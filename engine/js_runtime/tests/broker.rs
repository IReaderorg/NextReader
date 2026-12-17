use nextreader_js_runtime::*;
use std::collections::BTreeMap;

#[derive(Default)]
struct Fixture {
    requests: Vec<Request>,
}

impl Broker for Fixture {
    fn fetch(&mut self, req: Request, policy: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        assert!(!policy.cancellation.is_cancelled());
        assert!(policy.max_bytes > 0);
        self.requests.push(req);
        Ok(Response {
            status: 200,
            headers: BTreeMap::from([
                ("Content-Type".to_owned(), "application/json".to_owned()),
                ("Set-Cookie".to_owned(), "session=hidden".to_owned()),
            ]),
            body: r#"{"name":"Lantern","path":"key/4"}"#.to_owned(),
        })
    }
}

const MODULE: &str = r#"
  exports.default = {
    id: 'fixture',
    async searchNovels(q, page) {
      const headers = new Headers({'Accept':'application/json','Cookie':'ignored','Host':'ignored'});
      const res = await fetch(q, {headers});
      if (!res.ok || res.status !== 200 || res.url !== q ||
          res.headers.get('content-type') !== 'application/json' || res.headers.has('set-cookie')) {
        throw Error('bad response');
      }
      return [await res.json()];
    }
  };
  module.exports = this;
"#;

fn query(
    module: &str,
    term: &str,
    grants: &[&str],
    broker: &mut Fixture,
) -> Result<Output, RuntimeError> {
    let plugin = Plugin {
        id: "fixture",
        script: module,
        approved_origins: grants,
    };
    execute(
        &plugin,
        Operation::Search { term, page: 1 },
        &Limits::default(),
        &Cancellation::default(),
        broker,
    )
}

#[test]
fn consent_required_before_host_fetch_and_retry_uses_scoped_headers() {
    let mut host = Fixture::default();
    let url = "https://books.example.org/find?q=a%20b";
    assert_eq!(
        query(MODULE, url, &[], &mut host),
        Err(RuntimeError::OriginRequired(
            "https://books.example.org".into()
        ))
    );
    assert!(host.requests.is_empty());
    let result = query(MODULE, url, &["https://books.example.org"], &mut host);
    assert_eq!(
        result,
        Ok(Output::Books(vec![Book {
            name: "Lantern".into(),
            path: "key/4".into(),
            cover: None
        }]))
    );
    assert_eq!(host.requests.len(), 1);
    assert_eq!(host.requests[0].url, url);
    assert_eq!(host.requests[0].method, Method::Get);
    assert_eq!(
        host.requests[0].headers,
        BTreeMap::from([("accept".into(), "application/json".into())])
    );
}

#[test]
fn non_https_and_non_domain_targets_cannot_reach_the_broker() {
    let mut host = Fixture::default();
    for url in [
        "file:///local",
        "http://public.example.org",
        "https://localhost/",
        "https://127.0.0.1/",
        "https://[::1]/",
        "https://a.internal/",
        "https://x.example.org:8080/",
        "https://user:pass@x.example.org",
    ] {
        assert_eq!(
            query(MODULE, url, &[], &mut host),
            Err(RuntimeError::InvalidRequest)
        );
    }
    assert!(host.requests.is_empty());
}

const POST: &str = r#"
exports.default = {
  id: "fixture",
  async parseChapter(path) {
    const responses = await Promise.all([1, 2].map(async page => {
      const init = {
        method: 'POST',
        body: new URLSearchParams({page, path}).toString(),
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept-Encoding':'gzip', 'Connection':'keep-alive', 'Authorization':'ignored'
        }
      };
      const response = await fetch('https://books.example.org/parts', init);
      return await response.text();
    }));
    return responses.join(' / ');
  },
};
"#;

struct Parts {
    counter: usize,
    status: u16,
    cancel: bool,
}

impl Default for Parts {
    fn default() -> Self {
        Self {
            counter: 0,
            status: 200,
            cancel: false,
        }
    }
}

impl Broker for Parts {
    fn fetch(&mut self, req: Request, policy: FetchPolicy<'_>) -> Result<Response, BrokerError> {
        self.counter += 1;
        assert_eq!(req.method, Method::Post);
        assert_eq!(
            req.body,
            Some(format!("page={}&path=test+key", self.counter))
        );
        assert_eq!(
            req.headers,
            BTreeMap::from([(
                "content-type".into(),
                "application/x-www-form-urlencoded".into()
            )])
        );
        if self.cancel {
            policy.cancellation.cancel();
        }
        Ok(Response {
            status: self.status,
            headers: BTreeMap::new(),
            body: format!("part{}", self.counter),
        })
    }
}

fn parts(host: &mut Parts, limits: Limits) -> Result<Output, RuntimeError> {
    let plugin = Plugin {
        id: "fixture",
        script: POST,
        approved_origins: &["https://books.example.org"],
    };
    execute(
        &plugin,
        Operation::Chapter { path: "test key" },
        &limits,
        &Cancellation::default(),
        host,
    )
}

#[test]
fn promise_all_preserves_order_and_aggregate_budgets() {
    assert_eq!(
        parts(&mut Parts::default(), Limits::default()),
        Ok(Output::Chapter("part1 / part2".into()))
    );
    let mut host = Parts::default();
    assert_eq!(
        parts(
            &mut host,
            Limits {
                requests: 1,
                ..Limits::default()
            }
        ),
        Err(RuntimeError::RequestLimit)
    );
    assert_eq!(host.counter, 1);
    assert_eq!(
        parts(
            &mut Parts::default(),
            Limits {
                transfer_bytes: 9,
                ..Limits::default()
            }
        ),
        Err(RuntimeError::ResponseTooLarge)
    );
    assert_eq!(
        parts(
            &mut Parts::default(),
            Limits {
                response_bytes: 4,
                ..Limits::default()
            }
        ),
        Err(RuntimeError::ResponseTooLarge)
    );
    let mut blocked = Parts::default();
    assert_eq!(
        parts(
            &mut blocked,
            Limits {
                request_bytes: 8,
                ..Limits::default()
            }
        ),
        Err(RuntimeError::RequestTooLarge)
    );
    assert_eq!(blocked.counter, 0);
}

#[test]
fn declines_redirects_and_checks_cancellation_after_io() {
    let mut redirect = Parts {
        status: 302,
        ..Parts::default()
    };
    assert_eq!(
        parts(&mut redirect, Limits::default()),
        Err(RuntimeError::InvalidResponse)
    );
    assert_eq!(redirect.counter, 1);
    let mut cancelled = Parts {
        cancel: true,
        ..Parts::default()
    };
    assert_eq!(
        parts(&mut cancelled, Limits::default()),
        Err(RuntimeError::Cancelled)
    );
    assert_eq!(cancelled.counter, 1);
}

#[test]
fn granting_a_site_does_not_approve_subdomains_or_neighboring_origins() {
    let mut host = Fixture::default();
    for name in [
        "other.example.org",
        "books.example.org.example.net",
        "sub.books.example.org",
    ] {
        let origin = format!("https://{name}");
        assert_eq!(
            query(
                MODULE,
                &format!("{origin}/"),
                &["https://books.example.org"],
                &mut host
            ),
            Err(RuntimeError::OriginRequired(origin))
        );
    }
    assert_eq!(
        query(
            MODULE,
            "https://books.example.org/",
            &["https://books.example.org/path"],
            &mut host
        ),
        Err(RuntimeError::InvalidInput)
    );
    assert!(host.requests.is_empty());
}
