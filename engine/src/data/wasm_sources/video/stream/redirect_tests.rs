use super::*;
use reqwest::header::{AUTHORIZATION, COOKIE, REFERER};
use std::cell::RefCell;

#[test]
fn caption_documents_accept_direct_webvtt_without_widening_the_video_parser() {
    let track = "\u{feff}WEBVTT Example\n\n00:00.000 --> 00:01.000\nFirst\n";
    for mime in ["text/plain", "text/vtt", "application/octet-stream"] {
        assert!(Document::Captions.validate(mime, track).is_ok());
        assert!(Document::Hls.validate(mime, track).is_err());
    }
    assert!(Document::Hls.limit("text/vtt").is_err());
    assert!(Document::Captions.limit("text/html").is_err());
    assert!(
        Document::Captions
            .validate("text/vtt", "WEBVTTx\n")
            .is_err()
    );
    assert!(
        Document::Captions
            .validate("text/vtt", "#EXTM3U\n")
            .is_err()
    );
    assert!(
        Document::Captions
            .validate("application/x-mpegurl", "#EXTM3U\n")
            .is_ok()
    );
}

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
        &MediaClient::from(client.clone()),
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

#[cfg(feature = "cli-dev")]
#[test]
fn probe_reports_statuses_only_for_reviewed_media_hops() {
    use omnira_source_host::http::observe_http_statuses;

    let replies = [
        redirect(
            302,
            "https://mirror.example.org/captions.srt?ticket=private",
        ),
        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".into(),
    ];
    let ((review, requests), statuses) =
        observe_http_statuses(|| chain(&replies, &|_| Err(DENIED.to_owned())));
    assert_eq!(review.expect_err("unapproved site"), DENIED);
    assert_eq!(requests.len(), 1);
    assert_eq!(statuses, [302]);

    let ((response, _), statuses) = observe_http_statuses(|| chain(&replies, &|_| Ok(())));
    assert_eq!(
        response.expect("reviewed site").status(),
        StatusCode::NOT_FOUND
    );
    assert_eq!(statuses, [302, 404]);
    assert!(observe_http_statuses(|| ()).1.is_empty());
}

#[test]
fn scoped_playback_drops_context_after_leaving_the_selected_origin() {
    use omnira_source_sdk::content::PlaybackContext;
    let session = PlaybackSession::new(
        "example",
        "digest",
        "links.v1.builtin.example.movie.synthetic",
        "https://catalog.example.org",
        PlaybackContext {
            language: Some("fr".into()),
            same_origin_referrer: true,
            temporary_cookies: true,
            ..Default::default()
        },
        Some(Arc::new(|| true)),
    )
    .expect("approved");
    session
        .received(&start(), ["temporary=synthetic; Secure; Path=/"])
        .expect("lookup");
    let http = Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(5))
        .build()
        .expect("client");
    let transport = MediaClient::new(http.clone(), Some(&session));
    let replies = [
        redirect(302, "/stream/selected"),
        redirect(307, "https://cdn.example.org/hls/720"),
        redirect(302, "https://catalog.example.org/another"),
        "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".into(),
    ];
    let mut calls = 0;
    request_chain(
        &transport,
        start(),
        "application/vnd.apple.mpegurl",
        None,
        None,
        &|_| Ok(()),
        |mut request| {
            let headers = request.headers();
            assert!(!headers.contains_key(AUTHORIZATION));
            if calls < 2 {
                assert_eq!(headers[COOKIE], "temporary=synthetic");
                assert_eq!(headers[REFERER], "https://catalog.example.org/");
                assert_eq!(headers["Accept-Language"], "fr");
            } else {
                assert!(!headers.contains_key(COOKIE));
                assert!(!headers.contains_key(REFERER));
                assert!(!headers.contains_key("Accept-Language"));
            }
            let (local, server) = loopback_reply(&replies[calls]);
            calls += 1;
            *request.url_mut() = local;
            let response = http.execute(request);
            server.join().expect("loopback exchange");
            response
        },
    )
    .expect("approved redirect chain");
    assert_eq!(calls, replies.len());
}

#[test]
fn revoked_provider_stops_a_redirect_even_when_its_headers_are_already_detached() {
    use std::sync::atomic::{AtomicBool, Ordering};
    let allowed = Arc::new(AtomicBool::new(true));
    let consent = allowed.clone();
    let session = PlaybackSession::new(
        "example",
        "digest",
        "links.v1.builtin.example.movie.synthetic",
        "https://catalog.example.org",
        omnira_source_sdk::content::PlaybackContext {
            temporary_cookies: true,
            ..Default::default()
        },
        Some(Arc::new(move || consent.load(Ordering::Acquire))),
    )
    .expect("approved");
    let http = Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .expect("client");
    let transport = MediaClient::new(http.clone(), Some(&session));
    let mut calls = 0;
    let opened = request_chain(
        &transport,
        start(),
        "video/webm",
        None,
        None,
        &|_| {
            allowed.store(false, Ordering::Release);
            Ok(())
        },
        |mut request| {
            calls += 1;
            assert_eq!(calls, 1);
            let (local, server) = loopback_reply(&redirect(302, "https://cdn.example.org/stream"));
            *request.url_mut() = local;
            let response = http.execute(request);
            server.join().expect("loopback exchange");
            response
        },
    );
    assert_eq!(
        opened.expect_err("expired before a second GET"),
        super::super::EXPIRED
    );
    assert_eq!(calls, 1);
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
