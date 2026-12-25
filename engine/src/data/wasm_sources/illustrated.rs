//! Resolve one illustrated chapter offline. Only the requested page can use
//! the network, after an exact origin review. No raw asset URL crosses the API.
mod cache;
mod fetch;
pub mod progress;

use super::{
    NetworkPolicy, SourceContext, WasmSourceSelection, host, resolution::{Extraction, Grant},
    sha256_hex, validate_public_https_url, video::work_key,
};
use crate::domain::illustrated::{IllustratedChapter, IllustratedPage, IllustratedPlan};
use nextreader_source_host::{
    content::{self, Part, Request, Segment, Track},
    http::DEFAULT_MAX_COVER_BYTES,
    repository::approve_manifest_origins,
};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::sync::atomic::AtomicBool;

const DENIED: &str = "source.permission";
const INVALID: &str = "source.invalid_response";
const LIMIT: &str = "source.limit";
const STALE: &str = "source.stale";
const UNSUPPORTED: &str = "source.unsupported";
const EXPIRED: &str = "source.expired";
const MAX_CHAPTERS: usize = 1024;
const MAX_PAGES: usize = 1024;
const MAX_EXTRACTORS: usize = 4;
const MAX_ORIGINS: usize = 32;

struct Source {
    grant: Grant,
    wasm: Vec<u8>,
    work: String,
    metadata_only: bool,
}

struct Page {
    segment: String,
    ordinal: u32,
    key: String,
    track: Track,
    extractor: Option<String>,
}

// Only the selected chapter's descriptors are retained in memory. All source
// binaries, work responses, unrelated parts and credentials are dropped.
struct Session {
    binding: String,
    grant: Grant,
    work: String,
    part: String,
    pages: HashMap<String, Page>,
    origins: Vec<String>,
    extractors: HashMap<String, Grant>,
    cancelled: std::sync::Arc<AtomicBool>,
    images: cache::Images,
}

fn id(value: &impl serde::Serialize) -> Result<String, String> {
    Ok(sha256_hex(&serde_json::to_vec(value).map_err(|_| INVALID)?))
}

fn binding(
    dir: &str, selection: &WasmSourceSelection, book_url: &str, chapter_key: &str,
) -> Result<String, String> {
    if chapter_key.len() != 64 || !chapter_key.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    check_selection(selection, book_url)?;
    id(&(dir, selection, book_url, chapter_key))
}

fn check_selection(selection: &WasmSourceSelection, book_url: &str) -> Result<(), String> {
    if book_url.len() > 4096 || selection.source_id.len() > 512
        || selection.expected_sha256.len() != 64
        || selection.expected_origins.len() > 128 || selection.expected_cover_origins.len() > 128
        || selection.expected_origins.iter().chain(&selection.expected_cover_origins)
            .any(|o| o.len() > 4096)
    {
        return Err(LIMIT.into());
    }
    Ok(())
}

impl Source {
    fn open(
        dir: &str,
        selection: &WasmSourceSelection,
        book_url: &str,
    ) -> Result<Option<Self>, String> {
        let (grant, wasm) = Grant::snapshot(dir, selection)?;
        let ctx = SourceContext::new(grant.policy.clone());
        let (review, features) = host().for_source(&grant.source_id)?
            .inspect_contract(&wasm, &ctx).map_err(|_| INVALID)?;
        if review.manifest.id != grant.source_id || review.manifest.nsfw {
            return Err(DENIED.into());
        }
        let primary = grant.policy.approved_origins.first().ok_or(DENIED)?;
        approve_manifest_origins(&review.manifest.base_urls, std::slice::from_ref(primary))
            .map_err(|_| DENIED)?;
        if !features.enabled.iter().any(|entry| {
            entry.id == content::ID && entry.version == content::VERSION
        }) {
            cache::ordinary(selection);
            return Ok(None);
        }
        let metadata_only = features.enabled.iter().any(|e| e.id == "source.metadata");
        let work = work_key(book_url, &grant.policy.approved_origins)
            .map_err(|_| DENIED)?;
        Ok(Some(Self { grant, wasm, work, metadata_only }))
    }

    fn chapter(&self, part: &Part) -> Result<IllustratedChapter, String> {
        Ok(IllustratedChapter {
            key: id(&("illustrated/v1", &self.grant.source_id, &self.work, &part.key))?,
            title: part.title.clone(),
            direction: part.direction.clone(),
        })
    }

    /// The work catalog may contain image descriptors directly, or parts
    /// that require a separate chapter request. Never request every chapter.
    fn chapters(
        &self,
        mut visit: impl FnMut(IllustratedChapter, Part) -> Result<bool, String>,
    ) -> Result<(), String> {
        let runtime = host().for_source(&self.grant.source_id)?;
        let ctx = SourceContext::new(self.grant.policy.clone());
        let mut query = Request { work_key: self.work.clone(), ..Default::default() };
        let mut cursors = HashSet::new();
        let mut parts = HashSet::new();
        let mut work_kind = None;
        for _ in 0..8 {
            let response = runtime.content(&self.wasm, &query, &ctx)?;
            let work = response.work;
            if work_kind.as_ref().is_some_and(|kind| kind != &work.kind) {
                return Err(STALE.into());
            }
            if !matches!(work.kind.as_str(), "manga" | "manhua" | "manhwa" | "comic" | "cbz" | "mixed") {
                return Ok(());
            }
            work_kind = Some(work.kind);
            for part in work.parts {
                if !parts.insert(part.key.clone()) {
                    return Err(INVALID.into());
                }
                if parts.len() > MAX_CHAPTERS {
                    return Err(LIMIT.into());
                }
                let chapter = matches!(part.kind.as_str(), "chapter" | "special" | "episode" | "volume");
                if !chapter || (!part.segments.is_empty() && !part.segments.iter()
                    .any(|s| chosen(s, self.metadata_only).is_some()))
                {
                    continue;
                }
                if visit(self.chapter(&part)?, part)? {
                    return Ok(());
                }
            }
            let Some(cursor) = response.next_cursor else { return Ok(()) };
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
        let ctx = SourceContext::new(self.grant.policy.clone());
        let mut query = Request {
            work_key: self.work.clone(), part_key: Some(part.key.clone()), ..Default::default()
        };
        let mut cursors = HashSet::new();
        for _ in 0..8 {
            let response = runtime.content(&self.wasm, &query, &ctx)?;
            let resolved = response.work.parts.first().ok_or(STALE)?;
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
            let Some(cursor) = response.next_cursor else { return Ok(direction) };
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
    segment.tracks.iter().find(|track| {
        supported(track)
            && (!metadata_only || track.deferred_key.as_deref().is_some_and(|k| k.starts_with("extract/")))
    })
}

fn supported(track: &Track) -> bool {
    track.kind == "image" && !track.adaptive
        && track.size.is_none_or(|n| n <= DEFAULT_MAX_COVER_BYTES as u64)
        && track.format.as_ref().is_none_or(|s| matches!(s.to_ascii_lowercase().as_str(),
            "jpg" | "jpeg" | "png" | "webp" | "image/jpeg" | "image/jpg" | "image/png" | "image/webp"))
}

pub fn catalog(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
) -> Result<Vec<IllustratedChapter>, String> {
    if cache::known_ordinary(selection) {
        return Ok(Vec::new());
    }
    let _slot = cache::Slot::metadata()?;
    let Some(source) = Source::open(dir, selection, book_url)? else {
        return Ok(Vec::new());
    };
    let mut result = Vec::new();
    source.chapters(|chapter, _| {
        result.push(chapter);
        Ok(false)
    })?;
    source.grant.current()?;
    Ok(result)
}

fn origin(raw: &str, grant: &Grant) -> Result<String, String> {
    grant.policy.validate_cached_response(raw, "").map_err(|_| DENIED)?;
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED.into())
}

// Before consent only pin the extractor installation and its approved origins.
// Inspect and invoke that separate extension when this exact page is requested.
fn extractor<'a>(
    dir: &str,
    owner: &Grant,
    track: &Track,
    pinned: &'a mut HashMap<String, Grant>,
) -> Result<Option<&'a Grant>, String> {
    let Some(key) = track.deferred_key.as_deref().and_then(|k| k.strip_prefix("extract/")) else {
        return Ok(None);
    };
    let (source, _) = key.split_once('/').ok_or(INVALID)?;
    if !pinned.contains_key(source) {
        if pinned.len() >= MAX_EXTRACTORS {
            return Err(LIMIT.into());
        }
        let (grant, _, _) = Extraction::grant_for_reference(dir, owner, track.deferred_key.as_deref())?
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
    let _slot = cache::Slot::metadata()?;
    let mut generation = [0u8; 16];
    getrandom::fill(&mut generation).map_err(|_| STALE)?;
    let source = Source::open(dir, selection, book_url)?.ok_or(UNSUPPORTED)?;
    let mut selected = None;
    source.chapters(|chapter, part| {
        if chapter.key != chapter_key {
            return Ok(false);
        }
        selected = Some((chapter, part));
        Ok(true)
    })?;
    let (mut chapter, part) = selected.ok_or(STALE)?;
    let mut pages = Vec::new();
    let mut descriptors = HashMap::new();
    let mut segments = HashSet::new();
    let mut extractors = HashMap::new();
    let mut origins = BTreeSet::new();
    let mut budget = 2 * 1024 * 1024usize;
    chapter.direction = source.segments(&part, |segment| {
        if segment.kind != "image" {
            return Ok(());
        }
        if !segments.insert(segment.key.clone()) {
            return Err(INVALID.into());
        }
        if pages.len() >= MAX_PAGES {
            return Err(LIMIT.into());
        }
        let track = chosen(segment, source.metadata_only).ok_or(UNSUPPORTED)?;
        let other = extractor(dir, &source.grant, track, &mut extractors)?;
        let grant = other.unwrap_or(&source.grant);
        if let Some(raw) = &track.url {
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
            "illustrated-page/v1", generation, &binding, &source.grant.revision, &grant.revision,
            &segment.key, &segment.alt, track,
        )).map_err(|_| INVALID)?;
        budget = budget.checked_sub(encoded.len()).ok_or(LIMIT)?;
        let page_id = sha256_hex(&encoded);
        let key = id(&("illustrated-position/v1", chapter_key, &segment.key))?;
        descriptors.insert(page_id.clone(), Page {
            segment: segment.key.clone(),
            ordinal: pages.len() as u32,
            key: key.clone(),
            track: track.clone(),
            extractor: other.map(|g| g.source_id.clone()),
        });
        let (width, height) = match (track.width, track.height) {
            (Some(w), Some(h)) if w <= 4096 && h <= 4096 && w * h <= 4 * 1024 * 1024 => (w, h),
            _ => (0, 0),
        };
        pages.push(IllustratedPage {
            id: page_id, key, width, height,
            alt: segment.alt.as_ref().filter(|s| !s.contains("://")).cloned(),
        });
        Ok(())
    })?;
    if pages.is_empty() {
        return Err(UNSUPPORTED.into());
    }
    source.grant.current()?;
    for grant in extractors.values() {
        grant.current()?;
    }
    let origins: Vec<_> = origins.into_iter().collect();
    cache::remember(Session {
        binding, grant: source.grant, work: source.work, part: part.key, pages: descriptors,
        origins: origins.clone(), extractors, cancelled: std::sync::Arc::new(AtomicBool::new(false)),
        images: cache::Images::default(),
    })?;
    Ok(IllustratedPlan { chapter, pages, origins })
}

pub fn image(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    chapter_key: &str,
    page_id: &str,
    mut approved_origins: Vec<String>,
    consent: bool,
) -> Result<Vec<u8>, String> {
    if !consent || approved_origins.is_empty() || approved_origins.len() > MAX_ORIGINS
        || approved_origins.iter().any(|s| s.len() > 4096)
    {
        return Err(DENIED.into());
    }
    let key = binding(dir, selection, book_url, chapter_key)?;
    let session = cache::find(&key, page_id)?;
    approved_origins.sort_unstable();
    if approved_origins != session.origins {
        return Err(DENIED.into());
    }
    let page = session.pages.get(page_id).ok_or(STALE)?;
    fetch::page(&session, dir, selection, page_id, page)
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
