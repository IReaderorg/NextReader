//! Review one offline descriptor at a time. Rebuild the same bounded catalog
//! on save so no token, raw asset URL or guest response needs to be retained.
mod files;
mod render;

use super::{
    NetworkPolicy, SourceContext, WasmSourceSelection, host, jobs::{self, Job},
    resolution::{Extraction, Grant}, sha256_hex, validate_public_https_url, video::work_key,
};
use crate::domain::attachments::{AttachmentCatalog, AttachmentItem};
use nextreader_source_host::{
    content::{self, Part, Request, Segment, Track, Work},
    repository::approve_manifest_origins,
};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;

const INVALID: &str = "source.invalid_response";
const DENIED: &str = "source.permission";
const STALE: &str = "source.stale";
const UNSUPPORTED: &str = "source.unsupported";
const LIMIT: &str = "source.limit";
const MAX_FILE: usize = 2 * 1024 * 1024;
const MAX_PAGES: usize = 4;
const MAX_ITEMS: usize = 128;
const MAX_ORIGINS: usize = 32;

struct Source {
    grant: Grant,
    wasm: Vec<u8>,
    key: String,
    metadata_only: bool,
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

fn public_label(text: &str) -> bool {
    !text.contains("://") && !text.trim_start().starts_with("//") && !text.contains('\\')
        && !text.split_once('?').is_some_and(|(_, query)| query.contains('='))
        && !text.chars().any(|c| c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
}

fn origin(raw: &str, grant: &Grant) -> Result<String, String> {
    grant.policy.validate_cached_response(raw, "").map_err(|_| DENIED)?;
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED.into())
}

impl Asset<'_> {
    fn describe(&self, source: &Source, grant: &Grant) -> Result<AttachmentItem, String> {
        let mut size = 0;
        let mut origins = Vec::new();
        let (kind, title, language, extension, digest) = match *self {
            Self::Metadata(work) => (
                "metadata", work.title.clone(), work.language.clone(), "json",
                sha256_hex(&render::metadata(work)?),
            ),
            Self::Chapter(part) => {
                if part.segments.is_empty() {
                    origins.clone_from(&grant.policy.approved_origins);
                }
                ("chapter", part.title.clone(), part.language.clone(), "txt", hash(part)?)
            }
            Self::Captions(part, segment) => {
                let kind = if segment.kind == "subtitle" { "subtitle" } else { "transcript" };
                let timed = !segment.transcript.is_empty()
                    || !matches!(segment.format.as_deref(), None | Some("plain" | "text"));
                (kind, part.title.clone(), part.language.clone(), if timed { "vtt" } else { "txt" },
                    hash(&(&part.key, segment))?)
            }
            Self::Track(part, segment, track) => {
                let format = files::format(track, segment).ok_or(UNSUPPORTED)?;
                origins = match &track.url {
                    Some(raw) => vec![origin(raw, grant)?],
                    None => grant.policy.approved_origins.clone(),
                };
                size = track.size.unwrap_or_default() as u32;
                let title = if part.title == track.label { part.title.clone() }
                    else { format!("{} · {}", part.title, track.label) };
                (track.kind.as_str(), title, track.language.clone().or_else(|| part.language.clone()),
                    format.extension(), hash(&(&part.key, &segment.key, track))?)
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
            language,
            size,
            extractor: (source.grant.source_id != grant.source_id).then(|| grant.source_id.clone()),
            origins,
        };
        item.id = hash(&("attachment/v1", &source.grant.profile, &source.grant.source_id,
            &source.grant.revision, &source.key, &grant.revision, digest, &item))?;
        Ok(item)
    }
}

impl Source {
    fn open(
        dir: &str, selection: &WasmSourceSelection, book_url: &str,
    ) -> Result<Option<Self>, String> {
        let (grant, wasm) = Grant::snapshot(dir, selection)?;
        let (review, features) = host().for_source(&grant.source_id)?.inspect_contract(
            &wasm, &SourceContext::new(grant.policy.clone()),
        )?;
        if review.manifest.id != grant.source_id || review.manifest.nsfw {
            return Err(DENIED.into());
        }
        let primary = grant.policy.approved_origins.first().ok_or(DENIED)?;
        approve_manifest_origins(&review.manifest.base_urls, std::slice::from_ref(primary))
            .map_err(|_| DENIED)?;
        if !features.enabled.iter().any(|f| f.id == content::ID && f.version == content::VERSION) {
            return Ok(None);
        }
        let key = work_key(book_url, &grant.policy.approved_origins).map_err(|_| DENIED)?;
        let metadata_only = features.enabled.iter().any(|f| f.id == "source.metadata");
        Ok(Some(Self { grant, wasm, key, metadata_only }))
    }

    fn scan(
        &self, job: &Job,
        mut visit: impl FnMut(AttachmentItem, Asset<'_>, &Grant) -> Result<bool, String>,
    ) -> Result<bool, String> {
        let runtime = host().for_source(&self.grant.source_id)?;
        let mut context = SourceContext::new(self.grant.policy.clone());
        context.cancelled = Arc::clone(&job.0);
        context.limits.max_requests = 0;
        context.limits.deadline = std::time::Duration::from_secs(8);
        let mut query = Request { work_key: self.key.clone(), ..Default::default() };
        let mut cursors = HashSet::new();
        let mut parts = HashSet::new();
        let mut seen = HashSet::new();
        let mut extractors = HashMap::new();
        let mut budget = 256 * 1024usize;
        let mut emit = |asset: Asset<'_>| -> Result<bool, String> {
            job.current()?;
            if seen.len() >= MAX_ITEMS {
                return Ok(true);
            }
            let grant = if let Asset::Track(_, _, track) = asset {
                let Some(grant) = pin(&self.grant, track, &mut extractors)? else {
                    return Ok(false);
                };
                if self.metadata_only && grant.source_id == self.grant.source_id {
                    return Ok(false);
                }
                grant
            } else {
                &self.grant
            };
            let item = asset.describe(self, grant)?;
            if !public_label(&item.title) {
                return Ok(false);
            }
            if !seen.insert(item.id.clone()) {
                return Err(INVALID.into());
            }
            let Some(left) = budget.checked_sub(serde_json::to_vec(&item).map_err(|_| INVALID)?.len()) else {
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
            if page == 0 && public_label(&work.title) && emit(Asset::Metadata(work))? {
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
                let text = part.segments.iter().any(|s| s.kind == "text");
                let lazy = part.segments.is_empty() && matches!(part.kind.as_str(), "chapter" | "article")
                    && matches!(work.kind.as_str(), "novel" | "article" | "rich_article");
                if !self.metadata_only && (text || lazy) && emit(Asset::Chapter(part))? {
                    return Ok(true);
                }
                for segment in &part.segments {
                    if !self.metadata_only
                        && (!segment.transcript.is_empty() || segment.kind == "subtitle" && segment.text.is_some())
                        && emit(Asset::Captions(part, segment))?
                    {
                        return Ok(true);
                    }
                    for track in &segment.tracks {
                        if files::format(track, segment).is_some()
                            && emit(Asset::Track(part, segment, track))?
                        {
                            return Ok(true);
                        }
                    }
                }
            }
            let Some(cursor) = reply.next_cursor else { return Ok(false) };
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
) -> Result<Option<&'a Grant>, String> {
    let Some(reference) = track.deferred_key.as_deref().and_then(|value| value.strip_prefix("extract/")) else {
        return Ok(Some(owner));
    };
    let (source, _) = reference.split_once('/').ok_or(INVALID)?;
    if !pinned.contains_key(source) {
        if pinned.len() >= 4 {
            return Ok(None);
        }
        let result = Extraction::grant_for_reference(&owner.profile, owner, track.deferred_key.as_deref());
        let grant = match result {
            Ok(Some((grant, _, _))) => Some(grant),
            Err(error) if matches!(error.as_str(), "source.unavailable" | "source.permission") => None,
            Err(error) => return Err(error),
            Ok(None) => return Err(INVALID.into()),
        };
        pinned.insert(source.to_owned(), grant);
    }
    Ok(pinned.get(source).and_then(Option::as_ref))
}

pub fn catalog(
    dir: &str, selection: &WasmSourceSelection, book_url: &str, operation_id: &str,
) -> Result<AttachmentCatalog, String> {
    let job = Job::start(dir, selection, operation_id)?;
    let mut items = Vec::new();
    let mut truncated = false;
    if let Some(source) = Source::open(dir, selection, book_url)? {
        truncated = source.scan(&job, |item, _, _| {
            items.push(item);
            Ok(false)
        })?;
        source.grant.current()?;
    }
    job.current()?;
    Ok(AttachmentCatalog { items, truncated })
}

pub fn fetch(
    dir: &str, selection: &WasmSourceSelection, book_url: &str, id: &str,
    approved_origins: Vec<String>, operation_id: &str, consent: bool,
) -> Result<Vec<u8>, String> {
    if !consent || approved_origins.len() > MAX_ORIGINS || approved_origins.iter().any(|s| s.len() > 4096) {
        return Err(DENIED.into());
    }
    if id.len() != 64 || !id.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err("source.invalid".into());
    }
    let job = Job::start(dir, selection, operation_id)?;
    let source = Source::open(dir, selection, book_url)?.ok_or(UNSUPPORTED)?;
    let mut bytes = None;
    source.scan(&job, |item, asset, grant| {
        if item.id != id {
            return Ok(false);
        }
        if item.origins != approved_origins {
            return Err(DENIED.into());
        }
        source.grant.current()?;
        job.current()?;
        let result = files::export(&source, &item, asset, grant, &job, book_url)?;
        if result.is_empty() || result.len() > MAX_FILE {
            return Err(LIMIT.into());
        }
        if grant.source_id != source.grant.source_id {
            grant.current()?;
        }
        source.grant.current()?;
        job.current()?;
        bytes = Some(result);
        Ok(true)
    })?;
    bytes.ok_or_else(|| STALE.into())
}

pub fn cancel(dir: &str, selection: &WasmSourceSelection, operation_id: &str) -> Result<(), String> {
    jobs::cancel(dir, selection, operation_id)
}
