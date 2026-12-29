//! Native WebView verification handoff for WASM sources.
//!
//! When a WASM source asks the host for a page that needs a real browser
//! (Cloudflare or a similar interstitial, or JS-rendered content), the engine
//! fails the call with an error carrying [`WEBVIEW_REQUIRED_MARKER`] followed by
//! a JSON [`HostWebViewRequest`]. A [`ChallengeSolver`] turns that request into
//! a rendered page plus cookies, which the RPC layer caches in the engine and
//! then retries the original call.
//!
//! The desktop window mode implements [`ChallengeSolver`] with an embedded
//! WebView2 window; the pure helpers in this module (marker parsing, script
//! generation and result decoding) are shared and unit-tested everywhere.

use omnira_source_host::webview::find_webview_required;
use serde_json::Value;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

/// The URL, optional wait selector and optional timeout requested by a source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChallengeRequest {
    pub url: String,
    pub wait_selector: Option<String>,
    pub timeout_ms: Option<u32>,
}

/// A cookie harvested from the verification browser session.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChallengeCookie {
    pub name: String,
    pub value: String,
    pub domain: String,
    pub path: String,
    pub secure: bool,
    pub expires_at_unix: Option<i64>,
}

/// The verified page and cookies handed back to the engine.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SolvedChallenge {
    pub final_url: String,
    pub html: String,
    pub cookies: Vec<ChallengeCookie>,
}

/// Platform-provided browser that can satisfy a source's verification request.
///
/// `solve` blocks until the user finishes (or closes) the verification window.
/// `Ok(None)` means the user cancelled; `Err` means verification could not run.
pub trait ChallengeSolver: Send + Sync {
    fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String>;

    /// A lookup can be superseded while its native window is visible.
    fn solve_current(
        &self,
        request: &ChallengeRequest,
        cancelled: Arc<AtomicBool>,
    ) -> Result<Option<SolvedChallenge>, String> {
        if cancelled.load(Ordering::Acquire) {
            return Ok(None);
        }
        self.solve(request)
    }

    /// Desktop clients supply the current UI language. Existing solvers can
    /// keep their own controls and cancellation behavior.
    fn solve_scoped_labeled(
        &self,
        request: ChallengeRequest,
        cancelled: Arc<AtomicBool>,
        _labels: Option<SiteLabels>,
    ) -> Result<Option<SolvedChallenge>, String> {
        self.solve_current(&request, cancelled)
    }

    /// User-initiated site visit with a distinct, disposable profile.
    fn visit(&self, _request: SiteRequest) -> Result<SiteOutcome, String> {
        Err("source.unsupported".into())
    }
}

mod site;
pub(crate) use site::SiteVisits;
pub use site::{SiteLabels, SiteOutcome, SiteRequest};

/// Extracts a verification request from an RPC error string, if it carries the
/// engine's WebView handoff marker (directly or wrapped by a source message).
pub fn parse_challenge(error: &str) -> Option<ChallengeRequest> {
    let request = find_webview_required(error)?;
    Some(ChallengeRequest {
        url: request.url,
        wait_selector: request.wait_selector,
        timeout_ms: request.timeout_ms,
    })
}

/// JavaScript evaluated periodically in the verification window. Returns a JSON
/// string describing whether the page is ready or still showing an interstitial.
pub fn status_script(wait_selector: Option<&str>) -> String {
    let selector = serde_json::to_string(&wait_selector).unwrap_or_else(|_| "null".into());
    format!(
        r#"(function () {{
  try {{
    var sel = {selector};
    if (document.readyState === 'loading' || (sel && !document.querySelector(sel)) ||
        document.querySelector('input[type="password"],input[autocomplete~="one-time-code" i],input[autocomplete~="current-password" i],input[autocomplete~="new-password" i],input[autocomplete~="username" i]')) {{
      return JSON.stringify({{ ready: false, reason: 'waiting' }});
    }}
    var title = document.title || '';
    var text = (document.body && document.body.innerText ? document.body.innerText : '').slice(0, 4000);
    var interstitial = document.querySelector('#challenge-form, #challenge-running, #challenge-stage, #challenge-error-text, .cf-turnstile, iframe[src*="challenges.cloudflare.com"], #cf-please-wait');
    var pattern = /just a moment|checking your browser|verify you are human|attention required|ddos-guard|enable javascript and cookies/i;
    var challenge = !!interstitial || pattern.test(title) || pattern.test(text);
    return JSON.stringify({{ ready: !challenge, reason: challenge ? 'challenge' : 'ready' }});
  }} catch (e) {{
    return JSON.stringify({{ ready: false, reason: 'error', title: '', url: '' }});
  }}
}})()"#
    )
}

/// JavaScript that captures the verified page's final URL, content type, HTML
/// and rendered text. Non-HTML documents (JSON APIs, plain text) render inside
/// the browser's viewer, so callers should use the text rather than the HTML
/// wrapper for them (see [`captured_body`]).
pub const CAPTURE_SCRIPT: &str = r#"(function () {
  try {
    if (document.readyState === 'loading' ||
        document.querySelector('input[type="password"],input[autocomplete="one-time-code"],#challenge-form,.cf-turnstile')) return 'pending';
    var type = (document.contentType || '').toLowerCase();
    var html = !type || type.includes('html');
    var content = html ? document.documentElement.outerHTML : document.body.innerText;
    if (!content) return 'pending';
    if (content.length > 2097152 || new TextEncoder().encode(content).length > 2097152) return '';
    return JSON.stringify({
      url: location.href,
      contentType: type,
      html: html ? content : '',
      text: html ? '' : content
    });
  } catch (_) { return ''; }
})()"#;

/// A page can navigate or replace its form after the readiness callback.
/// Repeat the same checks in the script turn that actually reads the DOM.
#[cfg(any(test, all(target_os = "windows", feature = "desktop")))]
pub(crate) fn scoped_capture_script(request: &ChallengeRequest) -> String {
    let address = serde_json::to_string(&request.url).expect("serializable request URL");
    let status = status_script(request.wait_selector.as_deref());
    format!(
        r#"(function () {{
  try {{
    if (location.href !== new URL({address}).href || !JSON.parse({status}).ready) return 'pending';
    return {CAPTURE_SCRIPT};
  }} catch (_) {{ return 'pending'; }}
}})()"#
    )
}

#[cfg(any(test, all(target_os = "windows", feature = "desktop")))]
pub(crate) fn capture_pending(raw: &str) -> bool {
    raw.len() <= 48
        && (raw == "pending"
            || parse_script_json(raw).is_some_and(|value| value.as_str() == Some("pending")))
}

/// Decodes the value passed to a WebView script callback.
///
/// Depending on the platform, the callback receives either a JSON value or a
/// JSON-encoded string (sometimes encoded twice), so unwrap string layers until
/// a non-JSON-string value is reached.
pub fn parse_script_json(raw: &str) -> Option<Value> {
    let mut current = serde_json::from_str::<Value>(raw.trim()).ok()?;
    for _ in 0..2 {
        let Value::String(text) = &current else {
            return Some(current);
        };
        let trimmed = text.trim();
        match serde_json::from_str::<Value>(trimmed) {
            Ok(next) => current = next,
            Err(_) => return Some(current),
        }
    }
    Some(current)
}

/// Result of [`status_script`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PageStatus {
    pub ready: bool,
    pub reason: String,
    pub title: String,
    pub url: String,
}

/// Decodes a [`status_script`] result.
pub fn parse_status(raw: &str) -> Option<PageStatus> {
    let value = parse_script_json(raw)?;
    let object = value.as_object()?;
    Some(PageStatus {
        ready: object.get("ready").and_then(Value::as_bool)?,
        reason: string_field(object, "reason").unwrap_or_default(),
        title: string_field(object, "title").unwrap_or_default(),
        url: string_field(object, "url").unwrap_or_default(),
    })
}

/// Result of [`CAPTURE_SCRIPT`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CapturedPage {
    pub url: String,
    pub content_type: String,
    pub html: String,
    pub text: String,
}

/// Decodes a [`CAPTURE_SCRIPT`] result.
pub fn parse_captured(raw: &str) -> Option<CapturedPage> {
    // Bound both the callback envelope and the decoded result.
    const MAX: usize = omnira_source_host::cache::MAX_CACHED_ENTRY_BYTES;
    if raw.len() > MAX * 8 + 16_384 {
        return None;
    }
    let value = parse_script_json(raw)?;
    let object = value.as_object()?;
    let html = string_field(object, "html")?;
    let url = string_field(object, "url").unwrap_or_default();
    let content_type = string_field(object, "contentType").unwrap_or_default();
    let text = string_field(object, "text").unwrap_or_default();
    if html.len().saturating_add(text.len()) > MAX || url.len() > 4096 || content_type.len() > 256 {
        return None;
    }
    Some(CapturedPage {
        url,
        content_type,
        html,
        text,
    })
}

/// Picks the body a WASM source expects from a captured browser page.
///
/// HTML pages use the serialized DOM (`html`). JSON APIs, plain text and other
/// non-HTML documents are displayed by the browser inside a generated viewer,
/// so their serialized DOM is an `<html><pre>...</pre></html>` wrapper; those
/// need the rendered text (`text`) instead so JSON parsing keeps working.
pub fn captured_body(content_type: &str, html: &str, text: &str) -> String {
    let content_type = content_type.trim().to_ascii_lowercase();
    let html_document = content_type.is_empty() || content_type.contains("html");
    if !html_document {
        if !text.trim().is_empty() {
            return text.to_string();
        }
        return html.to_string();
    }
    // Some platforms do not report a content type; detect the browser's JSON
    // viewer wrapper when the rendered text is valid JSON and the DOM is just
    // a single <pre> document.
    let trimmed_text = text.trim();
    let looks_like_json = (trimmed_text.starts_with('{') || trimmed_text.starts_with('['))
        && serde_json::from_str::<Value>(trimmed_text).is_ok();
    let trimmed_html = html.trim();
    let wrapper = trimmed_html.starts_with("<html") && trimmed_html.contains("<pre");
    if looks_like_json && (wrapper || trimmed_html == trimmed_text) {
        return text.to_string();
    }
    html.to_string()
}

fn string_field(object: &serde_json::Map<String, Value>, key: &str) -> Option<String> {
    object.get(key).and_then(Value::as_str).map(str::to_string)
}

/// Extracts the host portion of an absolute URL, or an empty string.
pub fn host_of(url: &str) -> String {
    let rest = url.split_once("://").map(|(_, rest)| rest).unwrap_or(url);
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    let authority = authority
        .rsplit_once('@')
        .map(|(_, host)| host)
        .unwrap_or(authority);
    authority
        .split_once(':')
        .map(|(host, _)| host)
        .unwrap_or(authority)
        .to_string()
}

/// Normalizes a cookie read from a verification WebView into the engine's wire
/// shape: drops nameless/valueless cookies and fills in domain/path defaults.
pub fn normalize_cookie(
    name: String,
    value: String,
    domain: Option<String>,
    path: Option<String>,
    secure: Option<bool>,
    fallback_domain: &str,
) -> Option<ChallengeCookie> {
    if name.is_empty() || value.is_empty() {
        return None;
    }
    let domain = domain
        .filter(|d| !d.trim().is_empty())
        .unwrap_or_else(|| fallback_domain.to_string());
    if domain.is_empty() {
        return None;
    }
    let path = path
        .filter(|p| !p.trim().is_empty())
        .unwrap_or_else(|| "/".to_string());
    Some(ChallengeCookie {
        name,
        value,
        domain,
        path,
        secure: secure.unwrap_or(true),
        expires_at_unix: None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_direct_and_wrapped_challenge_errors() {
        let marker = omnira_source_host::webview::WEBVIEW_REQUIRED_MARKER;
        let direct = format!(
            "{marker}{{\"url\":\"https://example.org/sort/\",\"wait_selector\":\"ul.books\",\"timeout_ms\":15000}}"
        );
        let parsed = parse_challenge(&direct).expect("direct marker");
        assert_eq!(parsed.url, "https://example.org/sort/");
        assert_eq!(parsed.wait_selector.as_deref(), Some("ul.books"));
        assert_eq!(parsed.timeout_ms, Some(15_000));

        let wrapped = format!(
            "Cloudflare challenge on https://example.org/ requires WebView verification: {direct}"
        );
        assert_eq!(parse_challenge(&wrapped), Some(parsed));

        let minimal = format!("{marker}{{\"url\":\"https://example.org\"}}");
        let parsed = parse_challenge(&minimal).expect("minimal marker");
        assert_eq!(parsed.wait_selector, None);
        assert_eq!(parsed.timeout_ms, None);

        assert_eq!(
            parse_challenge("HTTP 404 fetching https://example.org"),
            None
        );
        assert_eq!(parse_challenge(&format!("{marker}not json")), None);
    }

    #[test]
    fn status_script_embeds_selector_safely() {
        let none = status_script(None);
        assert!(none.contains("var sel = null;"));
        assert!(none.contains("challenge-form"));
        assert!(none.contains("cf-turnstile"));

        let quoted = status_script(Some("ul.books\"data-x"));
        assert!(quoted.contains(r#"var sel = "ul.books\"data-x";"#));
        assert!(quoted.contains("document.querySelector(sel)"));
    }

    #[test]
    fn capture_rechecks_the_selected_page_and_selector_before_reading_it() {
        let script = scoped_capture_script(&ChallengeRequest {
            url: "https://reader.example/chapter/7?edition=en".into(),
            wait_selector: Some("#content".into()),
            timeout_ms: None,
        });
        let capture = script
            .find("document.documentElement.outerHTML")
            .expect("DOM");
        let guard = &script[..capture];
        assert!(guard.contains(r#"new URL("https://reader.example/chapter/7?edition=en")"#));
        assert!(guard.contains(r##"var sel = "#content";"##));
        assert!(guard.contains("input[type=\"password\"]"));
        assert!(guard.contains("challenge-form"));
        for raw in ["pending", r#""pending""#, r#""\"pending\"""#] {
            assert!(capture_pending(raw));
        }
        assert!(!capture_pending(r#"{"html":"pending"}"#));
        assert!(!capture_pending(r#""""#));
    }

    #[test]
    fn decodes_script_results_from_any_encoding() {
        let object =
            r#"{"ready":true,"reason":"ready","title":"Books","url":"https://example.org/sort"}"#;
        let single = serde_json::to_string(object).expect("encode once");
        let double = serde_json::to_string(&single).expect("encode twice");
        for raw in [object, single.as_str(), double.as_str()] {
            let status = parse_status(raw).expect("status");
            assert!(status.ready);
            assert_eq!(status.reason, "ready");
            assert_eq!(status.title, "Books");
            assert_eq!(status.url, "https://example.org/sort");
        }

        let waiting = parse_status(r#"{"ready":false,"reason":"waiting"}"#).expect("waiting");
        assert!(!waiting.ready);
        assert_eq!(waiting.reason, "waiting");
        assert_eq!(parse_status("not json"), None);
        assert_eq!(parse_status("{}"), None);
    }

    #[test]
    fn captures_page_url_html_and_text() {
        let page = r#"{"url":"https://example.org/final","contentType":"text/html","html":"<html><body>ok</body></html>","text":"ok"}"#;
        let encoded = serde_json::to_string(page).expect("encode");
        let captured = parse_captured(&encoded).expect("captured");
        assert_eq!(captured.url, "https://example.org/final");
        assert_eq!(captured.content_type, "text/html");
        assert_eq!(captured.html, "<html><body>ok</body></html>");
        assert_eq!(captured.text, "ok");
        assert_eq!(parse_captured(r#"{"url":"https://example.org"}"#), None);
    }

    #[test]
    fn captured_body_prefers_rendered_text_for_non_html_documents() {
        let json = r#"[{"id":1,"name":"Dusk"}]"#;
        let wrapper = format!(
            r#"<html><head><meta name="color-scheme" content="light dark"></head><body><pre style="word-wrap: break-word; white-space: pre-wrap;">{json}</pre></body></html>"#
        );
        // JSON API rendered by the browser's viewer: keep the raw JSON body.
        assert_eq!(captured_body("application/json", &wrapper, json), json);
        assert_eq!(
            captured_body("text/plain", &wrapper, "plain body"),
            "plain body"
        );
        // HTML pages keep their serialized DOM.
        assert_eq!(
            captured_body(
                "text/html",
                "<html><body><p>Chapter</p></body></html>",
                "Chapter"
            ),
            "<html><body><p>Chapter</p></body></html>"
        );
        // Missing content type: a JSON viewer wrapper is still detected.
        assert_eq!(captured_body("", &wrapper, json), json);
        let normal = "<html><body><pre>notes</pre></body></html>";
        assert_eq!(captured_body("", normal, "notes"), normal);
        // Empty rendered text falls back to the HTML.
        assert_eq!(
            captured_body("application/json", wrapper.as_str(), ""),
            wrapper
        );
    }

    #[test]
    fn normalizes_harvested_cookies() {
        let cookie = normalize_cookie(
            "cf_clearance".into(),
            "token".into(),
            Some(String::new()),
            Some(String::new()),
            Some(false),
            "example.org",
        )
        .expect("cookie");
        assert_eq!(cookie.domain, "example.org");
        assert_eq!(cookie.path, "/");
        assert!(!cookie.secure);
        assert_eq!(cookie.expires_at_unix, None);

        let explicit = normalize_cookie(
            "session".into(),
            "abc".into(),
            Some(".example.org".into()),
            Some("/sort".into()),
            None,
            "ignored.org",
        )
        .expect("cookie");
        assert_eq!(explicit.domain, ".example.org");
        assert_eq!(explicit.path, "/sort");
        assert!(explicit.secure);

        assert_eq!(
            normalize_cookie(String::new(), "v".into(), None, None, None, "example.org"),
            None
        );
        assert_eq!(
            normalize_cookie("n".into(), String::new(), None, None, None, "example.org"),
            None
        );
        assert_eq!(
            normalize_cookie("n".into(), "v".into(), None, None, None, ""),
            None
        );
    }

    #[test]
    fn extracts_hosts_from_urls() {
        assert_eq!(
            host_of("https://freewebnovel.com/sort/most-popular"),
            "freewebnovel.com"
        );
        assert_eq!(
            host_of("https://user@example.org:8443/a?b=1"),
            "example.org"
        );
        assert_eq!(host_of("http://127.0.0.1:8787/"), "127.0.0.1");
        assert_eq!(host_of("about:blank"), "about");
    }
}
