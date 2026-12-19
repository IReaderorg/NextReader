use nextreader_engine::{
    api,
    data::{
        kv::{self, KvEntry, LegacySource},
        sqlite::evict_path,
    },
    domain::Chapter,
};
use rusqlite::{Connection, params};
use serde_json::{Value, json};

const KEY: &str = "storage.cloudSync.v1";

fn library() -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("temp dir");
    let db = dir.path().join("library.db").display().to_string();
    let book = api::save_book(
        db.clone(),
        "Tale".into(),
        "Author".into(),
        vec![
            Chapter {
                title: "One".into(),
                text: "A".into(),
            },
            Chapter {
                title: "Two".into(),
                text: "B".into(),
            },
        ],
    )
    .expect("book");
    evict_path(&db);
    (dir, db, book.id)
}

fn legacy(value: Value) -> KvEntry {
    KvEntry {
        key: format!("flutter.{KEY}"),
        value_type: "String".into(),
        value_json: serde_json::to_string(&value.to_string()).expect("legacy"),
    }
}

fn prior() -> Value {
    json!({
        "queue":[{"id":"q1","entityType":"book","entityId":"1","summary":"local","updatedAtMs":1000,"attempts":2,"lastError":"private failure"}],
        "conflicts":[{"id":"c2","entityType":"book","entityId":"2","title":"Prior","localSummary":"ch 1","remoteSummary":"ch 5","localUpdatedAtMs":1000,"remoteUpdatedAtMs":2000}],
        "devices":[{"id":"device-current","name":"Desk","platform":"Windows Desktop","fingerprint":"001122aabbcc","addedAtMs":1000,"lastActiveAtMs":1400,"isCurrent":true,"revoked":false}],
        "conflictStrategy":"keepRemote","lastSyncedAtMs":1500,"lastResultMessage":"private result",
        "oauth":{"googleClientId":"google-client","googleAccountLabel":"Test account","googleConnected":true,"hasGoogleAccessToken":true,"hasGoogleRefreshToken":false,"pendingStateToken":"discard-me","lastCallbackSummary":"do not store"}
    })
}

#[test]
fn legacy_cloud_state_retires_the_blob_without_preserving_oauth_nonces_or_raw_errors() {
    for source in [LegacySource::Native, LegacySource::Server] {
        let (_dir, db, _) = library();
        kv::import_legacy(&db, source, vec![legacy(prior())]).expect("migrate");
        assert!(kv::get_all(&db).expect("preferences").is_empty());
        assert!(kv::set(&db, KEY.into(), "String".into(), "\"{}\"".into()).is_err());
        let conn = Connection::open(&db).expect("open");
        let customer: (String, String, Option<String>) = conn
            .query_row(
                "SELECT client_id,account_label,pending_digest FROM cloud_drive",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .expect("metadata");
        assert_eq!(
            customer,
            ("google-client".into(), "Test account".into(), None)
        );
        let count: i64 = conn
            .query_row("SELECT count(*) FROM cloud_changes", [], |r| r.get(0))
            .expect("count");
        assert_eq!(count, 2);
        let recovered: Option<String> = conn
            .query_row(
                "SELECT recovery_json FROM feature_imports WHERE name=?1",
                params![KEY],
                |r| r.get(0),
            )
            .expect("record");
        assert!(recovered.is_none());
    }
}

use nextreader_engine::{
    data::{backup, cloud_sync as cloud},
    domain::cloud_sync::{CloudChoice, CloudStrategy},
};

#[test]
fn changes_compare_revisions_and_device_identity_survives_reopen() {
    let (_dir, db, id) = library();
    let first = cloud::load(&db, "windows".into()).expect("new state");
    assert_eq!(first.devices.len(), 1);
    assert!(first.devices[0].is_current);
    assert!(cloud::revoke_device(&db, first.devices[0].id.clone(), first.revision).is_err());
    assert_eq!(
        cloud::enqueue_snapshot(&db, first.revision).expect_err("unread"),
        "cloud.empty"
    );
    let next = cloud::register_device(&db, "Tablet".into(), "android".into(), first.revision)
        .expect("device");
    let another = cloud::register_device(&db, "Phone".into(), "android".into(), next.revision)
        .expect("device");
    assert_ne!(next.devices[1].id, another.devices[2].id);
    assert_eq!(
        cloud::set_strategy(&db, CloudStrategy::KeepRemote, first.revision).expect_err("CAS"),
        "cloud.stale"
    );
    let renamed = cloud::rename_device(
        &db,
        next.devices[1].id.clone(),
        " Reader ".into(),
        another.revision,
    )
    .expect("rename");
    let revoked =
        cloud::revoke_device(&db, renamed.devices[1].id.clone(), renamed.revision).expect("revoke");
    evict_path(&db);
    assert_eq!(
        cloud::load(&db, "windows".into()).expect("reopened"),
        revoked
    );
    let conn = Connection::open(&db).expect("library");
    conn.execute_batch(
        "PRAGMA foreign_keys=ON;UPDATE books SET chapter=1,progress=0.42,last_read=1.25;",
    )
    .expect("progress");
    let queued = cloud::enqueue_snapshot(&db, revoked.revision).expect("capture");
    let next = cloud::enqueue_snapshot(&db, queued.revision).expect("idempotent");
    assert_eq!(queued.queue, next.queue);
    assert_eq!(next.queue[0].updated_at_ms, 1250);
    assert_eq!(next.queue[0].chapter, Some(1));
    assert_eq!(next.queue[0].progress, Some(0.42));
    conn.execute("DELETE FROM books WHERE id=?1", [id])
        .expect("delete");
    let after = cloud::load(&db, "windows".into()).expect("reopen");
    assert!(after.queue.is_empty());
    assert!(after.revision > next.revision);
    assert!(after.devices[1].revoked);
}

#[test]
fn portable_backup_preserves_only_an_explicit_strategy_and_never_overrides_a_local_choice() {
    let (dir, db, _) = library();
    let original = backup::export(&db).expect("backup");
    cloud::load(&db, "windows".into()).expect("device");
    assert_eq!(backup::export(&db).expect("unchanged"), original);
    kv::import_legacy(&db, LegacySource::Native, vec![legacy(prior())]).expect("import");
    let bytes = backup::export(&db).expect("portable strategy");
    assert!(bytes.starts_with(b"NextReader\x1a\x0c"));
    let state = cloud::load(&db, "windows".into()).expect("metadata");
    assert_eq!(state.queue.len(), 1);
    assert_eq!(state.conflicts.len(), 1);
    assert_eq!(state.strategy, CloudStrategy::KeepRemote);
    assert_eq!(state.drive.client_id, "google-client");
    assert!(!state.drive.pending);
    let changed = cloud::rename_device(
        &db,
        state.devices[0].id.clone(),
        "Private device".into(),
        state.revision,
    )
    .expect("rename");
    cloud::resolve(
        &db,
        changed.conflicts[0].id.clone(),
        CloudChoice::Local,
        changed.revision,
    )
    .expect("requeue");
    assert_eq!(backup::export(&db).expect("same archive"), bytes);
    let path = dir.path().join("preference.nrb").display().to_string();
    std::fs::write(&path, &bytes).expect("write");
    let dest = dir.path().join("target.db").display().to_string();
    let preview = backup::restore(&dest, &path, false).expect("preview");
    assert!(!std::path::Path::new(&dest).exists());
    assert_eq!(preview.warnings.last().expect("notice").count, 1);
    backup::restore(&dest, &path, true).expect("restore");
    let restored = cloud::load(&dest, "linux".into()).expect("target");
    assert_eq!(restored.strategy, CloudStrategy::KeepRemote);
    assert_eq!(restored.devices.len(), 1);
    assert_ne!(
        restored.devices[0].fingerprint,
        state.devices[0].fingerprint
    );
    assert!(restored.drive.client_id.is_empty());
    assert!(!restored.drive.connected);
    assert!(restored.queue.is_empty() && restored.conflicts.is_empty());
    assert_eq!(restored.last_synced_at_ms, 0);
    let local = cloud::set_strategy(&dest, CloudStrategy::KeepLocal, restored.revision)
        .expect("local preference");
    backup::restore(&dest, &path, true).expect("idempotent");
    assert_eq!(
        cloud::load(&dest, "linux".into()).expect("preserved"),
        local
    );
}

#[test]
fn malformed_legacy_items_preserve_neighbors_and_strip_provider_secrets_from_recovery() {
    let (_dir, db, _) = library();
    let mut data = prior();
    data["oauth"]["accessToken"] = json!("never-store");
    data["queue"]
        .as_array_mut()
        .expect("queue")
        .push(json!({"id":"broken","lastError":"sensitive exception"}));
    kv::import_legacy(&db, LegacySource::Server, vec![legacy(data)]).expect("partial import");
    let value = cloud::load(&db, "web".into()).expect("load");
    assert_eq!(value.queue.len(), 1);
    assert_eq!(value.conflicts.len(), 1);
    let recovery = Connection::open(&db)
        .expect("db")
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name=?1",
            [KEY],
            |r| r.get::<_, String>(0),
        )
        .expect("recovery");
    assert!(recovery.contains("broken"));
    for sensitive in [
        "never-store",
        "discard-me",
        "private failure",
        "sensitive exception",
        "private result",
    ] {
        assert!(!recovery.contains(sensitive));
        assert!(
            !serde_json::to_string(&value)
                .expect("snapshot")
                .contains(sensitive)
        );
    }
    let reset = cloud::reset(&db, value.revision).expect("reset");
    assert!(reset.queue.is_empty() && reset.conflicts.is_empty());
    assert_eq!(reset.drive, value.drive);
    kv::import_legacy(&db, LegacySource::Native, vec![legacy(prior())]).expect("late preferences");
    assert_eq!(cloud::load(&db, "web".into()).expect("no revival"), reset);
}

#[test]
fn failed_v18_upgrade_is_atomic_and_retryable() {
    let (_dir, db, _) = library();
    let conn = Connection::open(&db).expect("library");
    conn.execute_batch(
        "DROP TRIGGER cloud_book_changed; DROP TABLE cloud_changes;
        DROP TABLE cloud_state; DROP TABLE cloud_devices; DROP TABLE cloud_drive;
        PRAGMA user_version=18;
        CREATE TRIGGER interrupted BEFORE DELETE ON app_kv BEGIN SELECT RAISE(ABORT,'test'); END;",
    )
    .expect("v18");
    let old = legacy(prior());
    conn.execute(
        "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,?2,?3)",
        params![old.key, old.value_type, old.value_json],
    )
    .expect("preference");
    assert_eq!(
        cloud::load(&db, "windows".into()).expect_err("rollback"),
        "cloud.storage"
    );
    let count = |sql| {
        conn.query_row(sql, [], |r| r.get::<_, u32>(0))
            .expect("count")
    };
    assert_eq!(count("PRAGMA user_version"), 18);
    assert_eq!(count("SELECT count(*) FROM app_kv"), 1);
    assert_eq!(
        count("SELECT count(*) FROM sqlite_schema WHERE name='cloud_changes'"),
        0
    );
    conn.execute_batch("DROP TRIGGER interrupted;")
        .expect("retry");
    let state = cloud::load(&db, "windows".into()).expect("upgrade");
    assert_eq!(state.queue.len(), 1);
    assert_eq!(
        count("PRAGMA user_version"),
        nextreader_engine::data::sqlite::SCHEMA_VERSION
    );
    assert_eq!(count("SELECT count(*) FROM app_kv"), 0);
}

#[test]
fn legacy_default_does_not_force_a_cloud_archive_or_override_a_deliberate_setting() {
    let (_dir, db, _) = library();
    let original = backup::export(&db).expect("book backup");
    let mut prior = prior();
    prior["conflictStrategy"] = json!("mergeLatest");
    kv::import_legacy(&db, LegacySource::Server, vec![legacy(prior)]).expect("legacy default");
    assert_eq!(backup::export(&db).expect("unchanged archive"), original);
    let state = cloud::load(&db, "web".into()).expect("legacy");
    assert_eq!(state.strategy, CloudStrategy::MergeLatest);
    cloud::set_strategy(&db, CloudStrategy::MergeLatest, state.revision)
        .expect("explicit preference");
    assert!(
        backup::export(&db)
            .expect("explicit backup")
            .starts_with(b"NextReader\x1a\x0c")
    );
}

#[test]
fn stale_oauth_flags_do_not_claim_a_connection_without_vault_credentials() {
    let (_dir, db, _) = library();
    kv::import_legacy(&db, LegacySource::Native, vec![legacy(prior())]).expect("migrate");
    let drive = cloud::load(&db, "Desktop".into())
        .expect("load offline")
        .drive;
    assert_eq!(drive.client_id, "google-client");
    assert_eq!(drive.account_label, "Test account");
    assert!(!drive.connected && !drive.has_access_token && !drive.has_refresh_token);
}

#[cfg(target_os = "windows")]
#[test]
fn late_vault_import_controls_drive_status_and_signout_prevents_reimport() {
    use nextreader_engine::data::credentials;
    let (_dir, db, _) = library();
    kv::import_legacy(&db, LegacySource::Server, vec![legacy(prior())]).expect("migrate");
    let key = credentials::KEYS[0];
    let both = json!({"accessToken":"test-access", "refreshToken":"test-refresh"}).to_string();
    let load = || {
        cloud::load(&db, "Desktop".into())
            .expect("load offline")
            .drive
    };
    credentials::import(&db, key, both.clone()).expect("late vault import");
    let drive = load();
    assert!(drive.connected && drive.has_access_token && drive.has_refresh_token);
    assert!(
        !serde_json::to_string(&drive)
            .expect("metadata")
            .contains("test-access")
    );
    let refresh_only = json!({"refreshToken":"test-refresh"}).to_string();
    credentials::replace(&db, key, Some(refresh_only)).expect("refresh only");
    let drive = load();
    assert!(!drive.connected && !drive.has_access_token && drive.has_refresh_token);
    credentials::replace(&db, key, Some("malformed".into())).expect("unrecognized payload");
    let drive = load();
    assert!(!drive.connected && !drive.has_access_token && !drive.has_refresh_token);
    credentials::replace(&db, key, None).expect("sign out");
    credentials::import(&db, key, both).expect("one-way import");
    let drive = load();
    assert!(!drive.connected && !drive.has_access_token && !drive.has_refresh_token);
}
