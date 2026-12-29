//! WebView2's URL-filtered cookie API. Wry's cookie::Cookie::domain() and
//! domain_raw() both remove the leading dot that distinguishes a Domain
//! cookie from a host-only cookie. Never infer that permission from a host.
use crate::challenge::{ChallengeCookie, normalize_cookie};
use omnira_source_host::policy::validate_public_https_url;
use std::sync::mpsc;
use std::time::{SystemTime, UNIX_EPOCH};
use webview2_com::Microsoft::Web::WebView2::Win32::{
    ICoreWebView2_2, ICoreWebView2Cookie, ICoreWebView2CookieList,
};
use webview2_com::{GetCookiesCompletedHandler, take_pwstr, wait_with_pump};
use windows_core::{BOOL, HSTRING, Interface, PWSTR};
use wry::{WebView, WebViewExtWindows};

const UNAVAILABLE: &str = "source.verification";
const MAX_COOKIES: u32 = 128;

fn current_page(requested: &str, visible: &str) -> bool {
    // GetCookies accepts a null or empty URI to request the entire profile.
    // Neither is a valid document for this handoff.
    !requested.contains(['\\', '\0'])
        && !requested
            .chars()
            .any(|c| c.is_control() || c.is_whitespace())
        && validate_public_https_url(requested).is_ok_and(|expected| {
            validate_public_https_url(visible).is_ok_and(|actual| actual == expected)
        })
}

pub(super) fn harvest(view: &WebView, url: &str) -> Result<Vec<ChallengeCookie>, String> {
    let visible = || view.url().is_ok_and(|page| current_page(url, &page));
    if !visible() {
        return Err("source.conflict".into());
    }
    let webview = view
        .webview()
        .cast::<ICoreWebView2_2>()
        .map_err(|_| UNAVAILABLE)?;
    let (send, receive) = mpsc::channel();
    let handler = GetCookiesCompletedHandler::create(Box::new(move |status, list| {
        let result = status
            .map_err(|_| UNAVAILABLE)
            .and_then(|()| list.ok_or(UNAVAILABLE))
            .and_then(read_list);
        let _ = send.send(result);
        Ok(())
    }));
    let address = HSTRING::from(url);
    // SAFETY: the owning WebView and its live COM interface are used on the
    // WebView2 UI thread. The URI is nonempty, NUL-free and document scoped.
    // The completion handler owns its sender and borrows no window state.
    unsafe {
        webview
            .CookieManager()
            .and_then(|manager| manager.GetCookies(&address, &handler))
            .map_err(|_| UNAVAILABLE)?;
    }
    let cookies = wait_with_pump(receive).map_err(|_| UNAVAILABLE)??;
    if !visible() {
        return Err("source.conflict".into());
    }
    Ok(cookies)
}

fn read_list(list: ICoreWebView2CookieList) -> Result<Vec<ChallengeCookie>, &'static str> {
    let mut count = 0;
    // SAFETY: the list is owned for the duration of this callback and the
    // count is a valid out parameter. Never allocate an unbounded result.
    unsafe { list.Count(&mut count) }.map_err(|_| UNAVAILABLE)?;
    if count > MAX_COOKIES {
        return Err("source.limit");
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| UNAVAILABLE)?
        .as_secs() as i64;
    let mut result = Vec::with_capacity(count as usize);
    for index in 0..count {
        // SAFETY: the index belongs to this exact GetCookies result.
        let cookie = unsafe { list.GetValueAtIndex(index) }.map_err(|_| UNAVAILABLE)?;
        if let Some(entry) = read_cookie(&cookie, now)? {
            result.push(entry);
        }
    }
    Ok(result)
}

fn expiry(session: bool, seconds: f64) -> Result<Option<i64>, &'static str> {
    if session {
        return Ok(None);
    }
    if !seconds.is_finite() || !(0.0..=253_402_300_799.0).contains(&seconds) {
        return Err(UNAVAILABLE);
    }
    // Round down rather than extending the lifetime of a persistent cookie.
    Ok(Some(seconds.floor() as i64))
}

fn read_cookie(
    cookie: &ICoreWebView2Cookie,
    now: i64,
) -> Result<Option<ChallengeCookie>, &'static str> {
    let mut secure = BOOL::default();
    let mut session = BOOL::default();
    let mut expires = 0.0;
    // SAFETY: all getters run on the callback thread with valid out pointers.
    let flags = unsafe {
        cookie
            .IsSecure(&mut secure)
            .and_then(|()| cookie.IsSession(&mut session))
            .and_then(|()| cookie.Expires(&mut expires))
    };
    flags.map_err(|_| UNAVAILABLE)?;
    let expires_at_unix = expiry(session.as_bool(), expires)?;
    if expires_at_unix.is_some_and(|deadline| deadline <= now) {
        return Ok(None);
    }

    let text = |get: unsafe fn(&ICoreWebView2Cookie, *mut PWSTR) -> windows_core::Result<()>| {
        let mut value = PWSTR::null();
        // SAFETY: each getter returns one COM-allocated string. take_pwstr
        // takes ownership immediately, including when a later getter fails.
        unsafe { get(cookie, &mut value) }.map_err(|_| UNAVAILABLE)?;
        Ok::<_, &'static str>(take_pwstr(value))
    };
    let domain = text(ICoreWebView2Cookie::Domain)?;
    let path = text(ICoreWebView2Cookie::Path)?;
    if domain.is_empty() || !path.starts_with('/') {
        return Err(UNAVAILABLE);
    }
    let mut entry = normalize_cookie(
        text(ICoreWebView2Cookie::Name)?,
        text(ICoreWebView2Cookie::Value)?,
        Some(domain),
        Some(path),
        Some(secure.as_bool()),
        "",
    );
    if let Some(entry) = &mut entry {
        entry.expires_at_unix = expires_at_unix;
    }
    Ok(entry)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_visible_https_document_can_request_cookies() {
        let page = "https://reader.example/books/1?edition=en";
        assert!(current_page(page, page));
        for other in [
            "",
            "about:blank",
            "http://reader.example/books/1?edition=en",
            "https://reader.example/books/2?edition=en",
            "https://reader.example/books/1?edition=fr",
            "https://api.reader.example/books/1?edition=en",
            "https://reader.example/books/1?edition=en\0",
        ] {
            assert!(!current_page(other, page));
        }
    }

    #[test]
    fn persistent_cookie_expiry_never_becomes_a_session_cookie() {
        assert_eq!(expiry(true, -1.0), Ok(None));
        assert_eq!(expiry(false, 1700000000.9), Ok(Some(1700000000)));
        assert_eq!(expiry(false, 0.0), Ok(Some(0)));
        for invalid in [-1.0, f64::NAN, f64::INFINITY, f64::MAX] {
            assert!(expiry(false, invalid).is_err());
        }
    }
}
