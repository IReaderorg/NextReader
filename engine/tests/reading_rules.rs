use omnira_engine::{
    api,
    data::{
        kv::{self, KvEntry, LegacySource},
        reading_rules::{load, move_entry, put, remove, reset, set_server},
        sqlite::evict_path,
    },
    domain::{
        Chapter,
        reading_preferences::ReadingServer,
        reading_rules::{RuleKind, TermType, TextRule},
    },
};
use rusqlite::{Connection, params};
use serde_json::{Value, json};

const KEY: &str = "translation.settings.v1";

fn library() -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("directory");
    let db = dir.path().join("rules.sqlite3").display().to_string();
    let book = api::save_book(
        db.clone(),
        "Tale".into(),
        "Author".into(),
        vec![Chapter {
            title: "A".into(),
            text: "Sea".into(),
        }],
    )
    .expect("book");
    evict_path(&db);
    (dir, db, book.id)
}

fn legacy_rule(id: &str, term: &str) -> Value {
    json!({"id":id, "kind":"replacement", "source":term, "target":"Wave", "enabled":true,
        "matchCase":false, "book":null, "type":"custom", "note":""})
}

fn preference(data: Value) -> KvEntry {
    KvEntry {
        key: format!("flutter.{KEY}"),
        value_type: "String".into(),
        value_json: serde_json::to_string(&data.to_string()).expect("preference"),
    }
}

#[test]
fn native_and_server_preferences_retire_legacy_key_even_above_kv_limit() {
    for source in [LegacySource::Native, LegacySource::Server] {
        let (_dir, db, _) = library();
        let mut rows = Vec::new();
        for i in 0..512 {
            let mut row = legacy_rule(&i.to_string(), &format!("Sea {i}"));
            row["target"] = json!("a".repeat(512));
            row["note"] = json!("b".repeat(512));
            rows.push(row);
        }
        let old = preference(json!({"version":1,"rules":rows}));
        assert!(old.value_json.len() > kv::MAX_VALUE_JSON_BYTES);
        kv::import_legacy(&db, source, vec![old]).expect("direct typed migration");
        assert!(kv::get_all(&db).expect("generic preferences").is_empty());
        let conn = Connection::open(&db).expect("db");
        assert_eq!(
            conn.query_row("SELECT count(*) FROM reading_rules", [], |r| r
                .get::<_, u32>(0))
                .expect("rules"),
            512
        );
        assert!(kv::set(&db, KEY.into(), "String".into(), "\"stale\"".into()).is_err());
        assert_eq!(
            put(&db, draft("overflow"), 1).expect_err("limit"),
            "rules.limit"
        );
    }
}

fn draft(source: &str) -> TextRule {
    TextRule {
        id: String::new(),
        kind: RuleKind::Replacement,
        book_id: None,
        source: source.into(),
        target: "Sky".into(),
        enabled: true,
        match_case: false,
        is_regex: false,
        term_type: TermType::Custom,
        note: String::new(),
    }
}

fn server(endpoint: &str) -> ReadingServer {
    ReadingServer {
        endpoint: endpoint.into(),
        provider: "libreTranslate".into(),
        source: "auto".into(),
        target: "EN".into(),
        model: String::new(),
        prompt: String::new(),
        tuning: None,
    }
}

fn existing_v16(db: &str, old: &KvEntry) -> Connection {
    evict_path(db);
    let conn = Connection::open(db).expect("connection");
    conn.execute_batch(
        "DROP TRIGGER reading_rules_before_book_delete;
        DROP TABLE reading_server; DROP TABLE reading_preferences; DROP TABLE reading_rules;
        PRAGMA user_version=16;",
    )
    .expect("old schema");
    conn.execute(
        "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,?2,?3)",
        params![old.key, old.value_type, old.value_json],
    )
    .expect("old preference");
    conn
}

fn recovery(conn: &Connection) -> Option<String> {
    conn.query_row(
        "SELECT recovery_json FROM feature_imports WHERE name=?1",
        [KEY],
        |row| row.get(0),
    )
    .expect("ownership record")
}

#[test]
fn scoped_rules_preserve_order_across_edit_and_restart_and_book_removal_invalidates_editors() {
    let (_dir, db, id) = library();
    let initial = load(&db).expect("new editor");
    assert_eq!(initial.revision, 0);
    let a = put(&db, draft("North"), 0).expect("global");
    let mut scoped = draft("North");
    scoped.book_id = Some(id);
    let b = put(&db, scoped.clone(), a.revision).expect("book");
    let c = put(&db, draft("South"), b.revision).expect("global two");
    let mut changed = c.rules[0].clone();
    assert!(!changed.id.is_empty());
    assert_ne!(changed.id, b.rules[1].id);
    changed.target = "Ocean".into();
    assert_eq!(
        put(&db, changed.clone(), a.revision).expect_err("stale"),
        "rules.stale"
    );
    let edit = put(&db, changed.clone(), c.revision).expect("edit");
    let reordered = move_entry(&db, changed.id.clone(), 1, edit.revision).expect("reorder");
    assert_eq!(
        reordered.rules,
        vec![c.rules[2].clone(), c.rules[1].clone(), changed.clone()]
    );
    assert_eq!(
        put(&db, draft("NORTH"), reordered.revision).expect_err("duplicate"),
        "rules.duplicate"
    );
    evict_path(&db);
    assert_eq!(load(&db).expect("restart"), reordered);
    api::remove_book(db.clone(), id).expect("delete book");
    let after = load(&db).expect("after book deletion");
    assert!(after.revision > reordered.revision);
    assert_eq!(after.rules, vec![c.rules[2].clone(), changed.clone()]);
    assert_eq!(
        reset(&db, reordered.revision).expect_err("stale reset"),
        "rules.stale"
    );
    assert_eq!(
        put(&db, scoped, after.revision).expect_err("missing book"),
        "rules.stale"
    );
    let removed = remove(&db, changed.id.clone(), after.revision).expect("remove");
    assert_eq!(
        put(&db, changed, removed.revision).expect_err("deleted id"),
        "rules.stale"
    );
    assert_eq!(load(&db).expect("unchanged"), removed);
}

#[test]
fn concurrent_clients_cannot_overwrite_a_revision() {
    let (_dir, db, _) = library();
    let start = std::sync::Arc::new(std::sync::Barrier::new(2));
    let clients = ["Alpha", "Beta"].map(|source| {
        let path = db.clone();
        let barrier = start.clone();
        std::thread::spawn(move || {
            barrier.wait();
            put(&path, draft(source), 0)
        })
    });
    let results = clients.map(|c| c.join().expect("client"));
    assert_eq!(results.iter().filter(|r| r.is_ok()).count(), 1);
    assert!(
        results
            .iter()
            .any(|r| r.as_ref().is_err_and(|error| error == "rules.stale"))
    );
    let state = load(&db).expect("single change");
    assert_eq!((state.revision, state.rules.len()), (1, 1));
}

#[test]
fn server_uses_provider_path_and_one_revision_without_credential_fields() {
    let (_dir, db, _) = library();
    for url in [
        "https://reader:secret@example.com/",
        "https://example.com/translate?key=secret",
        "https://example.com/#secret",
        "https://example.com/%2Ftranslate",
        "https://example.com/path/../translate",
        "https://example.com:0/",
        "http://example.com",
        "http://127.1",
        "http://localhost.evil.test/",
        "https://example.com:66666",
        "file:///tmp",
    ] {
        assert_eq!(
            set_server(&db, Some(server(url)), 0).expect_err("unsafe"),
            "rules.server"
        );
    }
    let local = set_server(&db, Some(server("http://localhost:5000")), 0).expect("loopback");
    let value = local.server.expect("saved server");
    assert_eq!(value.endpoint, "http://127.0.0.1:5000/translate");
    assert_eq!(value.target, "en");
    let mut config = server("https://example.com/");
    config.provider = "openAiCompatible".into();
    assert_eq!(
        set_server(&db, Some(config.clone()), local.revision).expect_err("model"),
        "rules.server"
    );
    config.model = " small ".into();
    config.prompt = " custom ".into();
    let ai = set_server(&db, Some(config), local.revision).expect("AI metadata");
    let saved = ai.server.expect("metadata");
    assert_eq!(saved.endpoint, "https://example.com/v1/chat/completions");
    assert_eq!(
        (saved.model.as_str(), saved.prompt.as_str()),
        ("small", "custom")
    );
    let mut revision = ai.revision;
    for (input, expected) in [
        (
            "https://example.com/v1",
            "https://example.com/v1/chat/completions",
        ),
        (
            "https://example.com/v1/",
            "https://example.com/v1/chat/completions",
        ),
        (
            "https://api.groq.com/openai/v1",
            "https://api.groq.com/openai/v1/chat/completions",
        ),
        (
            "https://proxy.example.com/api/v1/",
            "https://proxy.example.com/api/v1/chat/completions",
        ),
        (
            "https://proxy.example.com/api/v1/chat/completions/",
            "https://proxy.example.com/api/v1/chat/completions",
        ),
        (
            "https://generativelanguage.googleapis.com/v1beta/openai",
            "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions",
        ),
        (
            "http://localhost:8080/v1",
            "http://127.0.0.1:8080/v1/chat/completions",
        ),
    ] {
        let mut custom = server(input);
        custom.provider = "openAiCompatible".into();
        custom.model = "gpt-6-luna-free".into();
        let next = set_server(&db, Some(custom), revision).expect(input);
        assert_eq!(next.server.expect("saved").endpoint, expected);
        revision = next.revision;
    }
    for bad in [
        "https://example.com/a/../v1",
        "https://example.com//v1",
        "https://example.com/v1/models",
        "http://example.com/v1",
        "http://192.168.1.1/v1",
        "https://example.com/v1?key=secret",
    ] {
        let mut custom = server(bad);
        custom.provider = "openAiCompatible".into();
        custom.model = "gpt-6-luna-free".into();
        assert_eq!(
            set_server(&db, Some(custom), revision).expect_err(bad),
            "rules.server"
        );
    }
    let mut deepl = server("https://api-free.deepl.com/v2");
    deepl.provider = "deepL".into();
    let deepl_saved = set_server(&db, Some(deepl), revision).expect("deepL /v2");
    assert_eq!(
        deepl_saved.server.expect("deepL").endpoint,
        "https://api-free.deepl.com/v2/translate"
    );
    revision = deepl_saved.revision;
    assert_eq!(
        set_server(&db, None, local.revision).expect_err("stale"),
        "rules.stale"
    );
    assert!(
        set_server(&db, None, revision)
            .expect("clear")
            .server
            .is_none()
    );
}

#[test]
fn v16_migration_salvages_valid_siblings_and_keeps_unsupported_patterns_disabled() {
    for key in ["flutter.translation.settings.v1", KEY] {
        let (_dir, db, id) = library();
        let mut glossary = legacy_rule("person", "North");
        glossary["book"] = json!(id);
        glossary["kind"] = json!("glossary");
        glossary["type"] = json!("character");
        let mut filter = legacy_rule("pattern", "(?=abc)");
        filter["kind"] = json!("filter");
        filter["isRegex"] = json!(true);
        filter["target"] = json!("");
        let mut orphan = legacy_rule("missing", "Orphan");
        orphan["book"] = json!(id + 1);
        let mut old = preference(json!({"version":1, "endpoint":"https://example.com/",
            "source":"auto", "target":"fa", "rules":[legacy_rule("global","North"),null,
            legacy_rule("bad",""),glossary,filter,orphan,legacy_rule("dup","north"),legacy_rule("global","West")]}));
        old.key = key.into();
        let conn = existing_v16(&db, &old);
        let state = load(&db).expect("upgrade");
        assert!(kv::get_all(&db).expect("retired").is_empty());
        assert!(kv::native_previously_active(&db).expect("sqlite ownership"));
        assert_eq!(recovery(&conn).as_deref(), Some(old.value_json.as_str()));
        assert_eq!(state.rules.len(), 3);
        assert_eq!(state.rules[1].term_type, TermType::Character);
        assert_eq!(state.rules[1].book_id, Some(id));
        assert!(!state.rules[2].enabled);
        assert_eq!(state.rules[2].source, "(?=abc)");
        assert_eq!(
            state.server.expect("server").endpoint,
            "https://example.com/translate"
        );
        let mut disabled = state.rules[2].clone();
        disabled.note = "Needs conversion".into();
        let edited = put(&db, disabled.clone(), state.revision).expect("annotation");
        disabled.enabled = true;
        assert_eq!(
            put(&db, disabled, edited.revision).expect_err("unsupported"),
            "rules.pattern"
        );
        let cleared = reset(&db, edited.revision).expect("reset");
        assert!(cleared.rules.is_empty() && cleared.server.is_none());
        kv::import_legacy(&db, LegacySource::Server, vec![old]).expect("late snapshot");
        assert_eq!(load(&db).expect("retired"), cleared);
    }
}

#[test]
fn interrupted_preference_import_rolls_back_and_a_reset_owns_the_empty_list() {
    let (_dir, db, _) = library();
    let old = preference(
        json!({"version":1,"rules":[legacy_rule("one","Sea"),legacy_rule("two","Hill")]}),
    );
    let conn = Connection::open(&db).expect("db");
    conn.execute_batch(
        "CREATE TRIGGER interrupt BEFORE INSERT ON reading_rules WHEN new.id='two'
        BEGIN SELECT RAISE(ABORT,'failure'); END;",
    )
    .expect("failure");
    assert!(kv::import_legacy(&db, LegacySource::Native, vec![old.clone()]).is_err());
    assert!(!kv::imported(&db, LegacySource::Native).expect("retryable"));
    assert!(load(&db).expect("rolled back").rules.is_empty());
    conn.execute_batch("DROP TRIGGER interrupt;")
        .expect("resume");
    kv::import_legacy(&db, LegacySource::Native, vec![old.clone()]).expect("retry");
    assert_eq!(load(&db).expect("success").rules.len(), 2);
    assert_eq!(recovery(&conn), None);
    let (_dir2, other, _) = library();
    let empty = reset(&other, 0).expect("claim empty");
    kv::import_legacy(&other, LegacySource::Server, vec![old]).expect("late server");
    assert_eq!(load(&other).expect("still empty"), empty);
}

#[test]
fn credential_fields_never_enter_server_or_recovery_rows() {
    let (_dir, db, _) = library();
    let old = preference(json!({"version":1,"rules":[legacy_rule("one","Sea"),null],
        "endpoint":"https://example.com/?token=secret","apiKey":"other-secret","source":"auto","target":"fa"}));
    let conn = existing_v16(&db, &old);
    let state = load(&db).expect("recover terms");
    assert!(state.server.is_none());
    assert_eq!(state.rules.len(), 1);
    let rescued = recovery(&conn).expect("recover malformed siblings");
    assert!(!rescued.contains("secret"));
    assert!(rescued.contains("Sea"));
}

#[test]
fn malformed_rule_array_does_not_drop_a_valid_local_provider() {
    for rules in [None, Some(json!(null)), Some(json!("corrupt"))] {
        let (_dir, db, _) = library();
        let mut payload = json!({"version":1, "endpoint":"https://example.com",
        "provider":"deepL","source":"auto","target":"PT-br"});
        if let Some(rules) = rules {
            payload["rules"] = rules;
        }
        let old = preference(payload);
        let conn = existing_v16(&db, &old);
        let state = load(&db).expect("independent config");
        assert!(state.rules.is_empty());
        let provider = state.server.expect("surviving server");
        assert_eq!(provider.target, "pt-br");
        assert_eq!(provider.endpoint, "https://example.com/v2/translate");
        assert_eq!(recovery(&conn), Some(old.value_json));
    }
}

#[test]
fn interrupted_schema_upgrade_retries_without_dropping_the_old_preference() {
    let (_dir, db, _) = library();
    let old = preference(json!({"version":1,"rules":[legacy_rule("one","Sea")]}));
    let conn = existing_v16(&db, &old);
    conn.execute_batch(
        "CREATE TRIGGER interrupted BEFORE DELETE ON app_kv
        BEGIN SELECT RAISE(ABORT,'failure'); END;",
    )
    .expect("interrupt");
    assert_eq!(load(&db).expect_err("failed migration"), "rules.storage");
    let count = |sql: &str| {
        conn.query_row(sql, [], |r| r.get::<_, u32>(0))
            .expect("inspect")
    };
    assert_eq!(count("PRAGMA user_version"), 16);
    assert_eq!(count("SELECT count(*) FROM app_kv"), 1);
    assert_eq!(
        count("SELECT count(*) FROM sqlite_schema WHERE name='reading_rules'"),
        0
    );
    conn.execute_batch("DROP TRIGGER interrupted;")
        .expect("retry");
    assert_eq!(load(&db).expect("recovered").rules.len(), 1);
    assert_eq!(
        count("PRAGMA user_version"),
        omnira_engine::data::sqlite::SCHEMA_VERSION
    );
    assert_eq!(count("SELECT count(*) FROM app_kv"), 0);
}

#[test]
fn damaged_sqlite_preferences_do_not_block_library_open_or_reset() {
    for damaged in [
        "UPDATE app_kv SET value_json=CAST(x'CEFF00' AS TEXT)",
        "UPDATE app_kv SET value_json=x'CEFF00'",
    ] {
        let (_dir, db, _) = library();
        let old = preference(json!({"version":1,"rules":[]}));
        let conn = existing_v16(&db, &old);
        conn.execute_batch(damaged).expect("bad encoding");
        let state = load(&db).expect("upgrade without parsing corrupt bytes");
        assert!(state.rules.is_empty() && state.server.is_none());
        assert!(kv::get_all(&db).expect("retired").is_empty());
        let bytes: String = conn
            .query_row(
                "SELECT hex(recovery_json) FROM feature_imports WHERE name=?1",
                [KEY],
                |row| row.get(0),
            )
            .expect("recovery");
        assert_eq!(bytes, "CEFF00");
        reset(&db, state.revision).expect("reset");
    }
}

#[test]
fn reset_can_remove_unreadable_typed_rows_without_bypassing_revision_checks() {
    let (_dir, db, _) = library();
    let first = put(&db, draft("Sea"), 0).expect("rule");
    let saved =
        set_server(&db, Some(server("https://example.com")), first.revision).expect("server");
    let conn = Connection::open(&db).expect("db");
    conn.execute_batch(
        "UPDATE reading_rules SET note=x'CEFF00'; UPDATE reading_server SET prompt=x'CEFF00';",
    )
    .expect("damage rows");
    assert_eq!(load(&db).expect_err("unreadable"), "rules.storage");
    assert_eq!(
        reset(&db, first.revision).expect_err("stale reset"),
        "rules.stale"
    );
    let current = omnira_engine::data::reading_rules::revision(&db).expect("revision only");
    assert_eq!(current, saved.revision);
    let cleared = reset(&db, current).expect("safe recovery");
    assert!(cleared.rules.is_empty() && cleared.server.is_none());
    assert!(cleared.revision > saved.revision);
    assert_eq!(load(&db).expect("read again"), cleared);
}

#[test]
fn invalid_nonsecret_provider_fields_are_recoverable_without_becoming_active() {
    let (_dir, db, _) = library();
    let old = preference(json!({"version":1,"rules":[legacy_rule("one","Sea")],
        "endpoint":"https://example.com/v1/chat/completions","source":"auto","target":"en",
        "provider":"openAiCompatible","model":"","prompt":"Keep custom phrasing."}));
    let conn = existing_v16(&db, &old);
    let state = load(&db).expect("recover healthy rules");
    assert!(state.server.is_none());
    assert_eq!(state.rules.len(), 1);
    assert_eq!(recovery(&conn), Some(old.value_json));
}
