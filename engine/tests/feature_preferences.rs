use nextreader_engine::{
    api,
    data::{
        kv::{self, KvEntry, LegacySource},
        sqlite::evict_path,
    },
};
use rusqlite::{Connection, params};
use serde_json::{Value, json};

fn fixture() -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("tempdir");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let path = dir.path().join("Passage.txt");
    std::fs::write(&path, "Chapter 1\nThe pier\nChapter 2\nThe tide").expect("write");
    let book = api::import_file(db.clone(), path.display().to_string()).expect("book");
    evict_path(&db);
    (dir, db, book.id)
}

fn entry(key: &str, raw: &str) -> KvEntry {
    KvEntry {
        key: key.into(),
        value_type: "String".into(),
        value_json: serde_json::to_string(raw).expect("string"),
    }
}

fn reviews(id: u32) -> Value {
    json!({"books":[{"bookId":id,"rating":4,"headline":"Pier","spoiler":false,"body":"Winter","updatedAt":"2026-12-18T00:00:00.000Z"}],
    "chapters":[{"bookId":id,"chapterIndex":0,"chapterTitle":"Returning","rating":5,"note":"Salt","updatedAt":"2026-12-18T00:00:00.123456Z"}]})
}

fn pre_upgrade(db: &str, legacy: &KvEntry) {
    let conn = Connection::open(db).expect("db");
    conn.execute_batch(
        "DROP TABLE IF EXISTS book_reviews; DROP TABLE IF EXISTS chapter_reviews;
        DROP TABLE IF EXISTS feature_imports; PRAGMA user_version=13;",
    )
    .expect("v13");
    conn.execute(
        "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,?2,?3)",
        params![legacy.key, legacy.value_type, legacy.value_json],
    )
    .expect("v13 data");
}

#[test]
fn sqlite_review_upgrade_retires_legacy_snapshot_and_preserves_ownership_across_deletion() {
    for key in ["flutter.reviews.v1", "reviews.v1"] {
        let (_dir, db, id) = fixture();
        let old = entry(key, &reviews(id).to_string());
        pre_upgrade(&db, &old);
        assert!(kv::get_all(&db).expect("migrate").is_empty());
        assert!(kv::native_previously_active(&db).expect("SQLite was in use"));
        assert_eq!(
            api::review_get(db.clone(), id, None)
                .expect("get")
                .expect("book review")
                .title,
            "Pier"
        );
        assert_eq!(api::chapter_review_count(db.clone(), id).expect("count"), 1);
        api::review_delete(db.clone(), id, None).expect("delete");
        evict_path(&db);
        kv::import_legacy(&db, LegacySource::Native, vec![old]).expect("late platform snapshot");
        assert!(
            api::review_get(db.clone(), id, None)
                .expect("get")
                .is_none()
        );
        assert!(kv::get_all(&db).expect("kv").is_empty());
        assert!(kv::set(&db, key.into(), "String".into(), "\"stale\"".into()).is_err());
        evict_path(&db);
    }
}

#[test]
fn feature_migration_keeps_recoverable_source_when_only_part_can_be_read() {
    let (_dir, db, id) = fixture();
    let mut payload = reviews(id);
    payload["books"][0]["rating"] = json!(17);
    let old = entry("flutter.reviews.v1", &payload.to_string());
    pre_upgrade(&db, &old);
    assert!(kv::get_all(&db).expect("read preferences").is_empty());
    assert_eq!(api::chapter_review_count(db.clone(), id).expect("count"), 1);
    let conn = Connection::open(&db).expect("db");
    let raw: String = conn
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name='reviews.v1'",
            [],
            |row| row.get(0),
        )
        .expect("recovery copy");
    assert_eq!(raw, old.value_json);
    evict_path(&db);
}

#[test]
fn oversize_legacy_collection_imports_directly_and_rolls_back_on_sql_error() {
    for source in [LegacySource::Native, LegacySource::Server] {
        let (_dir, db, id) = fixture();
        let mut payload = reviews(id);
        payload["books"][0]["body"] = json!("b".repeat(300_000));
        payload["chapters"][0]["note"] = json!("n".repeat(300_000));
        let old = entry("flutter.reviews.v1", &payload.to_string());
        assert!(old.value_json.len() > kv::MAX_VALUE_JSON_BYTES);
        let display = entry("flutter.appearance", "dark");
        let batch = vec![display.clone(), old];
        let conn = Connection::open(&db).expect("db");
        conn.execute_batch("CREATE TRIGGER fail_review BEFORE INSERT ON chapter_reviews BEGIN SELECT RAISE(ABORT,'no disk'); END;").expect("install trigger");
        let err = kv::import_legacy(&db, source, batch.clone()).expect_err("failing SQL");
        assert!(err.contains("no disk"), "{err}");
        assert!(!kv::imported(&db, source).expect("check completion"));
        assert!(kv::get_all(&db).expect("read preferences").is_empty());
        assert!(
            api::review_get(db.clone(), id, None)
                .expect("rolled back")
                .is_none()
        );
        conn.execute_batch("DROP TRIGGER fail_review;")
            .expect("drop trigger");
        kv::import_legacy(&db, source, batch).expect("retry");
        assert_eq!(kv::get_all(&db).expect("read preferences"), vec![display]);
        assert_eq!(
            api::review_get(db.clone(), id, None)
                .expect("get")
                .expect("retried review")
                .body
                .len(),
            300_000
        );
        assert_eq!(api::chapter_review_count(db.clone(), id).expect("count"), 1);
        evict_path(&db);
    }
}
