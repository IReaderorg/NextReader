use super::{RESPONSE, response};
use crate::author::replay::Offline;
use omnira_source_host::{
    cookies::CookieJar, http::HttpBroker, policy::NetworkPolicy, protocol::HostHttpRequest,
};
use serde_json::{Value, json};

const URL: &str = "https://catalog.example.test/books?page=2";

#[test]
fn anonymous_lookups_replay_distinct_requests_up_to_the_step_limit() {
    const BASE: &str = "https://catalog.example.test";
    let limit = omnira_source_host::runtime::PLAYBACK_STEP_LIMIT as usize;
    let accepted = |target: &str, paths: &[&str], session: bool| {
        let mut row = json!({
            "playbackProvider": "filmtest",
            "request": {"op":"resolve", "version":1,
                "work_key":format!("links.v1.builtin.filmtest.{target}")}
        });
        if session {
            row["playbackContext"] = json!({"cookies":"temporary"});
            row["approveCookies"] = json!(true);
        }
        let command = super::Command::parse(&row["request"]).expect("resolve request");
        let replies = paths
            .iter()
            .map(|s| {
                let url = if s.starts_with("https://") {
                    (*s).to_owned()
                } else {
                    format!("{BASE}/{s}")
                };
                response(&json!({"url":url,"body":"[]"})).expect("synthetic page")
            })
            .collect();
        super::provider(&row, command, &[BASE.into()], &replies).is_ok()
    };
    let lookup = omnira_source_host::runtime::PLAYBACK_LOOKUP_LIMIT as usize;
    let owned = (0..=limit).map(|n| format!("page{n}")).collect::<Vec<_>>();
    let pages = owned.iter().map(String::as_str).collect::<Vec<_>>();
    assert!(accepted("steps.series.1.3", &pages[..limit], false));
    assert!(!accepted("steps.series.1.3", &pages, false));
    assert!(accepted("series.1.3", &pages[..lookup], false));
    assert!(!accepted("series.1.3", &pages[..=lookup], false));
    assert!(!accepted("steps.series.1.3", &pages[..3], true));
    assert!(!accepted(
        "steps.series.1.3",
        &["find", "article", "find"],
        false
    ));
    assert!(accepted("series.1.3", &pages[..2], true));
    // A moved site: the old root, the public address list, then the new root.
    let moved = [
        "find",
        "https://list.example.test/urls.json",
        "https://new.example.test/find",
    ];
    assert!(accepted("series.1.3", &moved, false));
    assert!(!accepted("series.1.3", &moved[..2], true));
}

#[test]
fn playback_index_accepts_only_distinct_reviewed_service_slots() {
    use super::Command;
    let mut index = json!({"op":"resolve", "version":1, "role":"playback_index",
        "work_key":"series.tt123", "cursor":"next"});
    assert!(Command::parse(&index).is_ok());
    index["services"] = json!([[1, "https://example.test"], [2, "https://service.test"]]);
    assert!(Command::parse(&index).is_ok());
    for invalid in [
        json!(null),
        json!([[1, "https://service.test"], [1, "https://other.test"]]),
        json!([[3, "https://service.test"]]),
        json!([["1", "https://service.test"]]),
        json!([[1, "http://service.test"]]),
        json!([[1, "https://service.test/manifest.json"]]),
        json!([[1, "https://127.0.0.1"]]),
    ] {
        index["services"] = invalid;
        assert!(Command::parse(&index).is_err());
    }
}

#[test]
fn service_replay_binds_each_role_to_its_exact_slot() {
    use super::Command;
    let mut request = json!({"op":"resolve","version":1,"role":"stream_provider","slot":2,
        "manifest":"https://service.test/public/manifest.json",
        "work_key":"links.v1.svc.2.series.tt0000001.2.3"});
    let stream = Command::parse(&request).expect("explicit service selection");
    assert!(stream.scoped_grants() && !stream.provider());
    assert!(
        super::provider(
            &json!({"playbackProvider":"other"}),
            stream,
            &[],
            &Default::default()
        )
        .is_err()
    );
    for key in [
        "links.v1.svc.1.series.tt0000001.2.3",
        "links.v1.builtin.other.id",
        "links.v1.svc.2.subtitles.movie.tt0000001",
    ] {
        let mut wrong = request.clone();
        wrong["work_key"] = json!(key);
        assert!(Command::parse(&wrong).is_err());
    }
    for field in ["services", "part_key", "asset_key", "cursor"] {
        let mut extra = request.clone();
        extra[field] = json!("other");
        assert!(Command::parse(&extra).is_err());
    }
    request["role"] = json!("subtitle_provider");
    assert!(Command::parse(&request).is_err());
    request["work_key"] = json!("links.v1.svc.2.subtitles.movie.tt0000001");
    assert!(
        Command::parse(&request)
            .expect("subtitle selection")
            .scoped_grants()
    );
}

#[test]
fn index_fixtures_accept_only_declared_opt_in_switches() {
    use super::super::access::Preferences;
    use omnira_source_host::preferences::{Field, Schema};
    for invalid in [
        json!([]),
        json!(["catalog.a", "catalog.a"]),
        json!(["playback.provider"]),
        json!(["catalog."]),
        json!(["catalog.key=value"]),
        json!({"catalog.a": true}),
    ] {
        assert!(Preferences::index(&invalid).is_err());
    }
    let index = Preferences::index(&json!(["catalog.extra"])).expect("index switch");
    let mut saved = std::collections::BTreeMap::new();
    let mut schema = Schema {
        version: 1,
        items: vec![Field {
            key: "catalog.extra".into(),
            kind: "switch".into(),
            defaults: vec!["false".into()],
            ..Default::default()
        }],
    };
    assert!(index.apply_index(false, Some(&schema), &mut saved).is_err());
    assert!(index.apply_index(true, None, &mut saved).is_err());
    assert!(saved.is_empty());
    index
        .apply_index(true, Some(&schema), &mut saved)
        .expect("declared");
    assert_eq!(saved.len(), 1);
    schema.items[0].kind = "text".into();
    saved.clear();
    assert!(index.apply_index(true, Some(&schema), &mut saved).is_err());
    assert!(saved.is_empty());
}

#[test]
fn synthetic_csrf_fields_are_never_accepted_from_the_fixture() {
    let page = "https://catalog.example.test/books/7";
    let synthetic = json!({"url":page,"body":"<h1>Example</h1>","setCsrf":true});
    let reply = response(&synthetic).expect("offline bootstrap");
    assert!(reply.headers.iter().any(|(key, _)| key == "set-cookie"));
    assert!(String::from_utf8_lossy(&reply.body).contains("window.CSRF_TOKEN"));
    let next = response(&json!({"url":URL,"body":"[]","csrfQuery":true})).expect("synthetic query");
    assert!(
        next.url
            .query_pairs()
            .any(|(name, _)| name == "csrfmiddlewaretoken")
    );
    for invalid in [
        json!({"url":format!("{URL}&csrfmiddlewaretoken=private"),"body":"unsafe"}),
        json!({"url":URL,"body":"unsafe","setCsrf":"private"}),
        json!({"url":page,"body":"unsafe","setCsrf":true,"csrfQuery":true}),
        json!({"url":page,"body":"unsafe","contentType":"application/json","setCsrf":true}),
        json!({"url":page,"body":"unsafe","method":"POST","csrfQuery":true}),
    ] {
        assert!(response(&invalid).is_err());
    }
}

fn fixture(headers: Value) -> Value {
    json!({"url":URL,"headers":headers,"contentType":"application/json","body":"[]"})
}

#[test]
fn origin_date_is_a_bounded_response_only_clock_for_scheduled_content() {
    let date = "Mon, 01 Jan 2024 00:00:00 GMT";
    let offline = Offline::default();
    let reply = response(&fixture(json!({"date":date}))).expect("synthetic server clock");
    offline.0.lock().expect("state").replies.push_back(reply);
    let access = NetworkPolicy::strict(vec!["https://catalog.example.test".into()]);
    let mut jar = CookieJar::new();
    let page = HttpBroker::new(&offline, &access, &mut jar)
        .execute(&HostHttpRequest::get(URL.to_owned()))
        .expect("authorized catalog");
    assert_eq!(page.headers.get("date").map(String::as_str), Some(date));
    let state = offline.0.lock().expect("state");
    assert!(!state.mismatch && state.unused() == 0);
    assert!(
        !serde_json::to_string(&state.trace)
            .expect("trace")
            .contains(date)
    );
    for bad in [
        "Mon, 31 Feb 2024 00:00:00 GMT",
        "Mon, 01 Jan 2024 00:00:00 PST",
        "Mon, 01 Jan 2024 00:00:00 GMT\r\n",
        "token=synthetic",
    ] {
        assert_eq!(
            response(&fixture(json!({"date":bad}))).err(),
            Some(RESPONSE)
        );
    }
    let mut data = fixture(json!({}));
    data["expectRequest"] = json!({"headers":{"date":date}});
    assert_eq!(response(&data).err(), Some(RESPONSE));
}

#[test]
fn redirect_validation_preserves_the_reply_url_and_literal_location() {
    let page = "https://catalog.example.test/e/search/index.php";
    let redirect = |location: &str| {
        response(&json!({
            "url":page,"method":"POST","status":302,"body":"","headers":{"location":location}
        }))
    };
    for location in [
        "result/?searchid=42",
        "https://catalog.example.test/e/search/result/?searchid=42",
        // The runtime still has to deny an unapproved destination.
        "//other.example.test/result",
        "https://other.example.test/result",
    ] {
        let reply = redirect(location).expect("synthetic search redirect");
        assert_eq!(reply.url.as_str(), page);
        assert_eq!(reply.origin, "https://catalog.example.test");
        assert!(
            reply
                .headers
                .contains(&("location".into(), location.into()))
        );
    }
    for location in [
        "//",
        "///other.example.test/result",
        "//other.example.test:bad/result",
        r"\\other.example.test\result",
        "http://catalog.example.test/result",
        "//localhost/result",
        "https://127.0.0.1/result",
        "//reader:fixture@catalog.example.test/result",
        "result/#fragment",
        "result/?searchid=42&token=fixture",
        "result/?%61ccess%5Ftoken=fixture",
        "result/?API_KEY=fixture",
        "//other.example.test/result?searchid=42",
        "https://catalog.example.test:8443/result?searchid=42",
    ] {
        assert_eq!(redirect(location).err(), Some(RESPONSE), "{location}");
    }
}

#[test]
fn only_the_exact_challenge_marker_is_accepted_and_both_headers_are_response_only() {
    let marker = json!({"cf-mitigated":"challenge"});
    let mut data = fixture(marker.clone());
    data["method"] = json!("POST");
    let reply = response(&data).expect("synthetic verification marker");
    let header = ("cf-mitigated".into(), "challenge".into());
    assert!(reply.headers.contains(&header));
    for headers in [
        json!({"cf-mitigated":"Challenge"}),
        json!({"cf-mitigated":"challenge "}),
        json!({"cf-mitigated":"other"}),
        json!({"CF-Mitigated":"challenge"}),
        json!({"cf-mitigated":"challenge","x-custom":"challenge"}),
        json!({"cf-mitigated":"challenge","cookie":"synthetic=1"}),
        json!({"cf-mitigated":"challenge","set-cookie":"synthetic=1"}),
        json!({"Location":"https://catalog.example.test/result"}),
    ] {
        assert_eq!(response(&fixture(headers)).err(), Some(RESPONSE));
    }
    for headers in [
        marker,
        json!({"location":"https://catalog.example.test/result"}),
    ] {
        let mut data = fixture(json!({}));
        data["expectRequest"] = json!({"headers":headers});
        assert_eq!(response(&data).err(), Some(RESPONSE));
    }
}

#[test]
fn wordpress_page_count_reaches_only_an_approved_legacy_replay() {
    let offline = Offline::default();
    let mut cookies = CookieJar::new();
    // Keep strict transport policy without resolving a .test domain. The
    // in-memory Offline transport consumes the reply and opens no socket.
    let origin = "https://8.8.8.8";
    let url = format!("{origin}/books?page=2");
    let request = HostHttpRequest::get(url.clone());
    let denied = NetworkPolicy::strict(Vec::new());
    let allowed = NetworkPolicy::strict(vec![origin.to_owned()]);
    for total in ["0", "17", "4294967295"] {
        let mut data = fixture(json!({"x-wp-totalpages":total}));
        data["url"] = json!(url);
        let reply = response(&data).expect("numeric pagination header");
        offline.0.lock().expect("state").replies.push_back(reply);
        assert!(
            HttpBroker::new(&offline, &denied, &mut cookies)
                .execute(&request)
                .is_err()
        );
        let page = HttpBroker::new(&offline, &allowed, &mut cookies)
            .execute(&request)
            .expect("approved offline page");
        assert_eq!(
            page.headers.get("x-wp-totalpages").map(String::as_str),
            Some(total)
        );
    }
    let state = offline.0.lock().expect("state");
    assert!(!state.mismatch && state.unused() == 0);
    assert_eq!(state.trace.len(), 3);
    let trace = serde_json::to_string(&state.trace).expect("trace");
    assert!(!trace.contains("x-wp-totalpages") && !trace.contains("4294967295"));
}

#[test]
fn wordpress_pagination_is_decimal_bounded_and_response_only() {
    for invalid in [
        "",
        "+2",
        "-1",
        " 2",
        "2 ",
        "2.0",
        "2e1",
        "2,3",
        "٢",
        "2\r\n",
        "token=fixture",
        "4294967296",
        "00000000001",
    ] {
        let data = fixture(json!({"x-wp-totalpages":invalid}));
        assert_eq!(response(&data).err(), Some(RESPONSE));
    }
    let numeric = fixture(json!({"x-wp-totalpages":2}));
    assert_eq!(response(&numeric).err(), Some(RESPONSE));
    for name in [
        "X-WP-TotalPages",
        "x-wp-totalpages ",
        "x-wp-total",
        "authorization",
        "cookie",
        "set-cookie",
    ] {
        let data = fixture(json!({(name):"2"}));
        assert_eq!(response(&data).err(), Some(RESPONSE));
    }
    let mut data = fixture(json!({"x-wp-totalpages":"2"}));
    data["expectRequest"] = json!({"headers":{"x-wp-totalpages":"2"}});
    assert_eq!(response(&data).err(), Some(RESPONSE));
}
