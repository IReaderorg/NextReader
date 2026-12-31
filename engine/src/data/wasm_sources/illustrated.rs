//! Static descriptors run offline. Online chapter lookups and page images
//! use separate, explicit grants. No raw asset URL crosses the API.
mod cache;
mod disk;
mod download;
mod fetch;
mod freshness;
pub mod index;
mod legacy;
mod preview;
pub mod progress;
mod prose;
pub mod selected;

pub(in crate::data) use download::approved_download;

use super::{
    NetworkPolicy, SourceContext, WasmSourceSelection, host,
    resolution::{Extraction, Grant, book::BookSource as Source},
    sha256_hex, validate_public_https_url,
};
use crate::domain::illustrated::{IllustratedChapter, IllustratedPage, IllustratedPlan};
use omnira_source_host::content::{self, Part, Request, Segment, Track};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

const DENIED: &str = "source.permission";
const INVALID: &str = "source.invalid_response";
const LIMIT: &str = "source.limit";
const STALE: &str = "source.stale";
const UNSUPPORTED: &str = "source.unsupported";
const EXPIRED: &str = "source.expired";
const MAX_CHAPTERS: usize = 100_000;
const MAX_PAGES: usize = 10_000;
const MAX_EXTRACTORS: usize = 4;
const MAX_ORIGINS: usize = 256;
pub(super) const MAX_PAGE_BYTES: usize = 12 * 1024 * 1024;

pub(super) fn revoke(dir: &str, id: Option<&str>) {
    cache::cancel_pending(dir, id);
    index::revoke(dir, id);
    cache::revoke(dir, id);
    // A transient app lock cancels reads, but does not clear offline pages.
    // A targeted change (including sign-out) forgets that source's previews.
    if let Some(source) = id {
        disk::purge(dir, Some(&preview::scope(source)));
    }
}

struct Page {
    segment: String,
    ordinal: u32,
    key: String,
    track: Track,
    review_origin: Option<String>,
    extractor: Option<String>,
}

// Only the selected chapter's descriptors are retained in memory. All source
// binaries, work responses, unrelated parts and credentials are dropped.
struct Session {
    binding: String,
    chapter_title: String,
    next_title: Option<String>,
    grant: Grant,
    work: String,
    part: String,
    index_hint: Option<Arc<str>>,
    pages: HashMap<String, Page>,
    download: Option<download::Recipe>,
    origins: Vec<String>,
    extractors: HashMap<String, Grant>,
    cancelled: Arc<AtomicBool>,
    reads: cache::PageReads,
    images: cache::Images,
    linked: Option<selected::Link>,
    writer: selected::Writer,
    vertical: bool,
    preview: Option<preview::Preview>,
}

fn id(value: &impl serde::Serialize) -> Result<String, String> {
    Ok(sha256_hex(&serde_json::to_vec(value).map_err(|_| INVALID)?))
}

fn binding(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    chapter_key: &str,
) -> Result<String, String> {
    if chapter_key.len() != 64 || !chapter_key.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    check_selection(selection, book_url)?;
    id(&(dir, selection, book_url, chapter_key))
}

pub(super) fn work_key(url: &str, origins: &[String]) -> Result<String, String> {
    if let Some(origin) = origins.first()
        && let Some(key) = omnira_source_host::runtime::illustrated_path(url, origin)
    {
        super::check_linked_origin(url, origins).map_err(|_| DENIED)?;
        return Ok(key.to_owned());
    }
    super::video::work_key(url, origins)
}

fn check_selection(selection: &WasmSourceSelection, book_url: &str) -> Result<(), String> {
    if book_url.len() > 4096
        || selection.source_id.len() > 512
        || selection.expected_sha256.len() != 64
        || selection.expected_origins.len() > 128
        || selection.expected_cover_origins.len() > 128
        || selection
            .expected_origins
            .iter()
            .chain(&selection.expected_cover_origins)
            .any(|o| o.len() > 4096)
    {
        return Err(LIMIT.into());
    }
    Ok(())
}

impl Source {
    fn chapter(&self, part: &Part) -> Result<IllustratedChapter, String> {
        Ok(IllustratedChapter {
            key: id(&(
                "illustrated/v1",
                &self.grant.source_id,
                &self.work,
                &part.key,
            ))?,
            title: part.title.clone(),
            direction: part.direction.clone(),
        })
    }

    /// The work catalog may contain image descriptors directly, or parts
    /// that require a separate chapter request. Never request every chapter.
    fn chapters(
        &self,
        request: &cache::Metadata,
        mut visit: impl FnMut(&str, IllustratedChapter, Part, Option<&str>) -> Result<bool, String>,
    ) -> Result<Option<String>, String> {
        let runtime = host().for_source(&self.grant.source_id)?;
        let mut ctx = SourceContext::new(self.grant.policy.clone());
        ctx.cancelled = Arc::clone(&request.cancelled);
        let mut query = Request {
            work_key: self.work.clone(),
            ..Default::default()
        };
        let mut cursors = HashSet::new();
        let mut parts = HashSet::new();
        let mut work_kind = None;
        for _ in 0..500 {
            request.current()?;
            let response = runtime.content(&self.wasm, &query, &ctx)?;
            let work = response.work;
            if work_kind.as_ref().is_some_and(|kind| kind != &work.kind) {
                return Err(STALE.into());
            }
            if !matches!(
                work.kind.as_str(),
                "manga" | "manhua" | "manhwa" | "comic" | "cbz" | "mixed"
            ) {
                return Ok(None);
            }
            if content::illustrated_index(&work) {
                return Ok(Some(work.kind));
            }
            work_kind = Some(work.kind);
            let mut incoming = work.parts.into_iter().peekable();
            while let Some(part) = incoming.next() {
                if !parts.insert(part.key.clone()) {
                    return Err(INVALID.into());
                }
                if parts.len() > MAX_CHAPTERS {
                    return Err(LIMIT.into());
                }
                let chapter = matches!(
                    part.kind.as_str(),
                    "chapter" | "special" | "episode" | "volume"
                );
                if !chapter
                    || (!part.segments.is_empty()
                        && !part
                            .segments
                            .iter()
                            .any(|s| chosen(s, self.metadata_only).is_some()))
                {
                    continue;
                }
                // A display hint may use the next declared chapter in this
                // response, but must never cause an extra catalog request.
                let next = incoming
                    .peek()
                    .filter(|next| {
                        matches!(
                            next.kind.as_str(),
                            "chapter" | "special" | "episode" | "volume"
                        ) && (next.segments.is_empty()
                            || next
                                .segments
                                .iter()
                                .any(|s| chosen(s, self.metadata_only).is_some()))
                    })
                    .map(|next| next.title.as_str());
                if visit(&work.title, self.chapter(&part)?, part, next)? {
                    return Ok(None);
                }
            }
            let Some(cursor) = response.next_cursor else {
                return Ok(None);
            };
            if !cursors.insert(cursor.clone()) {
                return Err(INVALID.into());
            }
            query.cursor = Some(cursor);
        }
        Err(LIMIT.into())
    }

    fn segments(
        &self,
        part: &Part,
        request: &cache::Metadata,
        lookup: Option<&index::Lookup<'_>>,
        mut visit: impl FnMut(&Segment) -> Result<(), String>,
    ) -> Result<Option<String>, String> {
        let mut direction = part.direction.clone();
        if !part.segments.is_empty() {
            for segment in &part.segments {
                visit(segment)?;
            }
            return Ok(direction);
        }
        let runtime = host().for_source(&self.grant.source_id)?;
        let mut ctx = SourceContext::new(self.grant.policy.clone());
        ctx.cancelled = Arc::clone(&request.cancelled);
        let mut query = Request {
            work_key: self.work.clone(),
            part_key: Some(part.key.clone()),
            ..Default::default()
        };
        let mut cursors = HashSet::new();
        for _ in 0..500 {
            request.current()?;
            let response = match lookup {
                Some(active) => active.page(self, &query)?,
                None => runtime.content(&self.wasm, &query, &ctx)?,
            };
            let resolved = response.work.parts.first().ok_or(STALE)?;
            if lookup.is_some()
                && (resolved.key != part.key
                    || resolved.segments.is_empty()
                    || resolved
                        .segments
                        .iter()
                        .any(|row| !matches!(row.kind.as_str(), "text" | "image")))
            {
                return Err(INVALID.into());
            }
            if resolved.title != part.title || resolved.kind != part.kind {
                return Err(STALE.into());
            }
            if let Some(value) = &resolved.direction {
                if direction.as_ref().is_some_and(|prior| prior != value) {
                    return Err(STALE.into());
                }
                direction = Some(value.clone());
            }
            for segment in &resolved.segments {
                visit(segment)?;
            }
            let Some(cursor) = response.next_cursor else {
                return Ok(direction);
            };
            if !cursors.insert(cursor.clone()) {
                return Err(INVALID.into());
            }
            query.cursor = Some(cursor);
        }
        Err(LIMIT.into())
    }
}

fn chosen(segment: &Segment, metadata_only: bool) -> Option<&Track> {
    if segment.kind != "image" {
        return None;
    }
    let candidates = segment.tracks.iter().filter(|track| {
        supported(track)
            && (!metadata_only
                || track
                    .deferred_key
                    .as_deref()
                    .is_some_and(|k| k.starts_with("extract/")))
    });
    let first = candidates.clone().next()?;
    let now = fetch::now().ok();
    // A lower-cost copy is interchangeable only within the same edition,
    // language, region, server and retention policy. The chosen track still
    // determines the exact origins and extractor shown before reading.
    candidates
        .filter(|track| {
            track.language == first.language
                && track.edition == first.edition
                && track.region == first.region
                && track.server == first.server
                && track.download == first.download
        })
        .min_by_key(|track| {
            let expired = track
                .expires_at
                .zip(now)
                .is_some_and(|(until, now)| until <= now);
            let rank = match (track.width, track.height) {
                (Some(w), Some(h)) => {
                    let target = if h >= w.saturating_mul(3) { 800 } else { 1280 };
                    if w >= target {
                        (0, w - target)
                    } else if w >= target / 2 {
                        (1, target - w)
                    } else {
                        (3, target - w)
                    }
                }
                _ => (2, 0),
            };
            (expired, rank, track.size.unwrap_or(u64::MAX))
        })
}

fn supported(track: &Track) -> bool {
    track.kind == "image"
        && !track.adaptive
        && track
            .width
            .zip(track.height)
            .is_none_or(|(w, h)| crate::data::cover::page_dimensions(w, h))
        && track
            .size
            .is_none_or(|n| n <= MAX_PAGE_BYTES as u64)
        && track.format.as_ref().is_none_or(|s| {
            matches!(
                s.to_ascii_lowercase().as_str(),
                "jpg"
                    | "jpeg"
                    | "png"
                    | "webp"
                    | "gif"
                    | "image/jpeg"
                    | "image/jpg"
                    | "image/png"
                    | "image/webp"
                    | "image/gif"
            )
        })
}

pub fn catalog(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
) -> Result<Vec<IllustratedChapter>, String> {
    Ok(index::review(dir, selection, book_url)?.chapters)
}

pub(super) fn normalize_image_url(raw: &str, allow_loopback: bool) -> String {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("//") {
        format!("https://{rest}")
    } else if !allow_loopback
        && trimmed
            .get(..7)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
    {
        format!("https://{}", &trimmed[7..])
    } else {
        trimmed.to_owned()
    }
}

fn origin(raw: &str, grant: &Grant) -> Result<String, String> {
    let normalized = normalize_image_url(raw, grant.policy.allow_loopback);
    let url = if grant.policy.allow_loopback {
        grant
            .policy
            .validate_cached_url(&normalized, true)
            .map_err(|_| DENIED)?
    } else {
        validate_public_https_url(&normalized).map_err(|_| DENIED)?
    };
    NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED.into())
}

// Before consent only pin the extractor installation and its approved origins.
// Inspect and invoke that separate extension when this exact page is requested.
fn extractor<'a>(
    dir: &str,
    owner: &Grant,
    track: &Track,
    request: &cache::Metadata,
    pinned: &'a mut HashMap<String, Grant>,
) -> Result<Option<&'a Grant>, String> {
    let Some(key) = track
        .deferred_key
        .as_deref()
        .and_then(|k| k.strip_prefix("extract/"))
    else {
        return Ok(None);
    };
    let (source, _) = key.split_once('/').ok_or(INVALID)?;
    if !pinned.contains_key(source) {
        if pinned.len() >= MAX_EXTRACTORS {
            return Err(LIMIT.into());
        }
        request.pin(source)?;
        let (grant, _, _) =
            Extraction::grant_for_reference(dir, owner, track.deferred_key.as_deref())?
                .ok_or(INVALID)?;
        pinned.insert(grant.source_id.clone(), grant);
    }
    pinned.get(source).map(Some).ok_or_else(|| STALE.into())
}

pub fn plan(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    chapter_key: &str,
) -> Result<IllustratedPlan, String> {
    let binding = binding(dir, selection, book_url, chapter_key)?;
    let request = cache::Metadata::start(dir, &selection.source_id, Arc::default())?;
    let source = Source::open(dir, selection, book_url)?.ok_or(UNSUPPORTED)?;
    let mut selected = None;
    source.chapters(&request, |title, chapter, part, next| {
        if chapter.key != chapter_key {
            return Ok(false);
        }
        selected = Some((title.to_owned(), chapter, part, next.map(str::to_owned)));
        Ok(true)
    })?;
    describe(
        dir,
        book_url,
        binding,
        source,
        selected.ok_or(STALE)?,
        &request,
        None,
    )
}

fn describe(
    dir: &str,
    book_url: &str,
    binding: String,
    source: Source,
    (title, mut chapter, part, next_title): (String, IllustratedChapter, Part, Option<String>),
    request: &cache::Metadata,
    lookup: Option<&index::Lookup<'_>>,
) -> Result<IllustratedPlan, String> {
    let chapter_key = chapter.key.as_str();
    let mut generation = [0u8; 16];
    getrandom::fill(&mut generation).map_err(|_| STALE)?;
    let mut recipe = download::Recipe::new(&title, &part);
    let mut prose = prose::Passages::default();
    let mut pages = Vec::new();
    let mut descriptors = HashMap::new();
    let mut segments = HashSet::new();
    let mut extractors = HashMap::new();
    let mut origins = BTreeSet::new();
    let mut chapter_origin = None;
    let mut budget = 2 * 1024 * 1024usize;
    chapter.direction = source.segments(&part, request, lookup, |segment| {
        request.current()?;
        if !matches!(segment.kind.as_str(), "text" | "image") {
            recipe = None;
            return Ok(());
        }
        if segments.len() >= 4096 {
            return Err(LIMIT.into());
        }
        if !segments.insert(segment.key.clone()) {
            return Err(INVALID.into());
        }
        if segment.kind == "text" {
            if !prose.push(segment, book_url, source.metadata_only, &mut recipe) {
                recipe = None;
            }
            return Ok(());
        }
        if pages.len() >= MAX_PAGES {
            return Err(LIMIT.into());
        }
        let track = chosen(segment, source.metadata_only).ok_or(UNSUPPORTED)?;
        let other = extractor(dir, &source.grant, track, request, &mut extractors)?;
        let grant = other.unwrap_or(&source.grant);
        let review_origin = content::image_origin_for_review(segment)?;
        if let Some(candidate) = &review_origin {
            if lookup.is_none() || other.is_some() || source.metadata_only {
                return Err(DENIED.into());
            }
            // A chapter can span multiple resolve responses. Bind one review
            // origin across all cursors without extending the source's grants.
            if chapter_origin.get_or_insert_with(|| candidate.clone()) != candidate {
                return Err(INVALID.into());
            }
            origins.insert(candidate.clone());
        } else if let Some(raw) = &track.url {
            origins.insert(origin(raw, grant)?);
        } else {
            // A deferred resolution has not selected a host yet. Display its
            // entire potential destination set and never widen it afterwards.
            origins.extend(grant.policy.approved_origins.iter().cloned());
        }
        if origins.len() > MAX_ORIGINS {
            return Err(LIMIT.into());
        }
        let encoded = serde_json::to_vec(&(
            "illustrated-page/v1",
            generation,
            &binding,
            &source.grant.revision,
            &grant.revision,
            &segment.key,
            &segment.alt,
            track,
        ))
        .map_err(|_| INVALID)?;
        budget = budget.checked_sub(encoded.len()).ok_or(LIMIT)?;
        let page_id = sha256_hex(&encoded);
        if let Some(copy) = &mut recipe
            && !copy.page(segment, track, &page_id)
        {
            recipe = None;
        }
        let key = id(&("illustrated-position/v1", chapter_key, &segment.key))?;
        descriptors.insert(
            page_id.clone(),
            Page {
                segment: segment.key.clone(),
                ordinal: pages.len() as u32,
                key: key.clone(),
                track: track.clone(),
                review_origin,
                extractor: other.map(|g| g.source_id.clone()),
            },
        );
        let (width, height) = match (track.width, track.height) {
            (Some(w), Some(h)) if crate::data::cover::page_dimensions(w, h) => (w, h),
            _ => (0, 0),
        };
        pages.push(IllustratedPage {
            id: page_id,
            key,
            width,
            height,
            alt: segment.alt.as_ref().filter(|s| !s.contains("://")).cloned(),
            before_text: prose.take(),
            after_text: None,
        });
        Ok(())
    })?;
    let Some(last) = pages.last_mut() else {
        return Err(UNSUPPORTED.into());
    };
    last.after_text = prose.take();
    if prose.omitted {
        // Never present a fragment as the complete story.
        for page in &mut pages {
            page.before_text = None;
            page.after_text = None;
        }
    }
    source.grant.current()?;
    for grant in extractors.values() {
        grant.current()?;
    }
    let origins: Vec<_> = origins.into_iter().collect();
    let download = recipe.as_ref().map(|copy| {
        let mut processors: Vec<_> = extractors.keys().cloned().collect();
        processors.sort_unstable();
        super::attachments::illustrated_copy(
            &chapter.key,
            &pages[0].id,
            &chapter.title,
            &origins,
            copy.has_text(),
            processors,
        )
    });
    if let Some(active) = lookup {
        active.current()?;
    }
    let preview = request.reading.as_ref().and_then(|reading| {
        preview::Preview::for_plan(reading, &chapter, &pages, &descriptors, prose.omitted)
    });
    cache::remember(
        Session {
            binding,
            chapter_title: chapter.title.clone(),
            next_title,
            grant: source.grant,
            work: source.work,
            part: part.key,
            index_hint: lookup.and_then(|scope| scope.index_hint.clone()),
            pages: descriptors,
            download: recipe,
            origins: origins.clone(),
            extractors,
            cancelled: Arc::new(AtomicBool::new(false)),
            reads: cache::PageReads::default(),
            images: cache::Images::default(),
            linked: request.reading.as_ref().and_then(|r| r.link.clone()),
            writer: request
                .reading
                .as_ref()
                .map_or(selected::Writer::Catalog, |r| r.writer),
            vertical: chapter.direction.as_deref() == Some("vertical"),
            preview,
        },
        request,
    )?;
    Ok(IllustratedPlan {
        chapter,
        pages,
        origins,
        download,
        text_omitted: prose.omitted.then_some(true),
    })
}

fn approved_session(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    chapter_key: &str,
    page_id: &str,
    approved_origins: &[String],
    consent: bool,
) -> Result<std::sync::Arc<Session>, String> {
    if !consent
        || approved_origins.is_empty()
        || approved_origins.len() > MAX_ORIGINS
        || approved_origins.iter().any(|origin| origin.len() > 4096)
    {
        return Err(DENIED.into());
    }
    let key = binding(dir, selection, book_url, chapter_key)?;
    let session = cache::find(&key, page_id)?;
    // A warm page is still scoped to the exact reviewed chapter plan.
    if approved_origins != session.origins.as_slice() {
        let mut supplied = approved_origins.to_vec();
        supplied.sort_unstable();
        if supplied != session.origins {
            return Err(DENIED.into());
        }
    }
    Ok(session)
}

pub fn image(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    chapter_key: &str,
    page_id: &str,
    approved_origins: Vec<String>,
    consent: bool,
) -> Result<Vec<u8>, String> {
    read_image(
        dir,
        selection,
        &crate::domain::illustrated::IllustratedRead {
            book_url: book_url.into(),
            chapter_key: chapter_key.into(),
            page_id: page_id.into(),
            approved_origins,
            consent,
            operation_id: None,
        },
    )
}

pub fn read_image(
    dir: &str,
    selection: &WasmSourceSelection,
    request: &crate::domain::illustrated::IllustratedRead,
) -> Result<Vec<u8>, String> {
    read_variant(dir, selection, request, false)
}

pub(crate) fn read_variant(
    dir: &str,
    selection: &WasmSourceSelection,
    request: &crate::domain::illustrated::IllustratedRead,
    trim: bool,
) -> Result<Vec<u8>, String> {
    let session = approved_session(
        dir,
        selection,
        &request.book_url,
        &request.chapter_key,
        &request.page_id,
        &request.approved_origins,
        request.consent,
    )?;
    let page = session.pages.get(&request.page_id).ok_or(STALE)?;
    let job = request
        .operation_id
        .as_deref()
        .map(|op| super::jobs::Job::start(dir, selection, op))
        .transpose()?;
    let cancelled = if let Some(job) = &job {
        session.reads.watch(&session.cancelled, &job.0)?;
        &job.0
    } else {
        &session.cancelled
    };
    let bytes = fetch::page(&session, dir, selection, &request.page_id, page, cancelled)?;
    // The unmodified preview remains shared with normal and mixed pages.
    let bytes = if trim && !cancelled.load(Ordering::Acquire) {
        let trimmed = crate::data::chapter_images::borders(bytes);
        session.grant.current()?;
        if let Some(source) = &page.extractor {
            session.extractors.get(source).ok_or(STALE)?.current()?;
        }
        trimmed
    } else {
        bytes
    };
    // A cached read can race a close even on clients without an operation ID.
    if session.cancelled.load(Ordering::Acquire) || cancelled.load(Ordering::Acquire) {
        return Err("source.cancelled".into());
    }
    Ok(bytes)
}

/// Any page identifies this exact plan. Closing an evicted plan is a no-op,
/// even if the same chapter has already been opened again.
pub fn close(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    chapter_key: &str,
    page_id: &str,
) -> Result<(), String> {
    let key = binding(dir, selection, book_url, chapter_key)?;
    cache::close(&key, page_id)
}
