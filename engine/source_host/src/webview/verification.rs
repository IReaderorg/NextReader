//! Foreground HTTP verification is distinct from a rendered document.
//! A guest cannot supply the redirect, choose a cookie destination or see
//! the returned browser state.
use super::handoff::destination;
use crate::cookies::{CookieJar, StoredCookie};
use crate::policy::NetworkPolicy;
use omnira_source_sdk::protocol::{HostHttpRequest, HostHttpResponse};
use url::Url;

const DENIED: &str = "source.permission";

fn related(site: &Url, api: &Url) -> bool {
    if site.origin() == api.origin() {
        return true;
    }
    let (Some(site_name), Some(api_name)) = (site.domain(), api.domain()) else {
        return false;
    };
    site.port_or_known_default() == api.port_or_known_default()
        && api_name.split_once('.').is_some_and(|(label, parent)| {
            !label.is_empty() && parent == site_name && site_name.contains('.')
        })
}

/// Only a real, unfollowed redirect from a cookie-enabled foreground GET
/// is eligible. The guest still has to report verification for this read.
pub(crate) fn verification_page(
    policy: &NetworkPolicy,
    req: &HostHttpRequest,
    reply: &HostHttpResponse,
) -> Option<String> {
    if !req.use_cookies
        || req.allow_redirects
        || !req.method.eq_ignore_ascii_case("GET")
        || req.body.is_some()
        || !matches!(reply.status, 301 | 302 | 303 | 307 | 308)
    {
        return None;
    }
    let api = policy.validate_cached_url(&req.url, false).ok()?;
    if reply.final_url != api.as_str() {
        return None;
    }
    let mut locations = reply
        .headers
        .iter()
        .filter(|(key, _)| key.eq_ignore_ascii_case("location"));
    let page = crate::http::redirect_target(&api, locations.next()?.1).ok()?;
    if locations.next().is_some() || page.fragment().is_some() || !related(&page, &api) {
        return None;
    }
    policy.validate_cached_url(page.as_str(), false).ok()?;
    destination(page.as_str()).ok()?;
    Some(page.into())
}

/// The requesting origin has already been checked against the selected
/// installation, the interrupted operation and the user's visible review.
/// Preserve browser path and expiry. A host-only cookie cannot authorize a
/// subdomain, even one in the same source's grant list.
pub fn verification_cookies(
    url: &str,
    final_url: &str,
    requester: &str,
    mut cookies: Vec<StoredCookie>,
) -> Result<CookieJar, String> {
    let page = destination(url)?;
    let current = destination(final_url)?;
    let api = destination(requester)?;
    if page.origin() != current.origin()
        || !related(&page, &api)
        || api.origin().ascii_serialization() != requester
        || cookies.len() > 128
    {
        return Err(DENIED.into());
    }
    if api.origin() != page.origin() {
        let parent = page.domain().ok_or(DENIED)?;
        cookies.retain(|c| {
            c.secure
                && !c.name.starts_with("__Host-")
                && c.domain
                    .strip_prefix('.')
                    .is_some_and(|name| name.eq_ignore_ascii_case(parent))
        });
    }
    super::session_cookies(url, final_url, cookies).map(|(_, jar)| jar)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_declared_parent_can_verify_a_foreground_api_redirect() {
        let mut req = HostHttpRequest::get("https://api.books.example/v1/items?page=4");
        req.use_cookies = true;
        req.allow_redirects = false;
        let mut reply = HostHttpResponse {
            status: 307,
            final_url: req.url.clone(),
            body: String::new(),
            headers: [("Location".into(), "https://books.example/check".into())].into(),
        };
        let mut policy = NetworkPolicy::strict(vec!["https://api.books.example".into()]);
        assert!(verification_page(&policy, &req, &reply).is_none());
        policy.approved_origins.push("https://books.example".into());
        assert_eq!(
            verification_page(&policy, &req, &reply).as_deref(),
            Some("https://books.example/check")
        );
        req.use_cookies = false;
        assert!(verification_page(&policy, &req, &reply).is_none());
        req.use_cookies = true;
        policy.approved_origins.push("https://other.example".into());
        for bad in [
            "https://other.example/login",
            "https://books.example/check?token=private",
            "https://books.example:8443/check",
            "http://books.example/check",
        ] {
            reply.headers.insert("Location".into(), bad.into());
            assert!(verification_page(&policy, &req, &reply).is_none());
        }
    }

    #[test]
    fn website_host_only_credentials_never_reach_an_api() {
        let site = "https://books.example/";
        let target = "https://api.books.example";
        let scoped = StoredCookie {
            name: "session".into(),
            value: "synthetic".into(),
            domain: "books.example".into(),
            path: "/".into(),
            secure: true,
            expires_at_unix: None,
        };
        assert!(verification_cookies(site, site, target, vec![scoped.clone()]).is_err());
        let mut shared = scoped.clone();
        shared.name = "reviewed".into();
        shared.domain = ".books.example".into();
        let jar = verification_cookies(site, site, target, vec![scoped, shared.clone()])
            .expect("reviewed scope");
        assert_eq!(
            jar.cookie_header(&Url::parse(target).expect("api"))
                .as_deref(),
            Some("reviewed=synthetic")
        );
        assert!(
            verification_cookies(site, "https://other.example/", target, vec![shared.clone()])
                .is_err()
        );
        assert!(
            verification_cookies(
                site,
                site,
                "https://app.api.books.example",
                vec![shared.clone()]
            )
            .is_err()
        );
        shared.expires_at_unix = Some(1);
        assert!(verification_cookies(site, site, target, vec![shared]).is_err());
    }
}
