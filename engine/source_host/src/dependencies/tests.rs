use super::{ExtractorTarget, extractor_reference};
use crate::content::{Lookup, Request, checked_response};
use crate::policy::NetworkPolicy;
use serde_json::json;

#[test]
fn canonical_https_only_and_old_host_id_are_unambiguous() {
    let by_name = omnira_source_sdk::templates::extractor::by_host(
        "https://video.example.test",
        "episode_02",
    )
    .expect("SDK reference");
    let (target, key) = extractor_reference(&by_name).expect("accepted by host");
    assert!(
        matches!(target, ExtractorTarget::Origin(site) if site == "https://video.example.test")
    );
    assert_eq!(key, "episode_02");
    assert!(matches!(
        extractor_reference("extract/host/episode_02"),
        Ok((ExtractorTarget::Id("host"), "episode_02"))
    ));
    for bad in [
        "user@video.example.test",
        "video.example.test:443",
        "video.example.test:8000",
        "video.example.test.",
        "video.example.test?q",
        "video.example.test#other",
        "video.example.test/extra",
        "127.0.0.1",
        "8.8.8.8",
        "[::1]",
        "device.local",
        "localhost",
        "example\\test",
        "video%2eexample.test",
        "a..test",
        "video.example.Test",
        "https://video.example.test",
        "x.test\n",
        "*.example.test",
    ] {
        assert!(extractor_reference(&format!("extract/host/{bad}/asset")).is_err());
    }
    for bad in ["x/asset", "asset?x", "a%2fb", "x:y", ".", " ", "..", ""] {
        assert!(extractor_reference(&format!("extract/host/example.test/{bad}")).is_err());
    }
}

#[test]
fn only_a_single_initial_audio_or_video_reference_can_forward() {
    let network = NetworkPolicy::strict(vec!["https://lookup.example.test".into()]);
    let request = Request {
        work_key: "links.v1.builtin.web.episode".into(),
        ..Default::default()
    };
    let check = |page: &serde_json::Value, req: &Request, lookup| {
        checked_response(page.to_string().as_bytes(), req, &network, lookup)
    };
    let handoff = json!({"key":"selected","kind":"video","label":"Playlist",
        "deferred_key":"extract/host/media.example.test/episode"});
    let response = json!({"kind":"content","version":1,"work":{
        "key":request.work_key,"title":"Episode","kind":"series","parts":[{
            "key":"part","title":"Part","kind":"episode","segments":[{
                "key":"handoff","kind":"video","tracks":[handoff]
            }]
        }]
    }});
    let tracks = "/work/parts/0/segments/0/tracks";
    for role in [Lookup::Extractor, Lookup::Provider] {
        check(&response, &request, role).expect("one valid redirect");
        let mut bad = response.clone();
        bad["next_cursor"] = json!("again");
        assert!(check(&bad, &request, role).is_err());
        let mut later = request.clone();
        later.cursor = Some("next".into());
        assert!(check(&response, &later, role).is_err());
        let mut double = response.clone();
        *double.pointer_mut(tracks).expect("tracks") = json!([handoff, handoff]);
        assert!(check(&double, &request, role).is_err());
        for (key, value) in [
            ("url", json!("https://lookup.example.test/a.mp4")),
            ("deferred_key", json!("https://media.example.test/movie")),
            ("deferred_key", json!("links.v1.builtin.other.asset")),
            ("kind", json!("subtitle")),
        ] {
            let mut bad = response.clone();
            bad.pointer_mut(tracks).expect("tracks")[0][key] = value;
            assert!(check(&bad, &request, role).is_err());
        }
    }
    for right in ["download", "cast"] {
        let mut bad = response.clone();
        bad.pointer_mut(tracks).expect("tracks")[0][right] = json!(true);
        assert!(check(&bad, &request, Lookup::Provider).is_err());
    }
    assert!(
        network
            .validate_cached_response("https://media.example.test/v.mp4", "")
            .is_err()
    );
}
