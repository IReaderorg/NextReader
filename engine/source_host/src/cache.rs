mod pagination;
mod rendered;
use crate::cookies::CookieJar;
use omnira_source_sdk::protocol::{HostHttpRequest, HostHttpResponse};
pub use pagination::Continuations;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// Default TTL for cached HTTP GET 200 responses (4 hours in production, 15 minutes in tests).
#[cfg(not(test))]
pub const DEFAULT_HTTP_CACHE_TTL_SECS: u64 = 4 * 60 * 60;
#[cfg(test)]
pub const DEFAULT_HTTP_CACHE_TTL_SECS: u64 = 15 * 60;
/// Maximum number of cached responses persisted per source.
#[cfg(not(test))]
pub const MAX_CACHED_RESPONSES: usize = 1024;
#[cfg(test)]
pub const MAX_CACHED_RESPONSES: usize = 128;
/// Maximum combined cached body bytes persisted per source (64 MiB in production, 12 MiB in tests).
#[cfg(not(test))]
pub const MAX_CACHE_TOTAL_BYTES: usize = 64 * 1024 * 1024;
#[cfg(test)]
pub const MAX_CACHE_TOTAL_BYTES: usize = 12 * 1024 * 1024;
/// Maximum single response body cached on disk (8 MiB in production, 2 MiB in tests).
#[cfg(not(test))]
pub const MAX_CACHED_ENTRY_BYTES: usize = 8 * 1024 * 1024;
#[cfg(test)]
pub const MAX_CACHED_ENTRY_BYTES: usize = 2 * 1024 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CachedHttpEntry {
    pub url: String,
    pub response: HostHttpResponse,
    pub stored_at_unix: u64,
    pub ttl_secs: u64,
}

impl CachedHttpEntry {
    fn is_expired(&self, now_unix: u64) -> bool {
        now_unix.saturating_sub(self.stored_at_unix) >= self.ttl_secs
    }

    fn usable(&self, now: u64) -> bool {
        !self.is_expired(now) && full_page_response(&self.response)
    }
}

/// Persistent per-source HTTP response cache (mirrors IReader's OkHttp/Ktor GET 200 cache).
///
/// Only caches successful `GET 200` responses that are not Cloudflare/WAF challenges.
/// Persisted atomically to `<sources_dir>/state/<source_id>.http_cache.json` so
/// listings, book details, TOCs, and WebView-verified pages survive restarts.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct HttpCache {
    #[serde(skip)]
    pub continuations: Continuations,
    // Live guard for a context recovered from an installation. Never accept
    // this identity from a cache file or expose it to the guest.
    #[serde(skip)]
    owner: Option<(String, String)>,
    #[serde(default)]
    installation: String,
    #[serde(default)]
    session: String,
    #[serde(default)]
    entries: BTreeMap<String, CachedHttpEntry>,
    // Only opaque request fingerprints survive the native browser round trip.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pending_pages: BTreeMap<String, rendered::PendingPage>,
    #[serde(skip)]
    active_read: Option<String>,
    // Exists for the current invocation only. Never persist redirect URLs.
    #[serde(skip)]
    pub(crate) verification_redirect: Option<rendered::VerificationRedirect>,
    // Fingerprint only the interrupted host call. Untrusted guest error text
    // must never create a browser request on its own.
    #[serde(skip)]
    pub(crate) browser_request: Option<String>,
    // A newly issued handoff must be durable before returning it to the UI.
    #[serde(skip)]
    pub(crate) issued_page: bool,
}

impl HttpCache {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn clear(&mut self) {
        self.entries.clear();
        self.pending_pages.clear();
        self.verification_redirect = None;
        self.browser_request = None;
        self.issued_page = false;
        self.continuations = Continuations::default();
    }

    pub(crate) fn owner(&self) -> Option<(&str, &str)> {
        self.owner
            .as_ref()
            .map(|(id, digest)| (id.as_str(), digest.as_str()))
    }

    pub(crate) fn bind_owner(&mut self, id: &str, digest: &str) -> Result<(), String> {
        if let Some(owner) = self.owner() {
            if owner != (id, digest) {
                return Err("source.stale".into());
            }
        } else {
            self.owner = Some((id.into(), digest.into()));
        }
        Ok(())
    }

    pub(crate) fn bind_installation(&mut self, fingerprint: String) {
        if self.installation != fingerprint {
            // Previous URL-only files have no binding. Discard only response
            // data, leaving source preferences, cookies and saved books intact.
            self.clear();
            self.installation = fingerprint;
        }
    }

    pub(crate) fn bind_cookies(&mut self, cookies: &mut CookieJar) -> Result<bool, String> {
        cookies.prune_expired();
        let fingerprint = if cookies.is_empty() {
            String::new()
        } else {
            cookies.identity()?
        };
        if self.session == fingerprint {
            return Ok(false);
        }
        self.clear();
        self.session = fingerprint;
        Ok(true)
    }

    pub(crate) fn contains_url(&self, url: &str) -> bool {
        self.entries.contains_key(&normalize_cache_url(url))
    }

    /// Retire the verified URL and aliases before accepting a replacement.
    pub(crate) fn invalidate_page(&mut self, url: &str, final_url: &str) {
        let request = normalize_cache_url(url);
        let target = normalize_cache_url(final_url);
        self.cancel_rendered(&request);
        let previous = self
            .entries
            .get(&request)
            .map(|entry| normalize_cache_url(&entry.response.final_url));
        self.entries.retain(|key, entry| {
            let end = normalize_cache_url(&entry.response.final_url);
            ![key, &end].into_iter().any(|candidate| {
                candidate == &request
                    || candidate == &target
                    || previous
                        .as_ref()
                        .is_some_and(|old| !old.is_empty() && old == candidate)
            })
        });
    }

    pub fn prune_expired(&mut self) {
        let now = now_unix_secs();
        self.entries.retain(|_, entry| !entry.is_expired(now));
    }

    /// Looks up a fresh cached response for a cacheable GET request.
    pub fn get(&mut self, req: &HostHttpRequest) -> Option<HostHttpResponse> {
        if !is_cacheable_request(req) {
            return None;
        }
        self.get_url(&req.url)
    }

    /// Looks up a fresh cached response by URL.
    pub fn get_url(&mut self, url: &str) -> Option<HostHttpResponse> {
        let key = normalize_cache_url(url);
        let now = now_unix_secs();
        if let Some(page) = self.rendered_page(&key, now) {
            return Some(page);
        }
        if let Some(entry) = self.entries.get(&key) {
            if entry.usable(now) {
                return Some(entry.response.clone());
            }
            self.entries.remove(&key);
        }
        None
    }

    /// Caches a `GET 200` non-challenge response under the request URL (and final URL if redirected).
    pub fn put_request(&mut self, req: &HostHttpRequest, resp: &HostHttpResponse) {
        if !is_cacheable_request(req) {
            return;
        }
        self.put_url(
            &req.url,
            resp,
            Duration::from_secs(DEFAULT_HTTP_CACHE_TTL_SECS),
        );
    }

    /// Stores a `200 OK` non-challenge response directly under `url` (and `resp.final_url`).
    pub fn put_url(&mut self, url: &str, resp: &HostHttpResponse, ttl: Duration) {
        if !is_cacheable_response(resp) {
            return;
        }
        let now = now_unix_secs();
        self.entries.retain(|_, entry| !entry.is_expired(now));
        let ttl_secs = ttl.as_secs().max(1);

        let key = normalize_cache_url(url);
        self.entries.insert(
            key.clone(),
            CachedHttpEntry {
                url: key,
                response: resp.clone(),
                stored_at_unix: now,
                ttl_secs,
            },
        );
        if !resp.final_url.trim().is_empty() {
            let final_key = normalize_cache_url(&resp.final_url);
            if !self.entries.contains_key(&final_key) {
                self.entries.insert(
                    final_key.clone(),
                    CachedHttpEntry {
                        url: final_key,
                        response: resp.clone(),
                        stored_at_unix: now,
                        ttl_secs,
                    },
                );
            }
        }
        self.enforce_bounds();
    }

    fn enforce_bounds(&mut self) {
        while self.entries.len() > MAX_CACHED_RESPONSES
            || self.total_bytes() > MAX_CACHE_TOTAL_BYTES
        {
            let Some(oldest_key) = self
                .entries
                .iter()
                .min_by_key(|(_, entry)| entry.stored_at_unix)
                .map(|(k, _)| k.clone())
            else {
                break;
            };
            self.entries.remove(&oldest_key);
        }
    }

    fn total_bytes(&self) -> usize {
        self.entries
            .values()
            .map(|entry| entry.response.body.len())
            .sum()
    }
}

pub fn is_cacheable_request(req: &HostHttpRequest) -> bool {
    // The URL index has one representation. Guest authorization, custom
    // headers, anonymous requests and redirect overrides must bypass it.
    req.method.eq_ignore_ascii_case("GET")
        && req.body.as_deref().is_none_or(str::is_empty)
        && req.headers.is_empty()
        && req.use_cookies
        && req.allow_redirects
}

// A mislabelled range must not become a full catalog or rendered document.
// Check old cache entries too, before a hit can suppress a fresh request.
pub(crate) fn full_page_response(resp: &HostHttpResponse) -> bool {
    resp.status == 200
        && !resp
            .headers
            .keys()
            .any(|k| k.eq_ignore_ascii_case("content-range"))
}

pub fn is_cacheable_response(resp: &HostHttpResponse) -> bool {
    if !full_page_response(resp)
        || resp.body.trim().is_empty()
        || resp.body.len() > MAX_CACHED_ENTRY_BYTES
    {
        return false;
    }
    if is_challenge_interstitial(resp) {
        return false;
    }
    !resp.headers.iter().any(|(name, value)| {
        name.eq_ignore_ascii_case("cache-control")
            && value.split(',').any(|item| {
                let (directive, arg) = item.split_once('=').unwrap_or((item, ""));
                match directive.trim().to_ascii_lowercase().as_str() {
                    "private" | "no-cache" | "no-store" => true,
                    "max-age" => arg.trim().trim_matches('"') == "0",
                    _ => false,
                }
            })
    })
}

/// Detects Cloudflare / DDoS-Guard interstitials so they are never mistakenly cached.
pub fn is_challenge_interstitial(resp: &HostHttpResponse) -> bool {
    challenge(resp.status, resp.headers.iter(), &resp.body)
}

pub(crate) fn challenge<'a>(
    status: u16,
    mut headers: impl Iterator<Item = (&'a String, &'a String)>,
    body: &str,
) -> bool {
    let has_cf_header = headers.any(|(k, v)| {
        k.eq_ignore_ascii_case("cf-mitigated") && v.to_ascii_lowercase().contains("challenge")
    });
    if has_cf_header {
        return true;
    }
    if matches!(status, 403 | 503) {
        return body.contains("challenges.cloudflare.com")
            || body.contains("Just a moment")
            || body.contains("cf-turnstile");
    }
    body.contains("challenges.cloudflare.com/turnstile")
        || body.contains("<title>Just a moment...</title>")
}

pub fn normalize_cache_url(raw: &str) -> String {
    let trimmed = raw.trim();
    if let Ok(mut parsed) = url::Url::parse(trimmed) {
        parsed.set_fragment(None);
        return parsed.to_string();
    }
    trimmed.to_string()
}

fn now_unix_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ok_response(url: &str, body: &str) -> HostHttpResponse {
        HostHttpResponse {
            status: 200,
            final_url: url.into(),
            headers: BTreeMap::new(),
            body: body.into(),
        }
    }

    #[test]
    fn caches_get_200_and_skips_post_and_challenges() {
        let mut cache = HttpCache::new();
        let req = HostHttpRequest::get("https://example.org/sort/most-popular#top");
        let resp = ok_response("https://example.org/sort/most-popular", "<html>ok</html>");
        cache.put_request(&req, &resp);

        let hit = cache.get(&HostHttpRequest::get(
            "https://example.org/sort/most-popular",
        ));
        assert_eq!(
            hit.as_ref().map(|r| r.body.as_str()),
            Some("<html>ok</html>")
        );

        let post = HostHttpRequest {
            url: "https://example.org/sort/most-popular".into(),
            method: "POST".into(),
            headers: BTreeMap::new(),
            body: Some("a=1".into()),
            allow_redirects: true,
            use_cookies: true,
        };
        assert!(cache.get(&post).is_none());

        let challenge = HostHttpResponse {
            status: 200,
            final_url: "https://example.org/cf".into(),
            headers: BTreeMap::new(),
            body: "<title>Just a moment...</title>".into(),
        };
        cache.put_url(
            "https://example.org/cf",
            &challenge,
            Duration::from_secs(600),
        );
        assert!(cache.get_url("https://example.org/cf").is_none());
    }

    #[test]
    fn guest_headers_and_cookie_opt_out_never_share_a_url_only_response() {
        let url = "https://example.test/reader";
        let public = HostHttpRequest::get(url);
        let mut pages = HttpCache::new();
        pages.put_request(&public, &ok_response(url, "public"));
        for name in ["Authorization", "X-Api-Key", "Accept-Language"] {
            let mut custom = public.clone();
            custom.headers.insert(name.into(), "synthetic".into());
            assert!(pages.get(&custom).is_none());
            pages.put_request(&custom, &ok_response(url, "private"));
            assert_eq!(pages.get(&public).expect("anonymous").body, "public");
        }
        let mut no_cookies = public.clone();
        no_cookies.use_cookies = false;
        assert!(pages.get(&no_cookies).is_none());
        pages.put_request(&no_cookies, &ok_response(url, "separate mode"));
        assert_eq!(pages.get(&public).expect("public mode").body, "public");
    }

    #[test]
    fn a_range_mislabeled_as_ok_is_never_a_complete_page_even_after_reopen() {
        let url = "https://example.test/catalog";
        let req = HostHttpRequest::get(url);
        let mut cache = HttpCache::new();
        let mut partial = ok_response(url, "first row");
        partial
            .headers
            .insert("Content-Range".into(), "bytes 0-8/36".into());
        cache.put_request(&req, &partial);
        assert!(cache.get(&req).is_none());

        // Simulate a response persisted before the range check was added.
        cache.put_request(&req, &ok_response(url, "old"));
        cache.entries.get_mut(url).expect("cached").response = partial;
        let saved = serde_json::to_vec(&cache).expect("save");
        let mut reopened: HttpCache = serde_json::from_slice(&saved).expect("reopen");
        assert!(reopened.get_url(url).is_none());
        reopened.put_request(&req, &ok_response(url, "complete catalog"));
        assert_eq!(
            reopened.get(&req).expect("fresh retry").body,
            "complete catalog"
        );
    }

    #[test]
    fn private_and_revalidation_required_responses_are_never_stored() {
        let url = "https://example.test/reader";
        let req = HostHttpRequest::get(url);
        for value in ["private", "No-Cache", "max-age=0", "public, no-store"] {
            let mut resp = ok_response(url, "unshareable");
            resp.headers.insert("Cache-Control".into(), value.into());
            let mut pages = HttpCache::new();
            pages.put_request(&req, &resp);
            assert!(pages.get(&req).is_none());
        }
    }

    #[test]
    fn serializes_and_deserializes_cleanly() {
        let mut cache = HttpCache::new();
        cache.put_url(
            "https://example.org/book/1",
            &ok_response("https://example.org/book/1", "<h1>Book 1</h1>"),
            Duration::from_secs(600),
        );
        let bytes = serde_json::to_vec(&cache).expect("serialize");
        let mut restored: HttpCache = serde_json::from_slice(&bytes).expect("deserialize");
        assert_eq!(
            restored
                .get_url("https://example.org/book/1")
                .map(|r| r.body),
            Some("<h1>Book 1</h1>".to_string())
        );
    }
}
