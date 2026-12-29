use super::{Failure, by_host, delegate, respond};
use crate::content::{Page, Request, Track};

#[test]
fn host_selection_never_encodes_a_url_or_credentials_in_the_key() {
    let origin = "https://video.example.test";
    let reference = by_host(origin, "opaque_7").expect("exact HTTPS origin");
    assert_eq!(reference, "extract/host/video.example.test/opaque_7");
    for host in [
        "http://video.example.test",
        "https://a@video.example.test",
        "https://video.example.test:444",
        "https://video.example.test.",
        "https://video.example.test/private",
        "https://video.example.test?q=1",
        "https://*.example.test",
        "https://127.0.0.1",
        "https://localhost",
    ] {
        assert!(by_host(host, "key").is_err());
    }
    for invalid in ["", ".", "..", "id/7", "a#b", "a?b", "https://example.test"] {
        assert!(by_host(origin, invalid).is_err());
    }
    assert!(by_host(origin, &"a".repeat(246)).is_err());
}

#[test]
fn forwarding_is_explicit_and_does_not_change_terminal_response_helpers() {
    let request = Request {
        work_key: "episode_3".into(),
        ..Default::default()
    };
    let track = || {
        Track::extracted("selected", "video", "Direct", "demo.final", "asset_7")
            .expect("independent reference")
    };
    let page = delegate(&request, track()).expect("forward only this key");
    assert_eq!(page.work.key, request.work_key);
    assert!(page.next_cursor.is_none());
    let tracks = &page.work.parts[0].segments[0].tracks;
    assert_eq!(tracks.len(), 1);
    assert!(!tracks[0].download && !tracks[0].cast);
    assert_eq!(
        tracks[0].deferred_key.as_deref(),
        Some("extract/demo.final/asset_7")
    );
    assert!(matches!(
        respond(&request, |_, _| Ok(Page::from(page.work))),
        Err(Failure::Permission)
    ));
    let mut invalid = track();
    invalid.url = Some("https://media.example.test/main.mp4".into());
    assert!(delegate(&request, invalid).is_err());
    assert!(
        delegate(
            &request,
            Track::deferred("k", "video", "Other", "links.v1.else".into())
        )
        .is_err()
    );
    let later = Request {
        cursor: Some("next".into()),
        ..request
    };
    assert!(delegate(&later, track()).is_err());
}

#[test]
fn partial_discovery_never_promotes_a_remaining_mirror_to_a_redirect() {
    use super::{Routing, discovered};
    use crate::templates::media::Edition;

    let req = Request {
        work_key: "season_2_episode_3".into(),
        ..Default::default()
    };
    let make = || {
        let mut gone = Track::file("old", "video", "Old", "https://cdn.example.test/old".into());
        gone.expires_at = Some(50);
        let next =
            Track::extracted("next", "video", "Mirror", "demo.next", "part3").expect("route");
        vec![("original", vec![gone, next])]
    };
    let result = discovered(
        &req,
        Edition::video(),
        "Third",
        make(),
        Routing::Choices,
        50,
    )
    .expect("preserve menu for host expiry checks");
    assert_eq!(result.work.parts[0].segments[0].tracks.len(), 2);
    for mode in [Routing::Direct, Routing::Single] {
        assert!(matches!(
            discovered(&req, Edition::video(), "Third", make(), mode, 50),
            Err(Failure::Unsupported)
        ));
    }
}

#[test]
fn legacy_fallback_keeps_only_direct_siblings_and_their_own_captions() {
    use super::{Routing, discovered};
    use crate::templates::media::Edition;

    let request = Request {
        work_key: "links.v1.builtin.demo.s1e2".into(),
        ..Default::default()
    };
    let next = Track::extracted("server", "video", "Mirror", "demo.two", "s1e2").expect("route");
    let own = Track::file(
        "original",
        "video",
        "Direct",
        "https://cdn.example.test/a".into(),
    );
    let orphan = Track::file(
        "unused",
        "subtitle",
        "Unused",
        "https://cdn.example.test/u".into(),
    );
    let sub = Track::file(
        "caption",
        "subtitle",
        "Caption",
        "https://cdn.example.test/c".into(),
    );
    let page = discovered(
        &request,
        Edition::series(),
        "Two",
        vec![("dub", vec![next, orphan]), ("sub", vec![own, sub])],
        Routing::Single,
        100,
    )
    .expect("direct fallback");
    let segments = &page.work.parts[0].segments;
    assert_eq!(segments.len(), 1);
    assert_eq!(segments[0].key, "sub");
    assert_eq!(segments[0].tracks[1].key, "caption");
    assert!(
        segments[0]
            .tracks
            .iter()
            .all(|row| row.deferred_key.is_none())
    );
}

#[test]
fn discovery_rejects_ambiguous_groups_and_unapproved_authority() {
    use super::{Routing, discovered};
    use crate::templates::media::Edition;

    let req = Request {
        work_key: "links.v1.builtin.demo.s1e2".into(),
        ..Default::default()
    };
    let target =
        || Track::extracted("server", "video", "Mirror", "demo.two", "s1e2").expect("target");
    let mut changed = target();
    changed.download = true;
    assert!(matches!(
        discovered(
            &req,
            Edition::series(),
            "Two",
            vec![("group", vec![changed])],
            Routing::Single,
            10
        ),
        Err(Failure::Permission)
    ));
    assert!(
        discovered(
            &req,
            Edition::series(),
            "Two",
            vec![("one", vec![target()]), ("two", vec![target()])],
            Routing::Choices,
            10,
        )
        .is_err()
    );
    let mut old = target();
    old.expires_at = Some(10);
    assert!(matches!(
        discovered(
            &req,
            Edition::series(),
            "Two",
            vec![("dub", vec![old])],
            Routing::Choices,
            10
        ),
        Err(Failure::Expired)
    ));
    for authority in [
        "https://0x7f.0.0.1",
        "https://example.123",
        "https://0x7f000001",
    ] {
        assert!(by_host(authority, "id").is_err());
    }
}
