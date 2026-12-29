//! A foreground page and a same-origin AJAX read share a private copy of one
//! reader-approved session. Neither an interrupted exchange nor an old response
//! may overwrite cookies supplied by a newer sign-in.
use super::{
    AUTH, CookieJar, Execution, INVALID, LIMIT, NetworkPolicy, PERMISSION, RawHttpResponse,
    Request, Response, UNSUPPORTED, header,
};
use serde::Deserialize;
use std::sync::{Arc, LazyLock, Mutex};
use url::Url;

#[cfg(test)]
mod tests;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Command {
    op: String,
    version: u32,
    #[serde(deserialize_with = "crate::media::object")]
    request: Read,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Read {
    page: String,
    url: String,
    csrf: Csrf,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Csrf {
    Query,
    Cookie,
}

type Jar = Arc<Mutex<CookieJar>>;

pub(super) struct JarUpdate {
    grant: Jar,
    before: String,
    pub(super) pending: Jar,
}

impl JarUpdate {
    pub(super) fn begin(grant: Jar) -> Result<Self, String> {
        let mut cookies = grant.lock().map_err(|_| AUTH)?.clone();
        cookies.prune_expired();
        Ok(Self {
            grant,
            before: cookies.identity().map_err(|_| AUTH)?,
            pending: Arc::new(Mutex::new(cookies)),
        })
    }

    // Recheck after the scheduler, before credentials are used, and again
    // after the response. A grant withdrawn then reissued is a new session.
    fn checked<'a>(&self, live: &'a Jar) -> Result<std::sync::MutexGuard<'a, CookieJar>, String> {
        if !Arc::ptr_eq(live, &self.grant) {
            return Err(PERMISSION.into());
        }
        let mut jar = live.lock().map_err(|_| AUTH)?;
        jar.prune_expired();
        if jar.identity().map_err(|_| AUTH)? != self.before {
            return Err(AUTH.into());
        }
        Ok(jar)
    }

    pub(super) fn commit(self, live: &Jar) -> Result<(), String> {
        let mut current = self.checked(live)?;
        let mut replacement = self.pending.lock().map_err(|_| AUTH)?;
        replacement.prune_expired();
        replacement.identity().map_err(|_| LIMIT)?;
        *current = std::mem::take(&mut *replacement);
        Ok(())
    }
}

pub(super) struct Session {
    update: JarUpdate,
    page: String,
    protection: Csrf,
    bootstrap: bool,
    token: Option<zeroize::Zeroizing<String>>,
    sent: Option<zeroize::Zeroizing<String>>,
    target: Url,
}

impl Session {
    fn begin(grant: Jar, protection: Csrf, page: &Url, target: &Url) -> Result<Self, String> {
        Ok(Self {
            update: JarUpdate::begin(grant)?,
            page: page.to_string(),
            protection,
            bootstrap: true,
            token: None,
            sent: None,
            target: target.clone(),
        })
    }

    pub(super) fn jar(&self, live: &Jar) -> Result<Jar, String> {
        drop(self.update.checked(live)?);
        if !self.bootstrap {
            let current = self
                .update
                .pending
                .lock()
                .map_err(|_| AUTH)?
                .cookie_header(&self.target)
                .map(zeroize::Zeroizing::new);
            if current.as_ref().map(|value| value.as_str())
                != self.sent.as_ref().map(|value| value.as_str())
            {
                return Err(AUTH.into());
            }
        }
        Ok(self.update.pending.clone())
    }

    pub(super) fn before_send(&self, cookie: Option<&str>) -> Result<(), String> {
        if !self.bootstrap {
            let cookie = cookie.ok_or(AUTH)?;
            if self.sent.as_ref().map(|value| value.as_str()) != Some(cookie) {
                return Err(AUTH.into());
            }
            if matches!(self.protection, Csrf::Cookie) {
                let mut matches = cookie
                    .split("; ")
                    .filter_map(|part| part.strip_prefix("csrftoken="));
                if matches.next().is_none_or(str::is_empty) || matches.next().is_some() {
                    return Err(AUTH.into());
                }
            }
        }
        Ok(())
    }

    pub(super) fn received(&mut self, response: &mut RawHttpResponse) -> Result<(), String> {
        match response.status {
            200 => {}
            402 => return Err("source.subscription".into()),
            404 | 410 => return Err("source.removed".into()),
            401 | 403 | 419 => return Err(AUTH.into()),
            _ => return Err(super::UNAVAILABLE.into()),
        }
        // Reject cookie scope changes rather than silently reinterpreting
        // a parent-domain or unrelated Set-Cookie as a new login.
        let mut updates = std::collections::BTreeSet::new();
        for (_, value) in response
            .headers
            .iter()
            .filter(|(k, _)| k.eq_ignore_ascii_case("set-cookie"))
        {
            let mut parts = value.split(';');
            let (name, _) = parts
                .next()
                .and_then(|pair| pair.split_once('='))
                .ok_or(AUTH)?;
            let name = name.trim();
            if !(1..=256).contains(&name.len())
                || !name
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || b"!#$%&'*+-.^_|\x60~".contains(&c))
            {
                return Err(AUTH.into());
            }
            let mut domain = None;
            let mut path = None;
            let mut secure = false;
            for part in parts.map(str::trim) {
                if part.eq_ignore_ascii_case("secure") {
                    secure = true;
                } else if let Some((key, value)) = part.split_once('=') {
                    let value = value.trim();
                    if key.trim().eq_ignore_ascii_case("domain") {
                        let host = self.target.host_str().ok_or(PERMISSION)?;
                        if domain.replace(value).is_some()
                            || !value
                                .strip_prefix('.')
                                .unwrap_or(value)
                                .eq_ignore_ascii_case(host)
                        {
                            return Err(PERMISSION.into());
                        }
                    } else if key.trim().eq_ignore_ascii_case("path")
                        && (path.replace(value).is_some()
                            || !value.starts_with('/')
                            || value.len() > 1024)
                    {
                        return Err(AUTH.into());
                    }
                }
            }
            if name.starts_with("__Secure-") && !secure
                || name.starts_with("__Host-") && (!secure || path != Some("/") || domain.is_some())
                || !updates.insert((name, path.unwrap_or("/")))
            {
                return Err(AUTH.into());
            }
        }
        if !self.bootstrap {
            let current = self
                .update
                .pending
                .lock()
                .map_err(|_| AUTH)?
                .cookie_header(&self.target)
                .map(zeroize::Zeroizing::new);
            self.before_send(current.as_ref().map(|value| value.as_str()))?;
        }
        if self.bootstrap {
            if !header(response, "content-type")?.is_some_and(|value| {
                value
                    .split(';')
                    .next()
                    .unwrap_or("")
                    .trim()
                    .eq_ignore_ascii_case("text/html")
            }) {
                return Err(INVALID.into());
            }
            if matches!(self.protection, Csrf::Query) {
                self.token = Some(zeroize::Zeroizing::new(page_csrf(&response.body)?));
            }
            // The page is private even if it includes the site's CSRF cookie.
            // Reuse the ordinary HTTP response and Set-Cookie checks below.
            zeroize::Zeroize::zeroize(&mut response.body);
        }
        Ok(())
    }
}

// A fixed public CSRF field, never a guest-specified selector, header or
// cookie lookup. Multiple candidates are ambiguous and require a fresh page.
fn page_csrf(body: &[u8]) -> Result<String, String> {
    static FIELD: LazyLock<regex::bytes::Regex> = LazyLock::new(|| {
        regex::bytes::Regex::new(r#"\bwindow\.CSRF_TOKEN\s*=\s*["']([A-Za-z0-9_-]{16,128})["']"#)
            .expect("fixed CSRF field")
    });
    let mut tokens = FIELD.captures_iter(body);
    let first = tokens.next().ok_or(AUTH)?;
    if tokens.next().is_some() {
        return Err(AUTH.into());
    }
    String::from_utf8(first[1].to_vec()).map_err(|_| AUTH.into())
}

fn read(url: Url, page: Option<&Url>) -> Result<Request, String> {
    let mut headers = vec![
        ("user-agent".into(), "Omnira/1".into()),
        ("accept-encoding".into(), "identity".into()),
        ("cache-control".into(), "no-store".into()),
    ];
    if let Some(page) = page {
        if url.scheme() != "https"
            || page.origin() != url.origin()
            || page.query().is_some()
            || page.fragment().is_some()
            || !page.username().is_empty()
            || page.password().is_some()
        {
            return Err(PERMISSION.into());
        }
        headers.push(("referer".into(), page.to_string()));
        headers.push(("x-requested-with".into(), "XMLHttpRequest".into()));
    }
    Ok(Request {
        url: url.into(),
        method: "GET".into(),
        headers,
        body: None,
        redirects: false,
        cookies: true,
        bearer: false,
        timeout_ms: None,
        retries: 0,
        bytes: false,
        range: None,
    })
}

impl Execution<'_> {
    /// Check an ordinary credentialed response against the current grant, before
    /// retry, cookie mutation or disclosure. session_get owns a transactional
    /// copy and checks its grant separately at each step.
    pub(super) fn confirm_access(
        &self,
        req: &Request,
        url: &Url,
        origin: &str,
        approved: &super::Approved,
        generation: &Option<Arc<()>>,
    ) -> Result<(), String> {
        if !(req.bearer || req.cookies || req.write()) {
            return Ok(());
        }
        let access = self.access.ok_or(PERMISSION)?;
        let digest = self.contract.digest.as_deref().ok_or(PERMISSION)?;
        let source = &self.contract.source;
        if req.write() && !access.allow_write(source, digest, origin, &req.method) {
            return Err(PERMISSION.into());
        }
        let sent = |key: &str| {
            approved
                .headers
                .iter()
                .find(|(name, _)| name.eq_ignore_ascii_case(key))
                .map(|(_, value)| value.as_str())
        };
        if req.cookies {
            let live = access.cookies(source, digest, origin).ok_or(PERMISSION)?;
            if !approved
                .jar
                .as_ref()
                .is_some_and(|jar| Arc::ptr_eq(jar, &live))
            {
                return Err(PERMISSION.into());
            }
            let current = live
                .lock()
                .map_err(|_| AUTH)?
                .cookie_header(url)
                .map(zeroize::Zeroizing::new);
            if sent("cookie") != current.as_ref().map(|value| value.as_str()) {
                return Err(AUTH.into());
            }
        }
        if req.bearer {
            // This read must never advance the request to a newer generation.
            // In particular a late response cannot adopt a new login even if
            // its bearer text is identical to the previous login's.
            let mut current_generation = generation.clone();
            let current = zeroize::Zeroizing::new(
                access
                    .request_bearer(source, digest, origin, false, &mut current_generation)
                    .ok_or(AUTH)?,
            );
            match (generation, &current_generation) {
                (None, None) => {}
                (Some(first), Some(now)) if Arc::ptr_eq(first, now) => {}
                _ => return Err(AUTH.into()),
            }
            if sent("authorization").and_then(|value| value.strip_prefix("Bearer "))
                != Some(current.as_str())
            {
                return Err(AUTH.into());
            }
        }
        Ok(())
    }

    pub(super) fn expired_session(&self, session: &Session, origin: &str) -> String {
        let (Some(access), Some(digest)) = (self.access, self.contract.digest.as_deref()) else {
            return PERMISSION.into();
        };
        if self.transport.offline_replay()
            || !access.session_prompt(&self.contract.source, digest, origin)
            || self
                .reviewed_jar(origin)
                .and_then(|jar| session.update.checked(&jar).map(drop))
                .is_err()
        {
            return AUTH.into();
        }
        // Never send the AJAX URL, response, token or a guest-selected
        // completion script to the browser. A fresh ticket is still required.
        crate::webview::webview_required_error(&crate::protocol::HostWebViewRequest {
            url: session.page.clone(),
            wait_selector: None,
            timeout_ms: None,
        })
    }

    fn reviewed_jar(&self, origin: &str) -> Result<Jar, String> {
        let access = self
            .access
            .filter(|access| access.foreground())
            .ok_or(PERMISSION)?;
        let digest = self.contract.digest.as_deref().ok_or(PERMISSION)?;
        access
            .cookies(&self.contract.source, digest, origin)
            .ok_or_else(|| PERMISSION.into())
    }

    pub(super) fn session_get(&mut self, bytes: &[u8]) -> Result<Response, String> {
        if !self.contract.csrf || !self.contract.enabled || !self.contract.cookies {
            return Err(UNSUPPORTED.into());
        }
        if bytes.len() > 12 * 1024 || self.limits.max_requests.saturating_sub(*self.requests) < 2 {
            return Err(LIMIT.into());
        }
        let command: Command = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        if command.op != "session_get" || command.version != 1 {
            return Err(UNSUPPORTED.into());
        }
        let req = command.request;
        let page = self.destination(&req.page)?;
        let mut target = self.destination(&req.url)?;
        if page.scheme() != "https"
            || page.as_str() != req.page
            || target.as_str() != req.url
            || !page.username().is_empty()
            || page.password().is_some()
            || !target.username().is_empty()
            || target.password().is_some()
            || page.origin() != target.origin()
            || page.query().is_some()
            || target.query_pairs().any(|(name, _)| {
                matches!(
                    name.to_ascii_lowercase().as_str(),
                    "csrfmiddlewaretoken"
                        | "authorization"
                        | "access_token"
                        | "refresh_token"
                        | "id_token"
                        | "device_code"
                        | "client_secret"
                        | "password"
                        | "cookie"
                )
            })
        {
            return Err(PERMISSION.into());
        }
        let origin = NetworkPolicy::canonical_origin(&page).map_err(|_| PERMISSION)?;
        let mut session = Session::begin(self.reviewed_jar(&origin)?, req.csrf, &page, &target)?;
        self.perform(read(page.clone(), None)?, Some(&mut session))?;
        session.sent = session
            .update
            .pending
            .lock()
            .map_err(|_| AUTH)?
            .cookie_header(&target)
            .map(zeroize::Zeroizing::new);
        session.bootstrap = false;
        if let Some(token) = &session.token {
            target
                .query_pairs_mut()
                .append_pair("csrfmiddlewaretoken", token);
        }
        let result = self.perform(read(target, Some(&page))?, Some(&mut session))?;
        if session
            .token
            .as_deref()
            .is_some_and(|token| result.echoes(token))
        {
            return Err(AUTH.into());
        }
        session.update.commit(&self.reviewed_jar(&origin)?)?;
        Ok(result)
    }
}

#[cfg(test)]
mod scoped_cases {
    use super::*;

    #[test]
    fn session_headers_are_bound_to_a_public_same_origin_page() {
        let target = Url::parse("https://publisher.test/read").expect("target");
        for page in [
            "https://other.test/",
            "https://publisher.test:444/",
            "https://publisher.test/?a=b",
        ] {
            let url = Url::parse(page).expect("page");
            assert!(read(target.clone(), Some(&url)).is_err());
        }
    }

    #[test]
    fn a_response_cannot_replace_another_origin_or_ambiguous_cookie() {
        let page = Url::parse("https://books.publisher.test/").expect("page");
        let grant = Arc::new(Mutex::new(CookieJar::new()));
        let mut step = Session::begin(grant, Csrf::Cookie, &page, &page).expect("session");
        for cookie in [
            "a=1; Domain=publisher.test",
            "__Host-a=1; Path=/",
            "a=1; Path=/; Path=/books",
        ] {
            let mut response = RawHttpResponse {
                status: 200,
                headers: vec![
                    ("content-type".into(), "text/html".into()),
                    ("set-cookie".into(), cookie.into()),
                ],
                body: Vec::new(),
            };
            assert!(step.received(&mut response).is_err());
        }
    }
}
