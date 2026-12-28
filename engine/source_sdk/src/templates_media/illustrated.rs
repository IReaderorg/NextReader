//! Optional helpers for sources whose image identity is the position in a
//! chapter. Use media::pages instead when the source provides stable page IDs.
use super::{Edition, select_illustrated};
use crate::capabilities::Failure;
use crate::content::{MetadataValue, Page, Request, Segment, Track, VERSION};

const MAX_IMAGES: usize = 1024;
const REVIEW: &str = "omnira.illustrated";

impl Edition<'_> {
    /// Supply URLs in reading order. Offset counts earlier images in this
    /// chapter, independent of cursor size, filenames and the current CDN.
    /// Preserve the page-N / image-N identities used by the illustrated guests.
    pub fn numbered_images(
        &self,
        offset: usize,
        urls: impl IntoIterator<Item = String>,
    ) -> Result<Vec<Segment>, Failure> {
        if self.primary != "image" || self.part_kind != "chapter" {
            return Err(Failure::Unsupported);
        }
        if offset >= MAX_IMAGES {
            return Err(Failure::InvalidResponse);
        }
        let mut images = Vec::new();
        for url in urls {
            if images.len() >= MAX_IMAGES - offset || url.len() > 4096 {
                return Err(Failure::InvalidResponse);
            }
            let (host, path) = url
                .strip_prefix("https://")
                .and_then(|rest| rest.split_once('/'))
                .ok_or(Failure::InvalidResponse)?;
            if host.is_empty()
                || host.contains(['@', '?', '#'])
                || path.is_empty()
                || url.contains(['\\', '#'])
                || url.chars().any(|c| c.is_control() || c.is_whitespace())
            {
                return Err(Failure::InvalidResponse);
            }
            let n = offset + images.len() + 1;
            let track = Track::file(&format!("image-{n}"), "image", &format!("Page {n}"), url);
            images.push(self.segment(&format!("page-{n}"), vec![track]));
        }
        if images.is_empty() {
            return Err(Failure::InvalidResponse);
        }
        Ok(images)
    }
}

/// Only in an approved illustrated chapter resolve, after the source has
/// checked the assignment. The marker asks the reader to review one origin.
/// It never grants access. The host validates public URLs and enforces consent
/// across cursors. Use ordinary tracks for already granted image servers.
pub fn review_origin(request: &Request, page: Page, origin: &str) -> Result<Page, Failure> {
    if request.part_key.as_deref().is_none_or(str::is_empty) || request.asset_key.is_some() {
        return Err(Failure::Permission);
    }
    let authority = origin.strip_prefix("https://").ok_or(Failure::Permission)?;
    let domain = authority.strip_suffix(":443").unwrap_or(authority);
    if domain.len() > 253
        || !domain.contains('.')
        || !domain.bytes().any(|b| b.is_ascii_lowercase())
        || domain.split('.').any(|label| {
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

    if page.work.parts.len() > 256 {
        return Err(Failure::InvalidResponse);
    }
    let mut selected = select_illustrated(request, page, |_| Err(Failure::Permission))?;
    let [part] = selected.work.parts.as_mut_slice() else {
        return Err(Failure::InvalidResponse);
    };
    if part.segments.len() > 2048 {
        return Err(Failure::InvalidResponse);
    }
    let mut images = 0;
    for segment in &mut part.segments {
        if segment.kind == "text" && segment.tracks.is_empty() {
            continue;
        }
        images += 1;
        let [track] = segment.tracks.as_slice() else {
            return Err(Failure::InvalidResponse);
        };
        if images > MAX_IMAGES
            || segment.kind != "image"
            || segment.metadata.contains_key(REVIEW)
            || segment.metadata.len() >= 32
            || track.kind != "image"
            || track.adaptive
            || track.cast
            || track.deferred_key.is_some()
        {
            return Err(Failure::InvalidResponse);
        }
        // Match the exact authority, then accept only plain image paths.
        let path = track
            .url
            .as_deref()
            .filter(|url| url.len() <= 4096)
            .and_then(|url| url.strip_prefix(origin))
            .and_then(|rest| rest.strip_prefix('/'))
            .ok_or(Failure::Permission)?;
        if path.split('/').any(|piece| {
            matches!(piece, "" | "." | "..")
                || !piece
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~'))
        }) {
            return Err(Failure::Permission);
        }
        segment.metadata.insert(
            REVIEW.into(),
            MetadataValue {
                version: VERSION,
                values: [("origin".into(), "review".into())].into(),
            },
        );
    }
    if images == 0 {
        return Err(Failure::InvalidResponse);
    }
    Ok(selected)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::ChapterPageContent;
    use crate::templates::media::{pages, select_illustrated};

    const NODE: &str = "https://node.example.test";

    fn request() -> Request {
        Request {
            work_key: "title/1/fr".into(),
            part_key: Some("chapter/a".into()),
            ..Request::default()
        }
    }

    fn chapter(edition: Edition<'_>, segments: Vec<Segment>) -> Page {
        let part = edition.part("chapter/a", "A", segments);
        edition.work("title/1/fr", "Work", vec![part]).into()
    }

    #[test]
    fn numbered_images_follow_the_source_across_windows_and_server_changes() {
        for mut edition in [Edition::manga(), Edition::manhwa(), Edition::manhua()] {
            edition.language = Some("fr");
            let images = edition
                .numbered_images(0, [format!("{NODE}/10.jpg"), format!("{NODE}/2.jpg")])
                .expect("ordered images");
            let first = chapter(edition, images);
            let part = &first.work.parts[0];
            assert_eq!(part.direction.as_deref(), edition.direction);
            assert_eq!(part.language.as_deref(), Some("fr"));
            assert_eq!(part.segments[0].key, "page-1");
            let next = edition
                .numbered_images(1, ["https://replacement.example.test/2.jpg".into()])
                .expect("second window");
            let before = &part.segments[1].tracks[0];
            assert_eq!(
                before.url.as_deref(),
                Some("https://node.example.test/2.jpg")
            );
            assert_eq!(next[0].key, "page-2");
            assert_eq!(next[0].tracks[0].key, "image-2");
            assert_eq!(next[0].tracks[0].key, before.key);
            assert_eq!(next[0].tracks[0].label, "Page 2");
            assert!(next[0].metadata.is_empty());
            assert!(!before.download && !before.cast);
        }
        let row = || format!("{NODE}/a.jpg");
        let edition = Edition::manga();
        assert!(edition.numbered_images(0, []).is_err());
        assert!(edition.numbered_images(usize::MAX, [row()]).is_err());
        assert!(edition.numbered_images(1023, [row(), row()]).is_err());
        assert!(edition.numbered_images(0, [row(), String::new()]).is_err());
        assert!(Edition::movie().numbered_images(0, [row()]).is_err());
    }

    #[test]
    fn only_the_selected_chapter_can_nominate_one_direct_image_origin() {
        let edition = Edition::manga();
        let page = |last: &str| {
            let rows = pages([
                (
                    "intro".into(),
                    ChapterPageContent::Text {
                        text: "Intro".into(),
                    },
                ),
                (
                    "cover".into(),
                    ChapterPageContent::ImageUrl {
                        url: format!("{NODE}/a.jpg"),
                        alt: Some("Cover".into()),
                    },
                ),
                (
                    "end".into(),
                    ChapterPageContent::ImageUrl {
                        url: last.into(),
                        alt: None,
                    },
                ),
            ])
            .expect("mixed chapter");
            chapter(edition, rows)
        };
        let same = || page("https://node.example.test/b.jpg");
        let mut query = request();
        let marked = review_origin(&query, same(), NODE).expect("chapter review");
        let rows = &marked.work.parts[0].segments;
        assert!(rows[0].metadata.is_empty());
        assert_eq!(rows[1].tracks[0].key, "cover.image");
        assert_eq!(rows[1].alt.as_deref(), Some("Cover"));
        for row in &rows[1..] {
            let marker = &row.metadata["omnira.illustrated"];
            assert_eq!(marker.version, 1);
            assert_eq!(marker.values.len(), 1);
            assert_eq!(marker.values["origin"], "review");
            assert!(!row.tracks[0].download);
        }
        assert!(review_origin(&query, marked, NODE).is_err());
        for wrong in [
            "https://node.example.test.other.test/b.jpg",
            "https://node.example.test/b.jpg?token=temporary",
            "https://node.example.test/a/../b.jpg",
        ] {
            assert!(review_origin(&query, page(wrong), NODE).is_err());
        }
        let mut wrong_work = request();
        wrong_work.work_key = "title/1/es".into();
        assert!(review_origin(&wrong_work, same(), NODE).is_err());
        query.asset_key = Some("cover.image".into());
        assert!(review_origin(&query, same(), NODE).is_err());
        query.asset_key = None;
        query.part_key = Some("chapter/b".into());
        assert!(review_origin(&query, same(), NODE).is_err());
        query.part_key = None;
        assert!(review_origin(&query, same(), NODE).is_err());
    }

    #[test]
    fn deferred_pages_resolve_only_the_selected_track_without_server_review() {
        let edition = Edition::manhwa();
        let deferred = || {
            let images = ["a", "b"].map(|id| {
                edition.segment(
                    id,
                    vec![Track::deferred(
                        &format!("image-{id}"),
                        "image",
                        id,
                        id.into(),
                    )],
                )
            });
            chapter(edition, images.into())
        };
        let mut query = request();
        assert!(review_origin(&query, deferred(), NODE).is_err());
        query.asset_key = Some("image-b".into());
        let page = select_illustrated(&query, deferred(), |handle| {
            assert_eq!(handle, "b");
            Ok((format!("{NODE}/b.jpg"), Some(2_000_000_000)))
        })
        .expect("selected image");
        let rows = &page.work.parts[0].segments;
        assert_eq!(rows[0].tracks[0].deferred_key.as_deref(), Some("a"));
        assert!(rows[0].tracks[0].url.is_none());
        assert_eq!(rows[1].tracks[0].key, "image-b");
        assert_eq!(rows[1].tracks[0].expires_at, Some(2_000_000_000));
        assert!(rows[1].metadata.is_empty());
    }
}
