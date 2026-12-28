//! Authorized, foreground AJAX reads. The host owns the session and CSRF value.
//! Declare HTTP_V2, COOKIES and CSRF. An older host can still serve separate
//! anonymous operations. Never retry this request over a legacy transport.
use super::Response;
use serde::Serialize;

/// Fixed, host-controlled protections. Neither variant accepts a cookie name
/// or value from the guest, and neither returns the bootstrap page.
#[derive(Clone, Copy, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Csrf {
    /// Include the page's CSRF token as csrfmiddlewaretoken in a GET query.
    Query,
    /// Require a valid provider-issued csrftoken in the approved jar.
    Cookie,
}

#[derive(Serialize)]
pub struct SessionGet<'a> {
    pub page: &'a str,
    pub url: &'a str,
    pub csrf: Csrf,
}

#[derive(Serialize)]
struct Envelope<'a> {
    op: &'static str,
    version: u32,
    request: &'a SessionGet<'a>,
}

impl SessionGet<'_> {
    fn envelope(&self) -> Envelope<'_> {
        Envelope {
            op: "session_get",
            version: 1,
            request: self,
        }
    }

    /// Fetch the public page and its protected response on the same approved
    /// HTTPS origin, without redirects. Only the final response is returned.
    pub fn send(&self) -> Result<Response, String> {
        if self.page.len() > 4096 || self.url.len() > 4096 {
            return Err("source.limit".into());
        }
        super::super::exchange(&self.envelope())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::request::Request;

    #[test]
    fn separate_envelope_keeps_legacy_hosts_and_ordinary_reads_anonymous() {
        let page = "https://fiction.test/work/6";
        let url = "https://fiction.test/list?page=3";
        let plain = Request::get(page);
        assert!(!plain.use_cookies && !plain.bearer && !plain.allow_redirects);
        for (csrf, name) in [(Csrf::Query, "query"), (Csrf::Cookie, "cookie")] {
            let call = SessionGet { page, url, csrf };
            let wire = serde_json::to_value(call.envelope()).expect("wire format");
            assert_eq!(
                wire,
                serde_json::json!({
                    "op":"session_get", "version":1,
                    "request":{"page":page,"url":url,"csrf":name}
                })
            );
            assert!(wire.get("url").is_none());
        }
    }
}
