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

pub(super) struct Session {
    grant: Jar,
    page: String,
    before: String,
    pending: Jar,
    protection: Csrf,
    bootstrap: bool,
    token: Option<String>,
}

impl Session {
    fn begin(grant: Jar, protection: Csrf, page: &Url) -> Result<Self, String> {
        let mut cookies = grant.lock().map_err(|_| AUTH)?.clone();
        cookies.prune_expired();
        Ok(Self {
            grant,
            page: page.to_string(),
            before: cookies.identity().map_err(|_| AUTH)?,
            pending: Arc::new(Mutex::new(cookies)),
            protection,
            bootstrap: true,
            token: None,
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

    pub(super) fn jar(&self, live: &Jar) -> Result<Jar, String> {
        drop(self.checked(live)?);
        Ok(self.pending.clone())
    }

    pub(super) fn before_send(&self, cookie: Option<&str>) -> Result<(), String> {
        if !self.bootstrap {
            let cookie = cookie.ok_or(AUTH)?;
            if matches!(self.protection, Csrf::Cookie)
                && !cookie.split("; ").any(|part| {
                    part.strip_prefix("csrftoken=")
                        .is_some_and(|value| !value.is_empty())
                })
            {
                return Err(AUTH.into());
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
                self.token = Some(page_csrf(&response.body)?);
            }
            // The page is private even if it includes the site's CSRF cookie.
            // Reuse the ordinary HTTP response and Set-Cookie checks below.
            response.body.clear();
        }
        Ok(())
    }

    fn commit(self, live: &Jar) -> Result<(), String> {
        let mut current = self.checked(live)?;
        *current = self.pending.lock().map_err(|_| AUTH)?.clone();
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

fn read(url: Url, page: Option<&Url>) -> Request {
    let mut headers = vec![
        ("user-agent".into(), "NextReader/1".into()),
        ("accept-encoding".into(), "identity".into()),
        ("cache-control".into(), "no-store".into()),
    ];
    if let Some(page) = page {
        headers.push(("referer".into(), page.to_string()));
        headers.push(("x-requested-with".into(), "XMLHttpRequest".into()));
    }
    Request {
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
    }
}

impl Execution<'_> {
    pub(super) fn expired_session(&self, session: &Session, origin: &str) -> String {
        let (Some(access), Some(digest)) = (self.access, self.contract.digest.as_deref()) else {
            return PERMISSION.into();
        };
        if self.transport.offline_replay()
            || !access.session_prompt(&self.contract.source, digest, origin)
            || self
                .reviewed_jar(origin)
                .and_then(|jar| session.checked(&jar).map(drop))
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
            || page.origin() != target.origin()
            || page.query().is_some()
            || target
                .query_pairs()
                .any(|(name, _)| name.eq_ignore_ascii_case("csrfmiddlewaretoken"))
        {
            return Err(PERMISSION.into());
        }
        let origin = NetworkPolicy::canonical_origin(&page).map_err(|_| PERMISSION)?;
        let mut session = Session::begin(self.reviewed_jar(&origin)?, req.csrf, &page)?;
        self.perform(read(page.clone(), None), Some(&mut session))?;
        session.bootstrap = false;
        if let Some(token) = &session.token {
            target
                .query_pairs_mut()
                .append_pair("csrfmiddlewaretoken", token);
        }
        let result = self.perform(read(target, Some(&page)), Some(&mut session))?;
        if session
            .token
            .as_deref()
            .is_some_and(|token| result.echoes(token))
        {
            return Err(AUTH.into());
        }
        session.commit(&self.reviewed_jar(&origin)?)?;
        Ok(result)
    }
}
