use super::*;
use crate::policy::NetworkPolicy;
use crate::protocol::HostWebViewRequest;
use crate::webview::{
    WebViewChallengeCache, WebViewResult, checked_legacy_result, session_cookies,
};

const ORIGIN: &str = "https://publisher.test";
const WORK: &str = "https://publisher.test/series/7";

fn request() -> HostWebViewRequest {
    HostWebViewRequest {
        url: WORK.into(),
        wait_selector: None,
        timeout_ms: None,
    }
}

fn page(mime: &str, body: &str) -> WebViewResult {
    WebViewResult {
        response: HostHttpResponse {
            status: 200,
            final_url: WORK.into(),
            headers: [("Content-Type".into(), mime.into())].into(),
            body: body.into(),
        },
        cookies: vec![StoredCookie {
            name: "fixture".into(),
            value: "synthetic-value".into(),
            domain: "publisher.test".into(),
            secure: true,
            path: "/".into(),
            expires_at_unix: None,
        }],
    }
}

fn checked(page: WebViewResult) -> Result<WebViewResult, String> {
    checked_legacy_result(
        &NetworkPolicy::strict(vec![ORIGIN.into()]),
        &request(),
        page,
        8192,
    )
}

#[test]
fn public_navigation_and_readable_formats_keep_their_content() {
    for (mime, body) in [
        (
            "text/html",
            r#"<nav><a href="/login">Sign in</a></nav>
            <form action="/search"><input name=q type=search></form>
            <article><h1>An ordinary chapter</h1>He forgot his password.</article>"#,
        ),
        (
            "application/xhtml+xml",
            "<html><body><a href='/register'>Join</a></body></html>",
        ),
        (
            "text/plain",
            "A chapter about login links, cookies and bookmarks.",
        ),
        (
            "application/xml",
            "<feed><title>Available chapters</title></feed>",
        ),
        (
            "application/json",
            r#"{"title":"Login links","chapters":[1,2],"login_required":false}"#,
        ),
    ] {
        let result = checked(page(mime, body)).expect("public response");
        assert_eq!(result.response.body, body);
        assert_eq!(
            result.response.headers["content-type"],
            format!("{mime}; charset=utf-8")
        );
    }
}

#[test]
fn controls_and_embedded_secrets_never_enter_the_guest_or_cache() {
    for body in [
        "<title>Sign in | Publisher</title>",
        "<form action='/account/login'><input type=email></form>",
        "<INPUT TYPE='p&#97;ssword'>",
        "<input autocomplete='section-user one-time-code'>",
        "<input type=hidden name='access_token' value='synthetic'>",
        "<meta name='csrf-token' content='synthetic'>",
        "<div data-session-id='synthetic'></div>",
        "<script>window.data = { refreshToken: 'synthetic' }</script>",
        "<script>document.cookie='example=synthetic'</script>",
        "<script type='application/json'>{\"\\u0061ccess_token\":\"synthetic\"}</script>",
        "<p>synthetic&#45;value</p>",
        "<a href='/work?show=synthetic%2Dvalue'>Next</a>",
        "<h1>403 Forbidden</h1>",
        "<div>Please log in to read this work.</div>",
        "<main>Verify you are human</main>",
        "<form id='challenge-form'></form>",
        "<div class='cf-turnstile'></div>",
        "<meta http-equiv='refresh' content='0;url=/account'>",
    ] {
        let cache = WebViewChallengeCache::default();
        cache.store(WORK, page("text/html", "<article>Readable</article>"));
        assert!(cache.lookup(WORK).is_some());
        let result = page("text/html", body);
        let error = checked(result.clone()).expect_err("protected");
        assert!(matches!(error.as_str(), AUTH | VERIFY | DENIED));
        cache.store(WORK, result);
        assert!(cache.lookup(WORK).is_none());
    }
}

#[test]
fn other_document_types_cannot_hide_private_fields() {
    for (mime, body) in [
        ("text/plain", "Authorization: Bearer synthetic"),
        (
            "application/json",
            r#"{"error":"unauthorized","status":401}"#,
        ),
        (
            "application/json",
            r#"{"user":{"access\u005ftoken":"synthetic"}}"#,
        ),
        (
            "application/xml",
            "<reply><password>synthetic</password></reply>",
        ),
        ("text/plain", "<form><input type=password></form>"),
        (
            "text/html",
            "<pre>{&quot;cookie&quot;:&quot;synthetic&quot;}</pre>",
        ),
    ] {
        assert!(checked(page(mime, body)).is_err());
    }
}

#[test]
fn a_cookie_only_ticket_never_requires_a_rendered_login_document() {
    let mut req = request();
    req.url = format!("{ORIGIN}/login");
    let mut result = page("text/html", "<div>Account</div>");
    result.response.final_url = req.url.clone();
    let cookies = result.cookies.clone();
    assert!(
        checked_legacy_result(
            &NetworkPolicy::strict(vec![ORIGIN.into()]),
            &req,
            result,
            8192
        )
        .is_err()
    );
    let (site, jar) = session_cookies(WORK, &req.url, cookies).expect("origin-bound ticket");
    assert_eq!(site, ORIGIN);
    assert!(!jar.is_empty());
}
