//! Exercise the real guarded terminal and ordinary browser dispatch on one
//! private server state. No external traffic or host WebView is needed.
use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64};
use omnira_engine::{
    api,
    domain::linked::{LinkedChapter, LinkedDetails},
};
use omnira_server::{
    ServerConfig, ServerState,
    challenge::{
        ChallengeCookie, ChallengeRequest, ChallengeSolver, SiteOutcome, SiteRequest,
        SolvedChallenge,
    },
    rpc,
};
use omnira_source_host::{protocol::HostHttpResponse, repository::SourceInstaller};
use serde_json::{Value, json};
use std::{fs, path::Path, sync::Arc, time::Duration};

const ID: &str = "test.fixture.novel";
const ORIGIN: &str = "https://fixture.example.test";
const BOOK: &str = "https://fixture.example.test/book/1";

fn module() -> Vec<u8> {
    fs::read(Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "../source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    ))
    .expect("build the existing fixture")
}

fn install_args() -> Value {
    let bytes = module();
    let digest = omnira_source_host::runtime::sha256_hex(&bytes);
    json!({"wasmBytes": BASE64.encode(bytes), "expectedSha256":digest,
        "approvedOrigins":[ORIGIN], "coverOrigins":[], "consent":true})
}

fn setup() -> (tempfile::TempDir, ServerState, Value) {
    let temp = tempfile::tempdir().expect("fixture");
    let state = ServerState::new(ServerConfig::new(temp.path())).expect("server");
    let row = rpc::terminal(&state, "wasm_install_from_bytes", &install_args()).expect("install");
    let args = json!({"sourceId":ID, "expectedSha256":row["sha256"],
        "expectedOrigins":[ORIGIN], "expectedCoverOrigins":[]});
    (temp, state, args)
}

#[test]
fn terminal_registry_needs_no_db_and_only_installs_reviewed_public_modules() {
    let temp = tempfile::tempdir().expect("fixture");
    let state = ServerState::new(ServerConfig::new(temp.path())).expect("server");
    let install = |args: &Value| rpc::terminal(&state, "wasm_install_from_bytes", args);
    let mut args = install_args();
    args["consent"] = false.into();
    assert_eq!(install(&args).unwrap_err(), "source.consent");
    args["consent"] = true.into();
    args["approvedOrigins"] = json!(["https://other.invalid"]);
    assert_eq!(install(&args).unwrap_err(), "source.permission");
    args["approvedOrigins"] = json!([ORIGIN]);
    args["coverOrigins"] = json!([ORIGIN]);
    assert_eq!(install(&args).unwrap_err(), "source.permission");
    args["coverOrigins"] = json!([]);
    args["expectedSha256"] = "0".repeat(64).into();
    assert_eq!(install(&args).unwrap_err(), "source.conflict");
    let list = || rpc::terminal(&state, "wasm_list_sources", &json!({})).expect("list");
    assert_eq!(list(), json!([]));
    let installed = install(&install_args()).expect("approved");
    assert_eq!(list()[0]["id"], ID);
    let path = temp.path().join("wasm_sources/registry.json");
    let mut reg: Value = serde_json::from_slice(&fs::read(&path).expect("registry")).expect("json");
    reg["sources"][0]["nsfw"] = true.into();
    fs::write(&path, serde_json::to_vec(&reg).expect("json")).expect("registry");
    assert_eq!(list(), json!([]));
    assert_eq!(install(&install_args()).unwrap_err(), "source.permission");
    let diag = json!({"sourceId":ID,"expectedSha256":installed["sha256"],
        "expectedOrigins":[ORIGIN],"expectedCoverOrigins":[]});
    assert_eq!(
        rpc::terminal(&state, "source_diagnostics", &diag).unwrap_err(),
        "source.not_found"
    );
    assert!(!Path::new(&state.db_path()).exists());
}

#[test]
fn source_filter_discovery_is_offline_but_filtering_requires_consent_and_the_reviewed_grants() {
    let (_temp, state, selected) = setup();
    let mut args = json!({"selection":selected});
    let schema = rpc::terminal(&state, "wasm_source_filters", &args).expect("offline discovery");
    assert_eq!(schema[0]["id"], "genre");
    args["filters"] = json!([{"id":"genre","value":"sensitive-example"}]);
    args["listingId"] = json!("popular");
    args["page"] = json!(1);
    let filtered = |args: &Value| rpc::terminal(&state, "wasm_source_filtered_books", args);
    assert_eq!(filtered(&args).unwrap_err(), "source.consent");
    args["consent"] = json!(true);
    assert_eq!(filtered(&args).unwrap_err(), "source.invalid");
    args["selection"]["expectedOrigins"] = json!([]);
    assert_eq!(filtered(&args).unwrap_err(), "source.conflict");
    assert!(!Path::new(&state.db_path()).exists());
}

#[test]
fn same_digest_different_origins_invalidate_terminal_review_and_comparison() {
    let (_temp, state, mut args) = setup();
    rpc::terminal(&state, "source_diagnostics", &args).expect("offline diagnostic");
    let original = api::wasm_list_sources(state.sources_dir())
        .expect("reviewed")
        .remove(0);
    let selected = json!({"id":ID,"sha256":args["expectedSha256"],
        "expectedOrigins":[ORIGIN],"expectedCoverOrigins":[]});
    for (origins, covers) in [
        (
            vec![ORIGIN.into(), "https://another.example.test".into()],
            vec![],
        ),
        (
            vec![ORIGIN.into()],
            vec!["https://images.example.test".into()],
        ),
    ] {
        let row = api::wasm_install_from_bytes(state.sources_dir(), module(), origins, covers)
            .expect("reinstall");
        assert_eq!(args["expectedSha256"], row.sha256);
        let changed = omnira_engine::data::wasm_sources::source_catalog_reviewed(
            &state.sources_dir(),
            &original,
            BOOK,
        );
        assert_eq!(changed.unwrap_err(), "catalog.stale");
        args["enabled"] = false.into();
        assert_eq!(
            rpc::terminal(&state, "wasm_set_source_enabled", &args).unwrap_err(),
            "source.conflict"
        );
        assert!(api::wasm_list_sources(state.sources_dir()).expect("registry")[0].enabled);
        let cmp = json!({"query":"private","sources":[selected],"consent":true});
        assert_eq!(
            rpc::terminal(&state, "wasm_compare_start", &cmp).unwrap_err(),
            "source.conflict"
        );
    }
    for key in ["verified", "challengeId"] {
        let mut reply = json!({"token":"unknown"});
        reply[key] = Value::Null;
        assert_eq!(
            rpc::terminal(&state, "wasm_compare_poll", &reply).unwrap_err(),
            "source.permission"
        );
    }
}

#[test]
fn shared_catalog_uses_the_compiled_fixture_and_browser_only_wire_shape() {
    let (_temp, state, mut args) = setup();
    let installer = SourceInstaller::new(state.sources_dir());
    let mut cache = installer.load_http_cache(ID);
    for (suffix, body) in [
        (
            "",
            r#"<h1 class="title">Harbor</h1><p class="summary">Story</p>"#,
        ),
        (
            "/chapters?page=1",
            r#"<ul class="chapters"><li><a href="/1">One</a></li></ul>"#,
        ),
    ] {
        let url = format!("{BOOK}{suffix}");
        cache.put_url(
            &url,
            &HostHttpResponse {
                status: 200,
                final_url: url.clone(),
                headers: Default::default(),
                body: body.into(),
            },
            Duration::from_secs(3600),
        );
    }
    installer
        .save_http_cache(ID, &cache)
        .expect("fixture pages");
    args["bookKey"] = BOOK.into();
    assert_eq!(
        rpc::terminal(&state, "wasm_source_book_details", &args).unwrap_err(),
        "source.consent"
    );
    args["consent"] = true.into();
    assert_eq!(
        rpc::terminal(&state, "wasm_source_book_details", &args).expect("details")["title"],
        "Harbor"
    );
    assert!(rpc::terminal(&state, "wasm_source_catalog", &args).is_err());
    let mut params = json!({"sourceId":ID,"bookKey":BOOK,"expectedSha256":args["expectedSha256"]});
    let catalog = rpc::dispatch(&state, "wasm_source_catalog", &params).expect("browser catalog");
    assert_eq!(catalog["info"]["title"], "Harbor");
    assert_eq!(catalog["chapters"][0]["title"], "One");
    params["expectedSha256"] = "0".repeat(64).into();
    assert_eq!(
        rpc::dispatch(&state, "wasm_source_catalog", &params).unwrap_err(),
        "catalog.stale"
    );
}

fn linked_fixture(state: &ServerState) -> u32 {
    api::link_source_book(
        state.db_path(),
        LinkedDetails {
            genres: None,
            publication_status: None,
            source_id: ID.into(),
            book_url: BOOK.into(),
            title: "Private title".into(),
            author: "Reader".into(),
            synopsis: String::new(),
            chapters: vec![LinkedChapter {
                uploaded_at_ms: None,
                title: "Private chapter".into(),
                url: format!("{ORIGIN}/1"),
            }],
        },
    )
    .expect("book")
    .id
}

#[test]
fn terminal_queue_uses_the_owned_database_and_requires_explicit_consent_to_start() {
    let (_temp, state, _args) = setup();
    let book = linked_fixture(&state);
    let add = |args: Value| rpc::terminal(&state, "downloads_add_books", &args);
    let ids = json!({"bookIds":[book,book],"enqueueOnly":true,"unreadOnly":false});
    assert_eq!(add(ids).unwrap_err(), "downloads.invalid");
    let mut request = json!({"bookIds":[book],"unreadOnly":false,"enqueueOnly":false});
    assert_eq!(add(request.clone()).unwrap_err(), "downloads.consent");
    request["enqueueOnly"] = true.into();
    let selection = add(request).expect("enqueue");
    assert_eq!(selection["selected"], 1);
    let queue = &selection["queue"];
    assert_eq!(queue["jobs"][0]["state"], "paused");
    assert_eq!(queue["jobs"][0]["title"], "");
    assert!(queue["challenge"].is_null());
    let control = |action: &str| {
        rpc::terminal(
            &state,
            "downloads_control",
            &json!({"operation":action,"bookId":book}),
        )
    };
    assert_eq!(control("resume").unwrap_err(), "downloads.consent");
    assert_eq!(control("retryFailed").unwrap_err(), "downloads.consent");
    assert_eq!(
        rpc::terminal(
            &state,
            "downloads_poll",
            &json!({"revision":queue["revision"]})
        )
        .expect("unchanged"),
        Value::Null
    );
    assert_eq!(
        &rpc::terminal(&state, "downloads_load", &json!({})).expect("load"),
        queue
    );
    assert_eq!(
        rpc::dispatch(&state, "downloads_load", &json!({})).expect("interactive")["jobs"][0]["title"],
        "Private title"
    );
    for method in [
        "downloads_add",
        "downloads_work",
        "downloads_verify",
        "downloads_exclude",
    ] {
        assert!(rpc::terminal(&state, method, &json!({})).is_err());
    }
    assert_eq!(control("cancel").expect("cancel")["jobs"], json!([]));
    api::store_download(
        state.db_path(),
        book,
        format!("{ORIGIN}/1"),
        "Brief.".into(),
    )
    .expect("original");
    let report = api::chapter_health(state.db_path(), book, 0).expect("health");
    let token = report.issues[0].repair_token.as_ref().expect("review");
    let repair = |request: &Value| rpc::terminal(&state, "downloads_repair", request);
    let mut args = json!({"bookId":book,"chapters":[0],"tokens":[token]});
    assert_eq!(repair(&args).unwrap_err(), "downloads.invalid");
    args["confirmed"] = false.into();
    assert_eq!(repair(&args).unwrap_err(), "downloads.confirmation");
    args["confirmed"] = true.into();
    args["consent"] = true.into();
    assert_eq!(repair(&args).unwrap_err(), "downloads.invalid");
    args.as_object_mut().expect("arguments").remove("consent");
    let reviewed = repair(&args).expect("paused repair");
    assert_eq!(reviewed["jobs"][0]["state"], "paused");
    assert_eq!(reviewed["jobs"][0]["title"], "");
    assert!(!reviewed.to_string().contains(token));
    assert_eq!(control("resume").unwrap_err(), "downloads.consent");
    assert_eq!(
        api::read_chapter(state.db_path(), book, 0)
            .expect("retained")
            .text,
        "Brief."
    );
}

#[test]
fn explicit_chapter_capture_requires_the_saved_target_and_never_exports_html() {
    struct Chapter;
    impl ChallengeSolver for Chapter {
        fn solve(&self, _: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
            panic!("chapter fetch must not enter sign-in")
        }

        fn visit(&self, request: SiteRequest) -> Result<SiteOutcome, String> {
            assert!(!request.sign_in);
            assert_eq!(request.capture.expect("chapter capture").url, request.url);
            assert_eq!(request.labels.confirm, "Fetch Chapter Content");
            Ok(SiteOutcome::Captured {
                final_url: request.url,
                html: r#"<html><body><p>Outside the chapter</p><article id="chapter-body"><p>Approved text</p><p>Second paragraph</p></article><form><input value="private"></form></body></html>"#.into(),
            })
        }
    }

    let temp = tempfile::tempdir().expect("profile");
    let state =
        ServerState::with_challenge(ServerConfig::new(temp.path()), Some(Arc::new(Chapter)))
            .expect("local server");
    let row = rpc::terminal(&state, "wasm_install_from_bytes", &install_args()).expect("install");
    let id = linked_fixture(&state);
    let window = api::linked_chapter_window(state.db_path(), id, vec![0])
        .expect("saved link")
        .expect("chapter");
    let mut params = json!({
        "selection":{"sourceId":ID,"expectedSha256":row["sha256"],
            "expectedOrigins":[ORIGIN],"expectedCoverOrigins":[]},
        "origin": ORIGIN, "recoverSession":false,
        "labels":{"back":"Back","reload":"Reload","close":"Close","confirm":"Continue","consent":"Allow"},
        "chapterFetchLabel":"Fetch Chapter Content",
        "book":{"bookId":id,"revision":window.revision,"bookUrl":BOOK},
        "visit":format!("{:032x}", 32)
    });
    let open = |p: &Value| rpc::dispatch(&state, "wasm_open_source_site", p);
    assert!(open(&params).is_err());
    params["chapterIndex"] = 0.into();
    params["page"] = BOOK.into();
    assert_eq!(open(&params).expect_err("wrong URL"), "source.conflict");
    params["page"] = format!("{ORIGIN}/1").into();
    assert_eq!(
        open(&params).expect("chapter fetch"),
        json!({"chapterText":"Approved text\n\nSecond paragraph"})
    );
    let installer = SourceInstaller::new(state.sources_dir());
    assert!(installer.load_cookies(ID).is_empty());
    assert!(installer.load_http_cache(ID).is_empty());
    api::release_idle_library(state.db_path());
}

#[test]
fn explicit_chapter_capture_is_one_use_native_only_and_does_not_replace_cached_or_saved_text() {
    let (_temp, state, selected) = setup();
    let book = linked_fixture(&state);
    let url = format!("{ORIGIN}/1");
    let installer = SourceInstaller::new(state.sources_dir());
    let mut cache = installer.load_http_cache(ID);
    let cached = "<div id='chapter-body'><p>Cached original</p></div>";
    cache.put_url(
        &url,
        &HostHttpResponse {
            status: 200,
            final_url: url.clone(),
            headers: Default::default(),
            body: cached.into(),
        },
        Duration::from_secs(300),
    );
    installer
        .save_http_cache(ID, &cache)
        .expect("seed HTTP cache");
    let window = api::linked_chapter_window(state.db_path(), book, vec![0])
        .unwrap()
        .unwrap();
    let start = || {
        api::wasm_chapter_page_begin_capture(
            state.db_path(),
            state.sources_dir(),
            serde_json::from_value(selected.clone()).unwrap(),
            book,
            window.revision,
            0,
            url.clone(),
        )
        .expect("approved chapter")
        .expect("receipt")
    };
    let finish = |token: String, location: &str, html: Option<&str>| {
        api::wasm_chapter_page_finish_capture(
            state.db_path(),
            state.sources_dir(),
            token,
            location.to_owned(),
            html.map(str::to_owned),
        )
    };
    let html = "<article id='chapter-body'><p>Selected DOM</p><script>private</script></article>";
    let receipt = start();
    assert!(
        rpc::dispatch(
            &state,
            "wasm_chapter_page_finish_capture",
            &json!({
                "receipt":receipt, "html":html, "finalUrl":url
            })
        )
        .is_err()
    );
    let text = finish(receipt.clone(), &url, Some(html))
        .unwrap()
        .expect("parsed chapter");
    assert_eq!(text, "Selected DOM");
    assert!(finish(receipt, &url, Some(html)).is_err());
    // The guest stage is read-only. Only the library command may commit.
    assert!(
        !api::chapter_heading_at(state.db_path(), book, 0)
            .unwrap()
            .unwrap()
            .available
    );
    api::store_linked_download(state.db_path(), book, window.revision, 0, url.clone(), text)
        .expect("store missing text");
    api::release_idle_library(state.db_path());
    assert_eq!(
        api::read_chapter(state.db_path(), book, 0).unwrap().text,
        "Selected DOM"
    );
    let newer = "<article id='chapter-body'><p>Preview only</p></article>";
    let preview = finish(start(), &url, Some(newer)).unwrap().unwrap();
    assert_eq!(preview, "Preview only");
    // A competing download winning the race cannot be overwritten.
    api::store_linked_download(
        state.db_path(),
        book,
        window.revision,
        0,
        url.clone(),
        preview,
    )
    .expect("keep first copy");
    assert_eq!(
        api::read_chapter(state.db_path(), book, 0).unwrap().text,
        "Selected DOM"
    );
    assert_eq!(
        installer.load_http_cache(ID).get_url(&url).unwrap().body,
        cached
    );
    assert!(installer.load_cookies(ID).is_empty());
    api::release_idle_library(state.db_path());
}

#[test]
fn explicit_chapter_capture_rejects_cancel_navigation_replay_and_revoked_access() {
    let (_temp, state, selected) = setup();
    let book = linked_fixture(&state);
    let url = format!("{ORIGIN}/1");
    let window = api::linked_chapter_window(state.db_path(), book, vec![0])
        .unwrap()
        .unwrap();
    let start = || {
        api::wasm_chapter_page_begin_capture(
            state.db_path(),
            state.sources_dir(),
            serde_json::from_value(selected.clone()).unwrap(),
            book,
            window.revision,
            0,
            url.clone(),
        )
        .expect("start")
        .expect("receipt")
    };
    let finish = |token: String, location: &str, html: Option<&str>| {
        api::wasm_chapter_page_finish_capture(
            state.db_path(),
            state.sources_dir(),
            token,
            location.to_owned(),
            html.map(str::to_owned),
        )
    };
    let html = "<div id='chapter-body'><p>Chapter</p></div>";
    let cancelled = start();
    assert_eq!(finish(cancelled.clone(), &url, None).unwrap(), None);
    assert!(finish(cancelled, &url, Some(html)).is_err());
    let navigated = start();
    assert!(finish(navigated.clone(), BOOK, Some(html)).is_err());
    assert!(finish(navigated, &url, Some(html)).is_err());
    let token = start();
    assert!(
        api::wasm_source_cache_webview_checked(
            state.sources_dir(),
            ID.into(),
            url.clone(),
            url.clone(),
            html.into(),
            vec![],
            token.clone()
        )
        .is_err()
    );
    assert!(finish(token, &url, Some(html)).is_err());
    let legacy =
        api::wasm_source_begin_webview(state.sources_dir(), ID.into(), url.clone()).unwrap();
    assert!(finish(legacy, &url, Some(html)).is_err());
    let (_other, other, _) = setup();
    assert!(
        api::wasm_chapter_page_finish_capture(
            other.db_path(),
            state.sources_dir(),
            start(),
            url.clone(),
            Some(html.into())
        )
        .is_err()
    );
    for forbidden in [
        "<p>Unrelated page</p>",
        "<title>Just a moment</title><div id='chapter-body'><p>Verification</p></div>",
        "<form><input type='password'></form><div id='chapter-body'><p>Login</p></div>",
        "<div id='chapter-body'><p>Partial</p><img src='/a.png'></div>",
    ] {
        assert!(finish(start(), &url, Some(forbidden)).is_err());
    }
    let oversized = "é".repeat(524_289);
    assert!(finish(start(), &url, Some(&oversized)).is_err());
    let token = start();
    api::wasm_set_source_enabled(state.sources_dir(), ID.into(), false).expect("revoke");
    assert!(finish(token, &url, Some(html)).is_err());
    let installer = SourceInstaller::new(state.sources_dir());
    assert!(installer.load_cookies(ID).is_empty());
    assert!(installer.load_http_cache(ID).is_empty());
    assert!(
        !api::chapter_heading_at(state.db_path(), book, 0)
            .unwrap()
            .unwrap()
            .available
    );
    api::release_idle_library(state.db_path());
}

// The fixture's csr-challenge path invokes only the host WebView import. An
// address literal avoids DNS and the test solver never opens a browser.
const CHALLENGE_ORIGIN: &str = "https://93.184.216.34";

#[test]
fn desktop_visits_open_the_reviewed_browse_book_and_chapter_urls_without_capture() {
    #[derive(Default)]
    struct Visits(std::sync::Mutex<Vec<String>>);

    impl ChallengeSolver for Visits {
        fn solve(&self, _: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
            panic!("ordinary visits must not enter the challenge solver")
        }

        fn visit(&self, request: SiteRequest) -> Result<SiteOutcome, String> {
            assert_eq!(request.origin, ORIGIN);
            assert!(!request.sign_in && !request.cancelled());
            assert!(request.capture.is_none(), "the fixture has no page parser");
            self.0.lock().expect("visits").push(request.url);
            Ok(SiteOutcome::Continued)
        }
    }

    let temp = tempfile::tempdir().expect("profile");
    let visits = Arc::new(Visits::default());
    let state = ServerState::with_challenge(ServerConfig::new(temp.path()), Some(visits.clone()))
        .expect("local server");
    let row = rpc::terminal(&state, "wasm_install_from_bytes", &install_args()).expect("install");
    let id = linked_fixture(&state);
    let window = api::linked_chapter_window(state.db_path(), id, vec![0])
        .expect("saved link")
        .expect("chapter");
    let mut params = json!({
        "selection":{"sourceId":ID,"expectedSha256":row["sha256"],
            "expectedOrigins":[ORIGIN],"expectedCoverOrigins":[]},
        "origin": ORIGIN, "recoverSession":false,
        "labels":{"back":"Back","reload":"Reload","close":"Close","confirm":"Continue","consent":"Allow"}
    });
    let open = |params: &Value, key: u32| {
        let mut request = params.clone();
        request["visit"] = format!("{key:032x}").into();
        rpc::dispatch(&state, "wasm_open_source_site", &request)
    };
    assert_eq!(open(&params, 1).expect("browse"), "continued");
    params["book"] = json!({"bookId":id,"revision":window.revision,"bookUrl":BOOK});
    params["fetchLabel"] = "Fetch".into();
    assert_eq!(open(&params, 2).expect("book"), "continued");
    let chapter = format!("{ORIGIN}/1");
    params["chapterIndex"] = 0.into();
    params["page"] = chapter.clone().into();
    assert!(
        open(&params, 3).is_err(),
        "a chapter cannot use the book capture path"
    );
    params
        .as_object_mut()
        .expect("request")
        .remove("fetchLabel");
    assert_eq!(open(&params, 4).expect("chapter"), "continued");
    params["page"] = BOOK.into();
    assert_eq!(
        open(&params, 5).expect_err("wrong chapter"),
        "source.conflict"
    );
    params["page"] = chapter.clone().into();
    params["book"]["revision"] = (window.revision + 1).into();
    assert_eq!(open(&params, 6).expect_err("stale link"), "source.conflict");
    assert_eq!(
        visits.0.lock().expect("visits").as_slice(),
        [ORIGIN, BOOK, chapter.as_str()]
    );
    let installer = SourceInstaller::new(state.sources_dir());
    assert!(installer.load_cookies(ID).is_empty());
    assert!(installer.load_http_cache(ID).is_empty());
    api::release_idle_library(state.db_path());
}

struct Reinstall(String);

impl ChallengeSolver for Reinstall {
    fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
        api::wasm_install_from_bytes(
            self.0.clone(),
            module(),
            vec![ORIGIN.into(), CHALLENGE_ORIGIN.into()],
            vec!["https://images.example.test".into()],
        )?;
        Ok(Some(SolvedChallenge {
            final_url: request.url.clone(),
            html: r#"<div id="chapter-body"><p>Obsolete page</p></div>"#.into(),
            cookies: vec![ChallengeCookie {
                name: "session".into(),
                value: "obsolete".into(),
                domain: "93.184.216.34".into(),
                path: "/".into(),
                secure: true,
                expires_at_unix: None,
            }],
        }))
    }
}

#[test]
fn same_digest_replacement_during_browser_verification_discards_page_and_cookies() {
    let temp = tempfile::tempdir().expect("fixture");
    let config = ServerConfig::new(temp.path());
    let dir = temp.path().join("wasm_sources");
    let state = ServerState::with_challenge(
        config,
        Some(Arc::new(Reinstall(dir.to_string_lossy().into_owned()))),
    )
    .expect("server");
    api::wasm_install_from_bytes(
        state.sources_dir(),
        module(),
        vec![ORIGIN.into(), CHALLENGE_ORIGIN.into()],
        vec![],
    )
    .expect("fixture");
    let params = json!({"sourceId":ID,
        "chapterKey":format!("{CHALLENGE_ORIGIN}/chapter/csr-challenge/reapproved")});
    let result = rpc::envelope(&state, "wasm_source_chapter_content", &params);
    assert_eq!(result, json!({"ok":false,"error":"source.conflict"}));
    let installer = SourceInstaller::new(dir);
    assert!(installer.load_cookies(ID).is_empty());
    assert!(installer.load_http_cache(ID).is_empty());
}

struct AccountChange {
    rotate: Option<String>,
    cancel: bool,
}

fn change_account(dir: &str) -> Result<(), String> {
    api::wasm_source_merge_cookies(
        dir.into(),
        ID.into(),
        vec![omnira_engine::data::wasm_sources::WasmCookie {
            name: "session".into(),
            value: "current".into(),
            domain: "93.184.216.34".into(),
            path: "/".into(),
            secure: true,
            expires_at_unix: None,
        }],
    )
}

impl ChallengeSolver for AccountChange {
    fn solve_current(
        &self,
        request: &ChallengeRequest,
        cancelled: Arc<std::sync::atomic::AtomicBool>,
    ) -> Result<Option<SolvedChallenge>, String> {
        let response = self.solve(request)?;
        if self.cancel {
            cancelled.store(true, std::sync::atomic::Ordering::Release);
        }
        Ok(response)
    }

    fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
        if let Some(dir) = &self.rotate {
            change_account(dir)?;
        }
        Ok(Some(SolvedChallenge {
            final_url: request.url.clone(),
            html: "<div id='chapter-body'><p>Checked handoff</p></div>".into(),
            cookies: vec![ChallengeCookie {
                name: "session".into(),
                value: "rendered".into(),
                domain: "93.184.216.34".into(),
                path: "/".into(),
                secure: true,
                expires_at_unix: None,
            }],
        }))
    }
}

#[test]
fn desktop_solver_commits_only_for_the_account_that_started_verification() {
    // The fixture's csr-challenge branch calls webview::get. The host issues
    // a read1 receipt for that command, never permission to change accounts.
    for (seeded, changed, cancel) in [
        (false, false, false),
        (true, false, false),
        (false, true, false),
        (true, false, true),
    ] {
        let temp = tempfile::tempdir().expect("profile");
        let dir = temp.path().join("wasm_sources");
        let solver = AccountChange {
            rotate: changed.then(|| dir.to_string_lossy().into_owned()),
            cancel,
        };
        let state =
            ServerState::with_challenge(ServerConfig::new(temp.path()), Some(Arc::new(solver)))
                .expect("server");
        api::wasm_install_from_bytes(
            state.sources_dir(),
            module(),
            vec![ORIGIN.into(), CHALLENGE_ORIGIN.into()],
            vec![],
        )
        .expect("fixture");
        if seeded {
            change_account(&state.sources_dir()).expect("existing account");
        }
        let key = format!("{CHALLENGE_ORIGIN}/chapter/csr-challenge/account");
        let params = json!({"sourceId":ID,"chapterKey":key, "sourceVisit":"a".repeat(32)});
        let result = rpc::envelope(&state, "wasm_source_chapter_content", &params);
        let installer = SourceInstaller::new(dir);
        if cancel {
            assert_eq!(result, json!({"ok":false,"error":"source.cancelled"}));
            assert!(installer.load_http_cache(ID).is_empty());
        } else if changed {
            assert_eq!(result, json!({"ok":false,"error":"source.conflict"}));
            assert!(installer.load_http_cache(ID).is_empty());
        } else {
            assert_eq!(result["result"][0]["text"], "Checked handoff");
            assert!(installer.load_http_cache(ID).get_url(&key).is_none());
        }
        let jar = installer.load_cookies(ID);
        if seeded || changed {
            let value = serde_json::to_value(jar).expect("fixture session");
            assert_eq!(value["cookies"].as_array().expect("cookies").len(), 1);
            assert_eq!(value["cookies"][0]["value"], "current");
        } else {
            assert!(jar.is_empty());
        }
    }
}

#[test]
fn desktop_checked_legacy_verification_imports_scoped_cookies_only_once_for_the_original_account() {
    // An explicit checked legacy handoff starts before any interrupted guest
    // read. Its single-use receipt binds the reviewed site and cookie state.
    for changed in [false, true] {
        let temp = tempfile::tempdir().expect("profile");
        let state = ServerState::new(ServerConfig::new(temp.path())).expect("server");
        api::wasm_install_from_bytes(
            state.sources_dir(),
            module(),
            vec![ORIGIN.into(), CHALLENGE_ORIGIN.into()],
            vec![],
        )
        .expect("fixture");
        let url = format!("{CHALLENGE_ORIGIN}/chapter/csr-challenge/account");
        let start = rpc::envelope(
            &state,
            "wasm_source_begin_webview",
            &json!({"sourceId":ID,"url":url}),
        );
        let receipt = start["result"].as_str().expect("approved session");
        if changed {
            change_account(&state.sources_dir()).expect("account changed during verification");
        }
        let params = json!({
            "sourceId":ID, "url":url, "finalUrl":url, "receipt":receipt,
            "body":"<div id='chapter-body'><p>Checked handoff</p></div>",
            "cookies":[{"name":"session","value":"rendered","domain":"93.184.216.34","path":"/","secure":true}]
        });
        let complete = || rpc::envelope(&state, "wasm_source_cache_webview_checked", &params);
        let result = complete();
        let installer = SourceInstaller::new(state.sources_dir());
        let conflict = json!({"ok":false,"error":"source.conflict"});
        if changed {
            assert_eq!(result, conflict);
            assert!(installer.load_http_cache(ID).is_empty());
        } else {
            assert_eq!(result["ok"], true);
            let read = rpc::envelope(
                &state,
                "wasm_source_chapter_content",
                &json!({"sourceId":ID,"chapterKey":url}),
            );
            assert_eq!(read["result"][0]["text"], "Checked handoff");
        }
        assert_eq!(complete(), conflict);
        let jar = serde_json::to_value(installer.load_cookies(ID)).expect("fixture session");
        assert_eq!(jar["cookies"].as_array().expect("session").len(), 1);
        assert_eq!(jar["cookies"][0]["domain"], "93.184.216.34");
        assert_eq!(
            jar["cookies"][0]["value"],
            if changed { "current" } else { "rendered" }
        );
    }
}

#[test]
fn terminal_and_browser_comparison_tokens_cannot_be_exchanged() {
    let (_temp, state, _args) = setup();
    let dir = state.sources_dir();
    let token = api::wasm_compare_start(dir.clone(), "Fixture".into(), vec![], None)
        .expect("interactive empty comparison");
    let params = json!({"token":token});
    assert_eq!(
        rpc::terminal(&state, "wasm_compare_poll", &params).unwrap_err(),
        "comparison.stale"
    );
    rpc::terminal(&state, "wasm_compare_cancel", &params).expect("idempotent");
    let browser = api::wasm_compare_poll(dir.clone(), token.clone(), None, None)
        .expect("browser comparison is intact");
    assert!(browser.finished);
    api::wasm_compare_cancel(dir, token).expect("cleanup");
}
