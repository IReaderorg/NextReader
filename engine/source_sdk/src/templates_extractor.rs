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
    if cursor.is_some() || track.url.is_some() || track.key == "handoff" {
        return Err(Failure::InvalidResponse);
    }
    let reference = track.deferred_key.as_deref().ok_or(Failure::Permission)?;
    if reference.len() > 256 || key.starts_with("links.v1.svc.") {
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
    let label = track.label.clone();
    let segment = edition.segment("handoff", vec![track]);
    let part = edition.part("selection", &label, vec![segment]);
    Ok(edition.work(key, &label, vec![part]).into())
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
