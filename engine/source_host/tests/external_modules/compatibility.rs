//! Run the same public host operations against two compiled ABI 1 modules.
//! No fixture has a network fallback. Keep guest bytes and headers out of panics.
use super::{
    BOOK, DETAILS, Pages, Release, expect_challenge, expect_code, filter, verified_fixture,
};
use omnira_source_host::{
    cookies::CookieJar,
    http::{HttpBroker, HttpTransport, RawHttpResponse},
    policy::NetworkPolicy,
    runtime::{SourceContext, WasmSourceHost},
    webview::{WebViewChallengeCache, WebViewFetcher, WebViewResult},
};
use omnira_source_sdk::protocol::{HostHttpRequest, HostWebViewRequest, SourceManifest};
use std::sync::{Arc, Mutex, atomic::Ordering};
use std::time::Duration;
use url::Url;

#[derive(PartialEq)]
enum Call {
    Get(String, Vec<(String, String)>, usize),
    WebView(HostWebViewRequest),
}

#[derive(Default)]
struct Fixture {
    pages: Pages,
    challenges: WebViewChallengeCache,
    calls: Mutex<Vec<Call>>,
}

impl WebViewFetcher for Fixture {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String> {
        self.calls
            .lock()
            .expect("trace")
            .push(Call::WebView(request.clone()));
        self.challenges.fetch(request)
    }
}

impl HttpTransport for Fixture {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        remaining: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        assert!(method == "GET" && body.is_none(), "expected a bodyless GET");
        // The remaining deadline depends on elapsed time. Compare all wire inputs.
        self.calls.lock().expect("trace").push(Call::Get(
            url.as_str().to_owned(),
            headers.to_vec(),
            max_bytes,
        ));
        let data = match (url.path(), url.query()) {
            (
                path @ ("/sort/most-popular" | "/sort/latest-release" | "/sort/latest-novel"),
                None,
            ) => format!("{BOOK}<a href='{path}/2'>Next</a>"),
            (
                "/sort/latest-release/chinese-novel"
                | "/sort/latest-release/japanese-novel"
                | "/sort/latest-release/english-novel",
                None,
            ) => BOOK.into(),
            ("/sort/most-popular/2", None) => return Ok(redirect("/page/2")),
            ("/chapter/redirect", None) => return Ok(redirect("https://denied.invalid/")),
            ("/page/2" | "/sort/latest-release/2" | "/sort/latest-novel/2", None) => {
                LAST_LIST.into()
            }
            ("/search", Some(query)) if query.ends_with("&page=2") => LAST_LIST.into(),
            ("/fixture-cover.gif", None) if url.host_str() == Some("fixture.invalid") => {
                return Ok(RawHttpResponse {
                    status: 200,
                    headers: vec![("content-type".into(), "image/gif".into())],
                    body: b"GIF89a".to_vec(),
                });
            }
            ("/novel/8", None) => format!("{EDITION}{DETAILS}"),
            ("/novel/edition", Some("ajax=chapters&page=1&pageSize=200")) => CHAPTERS.into(),
            ("/chapter/3", None) => PROSE.into(),
            ("/novel/malformed", None) => "<h1>Outside details</h1>".into(),
            ("/novel/malformed", Some("ajax=chapters&page=1&pageSize=200")) => "{".into(),
            _ => {
                return self
                    .pages
                    .send_once(url, method, headers, body, remaining, max_bytes);
            }
        };
        Ok(RawHttpResponse {
            status: 200,
            headers: vec![("content-type".into(), "text/html; charset=utf-8".into())],
            body: data.into_bytes(),
        })
    }
}

const LAST_LIST: &str = r#"<div class='ul-list1'><div class='li-row'>
<div class='pic'><img data-src='/art/9'></div>
<div class='txt'><a href='/novel/9' title=' Last '>...</a></div>
</div></div>"#;

const EDITION: &str = r#"<link rel='canonical' href='/novel/edition'>
<div class='m-book1'><div class='pic'><img data-src='/art/8'></div></div>
<span title='Genre'></span><span> A , B </span>
<span title='Status'></span><span>complete</span>"#;
const CHAPTERS: &str = r#"{"totalPage":1,
"html":"<li><a href='/chapter/3' title=' Part '>...</a></li><li></li><li><a href='/chapter/4'>Part</a></li>"}"#;
const PROSE: &str = "<div class='txt'><div id='article'><h4>  One  </h4>
<p>سطر</p><p>  </p><p>Two &amp; Three</p></div></div>";

fn redirect(target: &str) -> RawHttpResponse {
    RawHttpResponse {
        status: 302,
        headers: vec![("location".into(), target.into())],
        body: vec![],
    }
}

#[test]
fn legacy_requests_and_covers_identify_omnira_without_browser_metadata() {
    let fixture = Fixture::default();
    let origin = "https://fixture.invalid";
    let policy = NetworkPolicy::for_local_test(vec![origin.into()]);
    let mut cookies = CookieJar::new();
    let mut broker = HttpBroker::new(&fixture, &policy, &mut cookies);
    broker
        .execute(&HostHttpRequest::get(format!("{origin}/novel/8")))
        .expect("page");
    broker
        .fetch_cover(&format!("{origin}/fixture-cover.gif"))
        .expect("cover");

    let calls = fixture.calls.lock().expect("trace");
    let [Call::Get(_, page, _), Call::Get(_, cover, _)] = calls.as_slice() else {
        panic!("expected page and cover requests");
    };
    for headers in [page, cover] {
        let agents = headers
            .iter()
            .filter(|(name, _)| name.eq_ignore_ascii_case("user-agent"))
            .map(|(_, value)| value.as_str());
        assert!(agents.eq([omnira_source_host::http::DEFAULT_USER_AGENT]));
        assert!(headers.iter().all(|(name, _)| {
            !name.to_ascii_lowercase().starts_with("sec-")
                && !name.eq_ignore_ascii_case("upgrade-insecure-requests")
        }));
    }
    for header in ["accept", "accept-language"] {
        assert!(
            page.iter()
                .any(|(name, _)| name.eq_ignore_ascii_case(header))
        );
    }
}

struct Guest<'a> {
    wasm: &'a [u8],
    fixture: Arc<Fixture>,
    host: WasmSourceHost,
    ctx: SourceContext,
}

impl<'a> Guest<'a> {
    fn new(wasm: &'a [u8]) -> Self {
        let fixture = Arc::new(Fixture::default());
        let host = WasmSourceHost::new(fixture.clone(), fixture.clone());
        // Skip DNS only with this socket-free fixture. Start with no grants.
        let ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![]));
        Self {
            wasm,
            fixture,
            host,
            ctx,
        }
    }

    fn trace(&self) -> Vec<Call> {
        std::mem::take(&mut *self.fixture.calls.lock().expect("trace"))
    }

    fn manifest(&mut self) -> SourceManifest {
        self.host
            .inspect_manifest(self.wasm, &mut self.ctx)
            .unwrap_or_else(|_| panic!("expected successful ABI 1 manifest"))
    }
}

struct Pair<'a>(Guest<'a>, Guest<'a>);

impl<'a> Pair<'a> {
    fn open(original: &'a [u8], candidate: &'a [u8], release: Release) -> (Self, String) {
        let mut pair = Self(Guest::new(original), Guest::new(candidate));
        let manifest = pair.0.manifest();
        let replacement = pair.1.manifest();
        pair.compare_state(0);
        release.expect_change(&manifest, &replacement);
        pair.ok(0, |h, w, c| h.listings(w, c));
        pair.ok(0, |h, w, c| h.filters(w, c));
        (pair, manifest.base_urls[0].clone())
    }

    #[track_caller]
    fn compare<T: PartialEq>(
        &mut self,
        calls: usize,
        action: impl Fn(&WasmSourceHost, &[u8], &mut SourceContext) -> Result<T, String>,
    ) -> Result<T, String> {
        let Self(a, b) = self;
        let expected = action(&a.host, a.wasm, &mut a.ctx);
        let got = action(&b.host, b.wasm, &mut b.ctx);
        self.compare_state(calls);
        assert!(expected == got, "baseline result or error changed");
        expected
    }

    #[track_caller]
    fn compare_state(&self, calls: usize) {
        let Self(a, b) = self;
        let trace = a.trace();
        assert!(trace == b.trace(), "HTTP or WebView requests changed");
        assert_eq!(trace.len(), calls, "unexpected fixture traffic");
        assert!(
            a.ctx.policy.approved_origins == b.ctx.policy.approved_origins
                && a.ctx.policy.cover_origins == b.ctx.policy.cover_origins
                && a.ctx.policy.allow_loopback == b.ctx.policy.allow_loopback,
            "origin grants changed"
        );
        assert!(a.ctx.settings == b.ctx.settings, "settings changed");
        assert_eq!(
            a.ctx.http_cache.len(),
            b.ctx.http_cache.len(),
            "cache changed"
        );
        assert!(
            serde_json::to_vec(&a.ctx.cookies).expect("original fixture cookies")
                == serde_json::to_vec(&b.ctx.cookies).expect("replacement fixture cookies"),
            "session changed"
        );
    }

    #[track_caller]
    fn ok<T: PartialEq>(
        &mut self,
        calls: usize,
        action: impl Fn(&WasmSourceHost, &[u8], &mut SourceContext) -> Result<T, String>,
    ) -> T {
        match self.compare(calls, action) {
            Ok(result) => result,
            Err(_) => panic!("expected successful baseline operation"),
        }
    }

    #[track_caller]
    fn fails<T: PartialEq>(
        &mut self,
        calls: usize,
        action: impl Fn(&WasmSourceHost, &[u8], &mut SourceContext) -> Result<T, String>,
    ) -> String {
        match self.compare(calls, action) {
            Ok(_) => panic!("expected baseline error"),
            Err(error) => error,
        }
    }
}

pub(super) fn catalog(original: &[u8], candidate: &[u8], release: Release) {
    let (mut pair, _) = Pair::open(original, candidate, release);
    let mut books = vec![];
    for listing in ["popular", "latest"] {
        for page in 0..=3 {
            let result = pair.ok(0, |h, w, c| h.book_list(w, listing, page, vec![], c));
            if listing == "popular" && (1..=2).contains(&page) {
                books.extend(result.books);
            }
        }
    }
    for genre in [
        "All",
        "Fantasy",
        "Sci-Fi",
        "Mystery",
        "Historical",
        "unknown",
    ] {
        pair.ok(0, |h, w, c| {
            h.book_list(w, "latest", 1, filter("genre", genre), c)
        });
    }
    for query in ["", "  cLOckwork ", "Mystery", "no match"] {
        for page in 1..=2 {
            pair.ok(0, |h, w, c| {
                h.search(w, query, page, filter("genre", "Historical"), c)
            });
        }
    }
    // Use keys from the pinned guest in both calls. Equality includes order,
    // numbers, dates and every content segment on both sides of the page break.
    assert_eq!(books.len(), 4);
    for (book, count) in books.iter().zip([5, 3, 2, 2]) {
        let details = pair.ok(0, |h, w, c| h.book_details(w, &book.key, c));
        let mut chapters = vec![];
        for page in [None, Some(2), Some(3)] {
            let result = pair.ok(0, |h, w, c| h.chapters(w, &details.key, page, c));
            chapters.extend(result.chapters);
        }
        assert_eq!(chapters.len(), count);
        for chapter in chapters {
            let pages = pair.ok(0, |h, w, c| h.chapter_content(w, &chapter.key, c));
            assert!(!pages.is_empty());
        }
    }

    let invalid = "source.invalid_response";
    expect_code(
        pair.fails(0, |h, w, c| h.book_details(w, "unknown", c)),
        invalid,
    );
    expect_code(
        pair.fails(0, |h, w, c| h.chapters(w, "unknown", None, c)),
        invalid,
    );
    for key in ["unknown", "unknown/1", "unknown/0", "unknown/NaN"] {
        expect_code(
            pair.fails(0, |h, w, c| h.chapter_content(w, key, c)),
            invalid,
        );
    }
    expect_code(
        pair.fails(0, |h, w, c| {
            h.chapter_content(w, format!("{}/99", books[0].key), c)
        }),
        invalid,
    );
}

pub(super) fn novels(original: &[u8], candidate: &[u8], release: Release) {
    let (mut pair, origin) = Pair::open(original, candidate, release);
    let korean = |h: &WasmSourceHost, w: &[u8], c: &mut SourceContext| {
        h.book_list(w, "latest", 1, filter("region", "Korean"), c)
    };
    expect_code(pair.fails(0, korean), "source.permission");
    for guest in [&mut pair.0, &mut pair.1] {
        guest.ctx.policy.approved_origins.push(origin.clone());
    }
    expect_code(pair.fails(1, korean), "source.rate_limited");
    let books = pair.ok(1, korean).books;
    assert_eq!(books.len(), 2);

    for listing in ["popular", "latest", "new_novels"] {
        let first = pair.ok(1, |h, w, c| h.book_list(w, listing, 1, vec![], c));
        assert!(first.has_next_page);
        let hops = if listing == "popular" { 2 } else { 1 };
        let last = pair.ok(hops, |h, w, c| h.book_list(w, listing, 2, vec![], c));
        assert!(!last.has_next_page && last.books.len() == 1);
    }
    for region in ["Chinese", "Japanese", "English"] {
        pair.ok(1, |h, w, c| {
            h.book_list(w, "latest", 0, filter("region", region), c)
        });
    }
    // Same URL, different row filter. A cached hit must still re-run the guest parser.
    let subset = pair.ok(0, |h, w, c| {
        h.book_list(w, "popular", 1, filter("region", "Korean"), c)
    });
    assert_eq!(subset.books.len(), 1);
    pair.ok(0, |h, w, c| h.search(w, "   ", 1, vec![], c));
    for page in 1..=2 {
        let found = pair.ok(1, |h, w, c| {
            h.search(w, "  شب & روز  ", page, filter("region", "Korean"), c)
        });
        assert_eq!(found.has_next_page, page == 1);
    }

    let details = pair.ok(1, |h, w, c| h.book_details(w, &books[1].key, c));
    assert!(details.key != books[1].key && details.cover_url.is_some());
    let both = pair.ok(1, |h, w, c| h.chapters(w, &details.key, Some(0), c));
    assert_eq!(both.chapters.len(), 2);
    let pages = pair.ok(1, |h, w, c| h.chapter_content(w, &both.chapters[0].key, c));
    assert_eq!(pages.len(), 3);

    let malformed = "/novel/malformed";
    expect_code(
        pair.fails(1, |h, w, c| h.book_details(w, malformed, c)),
        "source.invalid_response",
    );
    expect_code(
        pair.fails(1, |h, w, c| h.chapters(w, malformed, None, c)),
        "source.invalid_response",
    );
    expect_code(
        pair.fails(1, |h, w, c| h.chapter_content(w, "/chapter/redirect", c)),
        "source.permission",
    );
    expect_code(
        pair.fails(1, |h, w, c| h.chapter_content(w, "/chapter/unmatched", c)),
        "source.invalid_response",
    );

    let book = pair.ok(1, |h, w, c| h.book_details(w, &books[0].key, c));
    let first = pair.ok(1, |h, w, c| h.chapters(w, &book.key, None, c));
    pair.ok(0, |h, w, c| h.chapters(w, &book.key, Some(1), c));
    let last = pair.ok(1, |h, w, c| h.chapters(w, &book.key, Some(2), c));
    assert!(first.has_next_page && !last.has_next_page);
    let gated = &first.chapters[0].key;
    let protected = &last.chapters[0].key;
    let read =
        |h: &WasmSourceHost, w: &[u8], c: &mut SourceContext| h.chapter_content(w, protected, c);
    expect_code(pair.fails(1, read), "source.authentication");
    // Each host binds the same ABI 1 request to its own fresh scope.
    // Validate both complete markers without printing either in a failure.
    let challenge = |guest: &mut Guest<'_>| {
        let result = guest
            .host
            .chapter_content(guest.wasm, gated, &mut guest.ctx);
        expect_challenge(result, gated)
    };
    let original_scope = challenge(&mut pair.0);
    let candidate_scope = challenge(&mut pair.1);
    pair.compare_state(2);
    assert!(original_scope != candidate_scope, "reused read scope");
    for guest in [&mut pair.0, &mut pair.1] {
        guest
            .fixture
            .challenges
            .store(gated, verified_fixture(&origin, gated));
    }
    pair.ok(2, |h, w, c| h.chapter_content(w, gated, c));
    pair.ok(1, read);
    pair.ok(0, read);
    for guest in [&mut pair.0, &mut pair.1] {
        guest.ctx.policy.approved_origins.clear();
    }
    expect_code(pair.fails(0, read), "source.permission");
    for guest in [&mut pair.0, &mut pair.1] {
        guest.ctx.policy.approved_origins.push(origin.clone());
        guest.ctx.cancelled.store(true, Ordering::Relaxed);
    }
    expect_code(pair.fails(0, read), "source.cancelled");
    for guest in [&mut pair.0, &mut pair.1] {
        guest.ctx.cancelled.store(false, Ordering::Relaxed);
    }
    pair.ok(0, read);
}
