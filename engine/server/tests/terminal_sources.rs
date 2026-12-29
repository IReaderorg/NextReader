//! Exercise the real guarded terminal and ordinary browser dispatch on one
//! private server state. No external traffic or host WebView is needed.
use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64};
use omnira_engine::{
    api,
    domain::linked::{LinkedChapter, LinkedDetails},
};
use omnira_server::{
    ServerConfig, ServerState,
    challenge::{ChallengeCookie, ChallengeRequest, ChallengeSolver, SolvedChallenge},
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

#[test]
fn terminal_queue_uses_the_owned_database_and_requires_explicit_consent_to_start() {
    let (_temp, state, _args) = setup();
    let book = api::link_source_book(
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
    .id;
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

// The fixture's csr-challenge path invokes only the host WebView import. An
// address literal avoids DNS and the test solver never opens a browser.
const CHALLENGE_ORIGIN: &str = "https://93.184.216.34";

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

struct AccountChange(Option<String>);

impl ChallengeSolver for AccountChange {
    fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
        if let Some(dir) = &self.0 {
            api::wasm_source_merge_cookies(
                dir.clone(),
                ID.into(),
                vec![omnira_engine::data::wasm_sources::WasmCookie {
                    name: "session".into(),
                    value: "current".into(),
                    domain: "93.184.216.34".into(),
                    path: "/".into(),
                    secure: true,
                    expires_at_unix: None,
                }],
            )?;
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
    for changed in [false, true] {
        let temp = tempfile::tempdir().expect("profile");
        let dir = temp.path().join("wasm_sources");
        let solver = AccountChange(changed.then(|| dir.to_string_lossy().into_owned()));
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
        let params = json!({"sourceId":ID,"chapterKey":format!("{CHALLENGE_ORIGIN}/chapter/csr-challenge/account")});
        let result = rpc::envelope(&state, "wasm_source_chapter_content", &params);
        let installer = SourceInstaller::new(dir);
        if changed {
            assert_eq!(result, json!({"ok":false,"error":"source.conflict"}));
            assert!(installer.load_http_cache(ID).is_empty());
        } else {
            assert_eq!(result["result"][0]["text"], "Checked handoff");
        }
        let jar = serde_json::to_value(installer.load_cookies(ID)).expect("fixture session");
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
