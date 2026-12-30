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
    if raw.len() > 4096
        || raw.contains('\\')
        || raw.contains(char::is_whitespace)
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
            matches!(
                key.to_ascii_lowercase().as_str(),
                "code"
                    | "state"
                    | "access_token"
                    | "refresh_token"
                    | "id_token"
                    | "authorization"
                    | "password"
                    | "cookie"
                    | "session"
                    | "sessionid"
                    | "client_secret"
                    | "csrfmiddlewaretoken"
                    | "csrf_token"
                    | "device_code"
                    | "token"
                    | "api_key"
                    | "x-api-key"
                    | "signature"
                    | "x-amz-signature"
            )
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
    if request
        .wait_selector
        .as_deref()
        .is_some_and(|selector| selector.len() > 512 || selector.chars().any(char::is_control))
    {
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
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| AUTH)?
        .as_secs() as i64;
    let mut keys = BTreeSet::new();
    let mut bytes = 0;
    for cookie in cookies {
        let domain = cookie.domain.strip_prefix('.').unwrap_or(&cookie.domain);
        if !host.eq_ignore_ascii_case(domain)
            || !(1..=256).contains(&cookie.name.len())
            || !cookie
                .name
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"!#$%&'*+-.^_|\x60~".contains(&c))
            || !(1..=4096).contains(&cookie.value.len())
            || !cookie
                .value
                .bytes()
                .all(|c| c.is_ascii_graphic() && !matches!(c, b';' | b',' | b'"' | b'\\'))
            || cookie.path.len() > 1024
            || !cookie.path.starts_with('/')
            || cookie.path.contains([';', '\\', '?', '#'])
            || cookie.path.contains(char::is_control)
            || !target
                .path()
                .strip_prefix(&cookie.path)
                .is_some_and(|tail| {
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
    Ok((
        NetworkPolicy::canonical_origin(&initial).map_err(|_| DENIED)?,
        jar,
    ))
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
    if destination(&request.url)? != target {
        return Err(DENIED.into());
    }
    if result.response.body.len() > max_bytes.min(crate::cache::MAX_CACHED_ENTRY_BYTES)
        || result.response.headers.len() > 96
    {
        return Err(LIMIT.into());
    }
    if !crate::cache::full_page_response(&result.response) {
        return Err(DENIED.into());
    }
    scoped_cookies(&target, &mut result.cookies)?;
    let response = &mut result.response;
    let mut content_type = None;
    for (name, value) in &response.headers {
        if name.eq_ignore_ascii_case("content-type") {
            if content_type.is_some() {
                return Err(DENIED.into());
            }
            content_type = Some(super::document::media_type(value)?);
        }
    }
    if crate::cache::is_challenge_interstitial(response) || response.body.trim().is_empty() {
        return Err("source.verification".into());
    }
    let mime = content_type.as_deref().unwrap_or("text/html");
    super::document::validate(response, mime, &result.cookies)?;
    // Never turn a provider's explicit no-store directive into a cacheable
    // page by stripping private browser headers.
    let cacheable = crate::cache::is_cacheable_response(response);
    response.headers.clear();
    if !cacheable {
        response
            .headers
            .insert("cache-control".into(), "no-store".into());
    }
    response
        .headers
        .insert("content-type".into(), format!("{mime}; charset=utf-8"));
    Ok(result)
}

/// Legacy HTTP cookies use domain matching. If another grant can match the
/// same cookie on a different origin, require a separate scoped jar instead.
pub fn checked_legacy_result(
    policy: &NetworkPolicy,
    request: &HostWebViewRequest,
    result: WebViewResult,
    max_bytes: usize,
) -> Result<WebViewResult, String> {
    policy
        .validate_cached_response(&request.url, &result.response.final_url)
        .map_err(|_| DENIED)?;
    let result = checked_result(request, result, max_bytes)?;
    if !result.cookies.is_empty() {
        let page = destination(&request.url)?;
        let host = page.host_str().ok_or(DENIED)?;
        for raw in policy.approved_origins.iter().chain(&policy.cover_origins) {
            let other = Url::parse(raw).map_err(|_| DENIED)?;
            if other.scheme() != "https" || other.origin() == page.origin() {
                continue;
            }
            let candidate = other.host_str().ok_or(DENIED)?;
            if candidate == host
                || candidate
                    .strip_suffix(host)
                    .is_some_and(|p| p.ends_with('.'))
            {
                return Err(DENIED.into());
            }
        }
    }
    Ok(result)
}

#[cfg(test)]
mod integration {
    use super::*;
    use crate::protocol::HostHttpResponse;

    #[test]
    fn legacy_browser_does_not_share_with_child_or_other_port() {
        let request = HostWebViewRequest {
            url: "https://publisher.test/work".into(),
            wait_selector: None,
            timeout_ms: None,
        };
        let mut result = WebViewResult {
            response: HostHttpResponse {
                status: 200,
                final_url: request.url.clone(),
                headers: [("cache-control".into(), "private".into())].into(),
                body: "synthetic document".into(),
            },
            cookies: vec![StoredCookie {
                name: "fixture".into(),
                value: "synthetic-value".into(),
                domain: "publisher.test".into(),
                secure: true,
                path: "/".into(),
                expires_at_unix: None,
            }],
        };
        let policy = NetworkPolicy::strict(vec!["https://publisher.test".into()]);
        let page =
            checked_legacy_result(&policy, &request, result.clone(), 256).expect("one origin");
        assert!(!crate::cache::is_cacheable_response(&page.response));
        let mut partial = result.clone();
        partial
            .response
            .headers
            .insert("content-range".into(), "bytes 0-17/80".into());
        assert!(checked_legacy_result(&policy, &request, partial, 256).is_err());
        for other in [
            "https://publisher.test:8443",
            "https://covers.publisher.test",
        ] {
            let expanded = policy.clone().with_cover_origins(vec![other.into()]);
            assert!(checked_legacy_result(&expanded, &request, result.clone(), 256).is_err());
        }
        result
            .response
            .headers
            .insert("cf-mitigated".into(), "challenge".into());
        assert!(checked_legacy_result(&policy, &request, result, 256).is_err());
    }
}
