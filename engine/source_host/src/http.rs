use crate::cookies::CookieJar;
use crate::policy::NetworkPolicy;
use encoding_rs::Encoding;
use omnira_source_sdk::protocol::{HostHttpRequest, HostHttpResponse};
use std::collections::BTreeMap;
use std::io::Read;
use std::sync::Arc;
use std::sync::atomic::AtomicBool;
use std::time::Duration;
pub use url::Url;

// The CLI runs a single synchronous operation per call. Capture numbers only,
// on the authoring thread and within this invocation. Shipping builds omit it.
#[cfg(feature = "cli-dev")]
thread_local! {
    static STATUSES: std::cell::RefCell<Option<Vec<u16>>> = const { std::cell::RefCell::new(None) };
}

#[cfg(feature = "cli-dev")]
pub fn observe_http_statuses<T>(resolve: impl FnOnce() -> T) -> (T, Vec<u16>) {
    struct Scope(Option<Vec<u16>>);
    impl Drop for Scope {
        fn drop(&mut self) {
            STATUSES.set(self.0.take());
        }
    }
    let _scope = Scope(STATUSES.replace(Some(Vec::new())));
    let result = resolve();
    (result, STATUSES.take().unwrap_or_default())
}

#[cfg(feature = "cli-dev")]
/// Include an engine-owned transport response in this CLI thread's current trace.
pub fn record_http_status(status: u16) {
    STATUSES.with_borrow_mut(|current| {
        if let Some(rows) = current
            && rows.len() < 16
        {
            rows.push(status);
        }
    });
}

mod extended;
mod request;
mod retry;
pub(crate) use request::REQUEST_DEFAULTS;
pub(crate) use retry::{READ_RETRIES, ReadRetry};
mod schedule;
mod websocket;

pub use extended::Access;
pub(crate) use extended::{Contract, Execution, Reply};
pub(crate) use schedule::Schedule;

pub const DEFAULT_MAX_RESPONSE_BYTES: usize = 64 * 1024 * 1024;
pub const DEFAULT_MAX_COVER_BYTES: usize = 4 * 1024 * 1024;
pub const DEFAULT_MAX_REDIRECTS: usize = 10;

/// Interpret the server's HTTP clock without substituting the device clock.
pub fn http_timestamp(value: &str) -> Option<i64> {
    time::OffsetDateTime::parse(value, &time::format_description::well_known::Rfc2822)
        .ok()
        .map(|date| date.unix_timestamp())
}

/// Resolve one Location before URL normalization can discard ambiguous
/// authority syntax. Callers still enforce their own per-hop grants and DNS
/// policy. Plain HTTP is confined to the existing HTTP test transport.
pub fn redirect_target(base: &Url, reference: &str) -> Result<Url, &'static str> {
    if reference.is_empty()
        || reference.len() > 4096
        || reference.contains(['\\', '#'])
        || reference
            .chars()
            .any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(extended::PERMISSION);
    }
    let first = reference.split(['/', '?']).next().unwrap_or_default();
    let authority = if let Some((scheme, _)) = first.split_once(':') {
        let test_http = base.scheme() == "http" && scheme.eq_ignore_ascii_case("http");
        if !scheme.eq_ignore_ascii_case("https") && !test_http {
            return Err(extended::PERMISSION);
        }
        Some(
            reference[scheme.len()..]
                .strip_prefix("://")
                .ok_or(extended::PERMISSION)?,
        )
    } else {
        reference.strip_prefix("//")
    };
    if let Some(authority) = authority {
        let host = authority.split(['/', '?']).next().unwrap_or_default();
        if host.is_empty() || host.contains('@') {
            return Err(extended::PERMISSION);
        }
    }
    let target = base.join(reference).map_err(|_| extended::INVALID)?;
    if target.as_str().len() > 4096 || !target.username().is_empty() || target.password().is_some()
    {
        return Err(extended::PERMISSION);
    }
    Ok(target)
}

fn redirect_response(base: &Url, raw: &RawHttpResponse) -> Result<Url, String> {
    let location = extended::header(raw, "location")?.ok_or(extended::INVALID)?;
    Ok(redirect_target(base, location)?)
}

fn source_redirect_response(
    base: &Url,
    raw: &RawHttpResponse,
    allow_loopback: bool,
) -> Result<Url, String> {
    let location = extended::header(raw, "location")?.ok_or(extended::INVALID)?;
    let upgraded;
    let candidate = if !allow_loopback
        && base.scheme() == "https"
        && location
            .get(..7)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
    {
        upgraded = format!("https://{}", &location[7..]);
        upgraded.as_str()
    } else {
        location
    };
    Ok(redirect_target(base, candidate)?)
}

pub const DEFAULT_USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

/// Validate and normalize a user-configured User-Agent string.
/// Rejects empty values, overly long values, or any HTTP header control characters.
pub fn sanitize_user_agent(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.len() > 512 || trimmed.bytes().any(|b| b < 0x20 || b == 0x7f) {
        return None;
    }
    Some(trimmed.to_owned())
}
const DEFAULT_LANGUAGE: &str = "en-US,en;q=0.9";
pub(crate) const DEFAULT_HEADERS: &[(&str, &str)] = &[
    ("User-Agent", DEFAULT_USER_AGENT),
    (
        "Accept",
        "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
    ),
    ("Accept-Language", DEFAULT_LANGUAGE),
];

#[derive(Debug, Clone)]
pub struct RawHttpResponse {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

/// Low-level single-hop HTTP transport (redirects are handled by `HttpBroker` so every
/// hop is validated against `NetworkPolicy` and `CookieJar`).
pub trait HttpTransport: Send + Sync {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String>;

    /// One approved hop. Existing offline transports keep their single-hop
    /// implementation. The production client also checks cancellation per read.
    fn send_controlled(&self, req: &ControlledRequest<'_>) -> Result<RawHttpResponse, String> {
        self.send_once(
            req.url,
            req.method,
            req.headers,
            req.body,
            req.timeout,
            req.max_bytes,
        )
    }

    // Only the in-memory CLI implementation opts into synthetic socket
    // windows. BrowserTransport and all ordinary transports default to false.
    fn offline_replay(&self) -> bool {
        false
    }

    /// Only interactive, network-backed transports can upgrade a connection.
    /// In particular, never turn a replay transport into a network client.
    fn websocket_window(
        &self,
        _request: &ControlledRequest<'_>,
        _max_messages: u8,
        _authorized: &dyn Fn() -> bool,
    ) -> Result<Vec<String>, String> {
        Err("source.unsupported".into())
    }

    /// One anonymous foreground event window. Return only HTTP metadata,
    /// delivering body chunks until the reader has enough complete events.
    /// Finite offline transports can replay their existing exact responses.
    fn event_window(
        &self,
        req: &ControlledRequest<'_>,
        consume: &mut EventConsumer<'_>,
    ) -> Result<RawHttpResponse, String> {
        let mut reply = self.send_controlled(req)?;
        if reply.body.len() > req.max_bytes {
            return Err("source.limit".into());
        }
        if reply.status == 200 {
            consume(&reply.body)?;
        }
        reply.body.clear();
        Ok(reply)
    }
}

pub type EventConsumer<'a> = dyn FnMut(&[u8]) -> Result<bool, String> + 'a;

const EVENT_HEADERS: [(&str, &str); 4] = [
    ("accept", "text/event-stream"),
    ("accept-encoding", "identity"),
    ("cache-control", "no-cache"),
    ("user-agent", "Omnira"),
];

pub struct ControlledRequest<'a> {
    pub url: &'a Url,
    pub method: &'a str,
    pub headers: &'a [(String, String)],
    pub body: Option<&'a [u8]>,
    pub timeout: Duration,
    pub max_bytes: usize,
    pub cancelled: &'a AtomicBool,
}

/// Shared choice for the native HTTP adapters and the headless HTTPS listener.
/// Keep one TLS backend in the Windows and Android builds. Revisit when all
/// supported targets can use the same replacement without a second TLS stack.
#[expect(
    deprecated,
    reason = "The pinned ring backend lacks post-quantum suites"
)]
pub fn tls_provider() -> rustls::crypto::CryptoProvider {
    rustls::crypto::ring::default_provider()
}

/// Pure-Rust HTTP/2 + `rustls` (ring) transport using `reqwest::blocking::Client`
/// with gzip/brotli/deflate, pooled keep-alive, and bounded streaming read.
/// Redirects are disabled so `HttpBroker` validates every hop against `NetworkPolicy`
/// and updates the per-source `CookieJar`.
pub struct BrowserTransport {
    client: Option<reqwest::blocking::Client>,
    interactive: bool,
}

impl Default for BrowserTransport {
    fn default() -> Self {
        Self::new()
    }
}

impl BrowserTransport {
    pub fn new() -> Self {
        // A fallback to a default client would enable redirects and proxies.
        Self {
            client: Self::builder().build().ok(),
            interactive: true,
        }
    }

    /// Keep a separate pool for the worker. A restricted client must never
    /// replace a failed interface binding with an unrestricted connection.
    #[cfg(target_os = "android")]
    pub fn for_scheduled_downloads(wifi: Option<&str>) -> Result<Self, String> {
        let mut builder = Self::builder();
        if let Some(name) = wifi {
            if name.is_empty()
                || name.len() > 15
                || !name
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
            {
                return Err("downloads.network".into());
            }
            builder = builder.interface(name);
        }
        builder
            .build()
            .map(|client| Self {
                client: Some(client),
                interactive: false,
            })
            .map_err(|_| "downloads.network".into())
    }

    // Never forward transport diagnostics. Even a failed request may carry a
    // private URL. Cancellation takes precedence if it arrived during I/O.
    fn transfer_error(cancelled: &AtomicBool, timed_out: bool) -> &'static str {
        if cancelled.load(std::sync::atomic::Ordering::Acquire) {
            extended::CANCELLED
        } else if timed_out {
            extended::TIMEOUT
        } else {
            "source.network"
        }
    }

    fn read_error(
        cancelled: &AtomicBool,
        error: &std::io::Error,
        deadline_reached: bool,
    ) -> &'static str {
        // A blocking body read can wrap the reqwest timeout in an I/O error.
        let timed_out = deadline_reached
            || error.kind() == std::io::ErrorKind::TimedOut
            || error
                .get_ref()
                .and_then(|cause| cause.downcast_ref::<reqwest::Error>())
                .is_some_and(reqwest::Error::is_timeout);
        Self::transfer_error(cancelled, timed_out)
    }

    fn builder() -> reqwest::blocking::ClientBuilder {
        // Ensure rustls has the ring crypto provider installed (idempotent).
        #[allow(deprecated)]
        let _ = tls_provider().install_default();
        reqwest::blocking::Client::builder()
            .use_rustls_tls()
            .retry(reqwest::retry::never())
            .dns_resolver(Arc::new(crate::policy::PublicResolver))
            .redirect(reqwest::redirect::Policy::none())
            .pool_max_idle_per_host(8)
            .pool_idle_timeout(Duration::from_secs(90))
            .tcp_keepalive(Duration::from_secs(60))
            .user_agent(DEFAULT_USER_AGENT)
    }
}

impl HttpTransport for BrowserTransport {
    fn websocket_window(
        &self,
        request: &ControlledRequest<'_>,
        max_messages: u8,
        authorized: &dyn Fn() -> bool,
    ) -> Result<Vec<String>, String> {
        // A direct socket cannot inherit a scheduled worker's interface binding.
        if !self.interactive || self.client.is_none() {
            return Err(extended::PERMISSION.into());
        }
        websocket::read(request, max_messages, authorized)
    }

    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        let cancelled = AtomicBool::new(false);
        self.send_controlled(&ControlledRequest {
            url,
            method,
            headers,
            body,
            timeout,
            max_bytes,
            cancelled: &cancelled,
        })
    }

    fn send_controlled(&self, hop: &ControlledRequest<'_>) -> Result<RawHttpResponse, String> {
        use std::sync::atomic::Ordering;
        if hop.cancelled.load(Ordering::Relaxed) {
            return Err("source.cancelled".into());
        }
        let method = hop.method;
        let http_method = reqwest::Method::from_bytes(method.to_ascii_uppercase().as_bytes())
            .map_err(|_| format!("unsupported HTTP method '{method}'"))?;
        if !matches!(
            http_method,
            reqwest::Method::GET
                | reqwest::Method::POST
                | reqwest::Method::PUT
                | reqwest::Method::PATCH
                | reqwest::Method::DELETE
                | reqwest::Method::HEAD
        ) {
            return Err(format!("unsupported HTTP method '{method}'"));
        }
        let mut req = self
            .client
            .as_ref()
            .ok_or("source.unavailable")?
            .request(http_method.clone(), hop.url.as_str())
            .timeout(hop.timeout);
        for (k, v) in hop.headers {
            req = req.header(k.as_str(), v.as_str());
        }
        if let Some(body) = hop.body
            && !matches!(http_method, reqwest::Method::HEAD | reqwest::Method::GET)
        {
            req = req.body(body.to_vec());
        }

        let started = std::time::Instant::now();
        let mut resp = req
            .send()
            .map_err(|error| Self::transfer_error(hop.cancelled, error.is_timeout()))?;
        let status = resp.status().as_u16();
        #[cfg(feature = "cli-dev")]
        record_http_status(status);
        if status == 101
            || resp
                .headers()
                .get_all(reqwest::header::CONTENT_TYPE)
                .iter()
                .filter_map(|v| v.to_str().ok())
                .any(is_event_stream)
        {
            return Err("source.unsupported".into());
        }
        let mut resp_headers = Vec::new();
        for (name, value) in resp.headers() {
            if let Ok(val) = value.to_str() {
                resp_headers.push((name.as_str().to_ascii_lowercase(), val.to_string()));
            }
        }

        let mut body_bytes = Vec::new();
        let mut chunk = [0; 16 * 1024];
        loop {
            if hop.cancelled.load(Ordering::Relaxed) {
                return Err("source.cancelled".into());
            }
            let n = resp.read(&mut chunk).map_err(|error| {
                Self::read_error(hop.cancelled, &error, started.elapsed() >= hop.timeout)
            })?;
            if n == 0 {
                break;
            }
            if n > hop.max_bytes.saturating_sub(body_bytes.len()) {
                return Err("source.limit".into());
            }
            body_bytes.extend_from_slice(&chunk[..n]);
        }

        Ok(RawHttpResponse {
            status,
            headers: resp_headers,
            body: body_bytes,
        })
    }

    fn event_window(
        &self,
        req: &ControlledRequest<'_>,
        consume: &mut EventConsumer<'_>,
    ) -> Result<RawHttpResponse, String> {
        use extended::{CANCELLED, INVALID, LIMIT, PERMISSION, TIMEOUT, UNAVAILABLE, UNSUPPORTED};
        use std::{sync::atomic::Ordering, time::Instant};

        if req.cancelled.load(Ordering::Acquire) {
            return Err(CANCELLED.into());
        }
        if req.method != "GET" || req.body.is_some() || req.url.scheme() != "https" {
            return Err(PERMISSION.into());
        }
        // Use the same no-proxy, no-redirect TLS pool and connector resolver
        // as ordinary v2 reads, without an ambient cookie or login header.
        let deadline = Instant::now() + req.timeout;
        let mut request = self
            .client
            .as_ref()
            .ok_or(UNAVAILABLE)?
            .get(req.url.clone())
            .timeout(req.timeout);
        for (name, value) in EVENT_HEADERS {
            request = request.header(name, value);
        }
        let mut response = request
            .send()
            .map_err(|error| Self::transfer_error(req.cancelled, error.is_timeout()))?;
        if response.headers().len() > 96 {
            return Err(LIMIT.into());
        }
        let mut reply = RawHttpResponse {
            status: response.status().as_u16(),
            headers: Vec::new(),
            body: Vec::new(),
        };
        for (name, value) in response.headers() {
            let value = value.to_str().map_err(|_| INVALID)?;
            if value.len() > 4096 {
                return Err(LIMIT.into());
            }
            reply.headers.push((name.as_str().into(), value.into()));
        }
        if reply.status != 200 {
            return Ok(reply);
        }
        if !response
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .is_some_and(is_event_stream)
        {
            return Err(UNSUPPORTED.into());
        }
        let mut left = req.max_bytes;
        let mut chunk = [0; 4096];
        loop {
            if req.cancelled.load(Ordering::Acquire) {
                return Err(CANCELLED.into());
            }
            if Instant::now() >= deadline {
                return Err(TIMEOUT.into());
            }
            let cap = chunk.len().min(left.saturating_add(1));
            let n = response.read(&mut chunk[..cap]).map_err(|error| {
                Self::read_error(req.cancelled, &error, Instant::now() >= deadline)
            })?;
            if n > left {
                return Err(LIMIT.into());
            }
            if n == 0 || consume(&chunk[..n])? {
                return Ok(reply);
            }
            left -= n;
        }
    }
}

/// Pure-Rust `ureq` transport using `rustls` (ring) + gzip/brotli + bounded streaming read.
pub struct UreqTransport {
    agent: ureq::Agent,
    controlled: std::sync::OnceLock<BrowserTransport>,
}

impl Default for UreqTransport {
    fn default() -> Self {
        Self::new()
    }
}

impl UreqTransport {
    pub fn new() -> Self {
        let provider = Arc::new(tls_provider());
        let tls = ureq::tls::TlsConfig::builder()
            .provider(ureq::tls::TlsProvider::Rustls)
            .unversioned_rustls_crypto_provider(provider)
            .build();
        let config = ureq::Agent::config_builder()
            .tls_config(tls)
            .max_redirects(0)
            .http_status_as_error(false)
            .user_agent(DEFAULT_USER_AGENT)
            .build();
        Self {
            agent: config.into(),
            controlled: std::sync::OnceLock::new(),
        }
    }
}

impl HttpTransport for UreqTransport {
    fn websocket_window(
        &self,
        request: &ControlledRequest<'_>,
        max_messages: u8,
        authorized: &dyn Fn() -> bool,
    ) -> Result<Vec<String>, String> {
        self.controlled
            .get_or_init(BrowserTransport::new)
            .websocket_window(request, max_messages, authorized)
    }

    fn event_window(
        &self,
        req: &ControlledRequest<'_>,
        consume: &mut EventConsumer<'_>,
    ) -> Result<RawHttpResponse, String> {
        self.controlled
            .get_or_init(BrowserTransport::new)
            .event_window(req, consume)
    }

    fn send_controlled(&self, req: &ControlledRequest<'_>) -> Result<RawHttpResponse, String> {
        // The v2 lane uses the same connector resolver and cancellation path
        // regardless of the transport chosen for legacy requests.
        self.controlled
            .get_or_init(BrowserTransport::new)
            .send_controlled(req)
    }

    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        let mut resp = match method.to_ascii_uppercase().as_str() {
            "GET" => {
                let mut req = self
                    .agent
                    .get(url.as_str())
                    .config()
                    .timeout_global(Some(timeout))
                    .build();
                for (k, v) in headers {
                    req = req.header(k, v);
                }
                req.call().map_err(|e| format!("HTTP GET failed: {e}"))?
            }
            "POST" => {
                let mut req = self
                    .agent
                    .post(url.as_str())
                    .config()
                    .timeout_global(Some(timeout))
                    .build();
                for (k, v) in headers {
                    req = req.header(k, v);
                }
                req.send(body.unwrap_or(&[]))
                    .map_err(|e| format!("HTTP POST failed: {e}"))?
            }
            "PUT" => {
                let mut req = self
                    .agent
                    .put(url.as_str())
                    .config()
                    .timeout_global(Some(timeout))
                    .build();
                for (k, v) in headers {
                    req = req.header(k, v);
                }
                req.send(body.unwrap_or(&[]))
                    .map_err(|e| format!("HTTP PUT failed: {e}"))?
            }
            "HEAD" => {
                let mut req = self
                    .agent
                    .head(url.as_str())
                    .config()
                    .timeout_global(Some(timeout))
                    .build();
                for (k, v) in headers {
                    req = req.header(k, v);
                }
                req.call().map_err(|e| format!("HTTP HEAD failed: {e}"))?
            }
            other => return Err(format!("unsupported HTTP method '{other}'")),
        };

        let status = resp.status().as_u16();
        #[cfg(feature = "cli-dev")]
        record_http_status(status);
        let mut resp_headers = Vec::new();
        for (name, value) in resp.headers() {
            if let Ok(val) = value.to_str() {
                resp_headers.push((name.as_str().to_ascii_lowercase(), val.to_string()));
            }
        }

        let mut body_bytes = Vec::new();
        let reader = resp.body_mut().as_reader();
        let limit = max_bytes.saturating_add(1) as u64;
        reader
            .take(limit)
            .read_to_end(&mut body_bytes)
            .map_err(|e| format!("failed reading HTTP body: {e}"))?;
        if body_bytes.len() > max_bytes {
            return Err(format!("response exceeded {max_bytes}-byte limit"));
        }

        Ok(RawHttpResponse {
            status,
            headers: resp_headers,
            body: body_bytes,
        })
    }
}

/// High-level HTTP broker enforcing `NetworkPolicy`, hop-by-hop redirects,
/// per-source isolated cookies, charset decoding, and external CDN cover validation.
pub struct HttpBroker<'a> {
    transport: &'a dyn HttpTransport,
    policy: &'a NetworkPolicy,
    cookies: &'a mut CookieJar,
    timeout: Duration,
    max_bytes: usize,
    max_redirects: usize,
    user_agent: Option<&'a str>,
    allow_public_cover_redirects: bool,
    cover_max_bytes: Option<usize>,
}

impl<'a> HttpBroker<'a> {
    pub fn new(
        transport: &'a dyn HttpTransport,
        policy: &'a NetworkPolicy,
        cookies: &'a mut CookieJar,
    ) -> Self {
        Self {
            transport,
            policy,
            cookies,
            timeout: Duration::from_secs(20),
            max_bytes: DEFAULT_MAX_RESPONSE_BYTES,
            max_redirects: DEFAULT_MAX_REDIRECTS,
            user_agent: None,
            allow_public_cover_redirects: false,
            cover_max_bytes: None,
        }
    }

    pub fn with_limits(
        mut self,
        timeout: Duration,
        max_bytes: usize,
        max_redirects: usize,
    ) -> Self {
        self.timeout = timeout;
        self.max_bytes = max_bytes;
        self.max_redirects = max_redirects;
        self
    }

    pub fn with_user_agent(mut self, user_agent: Option<&'a str>) -> Self {
        self.user_agent = user_agent.filter(|ua| !ua.trim().is_empty());
        self
    }

    pub fn with_public_cover_redirects(mut self, allow: bool) -> Self {
        self.allow_public_cover_redirects = allow;
        self
    }

    pub fn with_cover_max_bytes(mut self, max_bytes: usize) -> Self {
        self.cover_max_bytes = Some(max_bytes);
        self
    }

    pub fn execute(&mut self, req: &HostHttpRequest) -> Result<HostHttpResponse, String> {
        self.execute_read(req, None)
    }

    pub(crate) fn execute_read(
        &mut self,
        req: &HostHttpRequest,
        mut reader: Option<ReadRetry<'_>>,
    ) -> Result<HostHttpResponse, String> {
        let mut current_method = req.method.to_ascii_uppercase();
        // A redirect from a write must never turn a write into a retried read.
        if !matches!(current_method.as_str(), "GET" | "HEAD")
            || req.body.is_some()
            || req
                .headers
                .keys()
                .any(|name| name.eq_ignore_ascii_case("authorization"))
        {
            reader = None;
        }
        if !matches!(
            current_method.as_str(),
            "GET" | "POST" | "PUT" | "PATCH" | "DELETE" | "HEAD" | "OPTIONS"
        ) || req.headers.iter().any(|(name, value)| {
                name.eq_ignore_ascii_case("upgrade")
                    || name.to_ascii_lowercase().starts_with("sec-websocket-")
                    || (name.eq_ignore_ascii_case("accept")
                        && value.split(',').any(is_event_stream))
            })
        {
            return Err("source.permission".into());
        }
        // Keep private origins out of guest errors, including denied redirects.
        // In-memory fixtures must never resolve DNS. Retain the exact same
        // URL, scheme, host and origin policy as the selected operation.
        // Upgrade plain HTTP URLs to HTTPS automatically outside local tests.
        let allow_loopback = self.policy.allow_loopback;
        let review = |raw: &str| {
            let upgraded;
            let candidate = if !allow_loopback
                && raw
                    .get(..7)
                    .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
            {
                upgraded = format!("https://{}", &raw[7..]);
                upgraded.as_str()
            } else {
                raw
            };
            if self.transport.offline_replay() {
                self.policy.validate_cached_url(candidate, false)
            } else {
                self.policy.validate_request_url(candidate, false)
            }
            .map_err(|err| {
                if err == "source.network" {
                    "source.network"
                } else {
                    extended::PERMISSION
                }
            })
        };
        let mut current_url = review(&req.url)?;
        let mut current_body = req.body.as_deref().map(|s| s.as_bytes().to_vec());
        // Crossing an origin once ends the caller's header and cookie scope,
        // even when a later redirect points back to the original host.
        let mut original_scope = true;
        let mut previous = Vec::new();

        for hop in 0..=self.max_redirects {
            let mut out_headers: Vec<(String, String)> = Vec::new();
            let mut seen_lower: Vec<String> = Vec::new();
            if original_scope {
                for (k, v) in &req.headers {
                    let lower = k.to_ascii_lowercase();
                    if matches!(lower.as_str(), "host" | "content-length" | "cookie") {
                        continue;
                    }
                    if lower == "user-agent" && self.user_agent.is_some() {
                        continue;
                    }
                    seen_lower.push(lower);
                    out_headers.push((k.clone(), v.clone()));
                }
            }

            if let Some(custom_ua) = self.user_agent {
                seen_lower.push("user-agent".into());
                out_headers.push(("User-Agent".into(), custom_ua.into()));
            }
            for &(name, value) in DEFAULT_HEADERS {
                let lower = name.to_ascii_lowercase();
                if !seen_lower.iter().any(|existing| existing == &lower) {
                    out_headers.push((name.into(), value.into()));
                }
            }
            if original_scope
                && req.use_cookies
                && let Some(cookie_hdr) = self.cookies.cookie_header(&current_url)
            {
                out_headers.push(("Cookie".into(), cookie_hdr));
            }

            let raw = if let Some(reader) = reader.as_mut() {
                reader.send(self, &current_url, &current_method, &out_headers)?
            } else {
                self.transport.send_once(
                    &current_url,
                    &current_method,
                    &out_headers,
                    current_body.as_deref(),
                    self.timeout,
                    self.max_bytes,
                )?
            };

            if original_scope && req.use_cookies {
                for (name, val) in &raw.headers {
                    if name.eq_ignore_ascii_case("set-cookie") {
                        self.cookies.store_set_cookie(val, &current_url);
                    }
                }
            }

            if req.allow_redirects && matches!(raw.status, 301 | 302 | 303 | 307 | 308) {
                if hop == self.max_redirects {
                    return Err(format!("exceeded redirect limit ({})", self.max_redirects));
                }
                let next = source_redirect_response(&current_url, &raw, allow_loopback)?;
                previous.push((current_url.clone(), current_method.clone()));
                if matches!(raw.status, 301..=303) && current_method == "POST" {
                    current_method = "GET".into();
                    current_body = None;
                }
                if next.origin() != current_url.origin() {
                    if current_body.is_some() || !matches!(current_method.as_str(), "GET" | "HEAD")
                    {
                        return Err(extended::PERMISSION.into());
                    }
                    original_scope = false;
                }
                if previous
                    .iter()
                    .any(|(url, method)| *url == next && method == &current_method)
                {
                    return Err(extended::LIMIT.into());
                }
                current_url = review(next.as_str())?;
                continue;
            }

            let content_type = raw
                .headers
                .iter()
                .find(|(k, _)| k == "content-type")
                .map(|(_, v)| v.as_str());
            let decoded = decode_text(&raw.body, content_type);

            let mut map = BTreeMap::new();
            for (k, v) in raw.headers {
                if !k.eq_ignore_ascii_case("set-cookie") {
                    map.insert(k, v);
                }
            }

            return Ok(HostHttpResponse {
                status: raw.status,
                final_url: current_url.to_string(),
                headers: map,
                body: decoded,
            });
        }

        Err("redirect loop terminated unexpectedly".into())
    }

    /// Fetches a cover image from an approved origin or approved CDN cover origin
    /// and validates image magic bytes before returning.
    pub fn fetch_cover(&mut self, url: &str) -> Result<Vec<u8>, String> {
        let validate_hop = |raw: &str| -> Result<Url, String> {
            let upgraded;
            let candidate = if self.allow_public_cover_redirects
                && !self.policy.allow_loopback
                && raw
                    .get(..7)
                    .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
            {
                upgraded = format!("https://{}", &raw[7..]);
                upgraded.as_str()
            } else {
                raw
            };
            if self.allow_public_cover_redirects {
                self.policy.validate_public_cover_url(candidate)
            } else {
                self.policy.validate_request_url(candidate, true)
            }
        };
        let mut current = validate_hop(url)?;
        let referer = self
            .policy
            .approved_origins
            .first()
            .map(|origin| format!("{origin}/"));
        let mut original_scope = true;
        let mut previous = Vec::new();
        for hop in 0..=self.max_redirects {
            let mut headers = vec![
                (
                    "User-Agent".into(),
                    self.user_agent.unwrap_or(DEFAULT_USER_AGENT).into(),
                ),
                (
                    "Accept".into(),
                    "image/webp,image/png,image/jpeg,image/gif,image/apng,image/bmp,image/tiff,image/x-icon,*/*;q=0.1".into(),
                ),
                ("Accept-Language".into(), DEFAULT_LANGUAGE.into()),
            ];
            if let Some(ref referer_value) = referer {
                headers.push(("Referer".into(), referer_value.clone()));
            }
            if original_scope && let Some(cookie_hdr) = self.cookies.cookie_header(&current) {
                headers.push(("Cookie".into(), cookie_hdr));
            }
            let raw = self.transport.send_once(
                &current,
                "GET",
                &headers,
                None,
                self.timeout,
                self.cover_max_bytes.unwrap_or(DEFAULT_MAX_COVER_BYTES),
            )?;
            if matches!(raw.status, 301 | 302 | 303 | 307 | 308) {
                if hop == self.max_redirects {
                    return Err("cover redirect limit exceeded".into());
                }
                let next = if self.allow_public_cover_redirects {
                    source_redirect_response(&current, &raw, self.policy.allow_loopback)?
                } else {
                    redirect_response(&current, &raw)?
                };
                original_scope &= next.origin() == current.origin();
                previous.push(current);
                if previous.contains(&next) {
                    return Err(extended::LIMIT.into());
                }
                current = validate_hop(next.as_str()).map_err(|_| extended::PERMISSION)?;
                continue;
            }
            if raw.status < 200 || raw.status >= 300 {
                return Err(format!("cover request failed with HTTP {}", raw.status));
            }
            if !is_cover_image(&raw.body) {
                return Err("cover payload is not a supported raster image".into());
            }
            return Ok(raw.body);
        }
        Err("cover redirect loop terminated unexpectedly".into())
    }
}

fn is_event_stream(content_type: &str) -> bool {
    content_type
        .split(';')
        .next()
        .is_some_and(|s| s.trim().eq_ignore_ascii_case("text/event-stream"))
}

fn decode_text(bytes: &[u8], content_type: Option<&str>) -> String {
    if let Some(ct) = content_type {
        for part in ct.split(';').skip(1) {
            let trimmed = part.trim();
            if let Some((k, v)) = trimmed.split_once('=')
                && k.trim().eq_ignore_ascii_case("charset")
            {
                let label = v.trim().trim_matches('"');
                if let Some(enc) = Encoding::for_label(label.as_bytes()) {
                    let (cow, _, _) = enc.decode(bytes);
                    return cow.into_owned();
                }
            }
        }
    }
    String::from_utf8_lossy(bytes).into_owned()
}

/// Sniff bytes, not filename extensions or server-provided MIME types.
/// The reader still has to decode the image under its allocation limits.
pub fn is_cover_image(bytes: &[u8]) -> bool {
    use image::ImageFormat::*;
    matches!(
        image::guess_format(bytes),
        Ok(Jpeg | Png | Gif | WebP | Bmp | Ico | Tiff | Pnm | Qoi | Farbfeld)
    )
}

#[cfg(test)]
mod browser_transport_tests {
    use super::*;
    use std::io::{Error, ErrorKind};

    #[test]
    fn transfer_failures_keep_timeout_and_cancellation_without_diagnostics() {
        let cancelled = AtomicBool::new(false);
        let reset = Error::new(ErrorKind::ConnectionReset, "private request detail");
        let timeout = Error::from(ErrorKind::TimedOut);
        let send = |expired| BrowserTransport::transfer_error(&cancelled, expired);
        let read =
            |error: &Error, expired| BrowserTransport::read_error(&cancelled, error, expired);

        assert_eq!(send(false), "source.network");
        assert_eq!(send(true), "source.timeout");
        assert_eq!(read(&reset, false), "source.network");
        assert_eq!(read(&timeout, false), "source.timeout");
        assert_eq!(read(&reset, true), "source.timeout");

        cancelled.store(true, std::sync::atomic::Ordering::Release);
        assert_eq!(send(false), "source.cancelled");
        assert_eq!(read(&timeout, true), "source.cancelled");
    }
}
