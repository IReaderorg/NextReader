//! source.broadcast v1 is scoped to an individual source.content programme.
//! An unrelated metadata namespace, media kind or a direct URL cannot confer
//! broadcast rights. Times are UTC Unix seconds and intervals are half-open.
use crate::content::{Part, Work};

pub const ID: &str = "source.broadcast";
pub const VERSION: u32 = 1;
const DENIED: &str = "source.permission";
const INVALID: &str = "source.invalid_response";
const MAX_TIME: u64 = 253_402_300_799;

#[derive(Clone, PartialEq, Eq, serde::Serialize)]
pub struct Programme {
    pub kind: String,
    pub channel: String,
    pub starts_at: Option<u64>,
    pub ends_at: Option<u64>,
    pub replay_until: Option<u64>,
    pub live_allowed: bool,
    pub seek_allowed: bool,
}

fn broadcast_work(work: &Work) -> bool {
    matches!(work.kind.as_str(), "tv" | "radio" | "broadcast" | "live")
}

/// A metadata provider and each extractor negotiate independently.
pub(crate) fn require(work: &Work, enabled: bool) -> Result<(), String> {
    if !enabled
        && (broadcast_work(work)
            || work
                .parts
                .iter()
                .any(|part| part.kind == "programme" || part.metadata.contains_key(ID)))
    {
        return Err(DENIED.into());
    }
    Ok(())
}

pub fn programme(work: &Work, part: &Part) -> Result<Option<Programme>, String> {
    if work.metadata.contains_key(ID) || part.segments.iter().any(|s| s.metadata.contains_key(ID)) {
        return Err(INVALID.into());
    }
    let Some(metadata) = part.metadata.get(ID) else {
        return if broadcast_work(work) || part.kind == "programme" {
            Err(DENIED.into())
        } else {
            Ok(None)
        };
    };
    if metadata.version != VERSION {
        return Err("source.incompatible".into());
    }
    if part.kind != "programme" || !(broadcast_work(work) || work.kind == "mixed") {
        return Err(INVALID.into());
    }
    let values = &metadata.values;
    if values.keys().any(|k| {
        !matches!(
            k.as_str(),
            "kind" | "channel" | "starts_at" | "ends_at" | "replay_until" | "live" | "seek"
        )
    }) {
        return Err(INVALID.into());
    }
    let flag = |name: &str| match values.get(name).map(String::as_str) {
        Some("true") => Ok(true),
        Some("false") => Ok(false),
        _ => Err(INVALID),
    };
    let time = |name: &str| {
        values
            .get(name)
            .map(|raw| {
                if raw.len() > 12 || !raw.bytes().all(|c| c.is_ascii_digit()) {
                    return Err(INVALID);
                }
                raw.parse::<u64>()
                    .ok()
                    .filter(|v| (1..=MAX_TIME).contains(v))
                    .ok_or(INVALID)
            })
            .transpose()
    };
    let kind = values.get("kind").ok_or(INVALID)?;
    let channel = values.get("channel").ok_or(INVALID)?;
    if !matches!(kind.as_str(), "tv" | "radio")
        || matches!(work.kind.as_str(), "tv" | "radio") && *kind != work.kind
        || !crate::media::label(channel, 160)
        || channel.trim() != channel
        || channel.contains("://")
        || channel
            .chars()
            .any(|c| matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
        || kind == "radio" && part.segments.iter().any(|s| s.kind == "video")
    {
        return Err(INVALID.into());
    }
    let starts_at = time("starts_at")?;
    let ends_at = time("ends_at")?;
    let replay_until = time("replay_until")?;
    let live_allowed = flag("live")?;
    let seek_allowed = flag("seek")?;
    match (starts_at, ends_at) {
        (None, None) if live_allowed && replay_until.is_none() => (),
        (Some(start), Some(end)) if start < end && replay_until.is_none_or(|t| t > end) => (),
        _ => return Err(INVALID.into()),
    }
    Ok(Some(Programme {
        kind: kind.clone(),
        channel: channel.clone(),
        starts_at,
        ends_at,
        replay_until,
        live_allowed,
        seek_allowed,
    }))
}
