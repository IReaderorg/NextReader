use nextreader_engine::data::{
    kv::{self, KvEntry, LegacySource, import_legacy},
    sqlite::evict_path,
};
use rusqlite::Connection;

fn entry(key: &str, value: &str) -> KvEntry {
    KvEntry {
        key: format!("flutter.{key}"),
        value_type: "String".into(),
        value_json: serde_json::to_string(value).expect("encode fixture"),
    }
}

#[test]
fn native_startup_distinguishes_pending_import_from_reset_and_hides_vault_rows() {
    let dir = tempfile::tempdir().expect("temp");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let display = entry("layout", "list");
    import_legacy(&db, LegacySource::Server, vec![display.clone()]).expect("server first");
    assert_eq!(kv::native_initial(&db).expect("pending"), None);
    let mut unprefixed = entry("other", "outside");
    unprefixed.key = "other".to_owned();
    // The public importer must reject credentials, even on a partially
    // migrated profile. Simulate rows left by a historical SQLite writer.
    for key in nextreader_engine::data::credentials::KEYS {
        assert!(import_legacy(&db, LegacySource::Native, vec![entry(key, "fixture")]).is_err());
    }
    assert_eq!(kv::native_initial(&db).expect("still pending"), None);
    import_legacy(&db, LegacySource::Native, vec![unprefixed]).expect("native import");
    let sql = Connection::open(&db).expect("legacy writer");
    for key in nextreader_engine::data::credentials::KEYS {
        let row = entry(key, "fixture");
        sql.execute(
            "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,?2,?3)",
            [row.key, row.value_type, row.value_json],
        )
        .expect("historical preference");
    }
    drop(sql);
    evict_path(&db);
    assert_eq!(
        kv::native_initial(&db).expect("reopen"),
        Some(vec![display])
    );
    kv::clear(&db, "flutter.".into(), None).expect("intentional reset");
    assert_eq!(kv::native_initial(&db).expect("empty"), Some(Vec::new()));
    evict_path(&db);
}

#[test]
fn partial_preference_migration_recovers_missing_rows_and_never_replays_after_clear() {
    let dir = tempfile::tempdir().expect("temp");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let current = entry("a", "newer");
    kv::set(
        &db,
        current.key.clone(),
        current.value_type.clone(),
        current.value_json.clone(),
    )
    .expect("existing");
    let legacy = vec![entry("a", "older"), entry("b", "restore")];
    let origin = LegacySource::Native;
    import_legacy(&db, origin, legacy.clone()).expect("import");
    assert_eq!(
        kv::get_all(&db).expect("all"),
        vec![current, legacy[1].clone()]
    );
    kv::clear(&db, "flutter.".into(), None).expect("user reset");
    evict_path(&db);
    import_legacy(&db, origin, legacy).expect("restart");
    assert!(kv::get_all(&db).expect("after clear").is_empty());
    let mut malformed = entry("a", "unexpected type");
    malformed.value_type = "Bool".into();
    assert!(import_legacy(&db, origin, vec![malformed]).is_err());
    let server = entry("c", "web");
    import_legacy(&db, LegacySource::Server, vec![server.clone()]).expect("independent source");
    assert_eq!(kv::get_all(&db).expect("list"), vec![server]);
    evict_path(&db);
}

#[test]
fn preference_import_limits_are_counted_in_encoded_bytes_and_do_not_record_success() {
    let dir = tempfile::tempdir().expect("temp");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let origin = LegacySource::Native;
    let large = "a".repeat(kv::MAX_VALUE_JSON_BYTES - 2);
    let batch = (0..32)
        .map(|index| entry(&index.to_string(), &large))
        .collect();
    assert!(import_legacy(&db, origin, batch).is_err());
    let too_many = (0..=kv::MAX_LEGACY_ENTRIES)
        .map(|index| entry(&index.to_string(), "small"))
        .collect();
    assert!(import_legacy(&db, origin, too_many).is_err());
    assert!(!kv::imported(&db, origin).expect("incomplete"));
    assert!(kv::get_all(&db).expect("empty").is_empty());
    import_legacy(&db, origin, vec![entry("valid", &large)]).expect("exact per-key limit");
    assert!(kv::imported(&db, origin).expect("completed"));
    evict_path(&db);
}

#[test]
fn failed_preference_batch_rolls_back_and_can_be_retried_after_reopening() {
    let dir = tempfile::tempdir().expect("temp");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let source = LegacySource::Server;
    let valid = entry("a", "valid");
    let too_big = entry("b", &"文".repeat(180_000));
    assert!(import_legacy(&db, source, vec![valid.clone(), too_big]).is_err());
    assert!(kv::get_all(&db).expect("no partial write").is_empty());
    assert!(
        import_legacy(
            &db,
            source,
            vec![entry("google", "1"), entry("google", "2")]
        )
        .is_err()
    );
    assert!(
        import_legacy(
            &db,
            source,
            vec![entry("community.supabaseSession.v1", "never import")]
        )
        .is_err()
    );
    let conn = Connection::open(&db).expect("inject interruption");
    conn.execute_batch("CREATE TRIGGER interrupt_pref BEFORE INSERT ON app_kv WHEN NEW.key='flutter.b' BEGIN SELECT RAISE(ABORT,'interrupted'); END;").expect("trigger");
    let pair = vec![valid, entry("b", "fixed")];
    assert!(import_legacy(&db, source, pair.clone()).is_err());
    assert!(kv::get_all(&db).expect("rollback").is_empty());
    conn.execute_batch("DROP TRIGGER interrupt_pref")
        .expect("resume");
    drop(conn);
    evict_path(&db);
    import_legacy(&db, source, pair.clone()).expect("retry");
    assert_eq!(kv::get_all(&db).expect("restored"), pair);
    evict_path(&db);
}

#[test]
fn a_write_after_a_locked_first_start_cannot_expire_unmigrated_credentials() {
    let dir = tempfile::tempdir().expect("temp");
    let db = dir.path().join("library.sqlite3").display().to_string();
    assert!(!kv::native_previously_active(&db).expect("fresh start"));
    kv::set(&db, "flutter.other".into(), "Int".into(), "1".into()).expect("offline preference");
    evict_path(&db);
    assert!(!kv::native_previously_active(&db).expect("retry"));
    assert!(!kv::imported(&db, LegacySource::Native).expect("still pending"));
    import_legacy(&db, LegacySource::Native, vec![entry("original", "legacy")]).expect("migrated");
    assert!(kv::imported(&db, LegacySource::Native).expect("done"));
    assert_eq!(kv::get_all(&db).expect("all").len(), 2);
    evict_path(&db);
}

#[test]
fn racing_bootstraps_commit_a_single_consistent_source() {
    let dir = tempfile::tempdir().expect("temp");
    let db = dir.path().join("library.sqlite3").display().to_string();
    kv::get_all(&db).expect("create");
    let gate = std::sync::Barrier::new(2);
    std::thread::scope(|s| {
        for key in ["a", "b"] {
            let db = &db;
            let gate = &gate;
            s.spawn(move || {
                gate.wait();
                import_legacy(db, LegacySource::Native, vec![entry(key, key)]).expect("open");
            });
        }
    });
    assert_eq!(kv::get_all(&db).expect("one source").len(), 1);
    evict_path(&db);
}
