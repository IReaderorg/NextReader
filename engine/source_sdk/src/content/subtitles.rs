//! Independent subtitle providers for a reader-approved playback service.
use super::{MetadataValue, Page, Part, Request, Segment, Track, Work, opaque};
use crate::capabilities::{Failure, Feature};
use std::collections::BTreeSet;

pub const FEATURE: Feature = Feature::new("source.subtitle_providers", 1);
pub const METADATA: &str = "omnira.subtitles";

/// Public coordinates use the same suffix as the matching service video.
/// The host also checks the exact ID and episode on each HTTP request.
pub fn handle(slot: u8, target: &str) -> Result<String, Failure> {
    let key = format!("links.v1.svc.{slot}.subtitles.{target}");
    if !matches!(slot, 1 | 2)
        || !opaque(&key)
        || !matches!(target.split_once('.'), Some(("movie" | "series" | "anime", id)) if opaque(id))
    {
        return Err(Failure::InvalidResponse);
    }
    Ok(key)
}

/// Advertise an optional provider on a single movie or episode in the playback
/// index. Supply only slots exposed by the host after negotiating FEATURE.
pub fn advertise(part: &mut Part, slot: u8, target: &str) -> Result<(), Failure> {
    handle(slot, target)?;
    if !matches!(part.kind.as_str(), "movie" | "episode") {
        return Err(Failure::InvalidResponse);
    }
    let entry = part
        .metadata
        .entry(METADATA.into())
        .or_insert_with(|| MetadataValue {
            version: FEATURE.version,
            values: Default::default(),
        });
    let name = format!("slot{slot}");
    if entry.version != FEATURE.version || entry.values.contains_key(&name) {
        return Err(Failure::InvalidResponse);
    }
    entry.values.insert(name, target.into());
    Ok(())
}

/// Resolve the approved service independently of video selection. Return
/// only direct subtitle tracks. No video, pagination or extractor handoff.
pub fn respond(request: &Request, tracks: Vec<Track>) -> Result<Page, Failure> {
    let Some((slot, target)) = request
        .playback_links()?
        .and_then(|s| s.strip_prefix("svc."))
        .and_then(|s| s.split_once(".subtitles."))
    else {
        return Err(Failure::Permission);
    };
    if request.cursor.is_some()
        || handle(slot.parse().map_err(|_| Failure::Permission)?, target)? != request.work_key
    {
        return Err(Failure::Permission);
    }
    if tracks.is_empty() {
        return Err(Failure::Unavailable);
    }
    let mut keys = BTreeSet::new();
    if tracks.len() > 64
        || tracks.iter().any(|t| {
            t.kind != "subtitle"
                || t.key.is_empty()
                || t.key == "subtitles"
                || !keys.insert(&t.key)
                || t.label.trim().is_empty()
                || t.deferred_key.is_some()
                || t.cast
                || t.download
                || t.url
                    .as_ref()
                    .is_none_or(|url| !url.starts_with("https://") || url.len() > 4096)
        })
    {
        return Err(Failure::InvalidResponse);
    }
    Ok(Work {
        key: request.work_key.clone(),
        kind: "movie".into(),
        title: "Subtitles".into(),
        parts: vec![Part {
            key: "subtitles".into(),
            kind: "movie".into(),
            title: "Subtitles".into(),
            segments: vec![Segment {
                key: "subtitles".into(),
                kind: "subtitle".into(),
                tracks,
                ..Default::default()
            }],
            ..Default::default()
        }],
        ..Default::default()
    }
    .into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::content::{Part, Request, Track};

    #[test]
    fn subtitles_without_a_stream_are_scoped_to_one_service() {
        let mut part = Part {
            kind: "episode".into(),
            ..Part::default()
        };
        advertise(&mut part, 2, "series.tt123.1.4").expect("slot");
        assert_eq!(
            part.metadata["omnira.subtitles"].values["slot2"],
            "series.tt123.1.4"
        );
        assert!(advertise(&mut part, 2, "series.tt123.1.5").is_err());
        assert!(advertise(&mut part, 1, "https://wrong.test").is_err());
        let mut req = Request {
            work_key: "links.v1.svc.2.subtitles.series.tt123.1.4".into(),
            ..Request::default()
        };
        let track = Track::file(
            "en",
            "subtitle",
            "English",
            "https://media.test/en.vtt".into(),
        );
        let page = respond(&req, vec![track.clone()]).expect("caption only");
        assert_eq!(page.work.parts[0].segments[0].kind, "subtitle");
        assert!(respond(&req, vec![]).is_err());
        assert!(respond(&req, vec![track.clone(), track.clone()]).is_err());
        assert!(
            respond(
                &req,
                vec![Track {
                    kind: "video".into(),
                    ..track.clone()
                }]
            )
            .is_err()
        );
        req.work_key = "links.v1.svc.2.series.tt123.1.4".into();
        assert!(respond(&req, vec![track]).is_err());
    }
}
