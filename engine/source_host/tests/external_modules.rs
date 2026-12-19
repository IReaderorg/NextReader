//! Opt-in compatibility checks for previously authored external guests.
//! No request can leave this test. The guest SDK and selectors are real.
use nextreader_source_host::{
    cookies::StoredCookie,
    http::{HttpTransport, RawHttpResponse},
    policy::NetworkPolicy,
    runtime::{SourceContext, WasmSourceHost},
    webview::{WebViewChallengeCache, WebViewResult, find_webview_required},
};
use nextreader_source_sdk::protocol::{
    ABI_VERSION, ChapterPageContent, FilterDef, FilterValue, HostHttpResponse,
};
use std::io::Read;
use std::path::PathBuf;
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use std::time::Duration;
use url::Url;

fn module(name: &str) -> Vec<u8> {
    let dir = PathBuf::from(
        std::env::var_os("NEXTREADER_TEST_WASM_DIR").expect("select a compiled guest directory"),
    );
    assert!(
        dir.is_absolute() && dir.is_dir(),
        "expected an absolute guest directory"
    );
    let path = dir.join(name);
    let meta = path.symlink_metadata().expect("required compiled guest");
    const LIMIT: u64 = 8 * 1024 * 1024;
    assert!(meta.is_file() && (8..=LIMIT).contains(&meta.len()));
    let mut bytes = vec![];
    std::fs::File::open(path)
        .expect("compiled guest")
        .take(LIMIT + 1)
        .read_to_end(&mut bytes)
        .expect("read guest");
    assert_eq!(bytes.len() as u64, meta.len());
    bytes
}

fn filter(id: &str, value: &str) -> Vec<FilterValue> {
    vec![FilterValue {
        id: id.into(),
        value: value.into(),
    }]
}

fn inspect(host: &WasmSourceHost, wasm: &[u8], id: &str) -> String {
    let mut denied = SourceContext::new(NetworkPolicy::strict(vec![]));
    let manifest = host
        .inspect_manifest(wasm, &mut denied)
        .expect("ABI and manifest");
    assert_eq!(ABI_VERSION, 1);
    assert_eq!(manifest.id, id);
    assert_eq!(
        (manifest.version, manifest.lang.as_str(), manifest.nsfw),
        (1, "en", false)
    );
    assert_eq!(manifest.base_urls.len(), 1);
    let origin = &manifest.base_urls[0];
    let parsed = Url::parse(origin).expect("manifest base");
    assert_eq!(parsed.scheme(), "https");
    assert_eq!(parsed.origin().ascii_serialization(), *origin);
    origin.clone()
}

#[test]
#[ignore = "requires existing external modules in NEXTREADER_TEST_WASM_DIR"]
fn external_catalog_filters_and_pagination_require_no_transport() {
    let wasm = module("source_en_testsource.wasm");
    let pages = Arc::new(Pages::default());
    let host = WasmSourceHost::new(pages.clone(), Arc::new(WebViewChallengeCache::default()));
    inspect(&host, &wasm, "org.nextreader.testsource");
    let mut ctx = SourceContext::new(NetworkPolicy::strict(vec![]));
    assert!(matches!(
        host.filters(&wasm, &mut ctx).expect("definitions").as_slice(),
        [FilterDef::Select { id, options, .. }] if id == "genre" && options.iter().any(|o| o == "Historical")
    ));
    let mut books = vec![];
    for page in 1..=2 {
        let list = host
            .book_list(&wasm, "popular", page, vec![], &mut ctx)
            .expect("catalog");
        assert_eq!(list.has_next_page, page == 1);
        assert_eq!(list.books.len(), 2);
        books.extend(list.books);
    }
    let subset = host
        .book_list(&wasm, "popular", 1, filter("genre", "Historical"), &mut ctx)
        .expect("guest-applied filter");
    assert!(!subset.has_next_page);
    assert_eq!(subset.books, vec![books[2].clone()]);
    let results = host
        .search(&wasm, "clockwork", 1, vec![], &mut ctx)
        .expect("search");
    assert_eq!(results.books.len(), 1);
    assert_eq!(results.books[0].title, "The Clockwork Orchard");
    assert_eq!(results.books[0], books[1]);
    // The first catalog entry has five chapters over two pages.
    let details = host
        .book_details(&wasm, &books[0].key, &mut ctx)
        .expect("details");
    let first = host
        .chapters(&wasm, &details.key, None, &mut ctx)
        .expect("first page");
    let last = host
        .chapters(&wasm, &details.key, Some(2), &mut ctx)
        .expect("last page");
    assert!(first.has_next_page && !last.has_next_page);
    assert_eq!(first.chapters.len() + last.chapters.len(), 5);
    let content = host
        .chapter_content(&wasm, &first.chapters[0].key, &mut ctx)
        .expect("chapter");
    assert!(!content.is_empty());
    assert_eq!(pages.calls.load(Ordering::Relaxed), 0);
}

const BOOK: &str = r#"<div class='ul-list1'>
<div class='li-row'><div class='txt'><a href='/novel/7'>چراغ</a></div>
<a href='/sort/latest-release/korean-novel'>K</a></div>
<div class='li-row'><div class='txt'><a href='/novel/8'>Other</a></div></div>
</div><a href='?keyword=x&amp;page=2'>Next</a>"#;
const DETAILS: &str = r#"<div class='m-desc'><h1 class='tit'>چراغ</h1></div>
<div class='inner'><p dir='rtl'>سطر اول</p><p>سطر دوم</p></div>
<div class='right'><a class='a1'>ندى</a></div>"#;
const CONTENT: &str = "<div class='txt'><div id='article'><p dir='rtl'>أهلا بالعالم</p></div></div>";

#[derive(Default)]
struct Pages {
    calls: AtomicUsize,
    listing: AtomicUsize,
}

impl HttpTransport for Pages {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        _: Duration,
        _: usize,
    ) -> Result<RawHttpResponse, String> {
        self.calls.fetch_add(1, Ordering::Relaxed);
        assert_eq!(method, "GET");
        assert!(body.is_none());
        let signed_in = headers
            .iter()
            .any(|(key, value)| key.eq_ignore_ascii_case("cookie") && value == "session=fixture");
        let (status, data) = match (url.path(), url.query()) {
            ("/sort/latest-release/korean-novel", None) => {
                if self.listing.fetch_add(1, Ordering::Relaxed) == 0 {
                    (429, "retry")
                } else {
                    (200, BOOK)
                }
            }
            ("/search", Some(_)) => {
                let pairs: Vec<_> = url.query_pairs().collect();
                assert_eq!(pairs.len(), 2);
                assert_eq!(pairs[0].0, "keyword");
                assert_eq!(pairs[0].1, "شب & روز");
                assert_eq!(pairs[1].0, "page");
                assert_eq!(pairs[1].1, "1");
                (200, BOOK)
            }
            ("/novel/7", None) => (200, DETAILS),
            ("/novel/7", Some("ajax=chapters&page=1&pageSize=200")) => (
                200,
                r#"{"totalPage":2,"html":"<li><a href='/chapter/1'>بداية</a></li>"}"#,
            ),
            ("/novel/7", Some("ajax=chapters&page=2&pageSize=200")) => (
                200,
                r#"{"totalPage":2,"html":"<li><a href='/chapter/2'>نهاية</a></li>"}"#,
            ),
            ("/chapter/1", None) => (403, "Just a moment"),
            ("/chapter/2", None) if signed_in => (200, CONTENT),
            ("/chapter/2", None) => (401, "signed out"),
            _ => return Err("unmatched synthetic request".into()),
        };
        Ok(RawHttpResponse {
            status,
            headers: vec![("content-type".into(), "text/html; charset=utf-8".into())],
            body: data.as_bytes().to_vec(),
        })
    }
}

#[test]
#[ignore = "requires existing external modules in NEXTREADER_TEST_WASM_DIR"]
fn external_html_ajax_rtl_filters_challenge_and_checked_retries() {
    let wasm = module("source_en_freewebnovel.wasm");
    let pages = Arc::new(Pages::default());
    let challenges = Arc::new(WebViewChallengeCache::default());
    let host = WasmSourceHost::new(pages.clone(), challenges.clone());
    let origin = inspect(&host, &wasm, "org.nextreader.en.freewebnovel");
    // Skip DNS only with this socket-free transport. It serves fixed routes and has no fallback.
    let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![origin.clone()]));
    assert_eq!(host.listings(&wasm, &mut ctx).expect("listings").len(), 3);
    assert!(matches!(
        host.filters(&wasm, &mut ctx).expect("definitions").as_slice(),
        [FilterDef::Select { id, options, .. }] if id == "region" && options.iter().any(|o| o == "Korean")
    ));
    let list = |ctx: &mut SourceContext| {
        host.book_list(&wasm, "latest", 1, filter("region", "Korean"), ctx)
    };
    assert!(list(&mut ctx).expect_err("rate limit").contains("429"));
    assert_eq!(list(&mut ctx).expect("manual retry").books.len(), 2);
    assert_eq!(pages.listing.load(Ordering::Relaxed), 2);
    let search = host
        .search(&wasm, "شب & روز", 1, filter("region", "Korean"), &mut ctx)
        .expect("encoded query");
    assert_eq!(search.books.len(), 1);
    assert!(search.has_next_page);
    let book = &search.books[0];
    assert_eq!(book.title, "چراغ");
    let details = host
        .book_details(&wasm, &book.key, &mut ctx)
        .expect("details");
    assert_eq!(details.author.as_deref(), Some("ندى"));
    assert_eq!(details.description.as_deref(), Some("سطر اول\nسطر دوم"));
    let first = host
        .chapters(&wasm, &book.key, Some(1), &mut ctx)
        .expect("JSON page 1");
    let last = host
        .chapters(&wasm, &book.key, Some(2), &mut ctx)
        .expect("JSON page 2");
    assert!(first.has_next_page && !last.has_next_page);
    assert_eq!(first.chapters[0].title, "بداية");
    assert_eq!(last.chapters[0].title, "نهاية");
    let gated = &first.chapters[0].key;
    let protected = &last.chapters[0].key;
    let read = |key: &str, ctx: &mut SourceContext| host.chapter_content(&wasm, key, ctx);
    assert!(
        read(protected, &mut ctx)
            .expect_err("cookie required")
            .contains("401")
    );
    let error = read(gated, &mut ctx).expect_err("verification required");
    let challenge = find_webview_required(&error).expect("wrapped structured request");
    assert_eq!(challenge.url, *gated);
    challenges.store(
        gated,
        WebViewResult {
            response: HostHttpResponse {
                status: 200,
                final_url: gated.clone(),
                headers: Default::default(),
                body: CONTENT.into(),
            },
            cookies: vec![StoredCookie {
                name: "session".into(),
                value: "fixture".into(),
                domain: Url::parse(&origin)
                    .expect("origin")
                    .host_str()
                    .expect("host")
                    .into(),
                path: "/".into(),
                secure: true,
                expires_at_unix: None,
            }],
        },
    );
    let text = vec![ChapterPageContent::Text {
        text: "أهلا بالعالم".into(),
    }];
    assert_eq!(read(gated, &mut ctx).expect("solved page"), text);
    assert_eq!(read(protected, &mut ctx).expect("session cookie"), text);
    ctx.policy.approved_origins.clear();
    let before = pages.calls.load(Ordering::Relaxed);
    assert!(read(protected, &mut ctx).is_err());
    assert_eq!(before, pages.calls.load(Ordering::Relaxed));
}
