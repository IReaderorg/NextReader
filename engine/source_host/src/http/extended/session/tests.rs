use super::*;
use crate::capabilities::{Capability, negotiate};
use crate::http::{Access, Contract, HttpTransport, Schedule};
use crate::runtime::ExecutionLimits;
use serde_json::json;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{Duration, Instant};

const ORIGIN: &str = "https://fiction.test";
const PAGE: &str = "https://fiction.test/books/13";
const URL: &str = "https://fiction.test/read/list?page=2";
const FORM: &str = "synthetic_CSRF_field_x";
const SCOPE: &str = "fixture-digest";

#[derive(Default)]
struct Offline {
    jar: Jar,
    calls: AtomicUsize,
    revoked: AtomicBool,
    at: usize,
    redirect: bool,
    echo: bool,
    expired: bool,
    login: bool,
    no_grant: bool,
    background: bool,
}

impl Access for Offline {
    fn session_prompt(&self, id: &str, digest: &str, origin: &str) -> bool {
        self.login && self.cookies(id, digest, origin).is_some()
    }

    fn foreground(&self) -> bool {
        !self.background
    }

    fn cookies(&self, id: &str, digest: &str, origin: &str) -> Option<Jar> {
        if self.no_grant
            || self.revoked.load(Ordering::Relaxed)
            || (id, digest, origin) != ("books", SCOPE, ORIGIN)
        {
            return None;
        }
        Some(self.jar.clone())
    }
}

impl HttpTransport for Offline {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        _timeout: Duration,
        _max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        let hop = self.calls.fetch_add(1, Ordering::Relaxed) + 1;
        assert!(hop <= 2);
        assert_eq!(method, "GET");
        assert!(body.is_none());
        assert_eq!(url.origin().ascii_serialization(), ORIGIN);
        let field = |name: &str| {
            headers
                .iter()
                .find(|(k, _)| k == name)
                .map(|(_, v)| v.as_str())
        };
        assert!(field("authorization").is_none());
        if hop == self.at {
            self.revoked.store(true, Ordering::Relaxed);
        }
        if self.redirect {
            return Ok(RawHttpResponse {
                status: 302,
                headers: vec![("location".into(), "https://other.test/".into())],
                body: Vec::new(),
            });
        }
        if hop == 1 {
            assert_eq!(url.as_str(), PAGE);
            assert!(field("cookie").is_none());
            let age = if self.expired { 0 } else { 60 };
            return Ok(RawHttpResponse {
                status: 200,
                headers: vec![
                    ("content-type".into(), "text/html; charset=utf-8".into()),
                    (
                        "set-cookie".into(),
                        format!("csrftoken=synthetic-session; Secure; Path=/read; Max-Age={age}"),
                    ),
                ],
                body: format!(r#"<script>window.CSRF_TOKEN = "{FORM}";</script>"#).into_bytes(),
            });
        }
        assert_eq!(field("cookie"), Some("csrftoken=synthetic-session"));
        assert_eq!(field("referer"), Some(PAGE));
        assert_eq!(field("x-requested-with"), Some("XMLHttpRequest"));
        if url.path() == "/read/list" {
            assert_eq!(
                url.query(),
                Some(format!("page=2&csrfmiddlewaretoken={FORM}").as_str())
            );
        } else {
            assert_eq!(url.as_str(), "https://fiction.test/read/chapter/8");
        }
        Ok(RawHttpResponse {
            status: if self.login { 419 } else { 200 },
            headers: vec![("content-type".into(), "text/plain".into())],
            body: if self.echo {
                FORM.as_bytes().to_vec()
            } else {
                b"public".to_vec()
            },
        })
    }
}

fn declarations() -> Vec<Capability> {
    [
        ("host.http", 2),
        ("host.http.cookies", 1),
        ("host.http.csrf", 1),
    ]
    .into_iter()
    .map(|(id, version)| Capability {
        id: id.into(),
        version,
        required: false,
    })
    .collect()
}

impl Offline {
    fn run(&self, url: &str, mode: &str, budget: u32) -> Result<String, String> {
        let wire =
            json!({"op":"session_get","version":1,"request":{"page":PAGE,"url":url,"csrf":mode}});
        let features = negotiate(declarations())?;
        let mut requests = 0;
        let mut exec = Execution {
            contract: &Contract::new("books".into(), Some(SCOPE), &features),
            access: Some(self),
            transport: self,
            schedule: &Schedule::default(),
            policy: &NetworkPolicy::for_local_test(vec![
                ORIGIN.into(),
                "https://other.test".into(),
            ]),
            limits: &ExecutionLimits {
                max_requests: budget,
                ..ExecutionLimits::default()
            },
            started: Instant::now(),
            cancelled: &AtomicBool::new(false),
            requests: &mut requests,
            read_retries: &mut 0,
        };
        let response = exec.dispatch(wire.to_string().as_bytes())?;
        serde_json::to_string(&response).map_err(|_| INVALID.into())
    }
}

#[test]
fn a_reviewed_expiry_can_only_open_the_original_public_page() {
    use crate::webview::parse_webview_required;
    let host = Offline {
        login: true,
        ..Default::default()
    };
    let error = host.run(URL, "query", 2).expect_err("interactive request");
    let challenge = parse_webview_required(&error).expect("approved handoff");
    assert_eq!(challenge.url, PAGE);
    assert!(challenge.wait_selector.is_none() && challenge.timeout_ms.is_none());
    assert!(!error.contains(FORM) && !error.contains("session="));
    assert!(host.jar.lock().expect("unchanged").is_empty());

    let stale = Offline {
        login: true,
        at: 2,
        ..Default::default()
    };
    assert_eq!(stale.run(URL, "query", 2), Err(AUTH.into()));
}

#[test]
fn an_opt_in_guest_cannot_fall_back_to_the_legacy_browser_jar() {
    let all = negotiate(declarations()).expect("contracts");
    let skipped = all.restricted_to(|id, _| id != "host.http.cookies");
    for negotiated in [&all, &skipped] {
        assert!(Contract::new("books".into(), Some(SCOPE), negotiated).isolated_browser);
    }
    assert!(!Contract::new("legacy".into(), None, &Default::default()).isolated_browser);
}

#[test]
fn optional_session_reads_are_atomic_and_never_return_private_fields() {
    for (mode, url) in [
        ("query", URL),
        ("cookie", "https://fiction.test/read/chapter/8"),
    ] {
        let host = Offline::default();
        let text = host.run(url, mode, 2).expect("approved two-hop read");
        assert_eq!(host.calls.load(Ordering::Relaxed), 2);
        assert!(text.contains("public"));
        for secret in [
            FORM,
            "synthetic-session",
            "csrfmiddlewaretoken",
            "?page=",
            "<script>",
        ] {
            assert!(!text.contains(secret));
        }
        assert!(!host.jar.lock().expect("session").is_empty());
    }
}

#[test]
fn unsupported_or_unauthorized_operations_stop_before_any_request() {
    for omit in ["host.http", "host.http.cookies"] {
        let report =
            negotiate(declarations().into_iter().filter(|cap| cap.id != omit)).expect("optional");
        assert!(report.skipped.iter().any(|cap| cap.id == "host.http.csrf"));
    }
    for (host, url, cap) in [
        (Offline::default(), "https://other.test/read", 2),
        (
            Offline::default(),
            "https://fiction.test/read?%63srfmiddlewaretoken=bogus",
            2,
        ),
        (
            Offline {
                background: true,
                ..Default::default()
            },
            URL,
            2,
        ),
        (
            Offline {
                no_grant: true,
                ..Default::default()
            },
            URL,
            2,
        ),
        (Offline::default(), URL, 1),
    ] {
        assert!(host.run(url, "query", cap).is_err());
        assert_eq!(host.calls.load(Ordering::Relaxed), 0);
    }
}

#[test]
fn expiry_redirect_echo_and_revocation_discard_both_responses() {
    for (host, hops, code) in [
        (
            Offline {
                expired: true,
                ..Default::default()
            },
            1,
            AUTH,
        ),
        (
            Offline {
                redirect: true,
                ..Default::default()
            },
            1,
            AUTH,
        ),
        (
            Offline {
                echo: true,
                ..Default::default()
            },
            2,
            AUTH,
        ),
        (
            Offline {
                at: 1,
                ..Default::default()
            },
            1,
            PERMISSION,
        ),
        (
            Offline {
                at: 2,
                ..Default::default()
            },
            2,
            PERMISSION,
        ),
    ] {
        assert_eq!(host.run(URL, "query", 2), Err(code.into()));
        assert_eq!(host.calls.load(Ordering::Relaxed), hops);
        assert!(host.jar.lock().expect("original grant").is_empty());
    }
}
