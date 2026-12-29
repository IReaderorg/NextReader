//! Dedicated extractors still implement the public Source and ExtendedSource
//! traits. Use the helpers independently or supply each piece directly.
use crate::capabilities::Failure;
use crate::capabilities::{CONTENT, Capability, EXTRACTOR, EXTRACTOR_ONLY};
use crate::content::{Page, Request, Track, extractor_reference};

/// Select a registered extractor by its exact HTTPS origin. Only the opaque
/// key reaches the extractor. A hostname is neither a URL nor an HTTP grant.
pub fn by_host(origin: &str, key: &str) -> Result<String, Failure> {
    let host = origin.strip_prefix("https://").ok_or(Failure::Permission)?;
    if host.len() > 253
        || !host.contains('.')
        || host.rsplit('.').next().is_some_and(|last| {
            last.bytes().all(|b| b.is_ascii_digit())
                || last
                    .strip_prefix("0x")
                    .is_some_and(|s| s.bytes().all(|b| b.is_ascii_hexdigit()))
        })
        || [
            ".local",
            ".internal",
            ".lan",
            ".home",
            ".home.arpa",
            ".localhost",
            ".onion",
        ]
        .iter()
        .any(|suffix| host.ends_with(suffix))
        || !host.bytes().any(|b| b.is_ascii_lowercase())
        || host.split('.').any(|label| {
            !(1..=63).contains(&label.len())
                || label.starts_with('-')
                || label.ends_with('-')
                || !label
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        })
    {
        return Err(Failure::Permission);
    }
    extractor_reference("host", key).map_err(|_| Failure::InvalidResponse)?;
    let reference = format!("extract/host/{host}/{key}");
    if reference.len() > 256 {
        return Err(Failure::InvalidResponse);
    }
    Ok(reference)
}

/// A single video or audio handoff, never a list of destinations. Older
/// hosts reject this response. Seeking, cast and download remain opt-in at
/// every hop. For direct renditions keep using `respond`.
pub fn delegate(request: &Request, track: Track) -> Result<Page, Failure> {
    use super::media::Edition;
    let edition = match track.kind.as_str() {
        "video" => Edition::video(),
        "audio" => Edition::audio(),
        _ => return Err(Failure::Permission),
    };
    handoff(request, edition, track)
}

pub(super) fn handoff(
    request: &Request,
    edition: super::media::Edition<'_>,
    track: Track,
) -> Result<Page, Failure> {
    let (key, cursor) = request.extraction()?;
    if cursor.is_some()
        || track.url.is_some()
        || matches!(track.key.as_str(), "handoff" | "selection")
        || !field(&track.key, 256)
        || !field(&track.label, 256)
        || track.kind != edition.primary
    {
        return Err(Failure::InvalidResponse);
    }
    let reference = track.deferred_key.as_deref().ok_or(Failure::Permission)?;
    if key.starts_with("links.v1.svc.") {
        return Err(Failure::Permission);
    }
    if key.starts_with("links.v1.builtin.") {
        super::playback::provider_selection(request, edition)?;
        if track.cast || track.download {
            return Err(Failure::Permission);
        }
    }
    check_reference(reference)?;
    let label = track.label.clone();
    let segment = edition.segment("handoff", vec![track]);
    let part = edition.part("selection", &label, vec![segment]);
    Ok(edition.work(key, &label, vec![part]).into())
}

fn check_reference(reference: &str) -> Result<(), Failure> {
    if reference.len() > 256 {
        return Err(Failure::Permission);
    }
    let (id, asset) = reference
        .strip_prefix("extract/")
        .and_then(|s| s.split_once('/'))
        .ok_or(Failure::Permission)?;
    if let ("host", Some((host, asset))) = (id, asset.split_once('/')) {
        by_host(&format!("https://{host}"), asset)?;
    } else {
        extractor_reference(id, asset).map_err(|_| Failure::InvalidResponse)?;
    }
    Ok(())
}

/// Offer a selected provider or extractor's alternatives for this episode.
/// Negotiate EXTRACTOR_ROUTING and EXTRACTOR_CHOICES v1 first. A reference
/// identifies a server, not an authorization. Never copy credentials or URLs
/// into the opaque service key. Use delegate for a single forwarding track.
pub fn choices(
    request: &Request,
    edition: super::media::Edition<'_>,
    title: &str,
    tracks: Vec<Track>,
) -> Result<Page, Failure> {
    let groups = vec![("alternatives", tracks)];
    let (count, deferred) = validate_groups(request, edition, title, &groups)?;
    if count < 2 || deferred == 0 {
        return Err(Failure::InvalidResponse);
    }
    Ok(render(request, edition, title, groups))
}

/// Negotiated features, never a grant. Use only capabilities both declared
/// by the guest and enabled by the current host. Multiple provider editions
/// additionally require PLAYBACK_EDITIONS, even without any handoffs.
#[derive(Clone, Copy, Eq, PartialEq)]
pub enum Routing {
    Direct,
    Single,
    Choices,
}

impl Routing {
    pub fn negotiated() -> Self {
        use crate::capabilities::{EXTRACTOR_CHOICES, EXTRACTOR_ROUTING};
        if !EXTRACTOR_ROUTING.supported() {
            Self::Direct
        } else if EXTRACTOR_CHOICES.supported() {
            Self::Choices
        } else {
            Self::Single
        }
    }
}

fn field(text: &str, max: usize) -> bool {
    !text.trim().is_empty() && text.len() <= max && !text.contains(char::is_control)
}

fn validate_groups(
    request: &Request,
    edition: super::media::Edition<'_>,
    title: &str,
    groups: &[(&str, Vec<Track>)],
) -> Result<(usize, usize), Failure> {
    let (key, cursor) = request.extraction()?;
    if cursor.is_some() || key.starts_with("links.v1.svc.") {
        return Err(Failure::Permission);
    }
    let provider = key.starts_with("links.v1.builtin.");
    if provider {
        super::playback::provider_selection(request, edition)?;
    }
    if !(1..=3).contains(&groups.len())
        || !matches!(edition.primary, "video" | "audio")
        || !field(title, 512)
    {
        return Err(Failure::InvalidResponse);
    }
    let mut ids = std::collections::BTreeSet::from(["selection"]);
    let mut count = 0;
    let mut deferred = 0;
    for (group, tracks) in groups {
        if !field(group, 256)
            || !ids.insert(*group)
            || tracks.len() > 64 - count
            || !tracks.iter().any(|t| t.kind == edition.primary)
        {
            return Err(Failure::InvalidResponse);
        }
        count += tracks.len();
        for track in tracks {
            if !field(&track.key, 256)
                || !field(&track.label, 256)
                || !ids.insert(track.key.as_str())
            {
                return Err(Failure::InvalidResponse);
            }
            if provider && (track.cast || track.download) {
                return Err(Failure::Permission);
            }
            if let Some(reference) = &track.deferred_key {
                if track.kind != edition.primary || track.url.is_some() || deferred == 16 {
                    return Err(Failure::InvalidResponse);
                }
                check_reference(reference)?;
                deferred += 1;
            } else if (track.kind != edition.primary && track.kind != "subtitle")
                || track.url.as_deref().is_none_or(|url| {
                    !url.starts_with("https://")
                        || url.len() > 4096
                        || url.contains(['#', '\\'])
                        || url.contains(char::is_whitespace)
                        || url.contains(char::is_control)
                })
            {
                return Err(Failure::InvalidResponse);
            }
        }
    }
    Ok((count, deferred))
}

fn render(
    request: &Request,
    edition: super::media::Edition<'_>,
    title: &str,
    groups: Vec<(&str, Vec<Track>)>,
) -> Page {
    let segments = groups
        .into_iter()
        .map(|(key, tracks)| edition.segment(key, tracks))
        .collect();
    let part = edition.part("selection", title, segments);
    edition.work(&request.work_key, title, vec![part]).into()
}

/// Build one selected episode from independently discovered renditions.
/// Input groups are stable edition keys and their own tracks, in source order.
/// Supply trusted Unix seconds. A partially expired menu keeps its shape so a
/// remaining mirror never becomes an implicit redirect. Hosts without choices
/// receive usable direct siblings only. A missing mirror is never auto-picked.
pub fn discovered(
    request: &Request,
    edition: super::media::Edition<'_>,
    title: &str,
    mut groups: Vec<(&str, Vec<Track>)>,
    routing: Routing,
    now: u64,
) -> Result<Page, Failure> {
    let (count, deferred) = validate_groups(request, edition, title, &groups)?;
    let live = |track: &Track| track.expires_at.is_none_or(|until| until > now);
    let primary = |track: &Track| track.kind == edition.primary && live(track);
    if !groups.iter().any(|(_, tracks)| tracks.iter().any(primary)) {
        return Err(Failure::Expired);
    }
    if count == 1 && deferred == 1 {
        if routing == Routing::Direct {
            return Err(Failure::Unsupported);
        }
        let track = groups[0].1.pop().ok_or(Failure::InvalidResponse)?;
        return handoff(request, edition, track);
    }
    if deferred == 0 || routing != Routing::Choices {
        for (_, tracks) in &mut groups {
            tracks.retain(|track| track.deferred_key.is_none() && live(track));
        }
        groups.retain(|(_, tracks)| tracks.iter().any(primary));
        if groups.is_empty() {
            return Err(Failure::Unsupported);
        }
    }
    Ok(render(request, edition, title, groups))
}

/// Call inside content for an offline extractor or resolve for an approved
/// online lookup. No HTTP call is made unless the supplied function makes it.
/// The returned work must belong to this request. Nested delegation is denied.
pub fn respond(
    request: &Request,
    load: impl FnOnce(&str, Option<&str>) -> Result<Page, Failure>,
) -> Result<Page, Failure> {
    let (key, cursor) = request.extraction()?;
    let page = load(key, cursor)?;
    if page.work.key != key
        || page.work.parts.is_empty()
        || page.next_cursor.as_deref().is_some_and(|next| {
            next.trim().is_empty() || next.trim() != next || Some(next) == cursor
        })
    {
        return Err(Failure::InvalidResponse);
    }
    for track in page
        .work
        .parts
        .iter()
        .flat_map(|p| &p.segments)
        .flat_map(|s| &s.tracks)
    {
        if track.deferred_key.is_some() {
            return Err(Failure::Permission);
        }
        if track.url.as_deref().is_none_or(|url| url.trim().is_empty()) {
            return Err(Failure::InvalidResponse);
        }
    }
    Ok(page)
}

/// Start an ExtendedSource::capabilities declaration for a dedicated service.
/// Extend it with RESOLVE and the specific host operations the service uses.
pub fn required() -> Vec<Capability> {
    vec![
        CONTENT.required(),
        EXTRACTOR.required(),
        EXTRACTOR_ONLY.required(),
    ]
}

/// Invoke inside impl Source next to manifest(). Dedicated extractors never
/// return listing data. The host enforces this independently of guest code.
#[macro_export]
macro_rules! extractor_catalog {
    () => {
        fn listings(&self) -> Vec<$crate::protocol::Listing> {
            Vec::new()
        }

        fn get_book_list(
            &self,
            _: &str,
            _: u32,
            _: &[$crate::protocol::FilterValue],
        ) -> Result<$crate::protocol::BookPage, String> {
            Err($crate::capabilities::Failure::Unsupported.into())
        }

        fn search(
            &self,
            _: &str,
            _: u32,
            _: &[$crate::protocol::FilterValue],
        ) -> Result<$crate::protocol::BookPage, String> {
            Err($crate::capabilities::Failure::Unsupported.into())
        }

        fn get_book_details(&self, _: &str) -> Result<$crate::protocol::BookDetails, String> {
            Err($crate::capabilities::Failure::Unsupported.into())
        }

        fn get_chapters(
            &self,
            _: &str,
            _: Option<u32>,
        ) -> Result<$crate::protocol::ChapterPage, String> {
            Err($crate::capabilities::Failure::Unsupported.into())
        }

        fn get_chapter_content(
            &self,
            _: &str,
        ) -> Result<Vec<$crate::protocol::ChapterPageContent>, String> {
            Err($crate::capabilities::Failure::Unsupported.into())
        }
    };
}

#[cfg(test)]
#[path = "templates_extractor_tests.rs"]
mod tests;
