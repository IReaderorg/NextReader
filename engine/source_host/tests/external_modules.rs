//! Opt-in compatibility checks for previously authored external guests.
//! No request can leave this test. The guest SDK and selectors are real.
//! Supply OMNIRA_ORIGINAL_WASM_DIR as well to compare a pinned v1 build
//! against OMNIRA_TEST_WASM_DIR. Each guest gets independent host state.
//! Leave OMNIRA_TEST_RELEASE unset for release 1. Both 2 and current
//! (Test Source v3 + FreeWebNovel v2) require pinned v1 originals.
//! historical-1 and historical-2 compare only the NextReader identities.
//! current-only explicitly checks the two candidates without a comparison.
//! The current crates are sources/novels/en/testsource and
//! sources/novels/en/freewebnovel in the guest checkout. Keep selecting the
//! compiled names here so pinned originals can use their historical layout.
use omnira_source_host::{
    cookies::StoredCookie,
    http::{HttpTransport, RawHttpResponse},
    policy::NetworkPolicy,
    repository::read_module,
    runtime::{SourceContext, WasmSourceHost},
    webview::{
        WebViewChallengeCache, WebViewResult, find_webview_required, webview_read_error,
        webview_read_scope,
    },
};
use omnira_source_sdk::protocol::{
    ABI_VERSION, ChapterPageContent, FilterDef, FilterValue, HostHttpResponse, SourceManifest,
};
use std::ffi::OsStr;
use std::path::PathBuf;
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use std::time::Duration;
use url::Url;

#[path = "external_modules/compatibility.rs"]
mod compatibility;

/// Match the entire error. Never echo a leaked provider response in a failed assertion.
#[track_caller]
fn expect_code(error: String, code: &str) {
    assert!(
        !error.contains("://")
            && !error.contains("session=fixture")
            && !error.contains("Outside details"),
        "private fixture data in a guest error"
    );
    assert!(error == code, "expected only {code}");
}

#[track_caller]
fn expect_challenge<T>(result: Result<T, String>, gated: &str) -> String {
    let Err(error) = result else {
        panic!("verification required");
    };
    let request = find_webview_required(&error).expect("structured verification request");
    let scope = webview_read_scope(&error).expect("host-bound ABI 1 read");
    assert!(
        request.url == gated
            && request.wait_selector.is_none()
            && request.timeout_ms.is_none()
            && webview_read_error(&request, Some(&scope)) == error,
        "expected the approved verification request without guest text"
    );
    scope
}

#[test]
#[ignore = "requires migrated FreeWebNovel in OMNIRA_TEST_WASM_DIR"]
fn supplied_details_use_the_ordinary_parser_without_transport() {
    use omnira_source_host::page::Document;
    use omnira_source_sdk::page::Action;
    use omnira_source_sdk::protocol::SourceResponse;
    let (wasm, original, id, release) = modules(HTML_FILE);
    let pages = Arc::new(Pages::default());
    let host = WasmSourceHost::new(pages.clone(), Arc::new(WebViewChallengeCache::default()));
    let origin = inspect(&host, &wasm, id, release);
    let key = format!("{origin}/novel/7");
    let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![origin.clone()]));
    let (page, _) = Document::review(&key, DETAILS).expect("approved public book");
    let review = host.inspect_media(&wasm, &ctx).expect("page review");
    assert_eq!(review.page_actions, [Action::BookDetails]);
    let expected = host
        .book_details(&wasm, &key, &mut ctx)
        .expect("ordinary request");
    let parse = |module: &[u8], page: &Document, ctx: &SourceContext| {
        host.parse_book_page(module, &key, page, Action::BookDetails, ctx)
    };
    let got = parse(&wasm, &page, &ctx).expect("authorized document");
    assert_eq!(got, SourceResponse::BookDetails { details: expected });
    for (url, html) in [
        (key.clone(), "<h1>Missing markup</h1>"),
        (format!("{origin}/novel/8"), DETAILS),
        ("https://other.invalid/novel/7".into(), DETAILS),
    ] {
        let (invalid, _) = Document::review(&url, html).expect("review");
        assert!(parse(&wasm, &invalid, &ctx).is_err());
    }
    assert!(
        host.parse_book_page(&wasm, &key, &page, Action::Chapters, &ctx)
            .is_err()
    );
    let cover_only =
        SourceContext::new(NetworkPolicy::strict(vec![]).with_cover_origins(vec![origin]));
    assert!(parse(&wasm, &page, &cover_only).is_err());
    if let Some(old) = original {
        let pinned = host.inspect_media(&old, &ctx).expect("v1");
        expect_manifest(&pinned.manifest, &review.manifest, release);
        assert!(pinned.page_actions.is_empty());
        assert!(parse(&old, &page, &ctx).is_err());
    }
    ctx.cancelled.store(true, Ordering::Relaxed);
    assert!(parse(&wasm, &page, &ctx).is_err());
    assert_eq!(pages.calls.load(Ordering::Relaxed), 1);
}

const TEST_FILE: &str = "source_en_testsource.wasm";
const HTML_FILE: &str = "source_en_freewebnovel.wasm";
const TEST_ID: &str = "org.omnira.testsource";
const HTML_ID: &str = "org.omnira.en.freewebnovel";
const OLD_TEST_ID: &str = "org.nextreader.testsource";
const OLD_HTML_ID: &str = "org.nextreader.en.freewebnovel";
const TEST_V3_DESCRIPTION: &str = "Offline-friendly dummy Rust WASM source for testing Omnira.";

fn selected_release(value: Option<&OsStr>, name: &str) -> Option<(&'static str, u32)> {
    let (id, historical, current) = match name {
        TEST_FILE => (TEST_ID, OLD_TEST_ID, 3),
        HTML_FILE => (HTML_ID, OLD_HTML_ID, 2),
        _ => return None,
    };
    match value {
        None => Some((id, 1)),
        Some(value) => match value.to_str()? {
            "2" => Some((id, 2)),
            "current" | "current-only" => Some((id, current)),
            "historical-1" => Some((historical, 1)),
            "historical-2" => Some((historical, 2)),
            _ => None,
        },
    }
}

#[test]
fn only_explicit_release_pairs_select_different_source_versions() {
    for (file, id, historical, version) in [
        (TEST_FILE, TEST_ID, OLD_TEST_ID, 3),
        (HTML_FILE, HTML_ID, OLD_HTML_ID, 2),
    ] {
        let select = |mode: &str| selected_release(Some(OsStr::new(mode)), file);
        assert_eq!(selected_release(None, file), Some((id, 1)));
        assert_eq!(select("2"), Some((id, 2)));
        assert_eq!(select("historical-1"), Some((historical, 1)));
        assert_eq!(select("historical-2"), Some((historical, 2)));
        for mode in ["current", "current-only"] {
            assert_eq!(select(mode), Some((id, version)));
        }
        for invalid in ["", "1", "02", " 2", "2 ", "3", "current ", "historical-3"] {
            assert_eq!(select(invalid), None);
        }
    }
    assert_eq!(
        selected_release(Some(OsStr::new("current")), "other.wasm"),
        None
    );
}

fn modules(name: &str) -> (Vec<u8>, Option<Vec<u8>>, &'static str, u32) {
    let selection = std::env::var_os("OMNIRA_TEST_RELEASE");
    let (id, release) = selected_release(selection.as_deref(), name)
        .expect("expected OMNIRA_TEST_RELEASE unset, 2, current, current-only, historical-1 or historical-2");
    let read = |root| {
        let dir = PathBuf::from(root);
        assert!(
            dir.is_absolute() && dir.is_dir(),
            "expected an absolute guest directory"
        );
        read_module(&dir.join(name)).expect("required compiled guest")
    };
    let candidate =
        read(std::env::var_os("OMNIRA_TEST_WASM_DIR").expect("select a compiled guest directory"));
    let original = std::env::var_os("OMNIRA_ORIGINAL_WASM_DIR").map(read);
    if selection.as_deref() == Some(OsStr::new("current-only")) {
        assert!(
            original.is_none(),
            "use current to compare pinned originals"
        );
        eprintln!("{name} current candidate only, no original comparison");
    } else {
        assert!(
            selection.is_none() || original.is_some(),
            "release comparisons require OMNIRA_ORIGINAL_WASM_DIR"
        );
    }
    (candidate, original, id, release)
}

fn filter(id: &str, value: &str) -> Vec<FilterValue> {
    vec![FilterValue {
        id: id.into(),
        value: value.into(),
    }]
}

fn expect_manifest(original: &SourceManifest, candidate: &SourceManifest, release: u32) {
    assert_eq!(original.version, 1, "expected a pinned release 1 original");
    assert_eq!(candidate.version, release, "unexpected source release");
    let mut expected = SourceManifest {
        version: release,
        ..original.clone()
    };
    if release == 3 {
        assert_eq!(original.id, TEST_ID);
        assert_eq!(
            original.description,
            "Offline-friendly dummy Rust WASM source for testing NextReader."
        );
        expected.description = TEST_V3_DESCRIPTION.into();
    }
    assert!(&expected == candidate, "unexpected source manifest change");
}

fn report_comparison(name: &str, release: u32) {
    if release == 1 {
        eprintln!("{name} v1 comparison passed");
    } else {
        eprintln!("{name} release 1 vs {release} comparison passed (ABI 1)");
    }
}

fn inspect(host: &WasmSourceHost, wasm: &[u8], id: &str, release: u32) -> String {
    let mut denied = SourceContext::new(NetworkPolicy::strict(vec![]));
    let manifest = host
        .inspect_manifest(wasm, &mut denied)
        .expect("ABI and manifest");
    assert_eq!(ABI_VERSION, 1);
    assert_eq!(manifest.id, id);
    assert_eq!(
        (manifest.version, manifest.lang.as_str(), manifest.nsfw),
        (release, "en", false)
    );
    assert_eq!(manifest.base_urls.len(), 1);
    let origin = &manifest.base_urls[0];
    let parsed = Url::parse(origin).expect("manifest base");
    assert_eq!(parsed.scheme(), "https");
    assert_eq!(parsed.origin().ascii_serialization(), *origin);
    assert!(manifest.supports_latest);
    let expected = match id {
        TEST_ID => ("Test Source", "https://testsource.omnira.dev"),
        OLD_TEST_ID => ("Test Source", "https://testsource.nextreader.dev"),
        HTML_ID | OLD_HTML_ID => ("FreeWebNovel", "https://freewebnovel.com"),
        _ => panic!("unknown guest"),
    };
    assert_eq!((manifest.name.as_str(), origin.as_str()), expected);
    if release == 3 {
        assert_eq!(manifest.description, TEST_V3_DESCRIPTION);
    } else if id == HTML_ID || id == OLD_HTML_ID {
        assert_eq!(
            manifest.description,
            "Reads English web novels from FreeWebNovel."
        );
    }
    origin.clone()
}

#[test]
#[ignore = "requires existing external modules in OMNIRA_TEST_WASM_DIR"]
fn external_catalog_filters_and_pagination_require_no_transport() {
    let (wasm, original, id, release) = modules(TEST_FILE);
    let pages = Arc::new(Pages::default());
    let host = WasmSourceHost::new(pages.clone(), Arc::new(WebViewChallengeCache::default()));
    let (_, module) = host.compile_cached(&wasm).expect("existing offline guest");
    assert!(
        module.imports().next().is_none(),
        "the offline guest requires no host imports"
    );
    inspect(&host, &wasm, id, release);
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
    if let Some(original) = original {
        compatibility::catalog(&original, &wasm, release);
        report_comparison("Test Source", release);
    }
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
#[ignore = "requires existing external modules in OMNIRA_TEST_WASM_DIR"]
fn external_html_ajax_rtl_filters_challenge_and_checked_retries() {
    let (wasm, original, id, release) = modules(HTML_FILE);
    let pages = Arc::new(Pages::default());
    let challenges = Arc::new(WebViewChallengeCache::default());
    let host = WasmSourceHost::new(pages.clone(), challenges.clone());
    let origin = inspect(&host, &wasm, id, release);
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
    expect_code(
        list(&mut ctx).expect_err("rate limit"),
        "source.rate_limited",
    );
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
    expect_code(
        read(protected, &mut ctx).expect_err("cookie required"),
        "source.authentication",
    );
    expect_challenge(read(gated, &mut ctx), gated);
    challenges.store(gated, verified_fixture(&origin, gated));
    let text = vec![ChapterPageContent::Text {
        text: "أهلا بالعالم".into(),
    }];
    assert_eq!(read(gated, &mut ctx).expect("solved page"), text);
    assert_eq!(read(protected, &mut ctx).expect("session cookie"), text);
    ctx.policy.approved_origins.clear();
    let before = pages.calls.load(Ordering::Relaxed);
    expect_code(
        read(protected, &mut ctx).expect_err("revoked origin"),
        "source.permission",
    );
    assert_eq!(before, pages.calls.load(Ordering::Relaxed));
    if let Some(original) = original {
        compatibility::novels(&original, &wasm, release);
        report_comparison("FreeWebNovel", release);
    }
}

fn verified_fixture(origin: &str, gated: &str) -> WebViewResult {
    WebViewResult {
        response: HostHttpResponse {
            status: 200,
            final_url: gated.to_owned(),
            headers: Default::default(),
            body: CONTENT.into(),
        },
        cookies: vec![StoredCookie {
            name: "session".into(),
            value: "fixture".into(),
            domain: Url::parse(origin)
                .expect("origin")
                .host_str()
                .expect("host")
                .into(),
            path: "/".into(),
            secure: true,
            expires_at_unix: None,
        }],
    }
}
