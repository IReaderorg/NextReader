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
