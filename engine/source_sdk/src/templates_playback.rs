//! Optional callback collection for one chosen server. The source controls
//! discovery, loading and transformation. No network calls or extra imports.
use super::{extractor, media::Edition};
use crate::capabilities::Failure;
use crate::content::{Page, Request, Segment, Track};
use std::collections::BTreeSet;

/// Preserve callback order and keep the first successful track for each
/// stable key. Use one collector per server or edition, never per catalog.
#[derive(Default)]
pub struct Links {
    keys: BTreeSet<String>,
    tracks: Vec<Track>,
}

impl Links {
    /// Accept a direct video, audio or subtitle callback. A duplicate leaves
    /// the first result intact. The host revalidates every URL and right.
    pub fn add(&mut self, track: Track) -> Result<bool, Failure> {
        if track.deferred_key.is_some() {
            return Err(Failure::Permission);
        }
        if !matches!(track.kind.as_str(), "video" | "audio" | "subtitle")
            || track
                .url
                .as_deref()
                .is_none_or(|url| url.is_empty() || url.len() > 4096)
            || track.key.is_empty()
            || track.key.len() > 256
            || track.label.trim().is_empty()
            || track.label.len() > 256
        {
            return Err(Failure::InvalidResponse);
        }
        if self.keys.contains(&track.key) {
            return Ok(false);
        }
        if self.tracks.len() >= 1024 {
            return Err(Failure::InvalidResponse);
        }
        self.keys.insert(track.key.clone());
        self.tracks.push(track);
        Ok(true)
    }

    /// Use independently for a custom work, extractor, broadcast or transcript.
    pub fn segment(self, edition: Edition<'_>, key: &str) -> Result<Segment, Failure> {
        if !matches!(edition.primary, "audio" | "video")
            || self.keys.contains(key)
            || (edition.primary == "audio" && self.tracks.iter().any(|t| t.kind == "video"))
        {
            return Err(Failure::InvalidResponse);
        }
        if !self.tracks.iter().any(|t| t.kind == edition.primary) {
            return Err(Failure::Unavailable);
        }
        Ok(edition.segment(key, self.tracks))
    }
}

/// Return one registered extractor after an approved built-in lookup.
/// Negotiate EXTRACTOR_ROUTING first. The next module gets only the
/// opaque key and uses its own grant. Direct media still uses load_links.
pub fn handoff(
    request: &Request,
    edition: Edition<'_>,
    track: Track,
) -> Result<Page, Failure> {
    provider_selection(request, edition)?;
    if track.kind != edition.primary || track.cast || track.download {
        return Err(Failure::Permission);
    }
    extractor::handoff(request, edition, track)
}

pub(super) fn provider_selection(
    request: &Request,
    edition: Edition<'_>,
) -> Result<(), Failure> {
    let Some((provider, opaque)) = request
        .playback_links()?
        .and_then(|handle| handle.strip_prefix("builtin."))
        .and_then(|tail| tail.split_once('.'))
    else {
        return Err(Failure::Permission);
    };
    if !(1..=32).contains(&provider.len())
        || !provider.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'_' | b'-'))
        || matches!(opaque, "" | "." | "..")
        || !matches!(
            (edition.work_kind, edition.part_kind),
            ("movie" | "anime", "movie") | ("series" | "anime", "episode")
        )
        || edition.primary != "video"
    {
        return Err(Failure::Permission);
    }
    Ok(())
}

/// Call from ExtendedSource::resolve for a selected playback_server. Supply
/// the next opaque cursor or None. Resolver failures remain typed and the
/// caller can keep useful partial results by handling individual errors.
/// For an independent extractor use extractor::respond with Links::segment.
pub fn load_links(
    request: &Request,
    edition: Edition<'_>,
    title: &str,
    load: impl FnOnce(&str, Option<&str>, &mut Links) -> Result<Option<String>, Failure>,
) -> Result<Page, Failure> {
    let handle = request.playback_links()?.ok_or(Failure::Unsupported)?;
    if !matches!(edition.primary, "video" | "audio") || edition.part_kind == "programme" {
        return Err(Failure::Unsupported);
    }
    extractor::respond(request, |key, cursor| {
        let mut links = Links::default();
        let next_cursor = load(handle, cursor, &mut links)?;
        let segment = links.segment(edition, "renditions")?;
        let part = edition.part("selection", title, vec![segment]);
        Ok(Page {
            work: edition.work(key, title, vec![part]),
            next_cursor,
        })
    })
}

#[cfg(test)]
#[path = "templates_playback_tests.rs"]
mod tests;
