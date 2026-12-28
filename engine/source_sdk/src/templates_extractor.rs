//! Dedicated extractors still implement the public Source and ExtendedSource
//! traits. Use these two helpers independently or supply both pieces directly.
use crate::capabilities::Failure;
use crate::capabilities::{CONTENT, Capability, EXTRACTOR, EXTRACTOR_ONLY};
use crate::content::{Page, Request};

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
