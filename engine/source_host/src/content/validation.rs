use super::{
    EXPIRED, INVALID, LIMIT, Metadata, PERMISSION, Request, Response, Segment, Track, VERSION,
};
use crate::media::{identity, label};
use crate::policy::{NetworkPolicy, validate_public_https_url};
use std::collections::HashSet;
use std::time::{SystemTime, UNIX_EPOCH};

const MAX_MS: u64 = u32::MAX as u64;
const MAX_TEXT: usize = 1024 * 1024;
const MAX_EXACT_JSON_INTEGER: u64 = (1 << 53) - 1;
const LAST_UNIX_SECOND_9999: u64 = 253_402_300_799;
const WORK_KINDS: &[&str] = &[
    "novel",
    "comic",
    "manga",
    "manhwa",
    "manhua",
    "movie",
    "anime",
    "series",
    "serial",
    "audiobook",
    "podcast",
    "article",
    "rich_article",
    "epub",
    "pdf",
    "cbz",
    "mixed",
    "tv",
    "radio",
    "broadcast",
    "live",
];
const PART_KINDS: &[&str] = &[
    "chapter",
    "episode",
    "special",
    "volume",
    "track",
    "article",
    "document",
    "movie",
    "programme",
];

fn key(value: &str) -> bool {
    if !identity(value) || value.contains("//") || value.split('/').any(|p| matches!(p, "." | ".."))
    {
        return false;
    }
    if !value.contains([':', '%']) {
        return true;
    }
    let lower = value.to_ascii_lowercase();
    !["http:", "https:", "file:", "javascript:", "data:", "blob:"]
        .into_iter()
        .any(|prefix| lower.starts_with(prefix))
        && !["%3f", "%23", "%5c", "%2f%2f", "%25"]
            .into_iter()
            .any(|s| lower.contains(s))
}

fn cursor(value: &str) -> bool {
    label(value, 512) && value == value.trim() && !value.contains("://")
}

pub(super) fn request(req: &Request) -> Result<(), String> {
    if !key(&req.work_key)
        || req.cursor.as_deref().is_some_and(|s| !cursor(s))
        || req.part_key.as_deref().is_some_and(|s| !key(s))
        || req
            .asset_key
            .as_deref()
            .is_some_and(|s| !key(s) || req.part_key.is_none())
    {
        return Err(INVALID.into());
    }
    Ok(())
}

fn language(tag: &Option<String>) -> bool {
    tag.as_deref().is_none_or(|s| {
        s.len() <= 64
            && s.split(['-', '_'])
                .all(|part| !part.is_empty() && part.bytes().all(|c| c.is_ascii_alphanumeric()))
    })
}

fn name(value: &str) -> bool {
    value.len() <= 128
        && value.split('.').all(|part| {
            !part.is_empty()
                && part.bytes().all(|c| {
                    c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, b'_' | b'-')
                })
        })
}

fn metadata(values: &Metadata) -> bool {
    values.iter().all(|(namespace, item)| {
        namespace.contains('.')
            && name(namespace)
            && item.version > 0
            && item
                .values
                .iter()
                .all(|(field, value)| name(field) && label(value, 1024))
    })
}

fn body(value: &str, max: usize) -> bool {
    value.len() <= max
        && !value.trim().is_empty()
        && !value
            .chars()
            .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
}

fn unique(values: &[String], primary: &str, valid: impl Fn(&str) -> bool) -> bool {
    let mut keys = HashSet::new();
    values
        .iter()
        .all(|s| s != primary && valid(s) && keys.insert(s))
}

// Keep public links separate from temporary signed asset URLs. An encoded
// separator must not smuggle a query, credentials or path parameters into a
// public link. Unicode slugs and escaped spaces remain valid.
pub(crate) fn share_path(path: &str) -> bool {
    let mut bytes = path.bytes();
    while let Some(c) = bytes.next() {
        match c {
            b'%' => {
                let (Some(a), Some(b)) = (bytes.next(), bytes.next()) else {
                    return false;
                };
                if (a, b) != (b'2', b'0')
                    && !(matches!(a.to_ascii_lowercase(), b'8'..=b'9' | b'a'..=b'f')
                        && b.is_ascii_hexdigit())
                {
                    return false;
                }
            }
            b'/' | b'-' | b'_' | b'~' | b'.' => {}
            _ if c.is_ascii_alphanumeric() => {}
            _ => return false,
        }
    }
    true
}

fn link(raw: &str, policy: &NetworkPolicy, share: bool) -> Result<(), String> {
    let url = validate_public_https_url(raw).map_err(|_| PERMISSION)?;
    if raw.contains('\\')
        || raw.contains(char::is_control)
        || raw.contains(char::is_whitespace)
        || policy.validate_cached_response(raw, "").is_err()
        || share && (url.as_str() != raw || url.query().is_some() || !share_path(url.path()))
    {
        return Err(PERMISSION.into());
    }
    Ok(())
}

/// The optional v1 marker nominates a single direct image destination for
/// display. It is never an HTTP grant. Offline, extractor and asset lookups
/// cannot opt in, and the caller must still obtain consent for this chapter.
pub fn image_origin_for_review(segment: &Segment) -> Result<Option<String>, String> {
    let Some(marker) = segment.metadata.get(super::ILLUSTRATED) else {
        return Ok(None);
    };
    let Some(mode) = marker.values.get("origin") else {
        return Ok(None);
    };
    let [track] = segment.tracks.as_slice() else {
        return Err(INVALID.into());
    };
    if marker.version != VERSION
        || marker.values.len() != 1
        || mode != "review"
        || segment.kind != "image"
        || track.kind != "image"
        || track.deferred_key.is_some()
        || track.adaptive
        || track.cast
    {
        return Err(INVALID.into());
    }
    let raw = track.url.as_deref().ok_or(INVALID)?;
    let url = validate_public_https_url(raw).map_err(|_| PERMISSION)?;
    let domain = url.domain().ok_or(PERMISSION)?;
    // Compare the original bytes as well as the parsed URL. A noncanonical
    // authority, path normalization or hidden separator changes what is sent.
    if url.query().is_some()
        || url.path() == "/"
        || url.path().contains("//")
        || !share_path(url.path())
        || url.as_str() != raw && raw != format!("https://{domain}:443{}", url.path())
    {
        return Err(PERMISSION.into());
    }
    NetworkPolicy::reviewable_origin(&url)
        .map(Some)
        .map_err(|_| PERMISSION.into())
}

/// A scoped resolver can nominate direct media for a *later* origin review.
/// No catalog, follow-up request or metadata resource may ride along with it.
fn provider_selection(
    req: &Request,
    reply: &Response,
    editions: bool,
    menu: bool,
) -> Result<(), String> {
    if super::playback_provider_key(&req.work_key).is_none()
        || req.cursor.is_some()
        || req.part_key.is_some()
        || req.asset_key.is_some()
        || reply.next_cursor.is_some()
    {
        return Err(PERMISSION.into());
    }
    let work = &reply.work;
    let [part] = work.parts.as_slice() else {
        return Err(INVALID.into());
    };
    let max_segments = if editions { 3 } else { 1 };
    if !matches!(
        (work.kind.as_str(), part.kind.as_str()),
        ("movie" | "anime", "movie") | ("series" | "anime", "episode")
    ) || work.share_url.is_some()
        || !work.aliases.is_empty()
        || !work.titles.is_empty()
        || !work.external_ids.is_empty()
        || !work.collections.is_empty()
        || !work.metadata.is_empty()
        || !part.metadata.is_empty()
        || !(1..=max_segments).contains(&part.segments.len())
        || part.segments.iter().any(|segment| {
            segment.kind != "video"
                || !segment.metadata.is_empty()
                || !segment.markers.is_empty()
                || !segment.transcript.is_empty()
                || segment.tracks.is_empty()
        })
        || part.segments.iter().map(|s| s.tracks.len()).sum::<usize>() > 64
    {
        return Err(INVALID.into());
    }
    // valid_segment still requires a primary video. The regular track
    // validator also checks identities, labels, dimensions and expiry.
    if !menu && let Some(handoff) = crate::dependencies::delegation(reply, true)? {
        if handoff.cast || handoff.download {
            return Err(PERMISSION.into());
        }
        return Ok(());
    }
    for track in part.segments.iter().flat_map(|segment| &segment.tracks) {
        if !matches!(track.kind.as_str(), "video" | "subtitle") || track.cast || track.download {
            return Err(PERMISSION.into());
        }
        if menu && track.deferred_key.is_some() {
            // extractor_menu validated this opaque route, including its kind.
            continue;
        }
        let raw = track.url.as_deref().ok_or(INVALID)?;
        public_media(raw)?;
    }
    Ok(())
}

// A returned URL is a playback candidate only. Never merge it into the
// resolver's policy or allow it to become a catalog or account request.
fn public_media(raw: &str) -> Result<(), String> {
    let url = validate_public_https_url(raw).map_err(|_| PERMISSION)?;
    // URL parsing normalizes explicit :443, separators and whitespace.
    // Never review an authority different from the guest's original bytes.
    if url.as_str() != raw
        || raw.contains('\\')
        || raw.contains(char::is_control)
        || raw.contains(char::is_whitespace)
        || raw.as_bytes().windows(3).any(|s| {
            matches!(s, [b'%', b'0' | b'1', c] if c.is_ascii_hexdigit())
                || matches!(s, [b'%', b'7', b'f' | b'F'] | [b'%', b'5', b'c' | b'C'])
        })
    {
        return Err(PERMISSION.into());
    }
    NetworkPolicy::reviewable_origin(&url).map_err(|_| PERMISSION)?;
    Ok(())
}

/// The resolved page is a terminal list, never an alternate catalog, handoff
/// or media grant. The regular validators below enforce track uniqueness,
/// language, expiry, size and each URL's membership in the reviewed policy.
fn subtitle_selection(req: &Request, reply: &Response) -> Result<(), String> {
    let work = &reply.work;
    let [part] = work.parts.as_slice() else {
        return Err(INVALID.into());
    };
    let [segment] = part.segments.as_slice() else {
        return Err(INVALID.into());
    };
    if req.cursor.is_some()
        || req.part_key.is_some()
        || req.asset_key.is_some()
        || reply.next_cursor.is_some()
        || work.kind != "movie"
        || work.share_url.is_some()
        || !work.aliases.is_empty()
        || !work.titles.is_empty()
        || !work.external_ids.is_empty()
        || !work.collections.is_empty()
        || !work.metadata.is_empty()
        || part.kind != "movie"
        || part.key != "subtitles"
        || !part.metadata.is_empty()
        || segment.key != "subtitles"
        || segment.kind != "subtitle"
        || !segment.metadata.is_empty()
        || segment.text.is_some()
        || !segment.transcript.is_empty()
        || !segment.markers.is_empty()
        || !(1..=64).contains(&segment.tracks.len())
    {
        return Err(INVALID.into());
    }
    if segment.tracks.iter().any(|track| {
        track.kind != "subtitle"
            || track.url.is_none()
            || track.deferred_key.is_some()
            || track.download
            || track.cast
    }) {
        return Err(PERMISSION.into());
    }
    Ok(())
}

pub(super) fn response(
    reply: &mut Response,
    req: &Request,
    policy: &NetworkPolicy,
    lookup: super::Lookup,
) -> Result<(), String> {
    let work = &reply.work;
    let provider = lookup.provider();
    use super::Lookup;
    let editions = matches!(
        lookup,
        Lookup::Editions | Lookup::ProviderChoices { editions: true }
    );
    let first = req.cursor.is_none() && !req.work_key.starts_with("links.v1.svc.");
    let menu = matches!(
        lookup,
        Lookup::ExtractorChoices
            | Lookup::OnlineExtractor { choices: true }
            | Lookup::ProviderChoices { .. }
    ) && crate::dependencies::extractor_menu(reply, first)?;
    if provider {
        provider_selection(req, reply, editions, menu)?;
    }
    if lookup == Lookup::SubtitleProvider {
        subtitle_selection(req, reply)?;
    }
    if lookup.selected_extractor() && !menu {
        crate::dependencies::delegation(reply, first)?;
    }
    let advertised = req.cursor.is_none()
        && req.part_key.is_none()
        && req.asset_key.is_none()
        && reply.next_cursor.is_none()
        && matches!(lookup, super::Lookup::Offline { illustrated, playback }
            if illustrated && super::illustrated_index(work) || playback && super::playback_index(work));
    let illustrated = lookup == super::Lookup::ResolveIllustrated;
    let services = lookup == super::Lookup::ResolvePlaybackServices;
    let playback = services || lookup == super::Lookup::ResolvePlayback;
    let nested_catalog = |values: &Metadata| {
        super::online(values, super::PLAYBACK)
            || playback && super::online(values, super::ILLUSTRATED)
    };
    if reply.kind != "content"
        || reply.version != VERSION
        || reply
            .next_cursor
            .as_deref()
            .is_some_and(|s| !cursor(s) || Some(s) == req.cursor.as_deref())
        || work.key != req.work_key
        || !WORK_KINDS.contains(&work.kind.as_str())
        || !label(&work.title, 512)
        || !language(&work.language)
        || !unique(&work.aliases, &work.key, key)
        || !unique(&work.titles, &work.title, |s| label(s, 512))
        || !work
            .external_ids
            .iter()
            .all(|(id, value)| name(id) && key(value))
        || !metadata(&work.metadata)
        || work.parts.is_empty()
            && !advertised
            && !(illustrated && super::illustrated_index_end(req, reply))
        || !advertised && nested_catalog(&work.metadata)
        || illustrated && !super::illustrated_kind(work)
        || playback
            && (!super::playback_kind(work) || req.part_key.is_some() || req.asset_key.is_some())
        || req.part_key.is_some() && work.parts.len() != 1
    {
        return Err(INVALID.into());
    }
    if let Some(url) = &work.share_url {
        link(url, policy, true)?;
    }
    let mut groups = HashSet::new();
    for group in &work.collections {
        if !key(&group.key)
            || !groups.insert(group.key.as_str())
            || !label(&group.title, 512)
            || !matches!(group.kind.as_str(), "volume" | "season" | "collection")
        {
            return Err(INVALID.into());
        }
    }

    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| EXPIRED)?
        .as_secs();
    let mut expired_mirrors = false;
    let mut parts = HashSet::new();
    let (mut segment_count, mut cue_count, mut track_count) = (0, 0, 0);
    for part in &work.parts {
        if illustrated
            && (!matches!(
                part.kind.as_str(),
                "chapter" | "special" | "episode" | "volume"
            ) || req.part_key.is_none() && !part.segments.is_empty())
        {
            return Err(INVALID.into());
        }
        // A catalog entry without a configured service is display-only.
        // Keep the ordinary playback and extractor contracts unchanged.
        let listing = services
            && matches!(part.kind.as_str(), "movie" | "episode")
            && part.segments.is_empty();
        if playback
            && !listing
            && (!matches!(
                part.kind.as_str(),
                "chapter" | "episode" | "special" | "volume" | "track" | "movie"
            ) || !part
                .segments
                .iter()
                .any(|s| matches!(s.kind.as_str(), "audio" | "video")))
        {
            return Err(INVALID.into());
        }
        if !key(&part.key)
            || !parts.insert(&part.key)
            || !PART_KINDS.contains(&part.kind.as_str())
            || req
                .part_key
                .as_ref()
                .is_some_and(|id| id != &part.key || part.segments.is_empty())
            || part
                .collection_key
                .as_deref()
                .is_some_and(|id| !groups.contains(id))
            || !label(&part.title, 512)
            || !language(&part.language)
            || part.number.as_deref().is_some_and(|s| !label(s, 64))
            || [&part.scanlator, &part.publisher, &part.uploader]
                .into_iter()
                .flatten()
                .any(|s| !label(s, 256))
            || !matches!(
                part.direction.as_deref(),
                None | Some("ltr" | "rtl" | "vertical")
            )
            || !metadata(&part.metadata)
            || nested_catalog(&part.metadata)
        {
            return Err(INVALID.into());
        }
        let _ = crate::broadcast::programme(work, part)?;
        let mut keys = HashSet::new();
        let mut resolved = req.asset_key.is_none();
        for segment in &part.segments {
            segment_count += 1;
            cue_count += segment.transcript.len();
            track_count += segment.tracks.len();
            if segment_count > 100_000 || cue_count > 200_000 || track_count > 200_000 {
                return Err(LIMIT.into());
            }
            if !keys.insert(&segment.key)
                || !valid_segment(segment)
                || illustrated && !matches!(segment.kind.as_str(), "text" | "image")
                || playback && !matches!(segment.kind.as_str(), "audio" | "video" | "subtitle")
                || nested_catalog(&segment.metadata)
            {
                return Err(INVALID.into());
            }
            let pending = image_origin_for_review(segment)?;
            if let Some(_candidate) = &pending
                && (!illustrated || req.part_key.is_none() || req.asset_key.is_some())
            {
                return Err(PERMISSION.into());
            }
            let selected = req.asset_key.as_ref() == Some(&segment.key);
            resolved |= selected
                && (segment.text.is_some()
                    || segment.kind == "subtitle" && !segment.transcript.is_empty());
            for track in &segment.tracks {
                if !keys.insert(&track.key) || !compatible(&segment.kind, &track.kind) {
                    return Err(INVALID.into());
                }
                let public_stream = matches!(lookup, Lookup::OnlineExtractor { .. })
                    && segment.kind == "video"
                    && matches!(track.kind.as_str(), "video" | "subtitle")
                    && !track.cast
                    && !track.download
                    && track
                        .url
                        .as_deref()
                        .is_some_and(|raw| policy.validate_cached_response(raw, "").is_err());
                if public_stream && let Some(raw) = track.url.as_deref() {
                    public_media(raw)?;
                }
                check_track(
                    track,
                    policy,
                    provider || pending.is_some() || public_stream,
                )?;
                if track.expires_at.is_some_and(|n| n <= now) {
                    if (!provider && !lookup.selected_extractor())
                        || !matches!(segment.kind.as_str(), "video" | "audio")
                        || !menu && track.deferred_key.is_some()
                    {
                        return Err(EXPIRED.into());
                    }
                    expired_mirrors = true;
                }
                resolved |= track.url.is_some()
                    && (req.asset_key.as_ref() == Some(&track.key)
                        || selected && track.kind == segment.kind);
            }
        }
        if !resolved {
            return Err(INVALID.into());
        }
    }
    // All original fields, identities, destinations and limits were checked.
    // Keep a menu's shape even when one mirror expires. The player filters
    // each expired choice before display and again before use. Collapsing
    // the reply here could turn a sibling into an implicit single redirect.
    if expired_mirrors && menu {
        if !reply
            .work
            .parts
            .iter()
            .flat_map(|part| &part.segments)
            .any(|s| {
                s.tracks
                    .iter()
                    .any(|t| t.kind == s.kind && t.expires_at.is_none_or(|n| n > now))
            })
        {
            return Err(EXPIRED.into());
        }
    } else if expired_mirrors {
        for segment in reply
            .work
            .parts
            .iter_mut()
            .flat_map(|part| &mut part.segments)
        {
            let before = segment.tracks.len();
            segment
                .tracks
                .retain(|track| track.expires_at.is_none_or(|n| n > now));
            if segment.tracks.len() != before
                && !segment.tracks.iter().any(|t| t.kind == segment.kind)
            {
                if !editions {
                    return Err(EXPIRED.into());
                }
                // Never attach orphaned captions to another cut or language.
                segment.tracks.clear();
            }
        }
        if editions {
            for part in &mut reply.work.parts {
                part.segments.retain(|segment| !segment.tracks.is_empty());
                if part.segments.is_empty() {
                    return Err(EXPIRED.into());
                }
            }
        }
    }
    Ok(())
}

fn interval(start: u64, end: u64) -> bool {
    start < end && end <= MAX_MS
}

fn valid_segment(segment: &Segment) -> bool {
    if !key(&segment.key)
        || !metadata(&segment.metadata)
        || segment.alt.as_deref().is_some_and(|s| !body(s, 1024))
        || segment.narrator.as_deref().is_some_and(|s| !label(s, 256))
        || segment.start_ms.is_some_and(|n| n >= MAX_MS)
        || segment
            .end_ms
            .is_some_and(|n| !interval(segment.start_ms.unwrap_or(0), n))
        || segment
            .text
            .as_deref()
            .is_some_and(|text| !body(text, MAX_TEXT))
    {
        return false;
    }

    let format = segment.format.as_deref();
    let primary = segment.tracks.iter().any(|t| t.kind == segment.kind);
    let supported = match segment.kind.as_str() {
        "text" => {
            segment.text.is_some()
                && segment.tracks.is_empty()
                && matches!(format, None | Some("plain" | "text" | "html" | "markdown"))
        }
        "subtitle" => {
            (primary || segment.text.is_some() || !segment.transcript.is_empty())
                && matches!(
                    format,
                    None | Some("plain" | "text" | "srt" | "vtt" | "webvtt" | "ass" | "ssa")
                )
        }
        "image" | "audio" | "video" | "document" => {
            primary && segment.text.is_none() && format.is_none_or(|s| label(s, 64))
        }
        _ => false,
    };
    if !supported {
        return false;
    }
    // Preserve overlapping captions and their order. Only exact duplicates
    // are ambiguous when combining multiple tracks or a second page.
    let mut cues = HashSet::new();
    let mut markers = HashSet::new();
    segment.transcript.iter().all(|cue| {
        interval(cue.start_ms, cue.end_ms)
            && body(&cue.text, 1024)
            && cues.insert((cue.start_ms, cue.end_ms, &cue.text))
    }) && segment.markers.iter().all(|marker| {
        interval(marker.start_ms, marker.end_ms)
            && matches!(
                marker.kind.as_str(),
                "intro" | "outro" | "recap" | "preview" | "chapter" | "ad" | "highlight"
            )
            && markers.insert((marker.start_ms, marker.end_ms, &marker.kind))
    })
}

fn compatible(segment: &str, track: &str) -> bool {
    segment == track
        || matches!(
            (segment, track),
            ("video", "audio" | "subtitle") | ("audio", "subtitle")
        )
}

fn check_track(track: &Track, policy: &NetworkPolicy, pending_review: bool) -> Result<(), String> {
    if !key(&track.key)
        || !label(&track.label, 256)
        || !language(&track.language)
        || [&track.edition, &track.server]
            .into_iter()
            .flatten()
            .any(|s| !label(s, 256))
        || [&track.format, &track.codec, &track.region]
            .into_iter()
            .flatten()
            .any(|s| !label(s, 64))
        || !matches!(
            track.dynamic_range.as_deref(),
            None | Some("sdr" | "hdr" | "hdr10" | "hdr10_plus" | "dolby_vision" | "hlg")
        )
        || !matches!(
            (track.width, track.height),
            (None, None) | (Some(1..=65536), Some(1..=65536))
        )
        || track.bitrate == Some(0)
        || track.channels.is_some_and(|n| !(1..=64).contains(&n))
        || track
            .frame_rate_milli
            .is_some_and(|n| !(1..=1_000_000).contains(&n))
        || track
            .size
            .is_some_and(|n| !(1..=MAX_EXACT_JSON_INTEGER).contains(&n))
        || track.duration_ms.is_some_and(|n| !interval(0, n))
        || track.expires_at.is_some_and(|n| n > LAST_UNIX_SECOND_9999)
    {
        return Err(INVALID.into());
    }
    match (track.url.as_deref(), track.deferred_key.as_deref()) {
        // The caller checked this candidate independently. Returning it
        // never grants the source permission to fetch it.
        (Some(_), None) if pending_review => Ok(()),
        // Image tracks (manga/manhwa pages, inline illustrations, covers) may
        // be hosted on any public HTTPS CDN without origin allowlisting.
        (Some(url), None) if track.kind == "image" => {
            if policy.allow_loopback {
                policy
                    .validate_cached_url(url, true)
                    .map(|_| ())
                    .map_err(|_| PERMISSION.into())
            } else {
                let upgraded;
                let candidate = if let Some(rest) = url.strip_prefix("//") {
                    upgraded = format!("https://{rest}");
                    upgraded.as_str()
                } else if url
                    .get(..7)
                    .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
                {
                    upgraded = format!("https://{}", &url[7..]);
                    upgraded.as_str()
                } else {
                    url
                };
                if candidate.contains('\\')
                    || candidate.contains(char::is_control)
                    || candidate.contains(char::is_whitespace)
                {
                    return Err(PERMISSION.into());
                }
                validate_public_https_url(candidate)
                    .map(|_| ())
                    .map_err(|_| PERMISSION.into())
            }
        }
        (Some(url), None) => link(url, policy, false),
        (None, Some(handle)) if key(handle) => Ok(()),
        _ => Err(INVALID.into()),
    }
}
