//! Policy for a return from the platform's interactive browser. Callers still
//! own installation, profile, current receipt and origin grant checks.
use super::{HostWebViewRequest, StoredCookie, WebViewResult};
use crate::cookies::CookieJar;
use crate::policy::{NetworkPolicy, validate_public_https_url};
use std::collections::BTreeSet;
use std::time::{SystemTime, UNIX_EPOCH};
use url::Url;

const DENIED: &str = "source.permission";
const LIMIT: &str = "source.limit";
const AUTH: &str = "source.authentication";

pub(crate) fn destination(raw: &str) -> Result<Url, String> {
    if raw.len() > 4096 || raw.contains('\\') || raw.contains(char::is_whitespace)
        || raw.contains(char::is_control)
    {
        return Err(DENIED.into());
    }
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    if url.host_str().is_none_or(|host| host.ends_with('.'))
        || raw.split_once("://").is_none_or(|(_, rest)| {
            let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
            authority.is_empty() || authority.contains(['@', '%'])
        })
        || url.query_pairs().any(|(key, _)| {
            matches!(key.to_ascii_lowercase().as_str(),
                "code" | "state" | "access_token" | "refresh_token" | "id_token" |
                "authorization" | "password" | "cookie" | "session" | "sessionid" |
                "client_secret" | "csrfmiddlewaretoken" | "csrf_token" | "device_code" |
                "token" | "api_key" | "x-api-key" | "signature" | "x-amz-signature")
        })
    {
        return Err(DENIED.into());
    }
    Ok(url)
}

/// Validates untrusted marker data before any platform navigation. This is
/// never sufficient to establish that the user approved a source or origin.
pub fn checked_request(request: &HostWebViewRequest) -> Result<HostWebViewRequest, String> {
    destination(&request.url)?;
    if request.wait_selector.as_deref().is_some_and(|selector| {
        selector.len() > 512 || selector.chars().any(char::is_control)
    }) {
        return Err(DENIED.into());
    }
    let mut safe = request.clone();
    safe.timeout_ms = safe.timeout_ms.map(|ms| ms.clamp(1000, 90_000));
    Ok(safe)
}

fn scoped_cookies(target: &Url, cookies: &mut [StoredCookie]) -> Result<(), String> {
    if cookies.len() > 128 {
        return Err(LIMIT.into());
    }
    let host = target.host_str().ok_or(DENIED)?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH).map_err(|_| AUTH)?.as_secs() as i64;
    let mut keys = BTreeSet::new();
    let mut bytes = 0;
    for cookie in cookies {
        let domain = cookie.domain.strip_prefix('.').unwrap_or(&cookie.domain);
        if !host.eq_ignore_ascii_case(domain)
            || !(1..=256).contains(&cookie.name.len())
            || !cookie.name.bytes().all(|c| c.is_ascii_alphanumeric() || b"!#$%&'*+-.^_|\x60~".contains(&c))
            || !(1..=4096).contains(&cookie.value.len())
            || !cookie.value.bytes().all(|c| c.is_ascii_graphic() && !matches!(c, b';' | b',' | b'"' | b'\\'))
            || cookie.path.len() > 1024 || !cookie.path.starts_with('/')
            || cookie.path.contains([';', '\\', '?', '#']) || cookie.path.contains(char::is_control)
            || !target.path().strip_prefix(&cookie.path).is_some_and(|tail| {
                tail.is_empty() || cookie.path.ends_with('/') || tail.starts_with('/')
            })
            || (cookie.name.starts_with("__Secure-") && !cookie.secure)
            || (cookie.name.starts_with("__Host-")
                && (!cookie.secure || cookie.path != "/" || cookie.domain.starts_with('.')))
            || !keys.insert((cookie.name.clone(), cookie.path.clone()))
        {
            return Err(DENIED.into());
        }
        if cookie.is_expired(now) {
            return Err(AUTH.into());
        }
        bytes += cookie.name.len() + cookie.value.len() + if keys.len() == 1 { 1 } else { 3 };
        if bytes > 8192 {
            return Err(LIMIT.into());
        }
        cookie.domain = host.to_owned();
        cookie.secure = true;
    }
    Ok(())
}

/// For a reviewed cookie-only browser ticket, replace the exact origin's jar.
/// The app's ticket must still check the live grant and revision at delivery.
pub fn session_cookies(
    url: &str,
    final_url: &str,
    mut cookies: Vec<StoredCookie>,
) -> Result<(String, CookieJar), String> {
    let initial = destination(url)?;
    let target = destination(final_url)?;
    if initial.origin() != target.origin() {
        return Err(DENIED.into());
    }
    if cookies.is_empty() {
        return Err("catalog.verification".into());
    }
    scoped_cookies(&target, &mut cookies)?;
    let mut jar = CookieJar::new();
    for cookie in cookies {
        jar.insert(cookie);
    }
    Ok((NetworkPolicy::canonical_origin(&initial).map_err(|_| DENIED)?, jar))
}

/// An HTML handoff must finish on the requested resource. Account sign-in
/// pages and arbitrary same-site redirects must never populate a source page.
pub fn checked_result(
    request: &HostWebViewRequest,
    mut result: WebViewResult,
    max_bytes: usize,
) -> Result<WebViewResult, String> {
    checked_request(request)?;
    let target = destination(&result.response.final_url)?;
    if destination(&request.url)? != target || result.response.status != 200 {
        return Err(DENIED.into());
    }
    if result.response.body.len() > max_bytes.min(crate::cache::MAX_CACHED_ENTRY_BYTES)
        || result.response.headers.len() > 96
    {
        return Err(LIMIT.into());
    }
    scoped_cookies(&target, &mut result.cookies)?;
    let response = &mut result.response;
    let mut content_type = false;
    for (name, value) in &response.headers {
        if name.eq_ignore_ascii_case("content-type") {
            let mime = value.split(';').next().unwrap_or_default().trim();
            if content_type || value.len() > 256 || value.contains(char::is_control)
                || !(mime.eq_ignore_ascii_case("text/html") || mime.eq_ignore_ascii_case("application/xhtml+xml"))
            {
                return Err(DENIED.into());
            }
            content_type = true;
        }
    }
    response.headers.clear();
    response.headers.insert("content-type".into(), "text/html; charset=utf-8".into());
    if result.cookies.iter().any(|cookie| {
        let secret = &cookie.value;
        response.body.contains(&format!("{}={secret}", cookie.name))
            || (secret.len() >= 4 && response.body.contains(secret))
            || response.body == *secret
    }) {
        return Err(AUTH.into());
    }
    Ok(result)
}
