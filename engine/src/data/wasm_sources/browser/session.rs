//! Browser capture rules live in the source host. This adapter maps the
//! existing UI cookie shape and preserves catalog limits at the app boundary.
use super::WasmCookie;
use omnira_source_host::{
    cookies::{CookieJar, StoredCookie},
    policy::{NetworkPolicy, validate_public_https_url},
    webview,
};
use omnira_source_sdk::protocol::HostWebViewRequest;

pub(super) fn request(raw: &str) -> Result<HostWebViewRequest, String> {
    if raw.len() > 4096 {
        return Err("source.permission".into());
    }
    webview::checked_request(&HostWebViewRequest {
        url: raw.to_owned(),
        wait_selector: None,
        timeout_ms: None,
    })
}

pub(super) fn origin(raw: &str) -> Result<String, String> {
    let url = validate_public_https_url(raw).map_err(|_| "source.permission")?;
    NetworkPolicy::canonical_origin(&url).map_err(|_| "source.permission".into())
}

pub(super) fn stored(cookies: Vec<WasmCookie>, legacy: bool) -> Result<Vec<StoredCookie>, String> {
    if cookies.len() > 128 {
        return Err("catalog.limit".into());
    }
    Ok(cookies
        .into_iter()
        .map(|cookie| StoredCookie {
            name: cookie.name,
            value: cookie.value,
            domain: cookie.domain,
            path: if legacy && cookie.path.is_empty() {
                "/".into()
            } else {
                cookie.path
            },
            secure: cookie.secure,
            // The current native cookie message has no expiry. Reviewed cookies
            // stay in the expiring RAM grant and never enter the legacy cache.
            expires_at_unix: None,
        })
        .collect())
}

pub(super) fn catalog_error(error: String) -> String {
    if error == "source.limit" {
        "catalog.limit".into()
    } else {
        error
    }
}

pub(super) fn capture(
    url: &str,
    final_url: &str,
    cookies: Vec<WasmCookie>,
) -> Result<(String, CookieJar), String> {
    webview::session_cookies(url, final_url, stored(cookies, false)?).map_err(catalog_error)
}
