use super::*;
use crate::capabilities::{Capability, negotiate};
use crate::cookies::CookieJar;
use crate::http::{Contract, Execution, HttpTransport};
use crate::runtime::ExecutionLimits;
use omnira_source_sdk::protocol::HostHttpRequest;
use std::sync::atomic::{AtomicUsize, Ordering};

const SITE: &str = "https://books.example.test";

struct Fixture {
    sent: AtomicUsize,
    reply: RawHttpResponse,
}

impl Fixture {
    fn response(status: u16) -> Self {
        Self {
            sent: AtomicUsize::new(0),
            reply: RawHttpResponse {
                status,
                headers: vec![],
                body: vec![],
            },
        }
    }
}

impl HttpTransport for Fixture {
    fn offline_replay(&self) -> bool {
        true
    }
    fn send_once(
        &self,
        _: &Url,
        _: &str,
        _: &[(String, String)],
        _: Option<&[u8]>,
        _: Duration,
        _: usize,
    ) -> Result<RawHttpResponse, String> {
        self.sent.fetch_add(1, Ordering::Relaxed);
        Ok(self.reply.clone())
    }
}

#[test]
fn one_host_retry_policy_does_not_stack_with_an_explicit_v2_budget() {
    let features = negotiate([Capability {
        id: "host.http".into(),
        version: 2,
        required: false,
    }])
    .expect("contract");
    let fixture = Fixture::response(502);
    let mut automatic = READ_RETRIES;
    let mut requests = 0;
    let mut execution = Execution {
        contract: &Contract::new("fixture".into(), Some("digest"), &features),
        access: None,
        transport: &fixture,
        schedule: &Schedule::default(),
        policy: &NetworkPolicy::strict(vec![SITE.into()]),
        limits: &ExecutionLimits::default(),
        started: Instant::now(),
        cancelled: &AtomicBool::new(false),
        requests: &mut requests,
        read_retries: &mut automatic,
    };
    let wire = |retries| {
        serde_json::json!({
            "op": "request", "version": 2,
            "request": { "url": format!("{SITE}/book"), "retries": retries }
        })
        .to_string()
    };
    execution
        .dispatch(wire(1).as_bytes())
        .expect("guest observes final 502");
    assert_eq!(fixture.sent.load(Ordering::Relaxed), 2);
    execution
        .dispatch(wire(0).as_bytes())
        .expect("automatic read recovery");
    assert_eq!(fixture.sent.load(Ordering::Relaxed), 5);
    execution
        .dispatch(wire(0).as_bytes())
        .expect("budget already consumed");
    assert_eq!(requests, 6);
    assert_eq!(fixture.sent.load(Ordering::Relaxed), 6);
}

#[test]
fn permanent_failures_challenges_writes_and_exhausted_budgets_are_not_retried() {
    for (method, status, max_requests, challenge) in [
        ("GET", 401, 4, false),
        ("GET", 403, 4, false),
        ("GET", 404, 4, false),
        ("POST", 503, 4, false),
        ("PUT", 502, 4, false),
        ("GET", 503, 1, false),
        ("GET", 503, 4, true),
        ("GET", 429, 4, false),
    ] {
        let mut fixture = Fixture::response(status);
        if challenge {
            fixture.reply.body = b"<title>Just a moment...</title>".to_vec();
        }
        let mut request = HostHttpRequest::get(format!("{SITE}/chapter"));
        request.method = method.into();
        let schedule = Schedule::default();
        let mut requests = 1;
        let mut budget = READ_RETRIES;
        let control = ReadRetry {
            schedule: &schedule,
            deadline: Instant::now() + Duration::from_secs(3),
            cancelled: &AtomicBool::new(false),
            requests: &mut requests,
            max_requests,
            budget: &mut budget,
            min_interval: Duration::ZERO,
        };
        let response = HttpBroker::new(
            &fixture,
            &NetworkPolicy::strict(vec![SITE.into()]),
            &mut CookieJar::new(),
        )
        .execute_read(&request, Some(control))
        .expect("single request");
        assert_eq!(response.status, status);
        assert_eq!(requests, 1);
        assert_eq!(fixture.sent.load(Ordering::Relaxed), 1);
    }
    for error in [
        "source.permission",
        "source.limit",
        "source.invalid_response",
        "source.authentication",
        "source.verification",
        "source.cancelled",
        "source.expired",
        "source.unsupported",
        "source.rate_limited",
    ] {
        assert!(matches!(
            failure(&Err(error.into())).expect("known error"),
            Failure::Other
        ));
    }
}

#[test]
fn retry_after_honors_seconds_or_http_dates_and_invalid_values_defer() {
    let now = OffsetDateTime::from_unix_timestamp(1_704_067_200).expect("2024-01-01");
    assert_eq!(retry_after(Some(" 120 "), now), 120);
    assert_eq!(retry_after(Some("Mon, 01 Jan 2024 00:03:00 GMT"), now), 180);
    assert_eq!(retry_after(Some("-50"), now), 60);
    assert_eq!(retry_after(None, now), 60);
    let mut response = Fixture::response(503).reply;
    response.headers.push(("Retry-After".into(), "300".into()));
    assert!(matches!(
        failure(&Ok(response)).expect("valid"),
        Failure::Limited(300)
    ));
}

#[test]
fn cancellation_or_an_expiring_deadline_does_not_spend_an_attempt() {
    let cancelled = AtomicBool::new(false);
    let mut budget = READ_RETRIES;
    let mut attempts = 0;
    assert!(
        !wait(
            &mut attempts,
            0,
            &mut budget,
            Instant::now() + Duration::from_millis(50),
            &cancelled
        )
        .expect("budget")
    );
    // Both threads are ready before either can enter the backoff. A slow
    // worker start under load must not outrun an arbitrary sleeping helper.
    let ready = std::sync::Barrier::new(2);
    std::thread::scope(|scope| {
        let sleeping = scope.spawn(|| {
            ready.wait();
            pause(
                Duration::from_secs(10),
                Instant::now() + Duration::from_secs(15),
                &cancelled,
            )
        });
        ready.wait();
        cancelled.store(true, Ordering::Release);
        assert_eq!(
            sleeping.join().expect("sleeping worker").err().as_deref(),
            Some("source.cancelled")
        );
        assert_eq!(
            wait(
                &mut attempts,
                0,
                &mut budget,
                Instant::now() + Duration::from_secs(3),
                &cancelled
            )
            .err()
            .as_deref(),
            Some("source.cancelled")
        );
    });
    assert_eq!(budget, READ_RETRIES);
    assert_eq!(attempts, 0);
}
