//! Only the approved HTTPS origin's cookies may enter a reviewed session.
//! No page, redirect target or untrusted provider error is returned to WASM.
use super::WasmCookie;
use nextreader_source_host::{
    cookies::{CookieJar, StoredCookie},
    policy::{NetworkPolicy, validate_public_https_url},
};
use std::collections::HashSet;
use url::Url;

const DENIED: &str = "source.permission";
const LIMIT: &str = "catalog.limit";

fn destination(raw: &str) -> Result<Url, String> {
    if raw.len() > 4096
        || raw.contains('\\')
        || raw.contains(char::is_whitespace)
        || raw.contains(char::is_control)
    {
        return Err(DENIED.into());
    }
    validate_public_https_url(raw).map_err(|_| DENIED.into())
}

pub(super) fn origin(raw: &str) -> Result<String, String> {
    NetworkPolicy::canonical_origin(&destination(raw)?).map_err(|_| DENIED.into())
}

fn valid(cookie: &WasmCookie, host: &str, path: &str) -> bool {
    let domain = cookie.domain.strip_prefix('.').unwrap_or(&cookie.domain);
    let scope = &cookie.path;
    domain.eq_ignore_ascii_case(host)
        && (1..=256).contains(&cookie.name.len())
        && cookie
            .name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"!#$%&'*+-.^_|\x60~".contains(&b))
        && (1..=4096).contains(&cookie.value.len())
        && cookie
            .value
            .bytes()
            .all(|b| b.is_ascii_graphic() && !matches!(b, b';' | b',' | b'"' | b'\\'))
        && scope.len() <= 1024
        && scope.starts_with('/')
        && !scope.contains([';', '\\', '?', '#'])
        && !scope.contains(char::is_control)
        && path
            .strip_prefix(scope.as_str())
            .is_some_and(|rest| rest.is_empty() || scope.ends_with('/') || rest.starts_with('/'))
        && (!cookie.name.starts_with("__Secure-") || cookie.secure)
        && (!cookie.name.starts_with("__Host-")
            || cookie.secure && scope == "/" && !cookie.domain.starts_with('.'))
}

pub(super) fn capture(
    url: &str,
    final_url: &str,
    cookies: Vec<WasmCookie>,
) -> Result<(String, CookieJar), String> {
    let site = origin(url)?;
    let target = destination(final_url)?;
    if NetworkPolicy::canonical_origin(&target).map_err(|_| DENIED)? != site {
        return Err(DENIED.into());
    }
    if cookies.is_empty() {
        return Err("catalog.verification".into());
    }
    if cookies.len() > 128 {
        return Err(LIMIT.into());
    }
    let host = target.host_str().ok_or(DENIED)?;
    let mut keys = HashSet::new();
    let mut bytes = 0;
    for cookie in &cookies {
        if !valid(cookie, host, target.path()) || !keys.insert((&cookie.name, &cookie.path)) {
            return Err(DENIED.into());
        }
        bytes += cookie.name.len() + 1 + cookie.value.len() + if keys.len() == 1 { 0 } else { 2 };
        if bytes > 8192 {
            return Err(LIMIT.into());
        }
    }
    let mut jar = CookieJar::new();
    for cookie in cookies {
        jar.insert(StoredCookie {
            name: cookie.name,
            value: cookie.value,
            domain: host.to_owned(),
            path: cookie.path,
            secure: true,
            expires_at_unix: None,
        });
    }
    Ok((site, jar))
}
