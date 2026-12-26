//! Optional video preview metadata. A sheet is scoped to one segment and
//! a matching direct track. No URL here extends the installation's grants.
use crate::{
    content::{Segment, Track, Work},
    policy::{NetworkPolicy, validate_public_https_url},
};
use std::time::{SystemTime, UNIX_EPOCH};
use url::Url;

pub const ID: &str = "source.storyboard";
pub const VERSION: u32 = 1;

// Neither Debug nor Serialize: the sheet may have an expiring query.
pub struct Sheet {
    pub id: String,
    pub url: Url,
    pub columns: u32,
    pub rows: u32,
    pub frames: u32,
    pub interval_ms: u32,
    pub expires_at: Option<u64>,
}

impl Sheet {
    pub fn current(&self) -> bool {
        self.expires_at.is_none_or(|end| {
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .is_ok_and(|t| t.as_secs() < end)
        })
    }

    fn matches(&self, track: &Track) -> bool {
        track.kind == "video"
            && (self.frames == 1 || track.seekable)
            && track
                .url
                .as_deref()
                .and_then(|s| validate_public_https_url(s).ok())
                .is_some_and(|url| url.origin() == self.url.origin())
    }
}

fn parse(segment: &Segment) -> Option<Sheet> {
    let metadata = segment.metadata.get(ID)?;
    let values = &metadata.values;
    if segment.kind != "video"
        || metadata.version != VERSION
        || values.get("preview_allowed")? != "true"
        || values.keys().any(|key| {
            !matches!(
                key.as_str(),
                "id" | "url"
                    | "columns"
                    | "rows"
                    | "frames"
                    | "interval_ms"
                    | "expires_at"
                    | "preview_allowed"
            )
        })
    {
        return None;
    }
    let id = values.get("id")?;
    let raw = values.get("url")?;
    if id.len() > 96
        || !id.as_bytes().first()?.is_ascii_alphanumeric()
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
        || raw.len() > 1024
        || raw.contains(['\\', '#'])
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return None;
    }
    let number = |name: &str| {
        let value = values.get(name)?;
        if !value.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        value.parse::<u32>().ok()
    };
    let columns = number("columns")?;
    let rows = number("rows")?;
    let frames = number("frames")?;
    let interval_ms = number("interval_ms")?;
    if !(1..=16).contains(&columns)
        || !(1..=16).contains(&rows)
        || !(1..=columns * rows).contains(&frames)
        || !(500..=3_600_000).contains(&interval_ms)
    {
        return None;
    }
    let expires_at = match values.get("expires_at") {
        Some(raw) if raw.bytes().all(|b| b.is_ascii_digit()) => Some(
            raw.parse()
                .ok()
                .filter(|s| (1..=253_402_300_799u64).contains(s))?,
        ),
        Some(_) => return None,
        None => None,
    };
    let sheet = Sheet {
        id: id.clone(),
        url: validate_public_https_url(raw).ok()?,
        columns,
        rows,
        frames,
        interval_ms,
        expires_at,
    };
    sheet.current().then_some(sheet)
}

/// Discard unsupported optional metadata without losing ordinary playback.
pub(crate) fn apply(work: &mut Work, enabled: bool, policy: &NetworkPolicy) {
    work.metadata.remove(ID);
    for part in &mut work.parts {
        part.metadata.remove(ID);
        for segment in &mut part.segments {
            if !segment.metadata.contains_key(ID) {
                continue;
            }
            if !enabled
                || !parse(segment).is_some_and(|sheet| {
                    policy
                        .validate_cached_response(sheet.url.as_str(), "")
                        .is_ok()
                        && segment.tracks.iter().any(|track| sheet.matches(track))
                })
            {
                segment.metadata.remove(ID);
            }
        }
    }
}

pub fn for_track(segment: &Segment, track: &Track) -> Option<Sheet> {
    parse(segment).filter(|sheet| sheet.matches(track))
}
