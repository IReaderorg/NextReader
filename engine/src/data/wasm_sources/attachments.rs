//! Review one offline descriptor at a time. Rebuild the same bounded catalog
//! on save so no token, raw asset URL or guest response needs to be retained.
mod files;
mod library;
pub(in crate::data) use library::illustrated_copy;
pub(super) use library::revoke;
pub use library::{finish_import, prepare_import};
mod player;
mod providers;
pub(super) use providers::subtitle_handles;
mod render;
pub(in crate::data) use render::paragraph;

pub(in crate::data) use player::{CaptionScope, caption_cues, captions};

use super::{
    NetworkPolicy, SourceContext, WasmSourceSelection, host,
    jobs::{self, Job},
    resolution::{Extraction, Grant, book::BookSource as Source},
    sha256_hex, validate_public_https_url,
};
use crate::domain::attachments::{AttachmentCatalog, AttachmentItem};
use omnira_source_host::content::{Part, Request, Segment, Track, Work};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

const INVALID: &str = "source.invalid_response";
const DENIED: &str = "source.permission";
const STALE: &str = "source.stale";
const UNSUPPORTED: &str = "source.unsupported";
const LIMIT: &str = "source.limit";
const MAX_FILE: usize = 2 * 1024 * 1024;
const MAX_PUBLICATION: usize = 32 * 1024 * 1024;
const MAX_PAGES: usize = 4;
const MAX_ITEMS: usize = 128;
const MAX_ORIGINS: usize = 32;

#[derive(Clone, Copy)]
enum Purpose<'a> {
    Export,
    Playback(&'a CaptionScope),
}

#[derive(Clone, Copy)]
enum Asset<'a> {
    Metadata(&'a Work),
    Chapter(&'a Part),
    Captions(&'a Part, &'a Segment),
    Track(&'a Part, &'a Segment, &'a Track),
}

fn hash(value: &impl serde::Serialize) -> Result<String, String> {
    Ok(sha256_hex(&serde_json::to_vec(value).map_err(|_| INVALID)?))
}

pub(super) fn public_label(text: &str) -> bool {
    !text.contains("://")
        && !text.trim_start().starts_with("//")
        && !text.contains('\\')
        && !text
            .split_once('?')
            .is_some_and(|(_, query)| query.contains('='))
        && !text.chars().any(|c| {
            c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
}

fn origin(raw: &str, grant: &Grant) -> Result<String, String> {
    grant
        .policy
        .validate_cached_response(raw, "")
        .map_err(|_| DENIED)?;
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED.into())
}

impl Asset<'_> {
    fn describe(
        &self,
        source: &Source,
        grant: &Grant,
        purpose: Purpose<'_>,
    ) -> Result<AttachmentItem, String> {
        let mut size = 0;
        let mut library_format = None;
        let mut origins = Vec::new();
        let (kind, title, language, extension, digest) = match *self {
            Self::Metadata(work) => (
                "metadata",
                work.title.clone(),
                work.language.clone(),
                "json",
                sha256_hex(&render::metadata(work)?),
            ),
            Self::Chapter(part) => {
                if part.segments.is_empty() {
                    origins.clone_from(&grant.policy.approved_origins);
                }
                library_format = Some("txt".to_owned());
                (
                    "chapter",
                    part.title.clone(),
                    part.language.clone(),
                    "txt",
                    hash(part)?,
                )
            }
            Self::Captions(part, segment) => {
                let kind = if segment.kind == "subtitle" {
                    "subtitle"
                } else {
                    "transcript"
                };
                let timed = !segment.transcript.is_empty()
                    || !matches!(segment.format.as_deref(), None | Some("plain" | "text"));
                if kind == "transcript" {
                    library_format = Some("txt".to_owned());
                }
                (
                    kind,
                    part.title.clone(),
                    part.language.clone(),
                    if timed { "vtt" } else { "txt" },
                    hash(&(&part.key, segment))?,
                )
            }
            Self::Track(part, segment, track) => {
                let format = files::format(track, segment, purpose).ok_or(UNSUPPORTED)?;
                origins = match &track.url {
                    Some(raw) => vec![origin(raw, grant)?],
                    None => grant.policy.approved_origins.clone(),
                };
                size = track.size.unwrap_or_default() as u32;
                let title = if part.title == track.label {
                    part.title.clone()
                } else {
                    format!("{} · {}", part.title, track.label)
                };
                if track.kind == "document" {
                    library_format = Some(format.library_format().to_owned());
                }
                let export = if size as usize > MAX_FILE {
                    ""
                } else {
                    format.extension()
                };
                (
                    track.kind.as_str(),
                    title,
                    track.language.clone().or_else(|| part.language.clone()),
                    export,
                    hash(&(&part.key, &segment.key, track))?,
                )
            }
        };
        if origins.len() > MAX_ORIGINS {
            return Err(LIMIT.into());
        }
        origins.sort_unstable();
        origins.dedup();
        let mut item = AttachmentItem {
            id: String::new(),
            kind: kind.to_owned(),
            title,
            extension: extension.to_owned(),
            library_format,
            language,
            size,
            extractor: (source.grant.source_id != grant.source_id).then(|| grant.source_id.clone()),
            additional_extractors: None,
            origins,
        };
        item.id = hash(&(
            "attachment/v1",
            &source.grant.profile,
            &source.grant.source_id,
            &source.grant.revision,
            &source.work,
            &grant.revision,
            digest,
            &item,
        ))?;
        if let Purpose::Playback(scope) = purpose {
            scope.bind(&mut item, *self)?;
        }
        Ok(item)
    }
}

impl Source {
    fn attachments(&self, job: &Job, purpose: Purpose<'_>) -> Result<AttachmentCatalog, String> {
        let mut items = Vec::new();
        let mut extractors = HashMap::new();
        let truncated = self.scan(job, purpose, &mut extractors, |item, _, _| {
            items.push(item);
            Ok(false)
        })?;
        // A later catalog page may have taken long enough for an earlier
        // extractor to be replaced. Publish only one current set of grants.
        let held = super::source_guard();
        self.grant.current_guarded(&held)?;
        for grant in extractors.values().flatten() {
            grant.current_guarded(&held)?;
        }
        job.current()?;
        Ok(AttachmentCatalog { items, truncated })
    }

    fn scan(
        &self,
        job: &Job,
        purpose: Purpose<'_>,
        extractors: &mut HashMap<String, Option<Grant>>,
        mut visit: impl FnMut(AttachmentItem, Asset<'_>, &Grant) -> Result<bool, String>,
    ) -> Result<bool, String> {
        let runtime = host().for_source(&self.grant.source_id)?;
        let mut context = SourceContext::new(self.grant.policy.clone());
        context.cancelled = Arc::clone(&job.0);
        context.limits.max_requests = 0;
        context.limits.deadline = std::time::Duration::from_secs(8);
        let mut query = Request {
            work_key: self.work.clone(),
            ..Default::default()
        };
        let mut cursors = HashSet::new();
        let mut parts = HashSet::new();
        let mut seen = HashSet::new();
        let mut budget = 256 * 1024usize;
        let mut emit = |asset: Asset<'_>| -> Result<bool, String> {
            job.current()?;
            if seen.len() >= MAX_ITEMS {
                return Ok(true);
            }
            let grant = if let Asset::Track(_, _, track) = asset {
                let Some(grant) = pin(&self.grant, track, extractors, purpose)? else {
                    return Ok(false);
                };
                if self.metadata_only && grant.source_id == self.grant.source_id {
                    return Ok(false);
                }
                grant
            } else {
                &self.grant
            };
            let item = asset.describe(self, grant, purpose)?;
            if !public_label(&item.title) {
                return Ok(false);
            }
            if !seen.insert(item.id.clone()) {
                return Err(INVALID.into());
            }
            let Some(left) =
                budget.checked_sub(serde_json::to_vec(&item).map_err(|_| INVALID)?.len())
            else {
                return Ok(true);
            };
            budget = left;
            visit(item, asset, grant)
        };
        let mut kind = None;
        for page in 0..MAX_PAGES {
            job.current()?;
            self.grant.current()?;
            let reply = runtime.content(&self.wasm, &query, &context)?;
            let work = &reply.work;
            if kind.as_ref().is_some_and(|s| s != &work.kind) {
                return Err(STALE.into());
            }
            kind = Some(work.kind.clone());
            if matches!(purpose, Purpose::Export)
                && page == 0
                && public_label(&work.title)
                && emit(Asset::Metadata(work))?
            {
                return Ok(true);
            }
            for part in &work.parts {
                if !parts.insert(part.key.clone()) {
                    return Err(INVALID.into());
                }
                // A programme's viewing window is never a file export grant.
                if part.kind == "programme" || !public_label(&part.title) {
                    continue;
                }
                if let Purpose::Playback(scope) = purpose
                    && !scope.includes(part)?
                {
                    continue;
                }
                let text = part.segments.iter().any(|s| s.kind == "text");
                let lazy = part.segments.is_empty()
                    && matches!(part.kind.as_str(), "chapter" | "article")
                    && matches!(work.kind.as_str(), "novel" | "article" | "rich_article");
                if matches!(purpose, Purpose::Export)
                    && !self.metadata_only
                    && (text || lazy)
                    && emit(Asset::Chapter(part))?
                {
                    return Ok(true);
                }
                for segment in &part.segments {
                    let inline = match purpose {
                        Purpose::Export => {
                            !segment.transcript.is_empty()
                                || segment.kind == "subtitle" && segment.text.is_some()
                        }
                        Purpose::Playback(scope) => {
                            if !scope.includes_segment(segment) {
                                continue;
                            }
                            player::timed_segment(segment)
                        }
                    };
                    if !self.metadata_only && inline && emit(Asset::Captions(part, segment))? {
                        return Ok(true);
                    }
                    for track in &segment.tracks {
                        if let Purpose::Playback(scope) = purpose
                            && scope.duplicate(segment, track)
                        {
                            continue;
                        }
                        if files::format(track, segment, purpose).is_some()
                            && emit(Asset::Track(part, segment, track))?
                        {
                            return Ok(true);
                        }
                    }
                }
                // Other episodes are outside the ticket even when pages remain.
                if matches!(purpose, Purpose::Playback(_)) {
                    return Ok(false);
                }
            }
            let Some(cursor) = reply.next_cursor else {
                return Ok(false);
            };
            if !cursors.insert(cursor.clone()) {
                return Err(INVALID.into());
            }
            query.cursor = Some(cursor);
        }
        Ok(true)
    }
}

// Pin only existing extractor grants during review. Never invoke an extractor
// until the exact descriptor and all destinations have been selected.
fn pin<'a>(
    owner: &'a Grant,
    track: &Track,
    pinned: &'a mut HashMap<String, Option<Grant>>,
    purpose: Purpose<'_>,
) -> Result<Option<&'a Grant>, String> {
    let Some(reference) = track
        .deferred_key
        .as_deref()
        .and_then(|value| value.strip_prefix("extract/"))
    else {
        return Ok(Some(owner));
    };
    let (source, _) = reference.split_once('/').ok_or(INVALID)?;
    if !pinned.contains_key(source) {
        if pinned.len() >= 4 {
            return Ok(None);
        }
        let result = match purpose {
            Purpose::Export => Extraction::grant_for_reference(
                &owner.profile,
                owner,
                track.deferred_key.as_deref(),
            )
            .map(|result| result.map(|(grant, _, _)| grant)),
            Purpose::Playback(_) => {
                Extraction::from_reference(&owner.profile, owner, track.deferred_key.as_deref())
                    .map(|result| result.map(|extractor| extractor.grant))
            }
        };
        let grant = match result {
            Ok(Some(grant)) => Some(grant),
            Err(error) if matches!(error.as_str(), "source.unavailable" | "source.permission") => {
                None
            }
            Err(error) => return Err(error),
            Ok(None) => return Err(INVALID.into()),
        };
        pinned.insert(source.to_owned(), grant);
    }
    Ok(pinned.get(source).and_then(Option::as_ref))
}

pub fn catalog(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    operation_id: &str,
) -> Result<AttachmentCatalog, String> {
    let job = Job::start(dir, selection, operation_id)?;
    if let Some(source) = Source::open(dir, selection, book_url)? {
        return source.attachments(&job, Purpose::Export);
    }
    job.current()?;
    Ok(AttachmentCatalog {
        items: Vec::new(),
        truncated: false,
    })
}

pub fn fetch(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    id: &str,
    approved_origins: Vec<String>,
    operation_id: &str,
    consent: bool,
) -> Result<Vec<u8>, String> {
    if !consent {
        return Err(DENIED.into());
    }
    let job = Job::start(dir, selection, operation_id)?;
    selected(
        dir,
        selection,
        book_url,
        id,
        &approved_origins,
        &job,
        |source, item, asset, grant, job| {
            let result = files::export(source, item, asset, grant, job, book_url)?;
            if result.is_empty() || result.len() > MAX_FILE {
                return Err(LIMIT.into());
            }
            if grant.source_id != source.grant.source_id {
                grant.current()?;
            }
            source.grant.current()?;
            job.current()?;
            Ok(result)
        },
    )
}

fn selected<T>(
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    id: &str,
    approved_origins: &[String],
    job: &Job,
    apply: impl FnOnce(&Source, &AttachmentItem, Asset<'_>, &Grant, &Job) -> Result<T, String>,
) -> Result<T, String> {
    if approved_origins.len() > MAX_ORIGINS || approved_origins.iter().any(|s| s.len() > 4096) {
        return Err(DENIED.into());
    }
    if id.len() != 64 || !id.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err("source.invalid".into());
    }
    job.current()?;
    let source = Source::open(dir, selection, book_url)?.ok_or(UNSUPPORTED)?;
    let mut result = None;
    let mut apply = Some(apply);
    source.scan(
        job,
        Purpose::Export,
        &mut HashMap::new(),
        |item, asset, grant| {
            if item.id != id {
                return Ok(false);
            }
            if item.origins != approved_origins {
                return Err(DENIED.into());
            }
            if grant.source_id != source.grant.source_id {
                jobs::using_extractor(&job.0, &grant.source_id)?;
            }
            source.grant.current()?;
            job.current()?;
            if grant.source_id != source.grant.source_id {
                grant.current()?;
            }
            let run = apply.take().ok_or(STALE)?;
            result = Some(run(&source, &item, asset, grant, job)?);
            Ok(true)
        },
    )?;
    result.ok_or_else(|| STALE.into())
}

pub fn cancel(
    dir: &str,
    selection: &WasmSourceSelection,
    operation_id: &str,
) -> Result<(), String> {
    jobs::cancel(dir, selection, operation_id)?;
    library::discard(dir, selection, operation_id)
}
