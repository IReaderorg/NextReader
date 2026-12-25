//! Projection from the optional work graph to the decoder's small catalog.
//! Selection is by stable keys. Only the selected deferred track is resolved.
use super::{Grant, INVALID, LIMIT, STALE, UNSUPPORTED, extension, host, sha256_hex};
use super::super::resolution::Extraction;
use crate::domain::video::{VideoQualityPage, VideoCue, VideoEpisode, VideoMarker, VideoQuality, VideoTimeline};
use nextreader_source_host::{
    content::{Request, Segment, Track},
    policy::validate_public_https_url,
    runtime::SourceContext,
};
use nextreader_source_sdk::media::{Subtitle, VideoChoice};
use std::collections::HashSet;
use url::{Position, Url};

type Selected = (VideoChoice, VideoQuality, VideoTimeline);
const MAX_EPISODES: usize = 512;
const MAX_CHOICES: usize = 1024;

fn direct(track: &Track) -> Result<Option<Url>, String> {
    let Some(value) = &track.url else { return Ok(None) };
    let url = validate_public_https_url(value).map_err(|_| super::DENIED)?;
    if super::stream::format(&url, track.format.as_deref(), track.kind == "audio").is_none() {
        return Err(UNSUPPORTED.into());
    }
    Ok(Some(url))
}

fn timeline(segment: &Segment) -> Result<VideoTimeline, String> {
    let ms = |time| u32::try_from(time).map_err(|_| LIMIT.to_owned());
    let mut result = VideoTimeline::default();
    for cue in &segment.transcript {
        result.transcript.push(VideoCue {
            start_ms: ms(cue.start_ms)?,
            end_ms: ms(cue.end_ms)?,
            text: cue.text.clone(),
        });
    }
    for marker in &segment.markers {
        result.markers.push(VideoMarker {
            kind: marker.kind.clone(),
            start_ms: ms(marker.start_ms)?,
            end_ms: ms(marker.end_ms)?,
        });
    }
    Ok(result)
}

fn subtitles(segment: &Segment, origin: &Url) -> Vec<Subtitle> {
    segment.tracks.iter().filter_map(|track| {
        if track.kind != "subtitle" { return None; }
        let value = track.url.as_ref()?;
        let url = validate_public_https_url(value).ok()?;
        (url.origin() == origin.origin()
            && matches!(extension(&url).as_str(), "vtt" | "srt" | "ass" | "ssa"))
            .then(|| Subtitle {
                language: track.language.clone().unwrap_or_else(|| track.label.clone()),
                url: value.clone(),
            })
    }).collect()
}

fn describe(
    id: String,
    segment: &Segment,
    track: &Track,
    url: Option<&Url>,
) -> VideoQuality {
    let format = url.and_then(|url| {
        super::stream::format(url, track.format.as_deref(), track.kind == "audio")
    });
    VideoQuality {
        id,
        format: format.map(String::from),
        label: track.label.clone(),
        host: url.map(|u| u[Position::BeforeHost..Position::AfterPort].to_owned()).unwrap_or_default(),
        subtitles: url.map(|u| subtitles(segment, u).into_iter().map(|s| s.language).collect())
            .unwrap_or_default(),
        expires_at: track.expires_at.and_then(|v| i64::try_from(v).ok()),
        server: track.server.clone(),
        language: track.language.clone(),
        edition: track.edition.clone(),
        codec: track.codec.clone(),
        resolution: track.height,
        audio_only: track.kind == "audio",
        deferred: url.is_none(),
        adaptive: matches!(format, Some("hls" | "dash")) || (url.is_none() && track.adaptive),
        seekable: track.seekable,
        cast_allowed: track.cast,
        download_allowed: track.download,
    }
}

fn playable(
    id: String,
    segment: &Segment,
    track: &Track,
) -> Result<Selected, String> {
    let url = direct(track)?.ok_or(UNSUPPORTED)?;
    let choice = VideoChoice {
        quality: track.label.clone(),
        url: url.as_str().to_owned(),
        expires_at: track.expires_at,
        subtitles: subtitles(segment, &url),
    };
    Ok((choice, describe(id, segment, track, Some(&url)), timeline(segment)?))
}

pub(super) struct Query<'a> {
    pub dir: &'a str,
    pub grant: &'a Grant,
    pub wasm: &'a [u8],
    pub ctx: &'a SourceContext,
    pub key: String,
    pub selected: Option<&'a str>,
    pub previews: Option<(u32, &'a mut VideoQualityPage)>,
    pub metadata_only: bool,
}

type Picked = (Selected, Option<Grant>);

fn restrict(quality: &mut VideoQuality, original: &VideoQuality) {
    quality.download_allowed &= original.download_allowed;
    quality.cast_allowed &= original.cast_allowed;
    quality.seekable &= original.seekable;
}

fn extracted(
    owner: &Grant,
    extractor: Extraction,
    entry: &VideoQuality,
    selected: &str,
    mut previews: Option<(u32, &mut VideoQualityPage)>,
) -> Result<Picked, String> {
    let mut cursor = None;
    let mut seen = HashSet::new();
    let mut keys = HashSet::new();
    let mut count = 0;
    for page in 0..8 {
        owner.current()?;
        let response = extractor.page(cursor)?;
        let mut first = None;
        let addressed = previews.as_ref().is_none_or(|(requested, _)| *requested == page);
        if addressed {
            for part in &response.work.parts {
                for segment in &part.segments {
                    if !matches!(segment.kind.as_str(), "audio" | "video") {
                        continue;
                    }
                    for track in &segment.tracks {
                        count += 1;
                        if count > MAX_CHOICES { return Err(LIMIT.into()); }
                        if (entry.audio_only && track.kind != "audio")
                            || (!entry.audio_only && track.kind != "video")
                        {
                            continue;
                        }
                        let binding = (
                            &extractor.grant.revision, &part.key, &segment.key, &track.key,
                            &track.kind, &track.label, &track.language, &track.edition, &track.server,
                        );
                        let suffix = sha256_hex(&serde_json::to_vec(&binding).map_err(|_| INVALID)?);
                        let id = format!("{}{suffix}", entry.id);
                        if !keys.insert(id.clone()) {
                            return Err(INVALID.into());
                        }
                        if selected != entry.id && selected != id { continue; }
                        let Some(url) = direct(track).ok().flatten() else { continue };
                        if let Some((_, out)) = &mut previews {
                            if out.choices.len() >= 128 { return Err(LIMIT.into()); }
                            let mut value = describe(id.clone(), segment, track, Some(&url));
                            restrict(&mut value, entry);
                            out.choices.push(value);
                        }
                        if first.is_none() {
                            let (choice, mut quality, info) = playable(id, segment, track)?;
                            restrict(&mut quality, entry);
                            first = Some((choice, quality, info));
                        }
                    }
                }
            }
        }
        owner.current()?;
        extractor.grant.current()?;
        if let Some(selected) = first {
            if let Some((_, out)) = previews {
                out.has_next_page = response.next_cursor.is_some() && page < 7;
            }
            return Ok((selected, Some(extractor.grant)));
        }
        if addressed && previews.is_some() { return Err(UNSUPPORTED.into()); }
        let Some(next) = response.next_cursor else { break };
        if !seen.insert(next.clone()) { return Err(INVALID.into()); }
        cursor = Some(next);
    }
    Err(STALE.into())
}

pub(super) fn resolve(query: Query<'_>) -> Result<(Vec<VideoEpisode>, Option<Picked>), String> {
    let Query { dir, grant, wasm, ctx, key, selected, mut previews, metadata_only } = query;
    let runtime = host().for_source(&grant.source_id)?;
    let mut query = Request {
        work_key: key,
        part_key: None,
        asset_key: None,
        cursor: None,
    };
    let mut episodes = Vec::new();
    let mut seen_parts = HashSet::new();
    let mut seen_pages = HashSet::new();
    let mut count = 0;
    let mut picked = None;
    for _ in 0..4 {
        let response = runtime.content(wasm, &query, ctx)?;
        let work = response.work;
        for part in &work.parts {
            if !seen_parts.insert(part.key.as_str().to_owned()) {
                return Err(INVALID.into());
            }
            let mut choices = Vec::new();
            for segment in &part.segments {
                if !matches!(segment.kind.as_str(), "video" | "audio") {
                    continue;
                }
                for track in &segment.tracks {
                    if !matches!(track.kind.as_str(), "video" | "audio") {
                        continue;
                    }
                    if metadata_only && !track.deferred_key.as_deref().is_some_and(|s| s.starts_with("extract/")) {
                        continue;
                    }
                    let url = match direct(track) {
                        Ok(url) => url,
                        Err(error) if error == UNSUPPORTED => continue,
                        Err(error) => return Err(error),
                    };
                    count += 1;
                    if count > MAX_CHOICES { return Err(LIMIT.into()); }
                    let binding = (
                        &grant.revision, &work.key, &part.key, &segment.key, &track.key,
                        &track.deferred_key, &track.kind,
                        &track.label, &track.language, &track.edition, &track.server,
                    );
                    let id = sha256_hex(&serde_json::to_vec(&binding).map_err(|_| INVALID)?);
                    let entry = describe(id.clone(), segment, track, url.as_ref());
                    if let Some(target) = selected.filter(|s| s.starts_with(&id)) {
                        if picked.is_some() { return Err(INVALID.into()); }
                        if url.is_some() {
                            if target != id { return Err(STALE.into()); }
                            picked = Some((playable(id, segment, track)?, None));
                        } else if let Some(extractor) = Extraction::from_reference(
                            dir, grant, track.deferred_key.as_deref(),
                        )? {
                            picked = Some(extracted(grant, extractor, &entry, target, previews.take())?);
                        } else {
                            if target != id { return Err(STALE.into()); }
                            let resolved = runtime.content(wasm, &Request {
                                work_key: work.key.clone(),
                                part_key: Some(part.key.clone()),
                                asset_key: Some(track.key.clone()),
                                cursor: None,
                            }, ctx)?;
                            let resolved_segment = resolved.work.parts.iter()
                                .find(|it| it.key == part.key)
                                .and_then(|it| it.segments.iter().find(|it| it.key == segment.key))
                                .ok_or(STALE)?;
                            let actual = resolved_segment.tracks.iter().find(|it| {
                                it.key == track.key && it.kind == track.kind
                                    && it.language == track.language && it.edition == track.edition
                                    && it.server == track.server && it.label == track.label
                            }).ok_or(STALE)?;
                            let (choice, mut quality, info) = playable(id, resolved_segment, actual)?;
                            // A successful resolve cannot add playback destinations.
                            restrict(&mut quality, &entry);
                            picked = Some(((choice, quality, info), None));
                        }
                    }
                    choices.push(entry);
                }
            }
            if choices.is_empty() { continue; }
            if episodes.len() == MAX_EPISODES { return Err(LIMIT.into()); }
            let season = part.collection_key.as_ref()
                .and_then(|k| work.collections.iter().find(|c| c.key == *k && c.kind == "season"))
                .and_then(|c| c.number);
            episodes.push(VideoEpisode {
                key: part.key.clone(),
                title: part.title.clone(),
                season,
                episode: part.number.as_deref().and_then(|v| v.parse().ok()),
                choices,
            });
        }
        let Some(next) = response.next_cursor else {
            return Ok((episodes, picked));
        };
        if !seen_pages.insert(next.clone()) { return Err(INVALID.into()); }
        query.cursor = Some(next);
    }
    Err(LIMIT.into())
}
