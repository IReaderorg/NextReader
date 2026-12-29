use super::super::{Arc, NetworkPolicy, Url};
use super::*;
use crate::{http::Access, runtime::playback::provider};
use omnira_source_sdk::content::PlaybackContext;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

const SITE: &str = "https://service.example.org";
const KEY: &str = "links.v1.builtin.service.movie.test";
const BOOT: &str = "/token?realm=de";
const SUBMIT: &str = "/playback/session";
const TOKEN: &str = "offline-original";

fn selected(approved: Arc<AtomicBool>) -> Result<PlaybackSession, String> {
    PlaybackSession::new(
        "example",
        "sha",
        KEY,
        SITE,
        PlaybackContext::default(),
        None,
    )?
    .with_exchange(
        PlaybackExchange {
            bootstrap: BOOT.into(),
            field: "data.token".into(),
            submit: SUBMIT.into(),
        },
        Arc::new(move || approved.load(Ordering::Acquire)),
    )
}

struct Stub {
    replies: Vec<(u16, &'static str)>,
    called: AtomicUsize,
}

impl HttpTransport for Stub {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        _: Option<&[u8]>,
        _: Duration,
        max: usize,
    ) -> Result<RawHttpResponse, String> {
        let index = self.called.fetch_add(1, Ordering::Relaxed);
        let bearer = headers
            .iter()
            .find(|(name, _)| name.eq_ignore_ascii_case("authorization"));
        if index == 0 {
            assert_eq!(url.as_str(), format!("{SITE}{BOOT}"));
            assert_eq!(method, "GET");
            assert!(bearer.is_none());
            assert!(max <= 65536);
        } else {
            assert_eq!(url.as_str(), format!("{SITE}{SUBMIT}"));
            assert_eq!(method, "POST");
            assert_eq!(
                bearer.map(|(_, v)| v.as_str()),
                Some("Bearer offline-original")
            );
        }
        let (status, body) = self.replies[index];
        Ok(RawHttpResponse {
            status,
            headers: vec![
                ("Content-Type".into(), "application/json".into()),
                ("Set-Cookie".into(), format!("secret={TOKEN}")),
            ],
            body: body.as_bytes().to_vec(),
        })
    }
}

fn transport(
    session: &PlaybackSession,
    replies: Vec<(u16, &'static str)>,
) -> Arc<dyn HttpTransport> {
    provider(
        Arc::new(Stub {
            replies,
            called: AtomicUsize::new(0),
        }),
        &NetworkPolicy::strict(vec![SITE.into()]),
        Arc::new(AtomicBool::new(false)),
        Some(session.clone()),
        false,
    )
    .expect("reviewed provider")
}

fn send(pipe: &dyn HttpTransport, path: &str, post: bool) -> Result<RawHttpResponse, String> {
    let mut headers = vec![
        ("user-agent".into(), "Omnira/1".into()),
        ("accept-encoding".into(), "identity".into()),
    ];
    if post {
        headers.push(("content-type".into(), "application/json".into()));
    }
    pipe.send_once(
        &Url::parse(&format!("{SITE}{path}")).expect("url"),
        if post { "POST" } else { "GET" },
        &headers,
        post.then_some(br#"{"videoId":123}"#.as_slice()),
        Duration::from_secs(1),
        524288,
    )
}

const OK: &str = r#"{"data":{"token":"offline-original"}}"#;

#[test]
fn bootstrap_and_reply_are_isolated_from_media_and_cannot_be_replayed() {
    let grant = Arc::new(AtomicBool::new(true));
    let session = selected(grant).expect("exchange");
    let pipe = transport(
        &session,
        vec![(200, OK), (200, r#"{"data":{"streaming":[]}}"#)],
    );
    let first = send(pipe.as_ref(), BOOT, false).expect("bootstrap");
    assert_eq!(first.body, b"{}");
    assert_eq!(first.headers.len(), 1);
    assert!(session.allow_write("example", "sha", SITE, "POST"));
    assert!(!session.allow_write("example", "other", SITE, "POST"));
    assert!(!session.allow_write("example", "sha", SITE, "PUT"));
    assert!(!session.allow_write("example", "sha", "https://other.test", "POST"));
    let second = send(pipe.as_ref(), SUBMIT, true).expect("approved request");
    assert_eq!(second.body, br#"{"data":{"streaming":[]}}"#);
    assert!(
        session
            .media_headers(&Url::parse(SITE).expect("media"))
            .expect("headers")
            .is_empty()
    );
    assert!(send(pipe.as_ref(), SUBMIT, true).is_err());
    assert!(send(pipe.as_ref(), BOOT, false).is_err());
}

#[test]
fn abandoned_bootstrap_cannot_outlive_its_resolver() {
    let session = selected(Arc::new(AtomicBool::new(true))).expect("approval");
    let pipe = transport(&session, vec![(200, OK)]);
    send(pipe.as_ref(), BOOT, false).expect("bootstrap");
    // A guest may stop after the first call. The media ticket can retain
    // the grant but must never retain an unspent service credential.
    drop(pipe);
    let state = session
        .exchange()
        .expect("exchange")
        .phase
        .lock()
        .expect("phase");
    assert!(matches!(*state, Phase::Spent));
}

#[test]
fn revoked_wrong_or_expired_requests_cannot_spend_a_service_credential() {
    let grant = Arc::new(AtomicBool::new(false));
    assert!(selected(grant.clone()).is_err());
    grant.store(true, Ordering::Release);
    let session = selected(grant.clone()).expect("exchange");
    let pipe = transport(&session, vec![(200, OK)]);
    assert!(send(pipe.as_ref(), "/token?realm=other", false).is_err());
    assert!(send(pipe.as_ref(), SUBMIT, true).is_err());
    send(pipe.as_ref(), BOOT, false).expect("bootstrap");
    assert!(send(pipe.as_ref(), "/other", true).is_err());
    grant.store(false, Ordering::Release);
    assert!(send(pipe.as_ref(), SUBMIT, true).is_err());
    assert!(!session.active());
    let old = Pending {
        token: Zeroizing::new(TOKEN.into()),
        issued: Instant::now() - Duration::from_secs(61),
    };
    assert!(old.authorization().is_err());
}

#[test]
fn protected_or_reflected_replies_never_expose_the_credential() {
    let selected_pipe = |replies| {
        transport(
            &selected(Arc::new(AtomicBool::new(true))).expect("exchange"),
            replies,
        )
    };
    for (status, body) in [
        (302, OK),
        (200, r#"{"data":{"token":"bad token"}}"#),
        (200, "{}"),
    ] {
        let pipe = selected_pipe(vec![(status, body)]);
        assert!(send(pipe.as_ref(), BOOT, false).is_err());
    }
    for body in [
        r#"{"url":"https://media.test/file?key=offline-original"}"#,
        r#"{"private":"offline\u002doriginal"}"#,
    ] {
        let pipe = selected_pipe(vec![(200, OK), (200, body)]);
        send(pipe.as_ref(), BOOT, false).expect("bootstrap");
        assert!(send(pipe.as_ref(), SUBMIT, true).is_err());
    }
    let pipe = selected_pipe(vec![(200, OK), (401, OK)]);
    send(pipe.as_ref(), BOOT, false).expect("bootstrap");
    let denial = send(pipe.as_ref(), SUBMIT, true).expect("denial");
    assert_eq!(denial.status, 401);
    assert_eq!(denial.body, b"{}");
}
