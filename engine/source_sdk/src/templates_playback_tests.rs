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
fn a_provider_preserves_the_selected_edition_and_cannot_forward_more_rights() {
    let req = Request {
        work_key: "links.v1.builtin.public.movie.work_3".into(),
        ..Request::default()
    };
    let next = extractor::by_host("https://files.example.org", "asset_3").expect("public key");
    let track = Track::deferred("one", "video", "Public", next);
    for edition in [Edition::movie(), Edition::series(), Edition::anime()] {
        let page = handoff(&req, edition, track.clone()).expect("selected handoff");
        assert_eq!(page.work.key, req.work_key);
        assert_eq!(page.work.kind, edition.work_kind);
        let part = &page.work.parts[0];
        assert_eq!(part.kind, edition.part_kind);
        let forwarded = &part.segments[0].tracks[0];
        assert_eq!(forwarded.deferred_key, track.deferred_key);
        assert!(forwarded.url.is_none() && !forwarded.cast && !forwarded.download);
    }
    let mut unsafe_track = track.clone();
    unsafe_track.download = true;
    assert!(handoff(&req, Edition::movie(), unsafe_track).is_err());
    assert!(handoff(&req, Edition::television(), track.clone()).is_err());
    for key in [
        "links.v1.svc.1.movie.work",
        "links.v1.builtin..work",
        "asset_3",
    ] {
        let other = Request {
            work_key: key.into(),
            ..Request::default()
        };
        assert!(handoff(&other, Edition::movie(), track.clone()).is_err());
    }
    let mut paged = req;
    paged.cursor = Some("second".into());
    assert!(handoff(&paged, Edition::movie(), track).is_err());
}

#[test]
fn one_selection_can_keep_direct_and_two_independent_mirrors() {
    let mut req = Request {
        work_key: "links.v1.builtin.public.s1e2".into(),
        ..Request::default()
    };
    let edition = Edition::series();
    let a = Track::deferred("a", "video", "Mirror", "extract/first/ch_2".into());
    let b = Track::deferred(
        "b",
        "video",
        "Mirror",
        "extract/host/media.example.org/ch_2".into(),
    );
    let mut direct = Track::file(
        "sd",
        "video",
        "SD",
        "https://public.example.org/sd.mp4".into(),
    );
    direct.cast = false;
    direct.download = false;
    let rows = vec![a.clone(), b.clone(), direct];
    let page = extractor::choices(&req, edition, "Two", rows.clone()).expect("bounded menu");
    assert_eq!(page.work.key, req.work_key);
    assert_eq!(page.work.parts[0].segments[0].tracks.len(), 3);
    let bad = vec![a.clone(), a.clone()];
    assert!(extractor::choices(&req, edition, "Two", bad).is_err());
    let mut bad = a.clone();
    bad.download = true;
    assert!(extractor::choices(&req, edition, "Two", vec![bad, b]).is_err());
    req.work_key = "links.v1.svc.1.s1e2".into();
    assert!(extractor::choices(&req, edition, "Two", rows).is_err());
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
