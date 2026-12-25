//! Support data may explain a failure without repairing or replacing the database.
use super::{TestServer, install_fixture_source, rpc_err, rpc_ok, translation_book};
use serde_json::json;

#[test]
fn diagnostics_are_read_only_and_the_server_library_is_authoritative() {
    let server = TestServer::start();
    let addr = server.addr();
    let db = server.data_dir().join("library.sqlite3");
    let requested = json!({"db":"ignored","checkIntegrity":true});
    let probe = || rpc_ok(addr, "library_diagnostics", requested.clone());
    assert_eq!(probe()["status"], "missing");
    assert!(!db.exists());
    assert!(rpc_err(addr, "library_diagnostics", json!({})).contains("checkIntegrity"));
    translation_book(addr);
    let quick = rpc_ok(addr, "library_diagnostics", json!({"checkIntegrity":false}));
    assert_eq!(quick["status"], "counted");
    let check = probe();
    assert_eq!(check["status"], "healthy");
    assert_eq!(quick["counts"], check["counts"]);
    assert_eq!(check["counts"]["books"], 1);
    assert_eq!(check["counts"]["chapters"], 1);
    assert_eq!(check["counts"]["downloadedChapters"], 1);
    assert_eq!(check["counts"]["queuedDownloads"], 0);
    assert!(!check.to_string().contains("Lighthouse"));
    let stats = rpc_ok(addr, "reading_statistics", json!({"today":20025}));
    assert_eq!(stats["insights"]["xp"], 0);
    assert_eq!(stats["insights"]["buddy"], "start");
    let badges = stats["insights"]["badges"].as_array().expect("badges");
    assert_eq!(badges.len(), 19);
    for (id, unit) in [
        ("first_chapter", "chapter"),
        ("first_book", "book"),
        ("night_owl", "session"),
        ("quote_collector", "quote"),
    ] {
        assert!(
            badges
                .iter()
                .any(|entry| entry["id"] == id && entry["unit"] == unit)
        );
    }
}

#[test]
fn diagnostics_preserve_a_damaged_database_and_hide_paths() {
    let server = TestServer::start();
    let path = server.data_dir().join("library.sqlite3");
    let content = b"synthetic unreadable data";
    std::fs::write(&path, content).expect("fixture");
    let data = rpc_ok(
        server.addr(),
        "library_diagnostics",
        json!({"checkIntegrity":true}),
    );
    assert_eq!(data["status"], "damaged");
    assert!(data["counts"].is_null());
    assert!(!data.to_string().contains("library.sqlite3"));
    assert_eq!(std::fs::read(path).expect("unchanged"), content);
}

#[test]
fn repository_installs_require_a_bound_identity_before_any_download() {
    let server = TestServer::start();
    let addr = server.addr();
    let method = "wasm_install_from_url_for_source";
    assert!(rpc_err(addr, method, json!({})).contains("entry"));
    let params = json!({"entry": {
        "id":"../untrusted","name":"Invalid", "lang":"en","version":1,"abi":1,"nsfw":false,
        "wasmUrl":"file:///not-an-install", "sha256":"0".repeat(64),
        "origins":["https://fixture.example.test"], "coverOrigins":[], "description":"",
    }});
    assert_eq!(rpc_err(addr, method, params), "source.id_mismatch");
    assert_eq!(rpc_ok(addr, "wasm_list_sources", json!({})), json!([]));
}

#[test]
fn repository_artwork_requires_a_profile_review_and_exact_install() {
    let server = TestServer::start();
    let addr = server.addr();
    let invalid = json!({"dir":"ignored","url":"file:///not-an-index"});
    assert_eq!(
        rpc_err(addr, "wasm_fetch_repository_index_for_preview", invalid),
        "source.conflict"
    );
    let row = json!({"dir":"ignored","sourceId":"test.fixture.novel","moduleSha256":"a".repeat(64),
        "repositoryUrl":"https://repo.example.test/index.json","iconUrl":"https://repo.example.test/icon.png"});
    assert_eq!(
        rpc_ok(addr, "wasm_repository_icon", row.clone()),
        json!(null)
    );
    assert_eq!(rpc_ok(addr, "wasm_source_icon", row.clone()), json!(null));
    install_fixture_source(addr);
    assert_eq!(rpc_ok(addr, "wasm_source_icon", row), json!(null));
}

#[test]
fn reviewed_book_pages_use_the_server_profile_and_reject_unbound_writes() {
    let server = TestServer::start();
    let addr = server.addr();
    install_fixture_source(addr);
    let url = "https://fixture.example.test/book/1";
    let source = "test.fixture.novel";
    let book = rpc_ok(
        addr,
        "link_source_book",
        json!({"details":{
            "sourceId":source,"bookUrl":url,"title":"Bound","author":"A","synopsis":"",
            "chapters":[{"title":"One","url":"https://fixture.example.test/chapter/1"}]
        }}),
    );
    let read = || rpc_ok(addr, "refresh_targets", json!({"bookIds":[book["id"]]}));
    let before = read();
    let mut params = json!({"db":"ignored","dir":"ignored","sourceId":source,
        "bookId":book["id"],"revision":before[0]["revision"],"bookUrl":url,"plain":false});
    assert_eq!(
        rpc_err(addr, "wasm_book_page_open", params.clone()),
        "page.permission"
    );
    params["plain"] = json!(true);
    // The existing v1 fixture has no declaration. Opening cannot perform I/O.
    assert_eq!(
        rpc_err(addr, "wasm_book_page_open", params.clone()),
        "page.unsupported"
    );
    params["bookUrl"] = json!("https://other.invalid/private");
    assert_eq!(rpc_err(addr, "wasm_book_page_open", params), "page.stale");
    let invalid = json!({"sessionId":"x","pageId":"y","receipt":"z","action":"chapters"});
    for method in ["wasm_book_page_prepare", "wasm_book_page_apply"] {
        assert_eq!(rpc_err(addr, method, invalid.clone()), "page.stale");
    }
    for method in ["wasm_book_page_discard", "wasm_book_page_close"] {
        assert_eq!(rpc_ok(addr, method, invalid.clone()), json!(null));
    }
    assert_eq!(read(), before);
}

#[test]
fn source_diagnostics_use_installed_metadata_and_reject_stale_cover_approvals() {
    let server = TestServer::start();
    let addr = server.addr();
    install_fixture_source(addr);
    let installed = rpc_ok(addr, "wasm_list_sources", json!({}));
    let source = &installed[0];
    let input = json!({"sourceId":source["id"],"dir":"ignored","repositoryUrl":"https://other.invalid/private?token=sample"});
    let report = rpc_ok(addr, "source_diagnostics", input);
    assert_eq!(report["id"], source["id"]);
    assert_eq!(report["sha256"], source["sha256"]);
    assert_eq!(report["localInstall"], true);
    assert!(report["repositoryOrigin"].is_null());
    assert!(!report.to_string().contains("private"));
    assert_eq!(
        rpc_err(
            addr,
            "source_diagnostics",
            json!({"sourceId":"../untrusted"})
        ),
        "diagnostics.invalidSource"
    );
    let request = json!({"sourceId":source["id"],"expectedSha256":"0".repeat(64),"url":"https://fixture.example.test/private?token=redacted"});
    assert_eq!(
        rpc_err(addr, "wasm_source_cover_preview", request),
        "cover.unavailable"
    );
}

#[test]
fn http_issues_fresh_ids_and_runtime_counters_match_the_engine() {
    use nextreader_engine::{
        api,
        data::telemetry::{self, Layer, Level},
    };
    let server = TestServer::start();
    let addr = server.addr();
    let root = server.data_dir();
    let db = root.join("library.sqlite3").display().to_string();
    assert_eq!(
        rpc_err(addr, "runtime_diagnostics", json!({})),
        "diagnostics.missing"
    );
    assert!(!root.join("library.sqlite3").exists());
    translation_book(addr);
    let params = json!({"db":"ignored"});
    // Sample identical physical files on both sides. A checkpoint between
    // snapshots can move rows from the WAL into the database.
    api::release_idle_library(db.clone());
    let stored = api::runtime_diagnostics(db.clone()).expect("read-only snapshot");
    let response = super::rpc(addr, "runtime_diagnostics", params);
    assert_eq!(
        response["result"],
        serde_json::to_value(stored).expect("json")
    );
    assert!(response.get("operationId").is_none());
    telemetry::configure(&root, Level::Detailed).expect("enable");
    let supplied = "0123456789abcdef0123456789abcdef";
    let body =
        json!({"method":"list_books","params":{"token":"confidential"},"operationId":supplied})
            .to_string();
    let reply = super::rpc_raw(addr, &body);
    let envelope = reply.json();
    assert_eq!(envelope["ok"], true);
    let id = envelope["operationId"].as_str().expect("server id");
    assert_ne!(id, supplied);
    assert!(telemetry::valid_id(id));
    let events = telemetry::events(&root, Some(id)).expect("snapshot");
    for layer in [Layer::Http, Layer::Bridge, Layer::Engine, Layer::Database] {
        assert!(events.iter().any(|e| e.success && e.layer == layer));
    }
    let http = events
        .iter()
        .find(|e| e.layer == Layer::Http)
        .expect("http event");
    assert_eq!(http.request_bytes, Some(body.len() as u64));
    assert_eq!(http.response_bytes, Some(reply.body.len() as u64));
    let failure = super::rpc(addr, "confidential-classified", json!({}));
    assert_eq!(failure["ok"], false);
    let id = failure["operationId"].as_str().expect("failed op");
    assert!(
        telemetry::events(&root, Some(id))
            .expect("recorded")
            .iter()
            .any(|e| !e.success && e.layer == Layer::Http && e.operation == "other")
    );
    let recording = std::fs::read_to_string(root.join(telemetry::FILE_NAME)).expect("recording");
    for secret in ["Lighthouse", "confidential", "library.sqlite3", supplied] {
        assert!(!recording.contains(secret));
    }
    api::release_idle_library(db);
}
