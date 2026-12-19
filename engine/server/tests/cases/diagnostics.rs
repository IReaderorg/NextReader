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
    assert_eq!(
        stats["insights"]["badges"]
            .as_array()
            .expect("badges")
            .len(),
        9
    );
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
