//! Offline illustration of a chapter response. All hosts and paths are synthetic.
use omnira_source_sdk::{
    capabilities::Failure,
    content::{Page, Request, Track},
    templates::media::{Edition, illustrated::review_origin, select_illustrated},
};

const WORK: &str = "title/7";
const CHAPTER: &str = "chapter/42";
const NODES: [&str; 2] = ["https://a.example.test", "https://b.example.test"];

/// In an approved ExtendedSource::resolve, Mihon's getPageList maps to the
/// selected chapter, never the index. Keep provider order across cursors.
/// A temporary server needs chapter review. The deferred getImageUrl result
/// below uses a separate, already granted source origin. No bytes are fetched.
fn chapter(request: &Request, assigned: Option<&str>) -> Result<Page, Failure> {
    let edition = Edition::manga();
    let reply = |images| {
        let part = edition.part(CHAPTER, "Crossing", images);
        Page::from(edition.work(WORK, "Harbor", vec![part]))
    };
    match (
        request.part_key.as_deref(),
        request.cursor.as_deref(),
        request.asset_key.as_deref(),
    ) {
        (None, None, None) => {
            select_illustrated(request, reply(vec![]), |_| Err(Failure::Permission))
        }
        (Some(CHAPTER), None, None) => {
            let node = assigned
                .filter(|s| NODES.contains(s))
                .ok_or(Failure::Permission)?;
            let urls = ["10.png", "2.png"].map(|file| format!("{node}/pages/{file}"));
            let mut page = reply(edition.numbered_images(0, urls)?);
            page.next_cursor = Some("last".into());
            review_origin(request, page, node)
        }
        (Some(CHAPTER), Some("last"), None) | (Some(CHAPTER), None, Some(_)) => {
            let image = Track::deferred("image-3", "image", "Page 3", "leaf-3".into());
            let page = reply(vec![edition.segment("page-3", vec![image])]);
            select_illustrated(request, page, |handle| match handle {
                "leaf-3" => Ok(("https://static.example.test/3.png".into(), None)),
                _ => Err(Failure::Removed),
            })
        }
        _ => Err(Failure::Unsupported),
    }
}

#[test]
fn refresh_keeps_page_keys_and_requires_fresh_origin_review() -> Result<(), Failure> {
    let index = Request {
        work_key: WORK.into(),
        ..Request::default()
    };
    let headers = chapter(&index, None)?;
    let header = &headers.work.parts[0];
    assert!(header.segments.is_empty());
    let selected = Request {
        part_key: Some(header.key.clone()),
        ..index
    };
    assert!(matches!(chapter(&selected, None), Err(Failure::Permission)));

    for node in NODES {
        let first = chapter(&selected, Some(node))?;
        let rows = &first.work.parts[0].segments;
        assert_eq!(rows.len(), 2);
        for (row, n, file) in [(&rows[0], 1, "10.png"), (&rows[1], 2, "2.png")] {
            assert_eq!(row.key, format!("page-{n}"));
            assert_eq!(row.tracks[0].key, format!("image-{n}"));
            assert_eq!(row.tracks[0].url, Some(format!("{node}/pages/{file}")));
            assert_eq!(
                row.metadata["omnira.illustrated"].values["origin"],
                "review"
            );
        }

        let more = Request {
            cursor: first.next_cursor,
            ..selected.clone()
        };
        let last = chapter(&more, None)?;
        assert!(last.next_cursor.is_none());
        let pending = &last.work.parts[0].segments[0].tracks[0];
        assert_eq!(pending.key, "image-3");
        assert!(pending.url.is_none());
        assert_eq!(pending.deferred_key.as_deref(), Some("leaf-3"));

        // The host selects the track by key, without the list cursor or node.
        let asset = Request {
            asset_key: Some(pending.key.clone()),
            ..selected.clone()
        };
        let resolved = chapter(&asset, None)?;
        let row = &resolved.work.parts[0].segments[0];
        assert_eq!(row.key, "page-3");
        assert_eq!(row.tracks[0].key, pending.key);
        assert_eq!(
            row.tracks[0].url.as_deref(),
            Some("https://static.example.test/3.png")
        );
        assert!(row.tracks[0].deferred_key.is_none());
        assert!(row.metadata.is_empty());
    }
    Ok(())
}
