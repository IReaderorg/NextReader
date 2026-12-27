use super::*;
use reqwest::header::{AUTHORIZATION, COOKIE, REFERER};
use std::cell::RefCell;

fn start() -> Url {
    Url::parse("https://catalog.example.org/get/episode.webm?session=fixture").expect("locator")
}

// Build production requests for synthetic HTTPS origins, then route only the
// actual send to a disposable in-process HTTP fixture. Never resolve a domain.
fn chain(replies: &[String], approve: &Redirect<'_>) -> (Result<Response, String>, Vec<Url>) {
    let client = Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(5))
        .build()
        .expect("client");
    let mut requested = Vec::new();
    let result = request_chain(
        &client,
        start(),
        "video/webm",
        Some("bytes=1-2"),
        Some(Duration::from_secs(10)),
        approve,
        |mut request| {
            let reply = replies.get(requested.len()).expect("no additional request");
            requested.push(request.url().clone());
            assert_eq!(request.method(), reqwest::Method::GET);
            assert_eq!(request.headers()[RANGE], "bytes=1-2");
            assert_eq!(request.headers()[ACCEPT_ENCODING], "identity");
            assert_eq!(request.headers()[ACCEPT], "video/webm");
            for private in [AUTHORIZATION, COOKIE, REFERER] {
                assert!(!request.headers().contains_key(private));
            }
            let (local, server) = loopback_reply(reply);
            *request.url_mut() = local;
            let result = client.execute(request);
            server.join().expect("local exchange");
            result
        },
    );
    (result, requested)
}

fn redirect(status: u16, to: &str) -> String {
    format!(
        "HTTP/1.1 {status} Redirect\r\nLocation: {to}\r\nSet-Cookie: private=fixture\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    )
}

#[test]
fn all_supported_hops_preserve_the_original_range_and_require_each_decision() {
    let visited = RefCell::new(Vec::new());
    let (result, requested) = chain(&[
        redirect(301, "../item/movie.webm"),
        redirect(302, "https://cdn.example.org/media/movie.webm"),
        redirect(303, "copy.webm"),
        redirect(307, "/final/movie.webm"),
        redirect(308, "?signature=synthetic"),
        "HTTP/1.1 206 Partial Content\r\nContent-Type: video/webm\r\nContent-Range: bytes 1-2/4\r\nContent-Length: 2\r\nConnection: close\r\n\r\nbc".into(),
    ], &|url| {
        visited.borrow_mut().push(url.clone());
        Ok(())
    });
    assert_eq!(&requested[1..], visited.borrow().as_slice());
    assert_eq!(requested[1].path(), "/item/movie.webm");
    assert_eq!(requested[2].domain(), Some("cdn.example.org"));
    assert!(requested[2].query().is_none());
    assert_eq!(requested[3].path(), "/media/copy.webm");
    let stream = bounded_stream(
        result.expect("accepted range"),
        "video/webm",
        VIDEO_BYTES,
        Some("bytes=1-2"),
        None,
    )
    .expect("same bounds");
    assert_eq!(stream.content_range.as_deref(), Some("bytes 1-2/4"));
    let mut data = Vec::new();
    stream.body.take(3).read_to_end(&mut data).expect("bytes");
    assert_eq!(data, b"bc");
}

#[test]
fn a_query_removed_by_a_same_origin_hop_cannot_be_replayed_at_the_cdn() {
    let relay = start().join("/relay").expect("unsigned relay");
    let first = redirect(302, "/relay");
    let fresh = Url::parse("https://cdn.example.org/movie.webm?session=fresh").expect("CDN");
    let mut replay = fresh.clone();
    replay.set_query(start().query());
    let reviewed = RefCell::new(Vec::new());
    let approve = |target: &Url| {
        reviewed.borrow_mut().push(target.clone());
        Ok(())
    };

    let (blocked, sent) = chain(&[first.clone(), redirect(307, replay.as_str())], &approve);
    assert_eq!(blocked.err().as_deref(), Some(DENIED));
    assert_eq!(sent, [start(), relay.clone()]);
    assert_eq!(reviewed.take().as_slice(), std::slice::from_ref(&relay));

    // Only the destination's query changes. chain checks Range on every GET.
    let (accepted, sent) = chain(
        &[
            first,
            redirect(307, fresh.as_str()),
            "HTTP/1.1 206 Partial Content\r\nContent-Type: video/webm\r\nContent-Range: bytes 1-2/4\r\nContent-Length: 2\r\nConnection: close\r\n\r\nbc".into(),
        ],
        &approve,
    );
    assert_eq!(sent, [start(), relay.clone(), fresh.clone()]);
    assert_eq!(reviewed.take(), [relay, fresh]);
    let stream = bounded_stream(
        accepted.expect("fresh destination query"),
        "video/webm",
        VIDEO_BYTES,
        Some("bytes=1-2"),
        None,
    )
    .expect("original range");
    assert_eq!(stream.content_range.as_deref(), Some("bytes 1-2/4"));
}

#[test]
fn pending_review_and_revocation_stop_before_a_second_connection() {
    for error in [DENIED, super::super::STALE] {
        let (answer, requested) = chain(&[redirect(302, "//new.example.org/movie.webm")], &|_| {
            Err(error.into())
        });
        assert_eq!(answer.err().as_deref(), Some(error));
        assert_eq!(requested, [start()]);
    }
}

#[test]
fn a_loop_or_a_sixth_redirect_cannot_spend_another_approval() {
    let (looped, requested) = chain(
        &[redirect(307, "next"), redirect(302, start().as_str())],
        &|_| Ok(()),
    );
    assert_eq!(looped.err().as_deref(), Some(DENIED));
    assert_eq!(requested.len(), 2);
    let hops: Vec<_> = (0..=DEFAULT_MAX_REDIRECTS)
        .map(|n| redirect(302, &format!("/step/{n}")))
        .collect();
    let (long, requested) = chain(&hops, &|_| Ok(()));
    assert_eq!(long.err().as_deref(), Some(LIMIT));
    assert_eq!(requested.len(), DEFAULT_MAX_REDIRECTS + 1);
}

#[test]
fn unsafe_locations_never_become_review_prompts() {
    for invalid in [
        "http://cdn.example.org/film",
        "https://user@cdn.example.org/film",
        "https://@cdn.example.org/film",
        "//@cdn.example.org/file",
        "https:///cdn.example.org/film",
        "https:cdn.example.org/film",
        "https://127.0.0.1/film",
        "//[::1]/film",
        "//localhost/film",
        "//router.local/file",
        "https://cdn.example.org/movie?session=fixture",
        "file:///tmp/a",
        "#fragment",
        "/ambiguous\\path",
        "a b",
        "",
    ] {
        let mut headers = HeaderMap::new();
        headers.insert(LOCATION, invalid.parse().expect("fixture header"));
        assert_eq!(
            redirect_target(&start(), &headers).err().as_deref(),
            Some(DENIED)
        );
    }
    let mut duplicate = HeaderMap::new();
    duplicate.append(LOCATION, "/a".parse().expect("a"));
    duplicate.append(LOCATION, "/b".parse().expect("b"));
    assert!(redirect_target(&start(), &duplicate).is_err());
}
