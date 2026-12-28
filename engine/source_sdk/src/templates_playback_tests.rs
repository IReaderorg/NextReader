use super::*;
use crate::templates::media::subtitle;

fn request() -> Request {
    let source = Track::playback_server("server", "video", "Original", "work.s2.e5")
        .expect("selected server");
    assert!(!source.download && !source.cast && !source.seekable);
    assert!(source.url.is_none());
    Request {
        work_key: source.deferred_key.expect("handle"),
        cursor: Some("second".into()),
        ..Request::default()
    }
}

#[test]
fn two_qualities_and_separate_subtitles_stay_in_callback_order() {
    let query = request();
    let result = load_links(
        &query,
        Edition::anime(),
        "Episode 5",
        |handle, cursor, links| {
            assert_eq!(handle, "work.s2.e5");
            assert_eq!(cursor, Some("second"));
            let media = Track::file("low", "video", "360p", "https://media.example/a.mp4".into());
            assert!(links.add(media.clone())?);
            assert!(links.add(subtitle(
                "sub-en",
                "en",
                "vtt",
                "https://media.example/a.vtt".into()
            ))?);
            assert!(!links.add(media)?);
            assert!(links.add(Track::file(
                "high",
                "video",
                "720p",
                "https://media.example/b.mp4".into()
            ))?);
            Ok(Some("third".into()))
        },
    )
    .expect("selected page");
    assert_eq!(result.work.kind, "anime");
    assert_eq!(result.work.key, query.work_key);
    let tracks = &result.work.parts[0].segments[0].tracks;
    assert_eq!(
        tracks.iter().map(|t| t.key.as_str()).collect::<Vec<_>>(),
        ["low", "sub-en", "high"]
    );
    assert_eq!(tracks[1].language.as_deref(), Some("en"));
    assert_eq!(result.next_cursor.as_deref(), Some("third"));
}

#[test]
fn catalog_and_legacy_selections_never_invoke_the_loader() {
    for command in [
        Request {
            work_key: "catalog".into(),
            ..Request::default()
        },
        Request {
            asset_key: Some("a".into()),
            ..request()
        },
        Request {
            part_key: Some("episode".into()),
            ..request()
        },
        Request {
            work_key: "links.v1.".into(),
            ..Request::default()
        },
    ] {
        let result = load_links(
            &command,
            Edition::movie(),
            "Movie",
            |_, _, _| unreachable!(),
        );
        assert!(result.is_err());
    }
    for malformed in [
        "",
        "..",
        "secret?key=a",
        "https://example.org/v",
        "extract/demo/b",
    ] {
        assert!(Track::playback_server("k", "video", "Original", malformed).is_err());
    }
    assert!(Track::playback_server("k", "video", "Original", &"a".repeat(238)).is_err());
    assert!(Track::playback_server("k", "image", "Original", "clip").is_err());
}

#[test]
fn nested_extraction_looping_cursors_and_captions_without_a_stream_fail_closed() {
    let query = request();
    let mut rows = Links::default();
    let delegated = Track::extracted("quality", "video", "A", "example.service", "asset")
        .expect("valid independent reference");
    assert_eq!(rows.add(delegated), Err(Failure::Permission));
    let result = load_links(&query, Edition::movie(), "Film", |_, cursor, rows| {
        rows.add(Track::file(
            "p",
            "video",
            "Film",
            "https://media.example/a.mp4".into(),
        ))?;
        Ok(cursor.map(str::to_owned))
    });
    assert!(matches!(result, Err(Failure::InvalidResponse)));
    rows.add(subtitle(
        "s",
        "en",
        "srt",
        "https://media.example/a.srt".into(),
    ))
    .expect("caption");
    assert!(matches!(
        rows.segment(Edition::series(), "episode"),
        Err(Failure::Unavailable)
    ));
}

#[test]
fn broadcast_presets_require_explicit_programme_rights() {
    assert_eq!(Edition::television().work_kind, "tv");
    assert_eq!(Edition::radio().primary, "audio");
    assert_eq!(Edition::radio().part_kind, "programme");
    assert!(
        load_links(
            &request(),
            Edition::television(),
            "Live",
            |_, _, _| unreachable!()
        )
        .is_err()
    );
}
