use super::{RESPONSE, response};
use crate::author::replay::Offline;
use nextreader_source_host::{
    cookies::CookieJar, http::HttpBroker, policy::NetworkPolicy, protocol::HostHttpRequest,
};
use serde_json::{Value, json};

const URL: &str = "https://catalog.example.test/books?page=2";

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
