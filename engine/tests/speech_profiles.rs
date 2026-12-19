use nextreader_engine::data::{
    kv::{self, KvEntry, LegacySource},
    sqlite::evict_path,
};
use rusqlite::{Connection, params};
use serde_json::json;

const PROFILES: &str = "audioStudioProfiles.v1";
const ACTIVE: &str = "audioStudioActive.v1";

fn db_path() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("directory");
    let db = dir
        .path()
        .join("profiles.sqlite3")
        .to_string_lossy()
        .into_owned();
    (dir, db)
}
fn old(key: &str, text: &str) -> KvEntry {
    KvEntry {
        key: format!("flutter.{key}"),
        value_type: "String".into(),
        value_json: json!(text).to_string(),
    }
}
fn legacy() -> Vec<KvEntry> {
    let rows = json!([
        {"id":"tts_123","name":" Voice ","kind":"coqui","address":"http://localhost:5002","speaker":"amy","language":"en"},
        {"id":"second","name":"Studio","kind":"openai","address":"https://voice.example.org","speed":1.5},
    ]);
    vec![old(ACTIVE, "tts_123"), old(PROFILES, &rows.to_string())]
}

#[test]
fn legacy_device_settings_in_either_order_are_retired_once() {
    for source in [LegacySource::Native, LegacySource::Server] {
        let (_dir, db) = db_path();
        let mut entries = legacy();
        if matches!(source, LegacySource::Server) {
            entries.reverse();
        }
        kv::import_legacy(&db, source, entries.clone()).expect("import");
        assert!(kv::get_all(&db).expect("retired").is_empty());
        evict_path(&db);
        kv::import_legacy(&db, source, entries).expect("repeat");
        let conn = Connection::open(&db).expect("connection");
        let profiles: i64 = conn
            .query_row("SELECT count(*) FROM speech_profiles", [], |row| row.get(0))
            .expect("typed rows");
        assert_eq!(profiles, 2);
        let selected: String = conn
            .query_row("SELECT selected FROM speech_profile_settings", [], |row| {
                row.get(0)
            })
            .expect("active");
        assert_eq!(selected, "tts_123");
        evict_path(&db);
    }
}

use nextreader_engine::data::speech_profiles as profiles;
use nextreader_engine::domain::speech_profiles::SpeechProfile;
use nextreader_engine::domain::speech_service::{SpeechProvider, SpeechServer};

fn new_profile() -> SpeechProfile {
    SpeechProfile {
        id: String::new(),
        name: " Narrator ".into(),
        server: SpeechServer {
            kind: SpeechProvider::Piper,
            address: "http://localhost:5000".into(),
            speaker: "amy".into(),
            language: String::new(),
            model: String::new(),
            speed: 1.0,
            api_name: String::new(),
            parameters: String::new(),
            output_index: 0,
            legacy: false,
        },
    }
}

#[test]
fn edits_are_atomic_stable_and_only_a_selected_profile_can_be_active() {
    let (_dir, db) = db_path();
    let empty = profiles::load(&db).expect("empty");
    assert_eq!(empty.revision, 0);
    let first = profiles::save(&db, new_profile(), 0).expect("create");
    let mut entry = first.items[0].clone();
    assert_eq!(entry.name, "Narrator");
    assert_eq!(entry.server.address, "http://127.0.0.1:5000/");
    assert_eq!(first.active_id, None);
    assert!(!entry.id.is_empty());
    assert_eq!(
        profiles::select(&db, Some(entry.id.clone()), 0).expect_err("stale"),
        "speech.stale"
    );
    assert_eq!(
        profiles::select(&db, Some("missing".into()), first.revision).expect_err("unknown"),
        "speech.stale"
    );
    let active = profiles::select(&db, Some(entry.id.clone()), first.revision).expect("select");
    entry.name = "An updated name".into();
    let edited = profiles::save(&db, entry.clone(), active.revision).expect("update");
    assert_eq!(edited.items, [entry.clone()]);
    assert_eq!(edited.active_id.as_deref(), Some(entry.id.as_str()));
    evict_path(&db);
    assert_eq!(profiles::load(&db).expect("reopen"), edited);
    assert_eq!(
        profiles::delete(&db, &entry.id, active.revision).expect_err("stale delete"),
        "speech.stale"
    );
    let removed = profiles::delete(&db, &entry.id, edited.revision).expect("delete");
    assert!(removed.items.is_empty() && removed.active_id.is_none());
    kv::import_legacy(&db, LegacySource::Server, legacy()).expect("late import");
    assert_eq!(profiles::load(&db).expect("deleted"), removed);
    assert_eq!(
        profiles::save(&db, entry, removed.revision).expect_err("deleted ID"),
        "speech.stale"
    );
    evict_path(&db);
}

#[test]
fn invalid_server_or_name_never_changes_selection_or_revision() {
    let (_dir, db) = db_path();
    for invalid in [" ", "bad\0name", &"x".repeat(129)] {
        let mut item = new_profile();
        item.name = invalid.into();
        assert_eq!(
            profiles::save(&db, item, 0).expect_err("name"),
            "speech.name"
        );
    }
    for invalid in [
        "http://10.1.1.1:90",
        "https://user:secret@example.org",
        "http://127.1:8080",
        "https://voice.example.org?key=private",
    ] {
        let mut item = new_profile();
        item.server.address = invalid.into();
        assert_eq!(
            profiles::save(&db, item, 0).expect_err("endpoint"),
            "speech.endpoint"
        );
    }
    assert_eq!(profiles::load(&db).expect("fresh").revision, 0);
    evict_path(&db);
}

#[test]
fn v20_migration_preserves_valid_siblings_recovers_bad_ids_and_rolls_back_sql_failures() {
    let (_dir, db) = db_path();
    kv::get_all(&db).expect("schema");
    evict_path(&db);
    let conn = Connection::open(&db).expect("raw db");
    conn.execute_batch(
        "DROP TABLE speech_profiles; DROP TABLE speech_profile_settings; PRAGMA user_version=20;",
    )
    .expect("old");
    let raw=json!([
        {"id":"a","name":"First","kind":"piper","address":"https://voice.example.org"},
        {"id":"a","name":"Second","kind":"piper","address":"https://other.example.org"},
        {"id":"b","name":"Bad","kind":"piper","address":"https://user:secret@example.org"},
        {"id":"c","name":"Last","kind":"gradio","address":"http://localhost:5001","apiName":"speak"},
    ]).to_string();
    for (name, value) in [(PROFILES, raw.as_str()), (ACTIVE, "c")] {
        conn.execute(
            "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,'String',?2)",
            params![name, json!(value).to_string()],
        )
        .expect("old setting");
    }
    conn.execute_batch("CREATE TRIGGER reject_cleanup BEFORE DELETE ON app_kv BEGIN SELECT RAISE(ABORT,'interrupt'); END;").expect("fail");
    assert!(profiles::load(&db).is_err());
    let version: u32 = conn
        .pragma_query_value(None, "user_version", |r| r.get(0))
        .expect("version");
    assert_eq!(version, 20);
    assert_eq!(
        conn.query_row("SELECT count(*) FROM app_kv", [], |row| row
            .get::<_, u32>(0))
            .expect("both intact"),
        2
    );
    conn.execute_batch("DROP TRIGGER reject_cleanup;")
        .expect("retry");
    let recovered = profiles::load(&db).expect("recovery");
    assert_eq!(
        recovered
            .items
            .iter()
            .map(|p| p.name.as_str())
            .collect::<Vec<_>>(),
        ["First", "Last"]
    );
    assert_eq!(recovered.active_id.as_deref(), Some("c"));
    let redacted: String = conn
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name=?1",
            [PROFILES],
            |row| row.get(0),
        )
        .expect("recovery");
    assert!(!redacted.contains("secret"));
    assert!(redacted.contains("Second"));
    assert!(kv::get_all(&db).expect("retired").is_empty());
    assert!(
        kv::set(
            &db,
            PROFILES.into(),
            "String".into(),
            json!("[]").to_string()
        )
        .is_err()
    );
    evict_path(&db);
}
