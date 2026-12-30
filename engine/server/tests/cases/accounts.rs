use super::{TestServer, rpc, rpc_err, rpc_ok};
use serde_json::json;

#[test]
fn sync_settings_reject_stale_writes_and_keep_keys_out_of_views() {
    let server = TestServer::start();
    let addr = server.addr();
    let initial = rpc_ok(addr, "sync_config_load", json!({}));
    let project = json!({"db":"other","revision":initial["revision"],"url":"https://demo.supabase.co/","anonKey":"public-test-only"});
    let configured = rpc_ok(addr, "sync_config_project", project.clone());
    assert_eq!(configured["readingUrl"], "https://demo.supabase.co");
    assert_eq!(configured["hasSingleKey"], true);
    assert!(!configured.to_string().contains("public-test-only"));
    assert_eq!(
        rpc_err(addr, "sync_config_project", project),
        "syncConfig.stale"
    );
    let current = rpc_ok(
        addr,
        "sync_config_update",
        json!({"revision":configured["revision"],"patch":{"wifiSyncPort":19145,"maxLocalBackups":4}}),
    );
    assert_eq!(rpc_ok(addr, "sync_config_load", json!({})), current);
    let read = json!({"revision":current["revision"]});
    assert!(rpc_err(addr, "sync_config_connections", read.clone()).contains("unknown RPC"));
    let backup = rpc_ok(addr, "sync_config_export", read.clone());
    let cleared = rpc_ok(addr, "sync_config_clear", read.clone());
    assert_eq!(cleared["configured"], false);
    assert_eq!(cleared["wifiSyncPort"], 19145);
    assert_eq!(
        rpc_err(addr, "sync_config_export", read),
        "syncConfig.stale"
    );
    let imported = rpc_ok(
        addr,
        "sync_config_import",
        json!({"revision":cleared["revision"],"text":backup}),
    );
    assert_eq!(imported["readingUrl"], current["readingUrl"]);
    assert_eq!(imported["wifiSyncPort"], 19145);
    assert_eq!(
        rpc_err(
            addr,
            "sync_config_load",
            json!({"defaults":{"projects":[{"project":"private-test-email"}]}})
        ),
        "syncConfig.invalid"
    );
}

#[test]
fn tracking_rpc_is_typed_and_does_not_expose_the_legacy_vault() {
    use omnira_engine::api;

    let server = TestServer::start();
    let addr = server.addr();
    let raw = json!({"namespace":"omnira_tracking","key":"omnira.tracking.v1.aniList","value":"private-token"});
    for method in ["vault_read", "vault_replace"] {
        assert_eq!(rpc_err(addr, method, raw.clone()), "tracking.rejected");
    }
    assert_eq!(rpc(addr, "tracking_import", raw)["ok"], false);
    // Only the native host can provision the test vault. Keep keys out of RPC.
    #[cfg(not(windows))]
    assert_eq!(
        rpc_err(addr, "tracking_accounts", json!({})),
        "tracking.storage"
    );
    let db = server
        .data_dir()
        .join("library.sqlite3")
        .display()
        .to_string();
    api::device_vault_slot(db.clone()).expect("test vault slot");
    let key = api::device_vault_create(db.clone()).expect("test vault key");
    api::device_vault_unlock(db, key).expect("unlock test vault");
    let rows = rpc_ok(addr, "tracking_accounts", json!({"db":"ignored"}));
    assert_eq!(rows.as_array().expect("trackers").len(), 5);
    assert_eq!(rows[0]["tracker"], "aniList");
    assert!(
        rows.as_array()
            .expect("trackers")
            .iter()
            .all(|row| row["connected"] == false)
    );
    assert_eq!(
        rpc_err(
            addr,
            "tracking_connect",
            json!({"input":{"tracker":"private-token"}})
        ),
        "tracking.rejected"
    );
    assert_eq!(
        rpc_err(
            addr,
            "tracking_change",
            json!({"change":{"action":"unknown"}})
        ),
        "tracking.rejected"
    );
    assert_eq!(
        rpc_err(
            addr,
            "tracking_search",
            json!({"tracker":"kitsu","revision":"","query":" "})
        ),
        "tracking.rejected"
    );
    assert_eq!(
        rpc_err(
            addr,
            "tracking_origin",
            json!({"address":"http://127.0.0.1"})
        ),
        "tracking.rejected"
    );
    assert_eq!(
        rpc_ok(
            addr,
            "tracking_origin",
            json!({"address":"https://example.org/"})
        ),
        "https://example.org"
    );
    let answer = rpc_ok(
        addr,
        "tracking_authorize",
        json!({"tracker":"aniList","clientId":"12345","reply":"OK"}),
    );
    assert!(
        answer["url"]
            .as_str()
            .expect("auth")
            .starts_with("https://anilist.co/")
    );
    assert!(answer["attemptId"].is_null());
    rpc_ok(addr, "tracking_cancel", json!({"attemptId":"expired"}));
    assert_eq!(
        rpc_err(addr, "tracking_finish", json!({"attemptId":"expired"})),
        "tracking.stale"
    );
    rpc_ok(addr, "tracking_record", json!({"incognito":true}));
    rpc_ok(
        addr,
        "tracking_record",
        json!({"incognito":false,"bookId":1,"chapter":1,"total":8}),
    );
    assert_eq!(rpc_ok(addr, "tracking_accounts", json!({})), rows);
}

#[cfg(target_os = "windows")]
#[test]
fn protected_tracking_migration_recovers_siblings_and_never_resurrects_sign_out() {
    use omnira_server::dpapi::{protect_vault_bytes, unprotect_vault_bytes};
    let server = TestServer::start();
    let addr = server.addr();
    let path = server.data_dir().join("vault.json");
    // Only an existing local book can own the migrated tracker binding.
    // The second legacy row points at an absent book and must stay private.
    let book = rpc_ok(
        addr,
        "save_book",
        json!({
            "title":"A Winter Passage","author":"A. River",
            "chapters":[{"title":"Departure","text":"The river froze."}]
        }),
    );
    let id = book["id"].as_u64().expect("saved book");
    let missing = id + 1;
    let legacy = json!({"provider":"aniList","token":"private-tracker-test-000001","id":"8","name":"Reader","books":[
        {"book":id,"id":"11","title":"A Winter Passage","total":10,"auto":true,"reading":{"chapter":2,"status":"reading","score":6}},
        {"book":missing,"id":"12","title":"Absent title","total":10,"auto":true,"reading":{"chapter":1,"status":"reading","score":4}}
    ]});
    let old = json!({"omnira_lock":{"pin":"keep"},"omnira_tracking":{
        "omnira.tracking.v1.aniList":legacy.to_string(),
        "omnira.tracking.v1.kitsu":"invalid"
    }});
    std::fs::write(
        &path,
        protect_vault_bytes(old.to_string().as_bytes()).expect("encrypt"),
    )
    .expect("vault");
    rpc_ok(addr, "tracking_record", json!({"incognito":true}));
    let file = || {
        serde_json::from_slice::<serde_json::Value>(
            &unprotect_vault_bytes(&std::fs::read(&path).expect("vault")).expect("decrypt"),
        )
        .expect("json")
    };
    assert_eq!(file(), old);
    let accounts = rpc_ok(addr, "tracking_accounts", json!({"bookId":id}));
    assert_eq!(accounts[0]["connected"], true);
    assert_eq!(accounts[0]["link"]["title"]["title"], "A Winter Passage");
    let orphan = rpc_ok(addr, "tracking_accounts", json!({"bookId":missing}));
    assert_eq!(orphan[0]["connected"], true);
    assert!(orphan[0]["link"].is_null());
    assert!(!orphan.to_string().contains("Absent title"));
    assert_eq!(accounts[2]["unreadable"], true);
    assert!(!accounts.to_string().contains("private-tracker-test"));
    assert_eq!(
        file(),
        json!({"omnira_lock":{"pin":"keep"},"omnira_tracking":{"omnira.tracking.v1.kitsu":"invalid"}})
    );
    assert!(rpc_ok(addr, "tracking_accounts", json!({}))[0]["link"].is_null());
    let disconnect = json!({"change":{"tracker":"aniList","revision":accounts[0]["revision"],"action":"disconnect"}});
    rpc_ok(addr, "tracking_change", disconnect.clone());
    assert_eq!(
        rpc_err(addr, "tracking_change", disconnect),
        "tracking.stale"
    );
    assert_eq!(
        rpc_ok(addr, "tracking_accounts", json!({}))[0]["connected"],
        false
    );
}
