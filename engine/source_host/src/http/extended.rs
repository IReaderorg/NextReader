//! Negotiated ABI 1 HTTP operations. No response uses the legacy URL cache.
//! Authorities and credentials live on a profile-scoped app handle only.
use super::request::{CHUNK, Request};
use super::schedule::{Schedule, pause, remaining};
use super::{ControlledRequest, HttpTransport, RawHttpResponse};
use crate::capabilities::Negotiation;
use crate::cookies::CookieJar;
use crate::policy::NetworkPolicy;
use crate::runtime::ExecutionLimits;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use url::Url;

mod events;
mod messages;
mod reply;
mod session;
pub(crate) use reply::Response;

#[derive(serde::Serialize)]
#[serde(untagged)]
pub(crate) enum Reply {
    Http(Response),
    Events(Vec<events::Event>),
    Messages(Vec<String>),
}

pub(super) const INVALID: &str = "source.invalid_response";
pub(super) const LIMIT: &str = "source.limit";
pub(super) const UNSUPPORTED: &str = "source.unsupported";
pub(super) const PERMISSION: &str = "source.permission";
pub(super) const UNAVAILABLE: &str = "source.unavailable";
pub(super) const CANCELLED: &str = "source.cancelled";
pub(super) const TIMEOUT: &str = "source.timeout";
pub(super) const RATE_LIMITED: &str = "source.rate_limited";
const AUTH: &str = "source.authentication";

/// Supplied by the app for one profile. Recheck the live installation,
/// exact reviewed origin and explicit grant in each callback. Never put
/// these values into guest-readable settings, cache files or diagnostics.
pub trait Access: Send + Sync {
    /// Only the app can ask the reader to reauthenticate an expired session.
    /// A replay, background task or plain HTTP transport never opens a browser.
    fn session_prompt(&self, _id: &str, _digest: &str, _origin: &str) -> bool {
        false
    }

    /// Separate permission for one anonymous, foreground WebSocket window.
    fn allow_websocket(&self, _source_id: &str, _sha256: &str, _origin: &str) -> bool {
        false
    }

    /// Dedicated reader consent for a short anonymous foreground SSE window.
    fn allow_sse(&self, _source_id: &str, _sha256: &str, _origin: &str) -> bool {
        false
    }

    fn allow_write(&self, _source_id: &str, _sha256: &str, _origin: &str, _method: &str) -> bool {
        false
    }

    /// Dedicated to this profile, installed digest and origin. Do not share
    /// the ABI 1 legacy jar or reuse a jar across parallel account sessions.
    fn cookies(
        &self,
        _source_id: &str,
        _sha256: &str,
        _origin: &str,
    ) -> Option<Arc<Mutex<CookieJar>>> {
        None
    }

    /// Return a raw token from the host vault. Refresh is requested at most
    /// once, on a challenged GET/HEAD. Refresh credentials stay with the app.
    fn bearer(
        &self,
        _source_id: &str,
        _sha256: &str,
        _origin: &str,
        _refresh: bool,
    ) -> Option<String> {
        None
    }

    fn foreground(&self) -> bool {
        false
    }
}

#[derive(Clone)]
pub(crate) struct Contract {
    pub enabled: bool,
    pub extractor_only: bool,
    pub isolated_browser: bool,
    pagination: bool,
    pub json_projection: Option<u32>,
    pub optional_covers: bool,
    writes: bool,
    cookies: bool,
    csrf: bool,
    bearer: bool,
    sse: bool,
    websocket: bool,
    source: String,
    digest: Option<String>,
}

impl Contract {
    pub(crate) fn continuation_owner(&self) -> Option<(&str, &str)> {
        if !self.pagination {
            return None;
        }
        Some((&self.source, self.digest.as_deref()?))
    }

    pub(crate) fn new(source: String, digest: Option<&str>, features: &Negotiation) -> Self {
        let supports = |id: &str, version| {
            features
                .enabled
                .iter()
                .any(|e| e.id == id && e.version == version)
        };
        Self {
            enabled: supports("host.http", 2),
            pagination: supports("host.pagination", 1),
            json_projection: [1, 2]
                .into_iter()
                .find(|v| supports("host.json_projection", *v)),
            optional_covers: features.optional_covers(),
            extractor_only: features.extractor_only(),
            isolated_browser: features
                .enabled
                .iter()
                .chain(&features.skipped)
                .any(|entry| entry.id == "host.http.csrf"),
            writes: supports("host.http.write", 1),
            cookies: supports("host.http.cookies", 1),
            csrf: supports("host.http.csrf", 1),
            bearer: supports("host.http.bearer", 1),
            sse: supports("host.http.sse", 1),
            websocket: supports("host.http.websocket", 1),
            source,
            digest: digest.map(str::to_owned),
        }
    }
}

pub(crate) struct Execution<'a> {
    pub contract: &'a Contract,
    pub access: Option<&'a dyn Access>,
    pub transport: &'a dyn HttpTransport,
    pub schedule: &'a Schedule,
    pub policy: &'a NetworkPolicy,
    pub limits: &'a ExecutionLimits,
    pub started: Instant,
    pub cancelled: &'a AtomicBool,
    pub requests: &'a mut u32,
}

struct Approved {
    headers: Vec<(String, String)>,
    jar: Option<Arc<Mutex<CookieJar>>>,
}

impl Execution<'_> {
    pub(crate) fn dispatch(&mut self, bytes: &[u8]) -> Result<Reply, String> {
        #[derive(serde::Deserialize)]
        struct Route {
            op: String,
        }
        let route: Route = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        match route.op.as_str() {
            "request" => self.execute(bytes).map(Reply::Http),
            "session_get" => self.session_get(bytes).map(Reply::Http),
            "events" => self.events(bytes).map(Reply::Events),
            "websocket" => self.messages(bytes).map(Reply::Messages),
            _ => Err(UNSUPPORTED.into()),
        }
    }

    fn approve(
        &self,
        req: &Request,
        url: &Url,
        origin: &str,
        refresh: bool,
        session: Option<&session::Session>,
    ) -> Result<Approved, String> {
        let mut headers = req.headers.clone();
        if !req.write() && !req.cookies && !req.bearer {
            return Ok(Approved { headers, jar: None });
        }
        let access = self.access.ok_or(PERMISSION)?;
        let digest = self.contract.digest.as_deref().ok_or(PERMISSION)?;
        let source = &self.contract.source;
        if req.write()
            && !(self.contract.writes && access.allow_write(source, digest, origin, &req.method))
        {
            return Err(PERMISSION.into());
        }
        if req.bearer {
            let token = access.bearer(source, digest, origin, refresh).ok_or(AUTH)?;
            if token.is_empty()
                || token.len() > 4096
                || !token.bytes().all(|b| b.is_ascii_graphic())
            {
                return Err(AUTH.into());
            }
            headers.push(("authorization".into(), format!("Bearer {token}")));
        }
        let jar = if req.cookies {
            let jar = access.cookies(source, digest, origin).ok_or(PERMISSION)?;
            let jar = match session {
                Some(step) if access.foreground() => step.jar(&jar)?,
                Some(_) => return Err(PERMISSION.into()),
                None => jar,
            };
            let cookie = jar.lock().map_err(|_| AUTH)?.cookie_header(url);
            if let Some(step) = session {
                step.before_send(cookie.as_deref())?;
            }
            if let Some(value) = cookie {
                if value.len() > 8192 || !value.bytes().all(|b| (32..=126).contains(&b)) {
                    return Err(AUTH.into());
                }
                headers.push(("cookie".into(), value));
            }
            Some(jar)
        } else {
            None
        };
        Ok(Approved { headers, jar })
    }

    fn destination(&self, raw: &str) -> Result<Url, String> {
        if raw.contains(['\\', '#'])
            || raw.contains(char::is_control)
            || raw.contains(char::is_whitespace)
        {
            return Err(PERMISSION.into());
        }
        self.policy
            .validate_cached_url(raw, false)
            .map_err(|_| PERMISSION.into())
    }

    pub(crate) fn execute(&mut self, bytes: &[u8]) -> Result<Response, String> {
        if !self.contract.enabled {
            return Err(UNSUPPORTED.into());
        }
        self.perform(Request::parse(bytes)?, None)
    }

    fn perform(
        &mut self,
        req: Request,
        mut session: Option<&mut session::Session>,
    ) -> Result<Response, String> {
        if (req.bearer && !self.contract.bearer)
            || (req.cookies && !self.contract.cookies)
            || (req.write() && !self.contract.writes)
        {
            return Err(PERMISSION.into());
        }
        let timeout =
            Duration::from_millis(u64::from(req.timeout_ms.unwrap_or(45_000).min(45_000)));
        let deadline = Instant::now()
            + timeout.min(self.limits.deadline.saturating_sub(self.started.elapsed()));
        let cap = if req.bytes || req.range.is_some() {
            CHUNK
        } else {
            1024 * 1024
        };
        let max_bytes = self.limits.max_response_bytes.min(cap);
        let foreground = self.access.is_some_and(|access| access.foreground());
        let mut url = self.destination(&req.url)?;
        let mut redirects = Vec::new();
        let mut retries = 0;
        let mut refreshed = false;
        let mut refresh = false;
        loop {
            if *self.requests >= self.limits.max_requests {
                return Err(LIMIT.into());
            }
            let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| PERMISSION)?;
            let permit = self
                .schedule
                .acquire(&origin, foreground, deadline, self.cancelled)?;
            *self.requests += 1;
            // destination() already checked the selected origin and URL.
            // Synthetic replay has no socket and must never perform DNS.
            if !self.transport.offline_replay() {
                self.policy
                    .validate_request_url(url.as_str(), false)
                    .map_err(|_| PERMISSION)?;
            }
            remaining(deadline, self.cancelled)?;
            let approved = self.approve(&req, &url, &origin, refresh, session.as_deref())?;
            refresh = false;
            let result = self.transport.send_controlled(&ControlledRequest {
                url: &url,
                method: &req.method,
                headers: &approved.headers,
                body: req.body.as_deref(),
                timeout: remaining(deadline, self.cancelled)?,
                max_bytes,
                cancelled: self.cancelled,
            });
            remaining(deadline, self.cancelled)?;
            let mut response = match result {
                Ok(response) => response,
                Err(error)
                    if matches!(
                        error.as_str(),
                        LIMIT
                            | CANCELLED
                            | TIMEOUT
                            | PERMISSION
                            | UNSUPPORTED
                            | AUTH
                            | "source.expired"
                            | "source.verification"
                            | INVALID
                    ) =>
                {
                    return Err(error);
                }
                Err(_) if retries < req.retries => {
                    drop(permit);
                    retries += 1;
                    pause(backoff(retries), deadline, self.cancelled)?;
                    continue;
                }
                Err(_) => return Err(UNAVAILABLE.into()),
            };
            if response.body.len() > max_bytes || response.headers.len() > 96 {
                return Err(LIMIT.into());
            }
            let retry_after = header(&response, "retry-after")?;
            if response.status == 429 || (response.status == 503 && retry_after.is_some()) {
                permit.cooldown(retry_after.and_then(|s| s.parse().ok()).unwrap_or(60));
                return Err(RATE_LIMITED.into());
            }
            drop(permit);
            if matches!(response.status, 401 | 419)
                && let Some(step) = session.as_deref()
            {
                return Err(self.expired_session(step, &origin));
            }
            match response.status {
                401 if req.bearer && !refreshed && !req.write() => {
                    refreshed = true;
                    refresh = true;
                    continue;
                }
                401 | 407 => return Err(AUTH.into()),
                403 => return Err(PERMISSION.into()),
                451 => return Err("source.region".into()),
                408 | 502..=504 if retries < req.retries => {
                    retries += 1;
                    pause(backoff(retries), deadline, self.cancelled)?;
                    continue;
                }
                301 | 302 | 303 | 307 | 308 if req.cookies || req.bearer => return Err(AUTH.into()),
                301 | 302 | 303 | 307 | 308 if req.redirects => {
                    if redirects.len()
                        >= self.limits.max_redirects.min(super::DEFAULT_MAX_REDIRECTS)
                    {
                        return Err(LIMIT.into());
                    }
                    let target = super::redirect_response(&url, &response)?;
                    // Conditional validators belong to the original resource.
                    // They can reveal private cache identifiers to a new server.
                    if target.origin() != url.origin()
                        && req.headers.iter().any(|(key, _)| key.starts_with("if-"))
                    {
                        return Err(PERMISSION.into());
                    }
                    redirects.push(url);
                    if redirects.contains(&target) {
                        return Err(LIMIT.into());
                    }
                    url = self.destination(target.as_str())?;
                    continue;
                }
                200..=599 => {}
                _ => return Err(UNSUPPORTED.into()),
            }
            if let Some(session) = session.as_deref_mut() {
                session.received(&mut response)?;
            }
            return reply::finish(&req, &approved, url, response, max_bytes);
        }
    }
}

pub(super) fn header<'a>(
    response: &'a RawHttpResponse,
    name: &str,
) -> Result<Option<&'a str>, String> {
    let mut values = response
        .headers
        .iter()
        .filter(|(k, _)| k.eq_ignore_ascii_case(name));
    let value = values.next().map(|(_, v)| v.as_str());
    if values.next().is_some()
        || value.is_some_and(|s| s.len() > 4096 || s.contains(char::is_control))
    {
        return Err(INVALID.into());
    }
    Ok(value)
}

fn backoff(attempt: u8) -> Duration {
    Duration::from_millis(if attempt == 1 { 150 } else { 450 })
}
