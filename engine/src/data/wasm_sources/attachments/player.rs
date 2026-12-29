//! Additional timed tracks for one selected episode. A player ticket owns
//! the scope. The caller cannot supply a different work, episode or segment.
use super::{
    Asset, AttachmentCatalog, AttachmentItem, DENIED, INVALID, Job, MAX_ORIGINS, NetworkPolicy,
    Part, Purpose, STALE, Segment, Source, Track, UNSUPPORTED, WasmSourceSelection, files, hash,
    public_label, validate_public_https_url,
};
use crate::domain::video::VideoCue;

#[derive(Clone)]
pub(crate) struct CaptionScope {
    pub(super) providers: Vec<super::providers::Provider>,
    selection: WasmSourceSelection,
    book_url: String,
    part_key: String,
    segment_key: String,
    playback_origin: String,
}

impl CaptionScope {
    pub(crate) fn new(
        selection: WasmSourceSelection,
        mut book_url: String,
        part_key: String,
        segment_key: String,
        playback_origin: String,
    ) -> Self {
        if let Some(at) = book_url.find(['?', '#']) {
            book_url.truncate(at);
        }
        let playback_origin = validate_public_https_url(&playback_origin)
            .ok()
            .and_then(|url| NetworkPolicy::canonical_origin(&url).ok())
            .unwrap_or_default();
        Self {
            providers: Vec::new(),
            selection,
            book_url,
            part_key,
            segment_key,
            playback_origin,
        }
    }

    pub(super) fn source(&self, dir: &str) -> Result<Source, String> {
        if self.playback_origin.is_empty()
            || self.part_key.is_empty()
            || self.segment_key.is_empty()
        {
            return Err(DENIED.into());
        }
        Source::open(dir, &self.selection, &self.book_url)?.ok_or_else(|| UNSUPPORTED.into())
    }

    pub(super) fn includes(&self, part: &Part) -> Result<bool, String> {
        if part.key != self.part_key {
            return Ok(false);
        }
        if part.kind == "programme"
            || !part.segments.iter().any(|segment| {
                segment.key == self.segment_key
                    && matches!(segment.kind.as_str(), "video" | "audio")
                    && segment
                        .tracks
                        .iter()
                        .any(|track| matches!(track.kind.as_str(), "video" | "audio"))
            })
        {
            return Err(STALE.into());
        }
        Ok(true)
    }

    pub(super) fn includes_segment(&self, segment: &Segment) -> bool {
        segment.key == self.segment_key || segment.kind == "subtitle"
    }

    // Ordinary same-origin tracks are already exposed on VideoQuality. Keep
    // standalone subtitle segments and unresolved references independent.
    pub(super) fn duplicate(&self, segment: &Segment, track: &Track) -> bool {
        if segment.key != self.segment_key || track.kind != "subtitle" {
            return false;
        }
        let Some(url) = track
            .url
            .as_deref()
            .and_then(|url| validate_public_https_url(url).ok())
        else {
            return false;
        };
        super::super::video::caption_format(&url, track.format.as_deref()).is_some()
            && NetworkPolicy::canonical_origin(&url)
                .is_ok_and(|origin| origin == self.playback_origin)
    }

    pub(super) fn bind(&self, item: &mut AttachmentItem, asset: Asset<'_>) -> Result<(), String> {
        if item.kind != "subtitle" || item.extension != "vtt" {
            return Err(DENIED.into());
        }
        match asset {
            Asset::Track(_, _, track) => item.title.clone_from(&track.label),
            Asset::Captions(_, segment) if timed_segment(segment) => {
                if let Some(title) = segment.alt.as_ref().filter(|s| public_label(s)) {
                    item.title.clone_from(title);
                }
            }
            _ => return Err(DENIED.into()),
        }
        // Scope and purpose are part of the approval. No exported attachment
        // ID works in the player, and a player ID can never authorize export.
        item.id = hash(&(
            "playback-caption/v1",
            &item.id,
            &self.part_key,
            &self.segment_key,
            &self.playback_origin,
        ))?;
        Ok(())
    }
}

pub(super) fn timed_segment(segment: &Segment) -> bool {
    segment.kind == "subtitle"
        && (!segment.transcript.is_empty()
            || segment.text.is_some()
                && matches!(
                    segment.format.as_deref(),
                    Some("srt" | "vtt" | "webvtt" | "ass" | "ssa")
                ))
}

/// The catalog reads offline descriptors only. No extractor job or caption
/// request runs until the reader chooses one of these exact destinations.
pub(in crate::data) fn captions(
    dir: &str,
    scope: &CaptionScope,
    job: &Job,
) -> Result<AttachmentCatalog, String> {
    let result = scope
        .source(dir)?
        .attachments(job, Purpose::Playback(scope));
    scope.with_providers(result, job)
}

pub(in crate::data) fn caption_cues(
    dir: &str,
    scope: &CaptionScope,
    id: &str,
    approved_origins: Vec<String>,
    job: &Job,
    consent: bool,
) -> Result<Vec<VideoCue>, String> {
    if !consent
        || approved_origins.len() > MAX_ORIGINS
        || approved_origins.iter().any(|s| s.len() > 4096)
    {
        return Err(DENIED.into());
    }
    if id.starts_with("sub.") {
        return scope.read_provider(dir, id, &approved_origins, job);
    }
    if id.len() != 64 || !id.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let source = scope.source(dir)?;
    let mut selected = None;
    source.scan(
        job,
        Purpose::Playback(scope),
        &mut std::collections::HashMap::new(),
        |item, asset, grant| {
            if item.id != id {
                return Ok(false);
            }
            if item.origins != approved_origins {
                return Err(DENIED.into());
            }
            source.grant.current()?;
            job.current()?;
            let cues = files::play(&source, &item, asset, grant, job, scope)?;
            if grant.source_id != source.grant.source_id {
                grant.current()?;
            }
            source.grant.current()?;
            job.current()?;
            selected = Some(cues);
            Ok(true)
        },
    )?;
    selected.ok_or_else(|| STALE.into())
}
