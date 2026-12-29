mod document;
mod handoff;
mod verification;
use crate::cookies::StoredCookie;
pub use handoff::{checked_legacy_result, checked_request, checked_result, session_cookies};
use omnira_source_sdk::protocol::{HostHttpResponse, HostWebViewRequest};
use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};
pub use verification::verification_cookies;
pub(crate) use verification::verification_page;

/// Marker embedded in host errors when a source asks for a WebView-rendered page
/// that the platform has not provided yet. The payload after the marker is the
/// JSON-encoded [`HostWebViewRequest`] so the UI can open the exact URL (and wait
/// selector) the source needs.
pub const WEBVIEW_REQUIRED_MARKER: &str = "OMNIRA_WEBVIEW_REQUIRED:";

const MAX_CACHED_PAGES: usize = 64;
const DEFAULT_PAGE_TTL: Duration = Duration::from_secs(15 * 60);

/// Result returned by a native platform WebView (Android/iOS/Desktop) when a source
/// requests JS-rendered HTML or Cloudflare clearance.
#[derive(Clone)]
pub struct WebViewResult {
    pub response: HostHttpResponse,
    /// Cookies harvested from the WebView session to merge into the source's Rust cookie jar.
    pub cookies: Vec<StoredCookie>,
}

impl std::fmt::Debug for WebViewResult {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WebViewResult")
            .field("status", &self.response.status)
            .field("cookie_count", &self.cookies.len())
            .finish_non_exhaustive()
    }
}

/// Platform-implemented bridge for CSR/SPA pages and Cloudflare/WAF challenges.
pub trait WebViewFetcher: Send + Sync {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String>;
}

/// Default implementation used when no native WebView bridge is attached.
#[derive(Debug, Default)]
pub struct UnavailableWebView;

impl WebViewFetcher for UnavailableWebView {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String> {
        Err(webview_required_error(request))
    }
}

/// Builds the structured error returned to a WASM source when it requests a page
/// that must be rendered or verified in a native WebView first.
pub fn webview_required_error(request: &HostWebViewRequest) -> String {
    webview_read_error(request, None)
}

pub(crate) fn valid_read_scope(value: &str) -> bool {
    value.len() == 32
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

/// Only the host supplies the correlation ID. Never include an operation,
/// request parameters or a browser credential in this field.
pub fn webview_read_error(request: &HostWebViewRequest, scope: Option<&str>) -> String {
    let Ok(request) = checked_request(request) else {
        return "source.permission".into();
    };
    #[derive(serde::Serialize)]
    struct Marker<'a> {
        #[serde(flatten)]
        request: HostWebViewRequest,
        #[serde(skip_serializing_if = "Option::is_none")]
        read_scope: Option<&'a str>,
    }
    if scope.is_some_and(|value| !valid_read_scope(value)) {
        return "source.conflict".into();
    }
    match serde_json::to_string(&Marker {
        request,
        read_scope: scope,
    }) {
        Ok(json) => format!("{WEBVIEW_REQUIRED_MARKER}{json}"),
        Err(_) => "source.invalid_response".into(),
    }
}

fn marker_json(error: &str) -> Option<&str> {
    if error.len() > 16 * 1024 {
        return None;
    }
    let (_, tail) = error.split_once(WEBVIEW_REQUIRED_MARKER)?;
    if tail.contains(WEBVIEW_REQUIRED_MARKER) {
        return None;
    }
    let rest = tail.trim();
    let end = rest.rfind('}')?;
    Some(&rest[..=end])
}

/// Extracts the challenge request embedded in a host error string, if any.
pub fn parse_webview_required(error: &str) -> Option<HostWebViewRequest> {
    let request = serde_json::from_str::<HostWebViewRequest>(marker_json(error)?).ok()?;
    checked_request(&request).ok()
}

/// A marker can correlate a pending read, never grant access on its own.
pub fn webview_read_scope(error: &str) -> Option<String> {
    #[derive(serde::Deserialize)]
    struct Scope {
        read_scope: String,
    }
    let parsed: Scope = serde_json::from_str(marker_json(error)?).ok()?;
    valid_read_scope(&parsed.read_scope).then_some(parsed.read_scope)
}

/// Parses the challenge request from any error text (including errors wrapped by a
/// WASM source, e.g. `"Cloudflare challenge on <url> requires WebView verification: ..."`).
pub fn find_webview_required(error: &str) -> Option<HostWebViewRequest> {
    parse_webview_required(error)
}

#[derive(Debug, Clone)]
struct CachedPage {
    result: WebViewResult,
    stored_at: Instant,
}

/// Two-step bridge between the UI and a running WASM source:
///
/// 1. The source calls `webview_fetch`; if the page was not solved yet, the host
///    returns [`webview_required_error`] so the UI can open a native WebView.
/// 2. After the user passes verification, the UI submits the rendered HTML and
///    harvested cookies via `store`; the source operation is retried and the
///    cached page is served.
///
/// Use one instance per installed source and profile. Reviewed account
/// sessions use the app's one-use ticket and `session_cookies`.
pub struct WebViewChallengeCache {
    pages: Mutex<HashMap<String, CachedPage>>,
    ttl: Duration,
}

impl Default for WebViewChallengeCache {
    fn default() -> Self {
        Self {
            pages: Mutex::new(HashMap::new()),
            ttl: DEFAULT_PAGE_TTL,
        }
    }
}

impl WebViewChallengeCache {
    pub fn new(ttl: Duration) -> Self {
        Self {
            pages: Mutex::new(HashMap::new()),
            ttl,
        }
    }

    pub fn store(&self, url: &str, result: WebViewResult) {
        let request = HostWebViewRequest {
            url: url.to_owned(),
            wait_selector: None,
            timeout_ms: None,
        };
        let validated = checked_result(&request, result, crate::cache::MAX_CACHED_ENTRY_BYTES);
        let Ok(mut pages) = self.pages.lock() else {
            return;
        };
        let Some(result) = validated
            .ok()
            .filter(|page| crate::cache::is_cacheable_response(&page.response))
        else {
            pages.remove(url);
            return;
        };
        let now = Instant::now();
        pages.retain(|_, page| now.duration_since(page.stored_at) < self.ttl);
        let key = url.to_owned();
        if pages.len() >= MAX_CACHED_PAGES
            && !pages.contains_key(&key)
            && let Some(oldest) = pages
                .iter()
                .min_by_key(|(_, page)| page.stored_at)
                .map(|(key, _)| key.clone())
        {
            pages.remove(&oldest);
        }
        pages.insert(
            key,
            CachedPage {
                result,
                stored_at: now,
            },
        );
    }

    pub fn lookup(&self, url: &str) -> Option<WebViewResult> {
        let Ok(pages) = self.pages.lock() else {
            return None;
        };
        let page = pages.get(url)?;
        if page.stored_at.elapsed() >= self.ttl {
            return None;
        }
        let result = page.result.clone();
        drop(pages);
        let request = HostWebViewRequest {
            url: url.to_owned(),
            wait_selector: None,
            timeout_ms: None,
        };
        checked_result(&request, result, crate::cache::MAX_CACHED_ENTRY_BYTES).ok()
    }

    pub fn clear(&self) {
        if let Ok(mut pages) = self.pages.lock() {
            pages.clear();
        }
    }

    pub fn len(&self) -> usize {
        self.pages.lock().map(|pages| pages.len()).unwrap_or(0)
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

impl WebViewFetcher for WebViewChallengeCache {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String> {
        checked_request(request)?;
        match self.lookup(&request.url) {
            Some(result) => Ok(result),
            None => Err(webview_required_error(request)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    fn response(body: &str) -> WebViewResult {
        WebViewResult {
            response: HostHttpResponse {
                status: 200,
                final_url: "https://example.org/sort".into(),
                headers: BTreeMap::new(),
                body: body.into(),
            },
            cookies: vec![StoredCookie {
                name: "cf_clearance".into(),
                value: "token".into(),
                domain: "example.org".into(),
                path: "/".into(),
                secure: true,
                expires_at_unix: None,
            }],
        }
    }

    #[test]
    fn reports_structured_challenge_then_serves_cached_page() {
        let cache = WebViewChallengeCache::default();
        let request = HostWebViewRequest {
            url: "https://example.org/sort/".into(),
            wait_selector: Some("ul.books".into()),
            timeout_ms: Some(15_000),
        };

        let error = cache.fetch(&request).expect_err("needs challenge");
        assert!(error.starts_with(WEBVIEW_REQUIRED_MARKER));
        let parsed = find_webview_required(&format!(
            "Cloudflare challenge on https://example.org/sort/ requires WebView verification: {error}"
        ))
        .expect("marker survives source wrapping");
        assert_eq!(parsed.url, "https://example.org/sort/");
        assert_eq!(parsed.wait_selector.as_deref(), Some("ul.books"));
        assert_eq!(parsed.timeout_ms, Some(15_000));

        cache.store("https://example.org/sort", response("<html>ok</html>"));
        assert!(cache.fetch(&request).is_err());
        let mut exact = response("<html>ok</html>");
        exact.response.final_url = request.url.clone();
        cache.store(&request.url, exact);
        let fetched = cache.fetch(&request).expect("exact request hit");
        assert_eq!(fetched.response.body, "<html>ok</html>");
        assert_eq!(fetched.cookies[0].name, "cf_clearance");
        assert_eq!(cache.len(), 2);
    }

    #[test]
    fn expired_entries_are_not_served() {
        let cache = WebViewChallengeCache::new(Duration::from_millis(1));
        let mut stale = response("stale");
        stale.response.final_url = "https://example.org/a".into();
        cache.store("https://example.org/a", stale);
        std::thread::sleep(Duration::from_millis(5));
        assert!(cache.lookup("https://example.org/a").is_none());
        let request = HostWebViewRequest {
            url: "https://example.org/a".into(),
            wait_selector: None,
            timeout_ms: None,
        };
        assert!(cache.fetch(&request).is_err());
    }

    #[test]
    fn cache_is_bounded() {
        let cache = WebViewChallengeCache::default();
        for i in 0..(MAX_CACHED_PAGES + 10) {
            let url = format!("https://example.org/page/{i}");
            let mut page = response("x");
            page.response.final_url = url.clone();
            cache.store(&url, page);
        }
        assert!(cache.len() <= MAX_CACHED_PAGES);
        assert!(cache.lookup("https://example.org/page/0").is_none());
    }

    #[test]
    fn handoff_rejects_credentials_and_cross_origin_or_stale_cookies() {
        let request = HostWebViewRequest {
            url: "https://example.org/sort".into(),
            wait_selector: None,
            timeout_ms: None,
        };
        let mut result = response("synthetic");
        result
            .response
            .headers
            .insert("set-cookie".into(), "private".into());
        let safe = checked_result(&request, result.clone(), 100).expect("bounded");
        assert!(!safe.response.headers.contains_key("set-cookie"));
        assert!(!format!("{safe:?}").contains("synthetic"));
        result.response.final_url = "https://example.org/account".into();
        assert!(checked_result(&request, result.clone(), 100).is_err());
        let mut cookies = result.cookies;
        assert!(session_cookies(&request.url, "https://elsewhere.test/", cookies.clone()).is_err());
        cookies[0].expires_at_unix = Some(1);
        assert!(session_cookies(&request.url, &request.url, cookies).is_err());
        let mut bad = request;
        bad.url.push_str("?access%5ftoken=synthetic");
        assert_eq!(webview_required_error(&bad), "source.permission");
    }

    #[test]
    fn errors_without_marker_are_ignored() {
        assert!(find_webview_required("HTTP 404 fetching https://example.org").is_none());
    }
}
