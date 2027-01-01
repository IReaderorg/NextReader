use super::*;
use serde_json::{Value, json};

const ORIGIN: &str = "https://fixture.example.test";

fn advertised() -> Advertisement {
    serde_json::from_value(json!({
        "version":1,
        "kinds":["novel","manga","manhua","movie","serial","future_kind"],
        "capabilities":["text","images","video","future_audio"]
    }))
    .expect("declaration")
}

fn request(kind: &str) -> Request {
    Request {
        work_key: "work-3".into(),
        media_kind: kind.into(),
    }
}

fn reply(kind: &str, items: Value) -> Value {
    json!({"kind":"media","version":1,"work_key":"work-3","media_kind":kind,"items":items})
}

fn check(data: &Value) -> Result<Response, String> {
    let kind = data["media_kind"].as_str().expect("kind");
    let policy = NetworkPolicy::strict(vec![ORIGIN.into()]);
    resolve(Some(&advertised()), &request(kind), &policy, || {
        Ok(data.to_string().into_bytes())
    })
}

fn page(key: &str) -> Value {
    json!({"kind":"image","key":key,"url":format!("{ORIGIN}/{key}.png"),"alt":"An illustration"})
}

fn video() -> Value {
    json!({"kind":"video","key":"main","choices":[{
        "quality":"720p","url":format!("{ORIGIN}/video?token=short"),
        "expires_at":4102444800u64,
        "subtitles":[{"language":"es","url":format!("{ORIGIN}/sub.vtt")}]
    }]})
}

#[test]
fn media_uses_a_separate_operation_with_strict_request_binding() {
    use omnira_source_sdk::media::{Command, Operation};
    use omnira_source_sdk::protocol::SourceRequest;
    let req = request("movie");
    let wire = json!(Command {
        op: Operation::Media,
        version: VERSION,
        request: req.clone()
    });
    assert_eq!(
        wire,
        json!({"op":"media","version":1,"work_key":"work-3","media_kind":"movie"})
    );
    assert!(serde_json::from_value::<SourceRequest>(wire.clone()).is_err());
    let decoded: Command = serde_json::from_value(wire).expect("new operation");
    assert_eq!(decoded.request, req);
    let policy = NetworkPolicy::strict(vec![ORIGIN.into()]);
    let items = json!([{"key":"film","title":"Film","parts":[video()]}]);
    let data = reply("movie", items.clone());
    let duplicate = data.to_string().replacen('{', r#"{"work_key":"other","#, 1);
    for bad in [
        duplicate,
        json!(["media", 1, "work-3", "movie", items]).to_string(),
        reply("serial", items).to_string(),
        json!({"kind":"error","message":"private response"}).to_string(),
    ] {
        let error = resolve(Some(&advertised()), &req, &policy, || Ok(bad.into_bytes()))
            .expect_err("bad response");
        assert!(error == INVALID, "expected only the redacted media error");
    }
    for (message, code) in [
        ("source.permission", "source.permission"),
        ("source.invalid_response", "source.invalid_response"),
        (
            "HTTP 429 fetching https://fixture.example.test/?token=short",
            "source.rate_limited",
        ),
    ] {
        let error = json!({"kind":"error", "message":message}).to_string();
        let descriptor = resolve(Some(&advertised()), &req, &policy, || {
            Ok(error.as_bytes().to_vec())
        })
        .expect_err("guest error");
        let manifest = decode_manifest(error.as_bytes()).expect_err("manifest error");
        assert!(
            descriptor == code && manifest == code,
            "expected only {code}"
        );
    }
    let movie = check(&data).expect("valid descriptor");
    assert!(!format!("{movie:?}").contains("token=short"));
    assert!(
        decode_manifest(br#"{"kind":"error","message":"private response"}"#).expect_err("private")
            == INVALID,
        "expected only the redacted manifest error"
    );
}

#[test]
fn legacy_unknown_optional_and_unadvertised_media_do_not_call_the_guest() {
    let policy = NetworkPolicy::strict(Vec::new());
    let mut ad = advertised();
    let no_call = || -> Result<Vec<u8>, String> { panic!("unexpected media request") };
    assert_eq!(
        resolve(None, &request("novel"), &policy, no_call).expect_err("v1"),
        UNSUPPORTED
    );
    for kind in ["future_kind", "future_audio", "text", "images"] {
        assert_eq!(
            resolve(Some(&ad), &request(kind), &policy, no_call).expect_err("unknown"),
            UNSUPPORTED
        );
    }
    ad.kinds.retain(|kind| kind != "movie");
    assert_eq!(
        resolve(Some(&ad), &request("movie"), &policy, no_call).expect_err("missing kind"),
        UNSUPPORTED
    );
    ad.capabilities.retain(|token| token != "video");
    assert_eq!(
        resolve(Some(&ad), &request("serial"), &policy, no_call).expect_err("missing capability"),
        UNSUPPORTED
    );
    ad.version = 2;
    assert_eq!(
        resolve(Some(&ad), &request("novel"), &policy, no_call).expect_err("future version"),
        UNSUPPORTED
    );
}

#[test]
fn prose_illustrations_and_comics_preserve_order_and_direction() {
    let text = json!({"kind":"text","key":"3","text":"Three"});
    let mixed = reply(
        "novel",
        json!([{"key":"chapter","title":"Three","parts":[text,page("1")]}]),
    );
    let checked = check(&mixed).expect("mixed chapter");
    assert_eq!(
        json!(checked)["items"][0]["parts"],
        mixed["items"][0]["parts"]
    );
    let mut only_text = advertised();
    only_text.capabilities = vec!["text".into()];
    let policy = NetworkPolicy::strict(vec![ORIGIN.into()]);
    assert_eq!(
        resolve(Some(&only_text), &request("novel"), &policy, || Ok(mixed
            .to_string()
            .into_bytes()))
        .expect_err("unadvertised images"),
        UNSUPPORTED
    );
    for kind in ["manga", "manhua"] {
        let pages = reply(
            kind,
            json!([{"key":"c-1","title":"One","direction":"rtl","parts":[page("9"),page("1")]}]),
        );
        let checked = check(&pages).expect("ordered art");
        assert_eq!(json!(checked)["items"], pages["items"]);
        let mut duplicate = pages.clone();
        duplicate["items"][0]["parts"][1]["key"] = json!("9");
        assert!(check(&duplicate).is_err());
        let mut wrong_renderer = pages;
        wrong_renderer["items"][0]["parts"][0] = video();
        assert!(check(&wrong_renderer).is_err());
    }
}

#[test]
fn a_movie_has_one_playable_item_and_episodes_have_stable_keys() {
    let item = json!({"key":"film","title":"A film","parts":[video()]});
    let film = reply("movie", json!([item]));
    let checked = check(&film).expect("standalone film");
    assert_eq!(json!(checked)["items"], film["items"]);
    assert!(check(&reply("movie", json!([item, item]))).is_err());
    assert!(check(&reply("serial", json!([item]))).is_err());
    let episode = |key: &str, season: u32| json!({"key":key,"title":"Episode","season":season,"episode":1,"parts":[video()]});
    let series = reply("serial", json!([episode("s2e1", 2), episode("s1e1", 1)]));
    assert_eq!(
        json!(check(&series).expect("season order"))["items"],
        series["items"]
    );
    for other in [episode("s2e1", 1), episode("other", 2)] {
        assert!(check(&reply("serial", json!([episode("s2e1", 2), other]))).is_err());
    }
}

#[test]
fn returned_descriptors_are_scoped_to_the_request_and_current_website_grants() {
    let original = reply(
        "movie",
        json!([{"key":"film","title":"Film","parts":[video()]}]),
    );
    let policy = NetworkPolicy::strict(Vec::new()).with_cover_origins(vec![ORIGIN.into()]);
    assert_eq!(
        resolve(Some(&advertised()), &request("movie"), &policy, || Ok(
            original.to_string().into_bytes()
        ))
        .expect_err("cover grant"),
        PERMISSION
    );
    for link in [
        "https://unapproved.example.test/a?token=private",
        "https://127.0.0.1/foo",
        "https://x@fixture.example.test/part",
        "http://fixture.example.test/a",
        "https://fixture.example.test/a#fragment",
        "https://fixture.example.test/pa\nge",
    ] {
        let mut film = original.clone();
        film["items"][0]["parts"][0]["choices"][0]["subtitles"][0]["url"] = json!(link);
        assert_eq!(check(&film).expect_err("subtitle link"), PERMISSION);
        let art = reply(
            "manga",
            json!([{"key":"c","title":"Chapter","parts":[{"kind":"image","key":"1","url":link}]}]),
        );
        assert_eq!(check(&art).expect_err("page link"), PERMISSION);
    }
    let mut expired = original.clone();
    expired["items"][0]["parts"][0]["choices"][0]["expires_at"] = json!(1);
    assert_eq!(check(&expired).expect_err("stale descriptor"), EXPIRED);
    for (field, invalid) in [
        ("kind", json!("book")),
        ("work_key", json!("other")),
        ("version", json!(2)),
        ("items", json!([])),
    ] {
        let mut film = original.clone();
        film[field] = invalid;
        assert!(check(&film).is_err());
    }
}

#[test]
fn request_and_response_limits_reject_bad_identities_and_oversize_payloads() {
    let policy = NetworkPolicy::strict(vec![ORIGIN.into()]);
    let ad = advertised();
    let mut req = request("movie");
    for key in [
        "",
        "  ",
        "https://fixture.example.test/video?token=tmp",
        "id\nextra",
    ] {
        req.work_key = key.into();
        assert_eq!(
            resolve(Some(&ad), &req, &policy, || panic!("bad key dispatched")).expect_err("key"),
            INVALID
        );
    }
    assert_eq!(
        resolve(Some(&ad), &request("movie"), &policy, || Ok(vec![
            b' ';
            MAX_REPLY_BYTES
                + 1
        ]))
        .expect_err("byte limit"),
        LIMIT
    );
    let mut film = reply(
        "movie",
        json!([{"key":"film","title":"Film","parts":[video()]}]),
    );
    film["items"][0]["parts"][0]["choices"] = json!(vec![video()["choices"][0].clone(); 9]);
    assert!(check(&film).is_err());
    let mut empty = reply(
        "movie",
        json!([{"key":"film","title":"Film","parts":[video()]}]),
    );
    empty["items"][0]["parts"][0]["choices"] = json!([]);
    assert!(check(&empty).is_err());
    let mut chapter = reply(
        "manga",
        json!([{"key":"c","title":"Chapter","parts":[page("1")]}]),
    );
    chapter["items"][0]["parts"] =
        json!((0..513).map(|id| page(&id.to_string())).collect::<Vec<_>>());
    assert!(check(&chapter).is_err());
}

#[test]
fn playback_links_require_resolve_and_fall_back_only_when_optional() {
    let chain =
        ["source.playback_links", "source.resolve", "source.content"].map(|id| Capability {
            id: id.to_owned(),
            version: 1,
            required: false,
        });
    let active = capabilities::negotiate(chain.clone()).expect("supported v1");
    assert_eq!(active.enabled, chain);
    let optional =
        capabilities::negotiate([chain[0].clone(), chain[2].clone()]).expect("older fallback");
    assert_eq!(optional.skipped, chain[..1]);
    let mut required = chain;
    required[0].required = true;
    let granted = capabilities::negotiate(required.clone()).expect("known capability");
    assert!(
        !granted
            .restricted_to(|name, _| name != "source.playback_links")
            .compatible()
    );
    required[0].version = 2;
    assert_eq!(
        capabilities::negotiate(required).expect_err("future required"),
        capabilities::INCOMPATIBLE
    );
    for invalid in [
        "links.v1.",
        "links.v1...",
        "links.v2.a",
        "links.v1.https://example.org",
    ] {
        assert!(!crate::content::playback_handle(invalid));
    }
}

#[test]
fn illustrated_language_requires_the_complete_v1_chain() {
    // Declare children first so losing content requires transitive pruning.
    let chain = [
        "source.illustrated.language",
        "source.illustrated",
        "source.resolve",
        "source.content",
    ]
    .map(|id| Capability {
        id: id.into(),
        version: 1,
        required: false,
    });
    let full = capabilities::negotiate(chain.clone()).expect("optional v1 chain");
    assert_eq!(full.enabled, chain);
    assert!(full.skipped.is_empty());

    let mut required = chain.clone();
    required[0].required = true;
    let strict = capabilities::negotiate(required).expect("supported required language");
    for (index, parent) in chain.iter().enumerate().skip(1) {
        let mut partial = chain.to_vec();
        partial.remove(index);
        let report = capabilities::negotiate(partial.clone()).expect("optional fallback");
        assert_eq!(report.enabled, chain[index + 1..]);
        assert!(report.skipped.contains(&chain[0]));
        partial[0].required = true;
        assert_eq!(
            capabilities::negotiate(partial).expect_err("missing ancestor"),
            capabilities::INCOMPATIBLE
        );
        assert!(
            !strict
                .restricted_to(|id, _| id != parent.id.as_str())
                .compatible()
        );
    }

    let mut future = chain.clone();
    future[0].version = 2;
    let report = capabilities::negotiate(future.clone()).expect("unknown optional version");
    assert_eq!(report.enabled, chain[1..]);
    assert_eq!(report.skipped, future[..1]);
    future[0].required = true;
    assert_eq!(
        capabilities::negotiate(future).expect_err("unknown required version"),
        capabilities::INCOMPATIBLE
    );
}

#[test]
fn dedicated_extractors_cannot_fall_back_to_a_legacy_catalog() {
    let inspect = |features: &Value| {
        let reply = json!({
            "kind":"manifest",
            "manifest":{"id":"test.fixture.novel","name":"Fixture Novel","lang":"en",
                "version":1,"base_urls":[ORIGIN],"supports_latest":false},
            "extensions":{"capabilities":features}
        });
        decode_contract(reply.to_string().as_bytes()).map(|(_, features)| features)
    };
    let mut features = json!([
        {"id":"source.content","version":1},
        {"id":"source.extractor","version":1},
    ]);
    let mixed = inspect(&features).expect("mixed catalog and extraction");
    assert!(!mixed.extractor_only());
    assert!(mixed.restricted_to(|_, _| false).compatible());

    features.as_array_mut().expect("features").push(json!({
        "id":"source.extractor_only","version":2
    }));
    let future = inspect(&features).expect("skip unknown optional version");
    assert!(!future.extractor_only());
    assert_eq!(future.skipped.len(), 1);
    assert_eq!(future.skipped[0].id, "source.extractor_only");

    features[2]["version"] = json!(1);
    assert_eq!(
        inspect(&features).expect_err("optional dedicated role"),
        capabilities::INCOMPATIBLE
    );
    features[0]["required"] = json!(true);
    features[1]["required"] = json!(true);
    assert_eq!(
        inspect(&features).expect_err("target may lack just the role"),
        capabilities::INCOMPATIBLE
    );
    features[2]["required"] = json!(true);
    for index in 0..2 {
        features[index]["required"] = json!(false);
        assert_eq!(
            inspect(&features).expect_err("dedicated prerequisite cannot be optional"),
            capabilities::INCOMPATIBLE
        );
        features[index]["required"] = json!(true);
    }
    let dedicated = inspect(&features).expect("required service");
    assert!(dedicated.extractor_only());
    assert!(!dedicated.restricted_to(|_, _| false).compatible());
    assert!(
        !dedicated
            .restricted_to(|id, _| id != "source.extractor_only")
            .compatible()
    );
}

#[test]
fn dedicated_extractor_requests_only_accept_an_opaque_key_and_cursor() {
    use crate::content::{Lookup, Request};
    let mut query = Request {
        work_key: "work_3.v1-1".into(),
        ..Default::default()
    };
    assert!(matches!(Lookup::extractor(&query), Ok(Lookup::Extractor)));
    query.cursor = Some("next".into());
    assert!(matches!(Lookup::extractor(&query), Ok(Lookup::Extractor)));
    let denied = |query: &Request| {
        assert_eq!(
            Lookup::extractor(query).err().as_deref(),
            Some("source.permission")
        );
    };
    query.part_key = Some("episode".into());
    denied(&query);
    query.asset_key = Some("track".into());
    denied(&query);
    query.part_key = None;
    denied(&query);
    query.asset_key = None;
    query.work_key = "x".repeat(246);
    assert!(matches!(Lookup::extractor(&query), Ok(Lookup::Extractor)));
    query.work_key.push('x');
    denied(&query);
    for key in ["work/3", "work:3", ".", "..", ""] {
        query.work_key = key.into();
        denied(&query);
    }
}

#[test]
fn dedicated_content_and_resolution_reject_a_deferred_second_track() {
    use crate::content::{Lookup, Request, checked_response};
    let query = Request {
        work_key: "work-3".into(),
        ..Default::default()
    };
    let policy = NetworkPolicy::strict(vec![ORIGIN.into()]);
    let check = |value: &Value, lookup| {
        checked_response(value.to_string().as_bytes(), &query, &policy, lookup)
    };
    let dedicated = Lookup::extractor(&query).expect("opaque key");
    let direct = json!({"key":"main","kind":"video","label":"Original",
        "url":format!("{ORIGIN}/video.mp4")});
    let mut response = json!({"kind":"content","version":1,"work":{
        "key":"work-3","kind":"movie","title":"Film",
        "parts":[{"key":"film","kind":"movie","title":"Film",
            "segments":[{"key":"feature","kind":"video","tracks":[direct]}]}]
    }});
    check(&response, dedicated).expect("direct track");
    for key in ["later", "extract/test.fixture.novel/other"] {
        response["work"]["parts"][0]["segments"][0]["tracks"] = json!([
            direct, {"key":"other","kind":"video","label":"Later","deferred_key":key}
        ]);
        assert_eq!(
            check(&response, dedicated).err().as_deref(),
            Some("source.permission")
        );
        let offline = Lookup::Offline {
            illustrated: false,
            playback: false,
        };
        check(&response, offline).expect("mixed catalog may defer playback");
        check(&response, Lookup::Standard).expect("mixed provider may return other choices");
    }
}

mod illustrated_origin {
    use super::{NetworkPolicy, ORIGIN, Value, json};
    use crate::content::{Lookup, Request, Response, checked_response};

    const PAGE: &str = "https://pages.example.test/one.jpg";

    fn selected() -> Request {
        Request {
            work_key: "work-3".into(),
            part_key: Some("chapter".into()),
            ..Default::default()
        }
    }

    fn image(key: &str, url: &str) -> Value {
        json!({"key":key,"kind":"image","metadata":{
            "omnira.illustrated":{"version":1,"values":{"origin":"review"}}
        },"tracks":[{"key":format!("track-{key}"),"kind":"image","label":"Page","url":url}]})
    }

    fn check(segments: &[Value], req: &Request, lookup: Lookup) -> Result<Response, String> {
        let kind = if lookup == Lookup::ResolvePlayback {
            "movie"
        } else {
            "manga"
        };
        let reply = json!({"kind":"content","version":1,"work":{
            "key":"work-3","kind":kind,"title":"Book",
            "parts":[{"key":"chapter","kind":"chapter","title":"One","segments":segments}]
        }});
        let policy = NetworkPolicy::strict(vec![ORIGIN.into()]);
        let result = checked_response(reply.to_string().as_bytes(), req, &policy, lookup);
        // A review candidate must never authorize a guest request or cover fetch.
        assert_eq!(policy.approved_origins, [ORIGIN]);
        assert!(policy.cover_origins.is_empty());
        assert!(policy.validate_cached_response(PAGE, "").is_err());
        result
    }

    fn rejected(result: Result<Response, String>) {
        assert!(matches!(
            result.err().as_deref(),
            Some("source.permission" | "source.invalid_response")
        ));
    }

    #[test]
    fn only_a_selected_illustrated_chapter_can_preview_one_ungranted_origin() {
        let mut req = selected();
        let pages = [
            image("p1", PAGE),
            image("p2", "https://pages.example.test/two.jpg"),
        ];
        let result = check(&pages, &req, Lookup::ResolveIllustrated).expect("one preview origin");
        let segments = &result.work.parts[0].segments;
        assert_eq!(segments.len(), 2);
        assert_eq!(segments[0].tracks[0].url.as_deref(), Some(PAGE));

        // Image tracks on any public HTTPS CDN are allowed without an explicit
        // image-origin review marker, while private/loopback hosts stay blocked.
        let mut unmarked = pages.clone();
        unmarked[1]["metadata"] = json!({});
        assert!(check(&unmarked[1..], &req, Lookup::Standard).is_ok());
        assert!(check(&unmarked[1..], &req, Lookup::ResolveIllustrated).is_ok());
        assert!(check(&unmarked, &req, Lookup::ResolveIllustrated).is_ok());
        let offline = Lookup::Offline {
            illustrated: true,
            playback: false,
        };
        rejected(check(&pages, &req, offline));
        rejected(check(&pages, &req, Lookup::Standard));
        req.asset_key = Some("track-p1".into());
        rejected(check(&pages, &req, Lookup::ResolveIllustrated));
        req.asset_key = None;
        req.part_key = None;
        rejected(check(&pages, &req, Lookup::ResolveIllustrated));
        rejected(check(&pages, &req, Lookup::Extractor));
        let mut video = image("feature", "https://pages.example.test/film.mp4");
        video["kind"] = json!("video");
        video["tracks"][0]["kind"] = json!("video");
        rejected(check(&[video], &req, Lookup::ResolvePlayback));
    }

    #[test]
    fn review_rejects_ambiguous_hosts_or_tracks_and_invalid_markers() {
        let invalid = |pages: &[Value]| {
            assert_eq!(
                check(pages, &selected(), Lookup::ResolveIllustrated)
                    .err()
                    .as_deref(),
                Some("source.invalid_response")
            );
        };
        // Multiple public CDN hosts in one chapter are allowed.
        assert!(
            check(
                &[
                    image("p1", PAGE),
                    image("p2", "https://other.pages.example.test/two.jpg"),
                ],
                &selected(),
                Lookup::ResolveIllustrated,
            )
            .is_ok()
        );
        let mut page = image("p1", PAGE);
        page["tracks"] = json!([page["tracks"][0], image("p2", PAGE)["tracks"][0]]);
        invalid(&[page]);
        let mut page = image("p1", PAGE);
        page["tracks"][0] = json!({"key":"track-p1","kind":"image","label":"Page",
            "deferred_key":"later"});
        invalid(&[page]);
        for marker in [
            json!({"version":0,"values":{"origin":"review"}}),
            json!({"version":1,"values":{"origin":"allow"}}),
        ] {
            let mut page = image("p1", PAGE);
            page["metadata"]["omnira.illustrated"] = marker;
            invalid(&[page]);
        }
    }

    #[test]
    fn review_excludes_non_https_private_literal_and_credentialed_origins() {
        for url in [
            "http://pages.example.test/page",
            "https://localhost/page",
            "https://images.internal/page",
            "https://127.0.0.1/page",
            "https://8.8.8.8/page",
            "https://[2001:4860:4860::8888]/page",
            "https://reader@pages.example.test/page",
            "https://pages.example.test:8443/page",
            "https://pages.example.test/page?number=1",
            "https://pages.example.test/page#section",
        ] {
            rejected(check(
                &[image("p1", url)],
                &selected(),
                Lookup::ResolveIllustrated,
            ));
        }
    }
}
