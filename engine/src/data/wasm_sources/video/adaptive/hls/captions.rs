//! Optional WebVTT renditions use the selected session's transport. They are
//! never advertised to the decoder and do not enter its resource table.
mod timing;

use super::super::{MAX_OUTPUT, stream};
use super::{
    Build, Fields, INVALID, LIMIT, MAX_TRACKS, STALE, UNSUPPORTED, Url, group, hls_attributes,
    media, positive, sha256_hex, token, validate,
};
use crate::domain::{attachments::AttachmentItem, video::VideoCue};
use std::collections::HashSet;
use std::time::{Duration, Instant};

const MAX_CAPTION_SEGMENTS: usize = 256;
const MAX_TIME_MS: u64 = 48 * 60 * 60 * 1_000;

#[derive(Clone)]
pub(in super::super) struct Caption {
    pub(in super::super) item: AttachmentItem,
    url: Url,
}

#[derive(Default)]
pub(super) struct Renditions {
    referenced: HashSet<String>,
    rows: Vec<(String, Caption)>,
}

impl Renditions {
    pub(super) fn reference(&mut self, fields: &Fields<'_>) {
        if let Some(id) = fields.get("SUBTITLES")
            && !id.is_empty()
            && id.len() <= 128
        {
            self.referenced.insert(group(id));
        }
    }

    pub(super) fn offer(&mut self, build: &Build<'_>, base: &Url, fields: &Fields<'_>) {
        if self.rows.len() >= MAX_TRACKS
            || base != build.effective_root.as_ref().unwrap_or(&build.session.root)
            || build.asset.quality.live
            || build.asset.quality.replay
            || fields.keys().any(|key| {
                !matches!(
                    key.as_str(),
                    "TYPE"
                        | "URI"
                        | "GROUP-ID"
                        | "NAME"
                        | "LANGUAGE"
                        | "ASSOC-LANGUAGE"
                        | "DEFAULT"
                        | "AUTOSELECT"
                        | "FORCED"
                        | "CHARACTERISTICS"
                        | "STABLE-RENDITION-ID"
                )
            })
        {
            return;
        }
        let (Some(&id), Some(&name), Some(&uri)) = (
            fields.get("GROUP-ID"),
            fields.get("NAME"),
            fields.get("URI"),
        ) else {
            return;
        };
        let language = fields.get("LANGUAGE").copied();
        if id.is_empty()
            || id.len() > 128
            || name.is_empty()
            || name.len() > 128
            || !name
                .chars()
                .all(|c| c.is_alphanumeric() || " ._()-[]'’".contains(c))
            || language.is_some_and(|s| !token(s) || s.len() > 35)
        {
            return;
        }
        let Ok(url) = build.resolve(base, uri) else {
            return;
        };
        let group = group(id);
        if url == *base
            || self
                .rows
                .iter()
                .any(|(key, row)| *key == group && (row.url == url || row.item.title == name))
        {
            return;
        }
        let Ok(binding) = serde_json::to_vec(&(
            "hls-caption/v1",
            &build.session.ticket,
            url.as_str(),
            &group,
            name,
            language,
        )) else {
            return;
        };
        let item = AttachmentItem {
            id: format!("hls.{}", sha256_hex(&binding)),
            kind: "subtitle".into(),
            title: name.to_owned(),
            language: language.map(str::to_owned),
            extension: "vtt".into(),
            library_format: None,
            size: 0,
            extractor: None,
            additional_extractors: None,
            origins: vec![url.origin().ascii_serialization()],
        };
        self.rows.push((group, Caption { item, url }));
    }

    pub(super) fn finish(self) -> Vec<Caption> {
        let mut urls = HashSet::new();
        self.rows
            .into_iter()
            .filter_map(|(group, row)| {
                (self.referenced.contains(&group) && urls.insert(row.url.clone())).then_some(row)
            })
            .collect()
    }
}

struct Piece {
    url: Url,
    start_ms: u64,
    end_ms: u64,
}

struct Playlist {
    header: Option<Url>,
    pieces: Vec<Piece>,
}

// Validate the complete schedule before reading even the first subtitle.
// Reject gaps, discontinuities, encrypted keys, byte ranges, nested masters
// and partial/live playlists rather than inferring their synchronization.
fn playlist(build: &Build<'_>, base: &Url, text: &str) -> Result<Playlist, String> {
    if validate(text)? {
        return Err(UNSUPPORTED.into());
    }
    let mut target = None;
    let mut sequence = None;
    let mut pieces = Vec::new();
    let mut pending = None;
    let mut header = None;
    let mut ended = false;
    let mut start_ms = 0u64;
    let mut seen = HashSet::new();
    for line in text
        .lines()
        .skip(1)
        .map(str::trim)
        .filter(|line| !line.is_empty())
    {
        if !(build.active)() {
            return Err(STALE.into());
        }
        if ended && (line.starts_with("#EXT") || !line.starts_with('#')) {
            return Err(INVALID.into());
        }
        let (tag, value) = line.split_once(':').unwrap_or((line, ""));
        match tag {
            "#EXT-X-TARGETDURATION" => {
                let seconds = positive(value)?;
                if seconds > 3600 || target.replace(seconds).is_some() {
                    return Err(INVALID.into());
                }
            }
            "#EXT-X-MEDIA-SEQUENCE" => {
                let first = value.parse::<u64>().map_err(|_| INVALID)?;
                if !pieces.is_empty() || sequence.replace(first).is_some() {
                    return Err(INVALID.into());
                }
            }
            "#EXT-X-MAP" => {
                let attrs = hls_attributes(value).map_err(|_| INVALID)?;
                if !pieces.is_empty() || header.is_some() || attrs.len() != 1 {
                    return Err(UNSUPPORTED.into());
                }
                let url = build.resolve(base, attrs.get("URI").ok_or(INVALID)?)?;
                if url == *base || url == build.session.root {
                    return Err(INVALID.into());
                }
                header = Some(url);
            }
            "#EXTINF" => {
                if pending.replace(media::duration(value)?).is_some() {
                    return Err(INVALID.into());
                }
            }
            "#EXT-X-ENDLIST" if value.is_empty() && pending.is_none() => ended = true,
            "#EXT-X-PLAYLIST-TYPE" if value == "VOD" => {}
            "#EXT-X-DISCONTINUITY-SEQUENCE" if value == "0" => {}
            // validate() permits only METHOD=NONE and denies all session keys.
            "#EXT-X-KEY" | "#EXT-X-VERSION" | "#EXT-X-INDEPENDENT-SEGMENTS" => {}
            _ if tag.starts_with("#EXT") => return Err(UNSUPPORTED.into()),
            _ if line.starts_with('#') => {}
            _ => {
                if pieces.len() >= MAX_CAPTION_SEGMENTS {
                    return Err(LIMIT.into());
                }
                let duration = pending.take().ok_or(INVALID)?;
                let end_ms = start_ms.checked_add(duration).ok_or(LIMIT)?;
                if end_ms > MAX_TIME_MS {
                    return Err(LIMIT.into());
                }
                let url = build.resolve(base, line)?;
                if url == *base
                    || url == build.session.root
                    || header.as_ref() == Some(&url)
                    || !seen.insert(url.clone())
                {
                    return Err(INVALID.into());
                }
                pieces.push(Piece {
                    url,
                    start_ms,
                    end_ms,
                });
                start_ms = end_ms;
            }
        }
    }
    if !ended || pieces.is_empty() || target.is_none() || pending.is_some() {
        return Err(UNSUPPORTED.into());
    }
    Ok(Playlist { header, pieces })
}

fn load(build: &mut Build<'_>, url: &Url) -> Result<String, String> {
    if !(build.active)() {
        return Err(STALE.into());
    }
    build.asset.check()?;
    build.asset.media_origin(url, false)?;
    let limit = MAX_OUTPUT
        .checked_sub(build.input_bytes)
        .filter(|n| *n > 0)
        .ok_or(LIMIT)?;
    let remaining = build.deadline.saturating_duration_since(Instant::now());
    if remaining.is_zero() {
        return Err("video.network".into());
    }
    let text = stream::webvtt(
        build.session.client()?,
        url.clone(),
        limit,
        remaining.min(Duration::from_secs(10)),
        build.active,
        &|target| build.asset.redirect(target, build.active),
    )?;
    if !(build.active)() {
        return Err(STALE.into());
    }
    build.asset.check()?;
    build.input_bytes += text.len();
    if build.input_bytes > MAX_OUTPUT {
        return Err(LIMIT.into());
    }
    if text
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
    {
        return Err(INVALID.into());
    }
    Ok(text)
}

pub(in super::super) fn caption_cues(
    build: &mut Build<'_>,
    row: &Caption,
) -> Result<Vec<VideoCue>, String> {
    let (effective, source) = build.load(&row.url)?;
    let plan = playlist(build, &effective, &source)?;
    let header = match &plan.header {
        Some(url) => Some(timing::initialization(&load(build, url)?)?),
        None => None,
    };
    let mut timeline = timing::Timeline::default();
    for piece in plan.pieces {
        let text = load(build, &piece.url)?;
        timeline.append(&text, header, piece.start_ms, piece.end_ms)?;
    }
    if Instant::now() >= build.deadline {
        return Err("video.network".into());
    }
    timeline.finish()
}
