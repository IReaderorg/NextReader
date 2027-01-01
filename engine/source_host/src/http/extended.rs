//! Negotiated ABI 1 HTTP operations. No response uses the legacy URL cache.
//! Authorities and credentials live on a profile-scoped app handle only.
use super::request::{CHUNK, Request};
use super::retry::{self, Failure};
use super::schedule::{Schedule, remaining};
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
    /// Temporary user-approved browser state for an interrupted ABI 1 GET.
    /// No persistence, background access, or fallback to an account jar.
    fn verification_jar(
        &self,
        _id: &str,
        _digest: &str,
        _origin: &str,
    ) -> Option<Arc<Mutex<CookieJar>>> {
        None
    }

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

    /// Pin a host-only grant across this operation, its retries and any
    /// one-shot replacement. A versioned owner compares the pin under its
    /// grant lock before returning a token or consuming a replacement.
    /// Existing access implementations retain their original behavior.
    fn request_bearer(
        &self,
        source_id: &str,
        sha256: &str,
        origin: &str,
        refresh: bool,
        generation: &mut Option<Arc<()>>,
    ) -> Option<String> {
        if generation.is_some() {
            return None;
        }
        self.bearer(source_id, sha256, origin, refresh)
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
    pub illustrated: bool,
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
            illustrated: supports(crate::content::ILLUSTRATED_ID, 1),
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
    pub read_retries: &'a mut u8,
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
        generation: &mut Option<Arc<()>>,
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
            let token = zeroize::Zeroizing::new(
                access
                    .request_bearer(source, digest, origin, refresh, generation)
                    .ok_or(AUTH)?,
            );
            if token.is_empty()
                || token.len() > 4096
                || !token.bytes().all(|b| b.is_ascii_graphic())
            {
                return Err(AUTH.into());
            }
            headers.push(("authorization".into(), format!("Bearer {}", token.as_str())));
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
            64 * 1024 * 1024
        };
        let max_bytes = self.limits.max_response_bytes.min(cap);
        let foreground = self.access.is_some_and(|access| access.foreground());
        let mut url = self.destination(&req.url)?;
        let mut redirects = Vec::new();
        let mut retries = 0;
        let mut refreshed = false;
        let mut refresh = false;
        let mut generation = None;
        loop {
            if *self.requests >= self.limits.max_requests {
                return Err(LIMIT.into());
            }
            let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| PERMISSION)?;
            let min_interval =
                Duration::from_millis(u64::from(self.limits.min_request_interval_ms));
            let permit = self.schedule.acquire_paced(
                &origin,
                foreground,
                min_interval,
                deadline,
                self.cancelled,
            )?;
            *self.requests += 1;
            // destination() already checked the selected origin and URL.
            // Synthetic replay has no socket and must never perform DNS.
            if !self.transport.offline_replay() {
                self.policy
                    .validate_request_url(url.as_str(), false)
                    .map_err(|err| {
                        if err == "source.network" {
                            "source.network"
                        } else {
                            PERMISSION
                        }
                    })?;
            }
            remaining(deadline, self.cancelled)?;
            let mut approved = self.approve(
                &req,
                &url,
                &origin,
                refresh,
                &mut generation,
                session.as_deref(),
            )?;
            // A session_get already has its own transaction spanning both calls.
            let update = if session.is_none() {
                approved
                    .jar
                    .as_ref()
                    .cloned()
                    .map(session::JarUpdate::begin)
                    .transpose()?
            } else {
                None
            };
            refresh = false;
            // A cookie lookup or jar snapshot may have waited for a different
            // login. Recheck pinned bearer grants before using those headers.
            if generation.is_some() {
                self.confirm_access(&req, &url, &origin, &approved, &generation)?;
            }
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
            if session.is_none() {
                self.confirm_access(&req, &url, &origin, &approved, &generation)?;
            }
            if result.as_ref().is_ok_and(|response| {
                response.body.len() > max_bytes || response.headers.len() > 96
            }) {
                return Err(LIMIT.into());
            }
            let failure = retry::failure(&result)?;
            if let Failure::Limited(seconds) = failure {
                #[cfg(test)]
                {
                    permit.cooldown(seconds);
                    return Err(RATE_LIMITED.into());
                }
                #[cfg(not(test))]
                {
                    drop(permit);
                    if !req.write()
                        && session.is_none()
                        && retries < 3
                        && *self.requests < self.limits.max_requests
                    {
                        let backoff_secs = if seconds >= 60 {
                            1u64 << retries
                        } else {
                            seconds.clamp(1, 6)
                        };
                        let delay = Duration::from_secs(backoff_secs);
                        if remaining(deadline, self.cancelled)? > delay {
                            super::schedule::pause(delay, deadline, self.cancelled)?;
                            retries += 1;
                            continue;
                        }
                    }
                    return Err(RATE_LIMITED.into());
                }
            }
            drop(permit);
            if matches!(failure, Failure::Transient)
                && !req.write()
                && session.is_none()
                && *self.requests < self.limits.max_requests
                && retry::wait(
                    &mut retries,
                    req.retries,
                    self.read_retries,
                    deadline,
                    self.cancelled,
                )?
            {
                continue;
            }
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
                Err(_) => return Err(UNAVAILABLE.into()),
            };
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
                return reply::finish(&req, &approved, url, response, max_bytes);
            }
            // Decode and process Set-Cookie in private. Never publish a new
            // response if sign-out, expiry or a replacement login won the race.
            let live = update
                .as_ref()
                .and_then(|step| approved.jar.replace(step.pending.clone()));
            let reply = reply::finish(&req, &approved, url.clone(), response, max_bytes)?;
            if let Some(live) = live {
                approved.jar = Some(live);
            }
            remaining(deadline, self.cancelled)?;
            self.confirm_access(&req, &url, &origin, &approved, &generation)?;
            if let Some(update) = update {
                update.commit(approved.jar.as_ref().ok_or(PERMISSION)?)?;
            }
            return Ok(reply);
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

#[cfg(test)]
mod credential_return_cases {
    use super::*;
    use crate::capabilities::{Capability, negotiate};
    use std::sync::atomic::Ordering;

    const SITE: &str = "https://origin.test";

    #[derive(Default)]
    struct Window {
        logged_out: AtomicBool,
        cookies: Arc<Mutex<CookieJar>>,
    }

    impl Access for Window {
        fn cookies(&self, _: &str, _: &str, _: &str) -> Option<Arc<Mutex<CookieJar>>> {
            (!self.logged_out.load(Ordering::Acquire)).then(|| self.cookies.clone())
        }

        fn bearer(&self, _: &str, _: &str, _: &str, refresh: bool) -> Option<String> {
            (!refresh && !self.logged_out.load(Ordering::Acquire)).then(|| "synthetic".to_owned())
        }

        fn foreground(&self) -> bool {
            true
        }
    }

    impl HttpTransport for Window {
        fn offline_replay(&self) -> bool {
            true
        }

        fn send_once(
            &self,
            _: &Url,
            _: &str,
            _: &[(String, String)],
            _: Option<&[u8]>,
            _: Duration,
            _: usize,
        ) -> Result<RawHttpResponse, String> {
            self.logged_out.store(true, Ordering::Release);
            Ok(RawHttpResponse {
                status: 200,
                headers: vec![("set-cookie".into(), "new=fixture; Secure; Path=/".into())],
                body: b"private result".to_vec(),
            })
        }
    }

    #[test]
    fn revoke_during_network_wait_discards_response_and_update() {
        let features = negotiate(
            [
                ("host.http", 2),
                ("host.http.cookies", 1),
                ("host.http.bearer", 1),
            ]
            .into_iter()
            .map(|(id, version)| Capability {
                id: id.into(),
                version,
                required: false,
            }),
        )
        .expect("features");
        for cookies in [true, false] {
            let window = Window::default();
            let mut requests = 0;
            let mut execution = Execution {
                contract: &Contract::new("fixture".into(), Some("digest"), &features),
                access: Some(&window),
                transport: &window,
                schedule: &Schedule::default(),
                policy: &NetworkPolicy::strict(vec![SITE.into()]),
                limits: &ExecutionLimits::default(),
                started: Instant::now(),
                cancelled: &AtomicBool::new(false),
                requests: &mut requests,
                read_retries: &mut 0,
            };
            let wire = serde_json::json!({
                "op": "request", "version": 2,
                "request": { "url": format!("{SITE}/book"), "use_cookies": cookies, "bearer": !cookies }
            });
            assert_eq!(
                execution
                    .dispatch(wire.to_string().as_bytes())
                    .err()
                    .as_deref(),
                Some(if cookies { PERMISSION } else { AUTH })
            );
            assert!(window.logged_out.load(Ordering::Acquire));
            assert!(window.cookies.lock().expect("jar").is_empty());
        }
    }

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Change {
        DuringRead,
        BeforeRefresh,
        DuringRefreshedRead,
        Unchanged,
    }

    struct Reissued {
        when: Change,
        generation: Mutex<Arc<()>>,
        sent: std::sync::atomic::AtomicUsize,
        replacement_used: AtomicBool,
    }

    impl Access for Reissued {
        fn bearer(&self, _: &str, _: &str, _: &str, _: bool) -> Option<String> {
            Some("synthetic".to_owned())
        }

        fn request_bearer(
            &self,
            id: &str,
            digest: &str,
            origin: &str,
            refresh: bool,
            pin: &mut Option<Arc<()>>,
        ) -> Option<String> {
            let mut live = self.generation.lock().ok()?;
            if refresh && self.when == Change::BeforeRefresh {
                // A different approval won while the scheduler waited.
                *live = Arc::new(());
            }
            if pin
                .as_ref()
                .is_some_and(|previous| !Arc::ptr_eq(previous, &live))
            {
                return None;
            }
            if refresh {
                assert!(pin.is_some());
                assert!(!self.replacement_used.swap(true, Ordering::AcqRel));
                *live = Arc::new(());
            }
            *pin = Some(Arc::clone(&live));
            self.bearer(id, digest, origin, refresh)
        }
    }

    impl HttpTransport for Reissued {
        fn offline_replay(&self) -> bool {
            true
        }

        fn send_once(
            &self,
            _: &Url,
            _: &str,
            _: &[(String, String)],
            _: Option<&[u8]>,
            _: Duration,
            _: usize,
        ) -> Result<RawHttpResponse, String> {
            let first = self.sent.fetch_add(1, Ordering::AcqRel) == 0;
            let challenge = first && self.when != Change::DuringRead;
            if !challenge && self.when != Change::Unchanged {
                *self.generation.lock().expect("generation") = Arc::new(());
            }
            Ok(RawHttpResponse {
                status: if challenge { 401 } else { 200 },
                headers: vec![],
                body: b"fixture".to_vec(),
            })
        }
    }

    #[test]
    fn identical_bearers_do_not_transfer_a_request_to_a_new_grant() {
        let features = negotiate([("host.http", 2), ("host.http.bearer", 1)].into_iter().map(
            |(id, version)| Capability {
                id: id.into(),
                version,
                required: false,
            },
        ))
        .expect("features");
        let wire = serde_json::json!({
            "op": "request", "version": 2,
            "request": { "url": format!("{SITE}/book"), "bearer": true }
        })
        .to_string();
        for (when, sends, replaced) in [
            (Change::DuringRead, 1, false),
            (Change::BeforeRefresh, 1, false),
            (Change::DuringRefreshedRead, 2, true),
            (Change::Unchanged, 2, true),
        ] {
            let window = Reissued {
                when,
                generation: Mutex::new(Arc::new(())),
                sent: std::sync::atomic::AtomicUsize::new(0),
                replacement_used: AtomicBool::new(false),
            };
            let mut requests = 0;
            let mut execution = Execution {
                contract: &Contract::new("fixture".into(), Some("digest"), &features),
                access: Some(&window),
                transport: &window,
                schedule: &Schedule::default(),
                policy: &NetworkPolicy::strict(vec![SITE.into()]),
                limits: &ExecutionLimits::default(),
                started: Instant::now(),
                cancelled: &AtomicBool::new(false),
                requests: &mut requests,
                read_retries: &mut 0,
            };
            let result = execution.dispatch(wire.as_bytes());
            if when == Change::Unchanged {
                assert!(result.is_ok());
            } else {
                assert_eq!(result.err().as_deref(), Some(AUTH));
            }
            assert_eq!(window.sent.load(Ordering::Acquire), sends);
            assert_eq!(window.replacement_used.load(Ordering::Acquire), replaced);
        }
    }

    #[test]
    fn concurrent_sign_in_cannot_be_overwritten_by_a_late_response() {
        let grant = Arc::new(Mutex::new(CookieJar::new()));
        let request = Url::parse(SITE).expect("fixture");
        let update = session::JarUpdate::begin(grant.clone()).expect("begin");
        update
            .pending
            .lock()
            .expect("pending")
            .store_set_cookie("page=old", &request);
        grant
            .lock()
            .expect("live")
            .store_set_cookie("page=new", &request);
        assert_eq!(update.commit(&grant).err().as_deref(), Some(AUTH));
        assert_eq!(
            grant
                .lock()
                .expect("live")
                .cookie_header(&request)
                .as_deref(),
            Some("page=new")
        );
    }
}
