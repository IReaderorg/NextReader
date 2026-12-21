use super::*;
use crate::{
    api,
    data::sqlite,
    domain::linked::{LinkedChapter, LinkedDetails},
};
use std::fs;

fn link_book(db: &str, n: u32) -> u32 {
    api::link_source_book(
        db.to_owned(),
        LinkedDetails {
            genres: None,
            publication_status: None,
            source_id: "private-source".into(),
            book_url: format!("https://example.invalid/private/{n}"),
            title: "Private title".into(),
            author: "Private name".into(),
            synopsis: "Private synopsis".into(),
            chapters: (0..2)
                .map(|index| LinkedChapter {
                    uploaded_at_ms: None,
                    title: format!("Private heading {index}"),
                    url: format!("https://example.invalid/private/{n}/{index}"),
                })
                .collect(),
        },
    )
    .expect("book")
    .id
}

#[test]
fn one_snapshot_counts_persisted_states_without_exposing_content_or_touching_jobs() {
    let dir = tempfile::tempdir().expect("profile");
    let path = dir.path().join("private.sqlite");
    let db = path.display().to_string();
    let ids = [link_book(&db, 1), link_book(&db, 2), link_book(&db, 3)];
    sqlite::evict_path(&db);
    let conn = Connection::open(&db).expect("fixture");
    for (book, state) in ids.into_iter().zip(["queued", "paused", "failed"]) {
        conn.execute(
            "INSERT INTO download_jobs(book_id,link_revision,state,owner,failure) VALUES(?1,0,?2,
                CASE WHEN ?2='queued' THEN 'private-session' END,
                CASE WHEN ?2='failed' THEN 'network' END)",
            rusqlite::params![book, state],
        )
        .expect("job");
        conn.execute(
            "INSERT INTO download_pending(book_id,ordinal) VALUES (?1,0)",
            [book],
        )
        .expect("pending");
    }
    conn.execute(
        "INSERT INTO download_pending(book_id,ordinal) VALUES (?1,1)",
        [ids[0]],
    )
    .expect("pending");
    for status in [
        "queued",
        "running",
        "completed",
        "cancelled",
        "failed",
        "failed",
    ] {
        conn.execute(
            "INSERT INTO translation_jobs(id,book_id,title,status,owner,foreground,glossary,
                revision,provider_hash,source_hash)
             VALUES(lower(hex(randomblob(16))),?1,'Private title',?2,hex(zeroblob(16)),1,0,
                0,hex(zeroblob(32)),hex(zeroblob(32)))",
            rusqlite::params![ids[0], status],
        )
        .expect("translation");
    }
    conn.execute("UPDATE translation_queue SET paused=1", [])
        .expect("paused");
    let state = dir.path().join("wasm_sources/state");
    fs::create_dir_all(&state).expect("managed source state");
    fs::write(
        state.join("private-source.http_cache.json"),
        b"private bytes",
    )
    .expect("cache metadata");
    for name in [
        "private.cookies.json",
        "private.settings.json",
        "private.http_cache.json.bak",
        "not valid.http_cache.json",
    ] {
        fs::write(state.join(name), b"private cookie or setting").expect("foreign record");
    }
    let version = || {
        conn.query_row("PRAGMA data_version", [], |row| row.get::<_, i64>(0))
            .expect("data version")
    };
    let before = version();
    let db_size = fs::metadata(&path).expect("main file").len();
    let wal_size = fs::metadata(format!("{db}-wal")).expect("WAL file").len();
    let result = runtime_diagnostics(&db).expect("aggregate");
    assert_eq!(version(), before);
    assert_eq!(
        result,
        RuntimeDiagnostics {
            database_bytes: db_size as i64,
            wal_bytes: wal_size as i64,
            queued_downloads: 1,
            paused_downloads: 1,
            failed_downloads: 1,
            queued_chapters: 2,
            paused_chapters: 1,
            failed_chapters: 1,
            queued_translations: 1,
            running_translations: 1,
            completed_translations: 1,
            failed_translations: 2,
            cancelled_translations: 1,
            translations_paused: true,
            source_cache_files: 1,
            source_cache_bytes: 13,
            source_cache_truncated: false,
        }
    );
    let wire = serde_json::to_string(&result).expect("wire");
    assert!(wire.contains("sourceCacheBytes"));
    assert!(!wire.to_lowercase().contains("private"));
}

#[test]
fn missing_legacy_damaged_and_non_table_schemas_are_never_created_or_repaired() {
    static SLOTS: Mutex<u8> = Mutex::new(0);
    let dir = tempfile::tempdir().expect("profile");
    let db = dir.path().join("private.sqlite").display().to_string();
    let probe = || run(&db, BUDGET, &SLOTS).expect_err("no snapshot");
    assert_eq!(probe(), "diagnostics.missing");
    assert!(!Path::new(&db).exists());
    fs::write(&db, "Private corrupt data").expect("corrupt");
    assert_eq!(probe(), "diagnostics.damaged");
    assert_eq!(
        fs::read_to_string(&db).expect("intact"),
        "Private corrupt data"
    );
    fs::remove_file(&db).expect("remove fixture");
    let conn = Connection::open(&db).expect("fixture");
    conn.execute_batch(
        "CREATE VIEW download_jobs AS SELECT 'Private' AS state; PRAGMA user_version=1;",
    )
    .expect("old");
    let before = fs::read(&db).expect("old bytes");
    assert_eq!(probe(), "diagnostics.schema");
    assert_eq!(fs::read(&db).expect("intact"), before);
    conn.pragma_update(None, "user_version", SCHEMA_VERSION)
        .expect("current version only");
    assert_eq!(probe(), "diagnostics.damaged");
    assert!(!dir.path().join("wasm_sources").exists());
}

#[test]
fn malformed_states_or_oversized_queues_cannot_look_idle() {
    let conn = Connection::open_in_memory().expect("queue fixture");
    conn.execute_batch(
        "CREATE TABLE download_jobs(book_id INTEGER PRIMARY KEY,state TEXT);
         CREATE TABLE download_pending(book_id INTEGER);
         CREATE TABLE translation_jobs(status TEXT);
         INSERT INTO download_jobs VALUES(1,'unknown');
         INSERT INTO download_pending VALUES(2);
         INSERT INTO translation_jobs VALUES('private state');",
    )
    .expect("malformed queues");
    assert_eq!(
        downloads(&conn, false).expect_err("expected read-only probe to reject the fixture"),
        DAMAGED
    );
    assert_eq!(
        downloads(&conn, true).expect_err("expected read-only probe to reject the fixture"),
        DAMAGED
    );
    assert_eq!(
        translations(&conn, &mut RuntimeDiagnostics::default())
            .expect_err("expected read-only probe to reject the fixture"),
        DAMAGED
    );
    conn.execute(
        "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<?1)
                  INSERT INTO download_jobs(state) SELECT 'queued' FROM n",
        [MAX_JOBS as i64],
    )
    .expect("excess jobs");
    assert_eq!(
        downloads(&conn, false).expect_err("expected read-only probe to reject the fixture"),
        LIMIT
    );
}

#[test]
fn runtime_probe_respects_busy_and_timeout_independently_of_the_library_probe() {
    static SLOTS: Mutex<u8> = Mutex::new(2);
    let dir = tempfile::tempdir().expect("profile");
    let db = dir.path().join("locked.sqlite").display().to_string();
    let conn = Connection::open(&db).expect("fixture");
    conn.execute_batch("PRAGMA user_version=1; BEGIN EXCLUSIVE;")
        .expect("lock");
    assert_eq!(
        run(&db, BUDGET, &SLOTS).expect_err("expected read-only probe to reject the fixture"),
        "diagnostics.busy"
    );
    *SLOTS.lock().expect("slots") = 0;
    assert_eq!(
        run(&db, BUDGET, &SLOTS).expect_err("expected read-only probe to reject the fixture"),
        "diagnostics.busy"
    );
    assert_eq!(
        run(&db, Duration::ZERO, &SLOTS)
            .expect_err("expected read-only probe to reject the fixture"),
        "diagnostics.timeout"
    );
    conn.execute_batch("ROLLBACK;").expect("release");
    assert_eq!(
        run(&db, BUDGET, &SLOTS).expect_err("expected read-only probe to reject the fixture"),
        "diagnostics.schema"
    );
}

#[test]
fn cache_budget_counts_every_entry_and_stops_before_unbounded_work() {
    let dir = tempfile::tempdir().expect("profile");
    let state = dir.path().join("wasm_sources/state");
    fs::create_dir_all(&state).expect("state");
    for i in 0..5 {
        fs::write(state.join(format!("{i}.http_cache.json")), b"cache").expect("entry");
    }
    let mut result = RuntimeDiagnostics::default();
    cache(dir.path(), &mut result, 3, Instant::now() + BUDGET).expect("bounded");
    assert_eq!(
        (result.source_cache_files, result.source_cache_bytes),
        (3, 15)
    );
    assert!(result.source_cache_truncated);
}

#[cfg(unix)]
#[test]
fn an_aliased_temp_ancestor_preserves_counts_but_a_linked_profile_is_rejected() {
    use std::os::unix::fs::symlink;
    static SLOTS: Mutex<u8> = Mutex::new(0);
    let dir = tempfile::tempdir().expect("temporary root");
    let root = dir.path().canonicalize().expect("real ancestor");
    let actual = root.join("actual");
    let profile = actual.join("profile");
    let state = profile.join("wasm_sources/state");
    fs::create_dir_all(&state).expect("cache directory");
    fs::write(state.join("fixture.test.http_cache.json"), b"cache").expect("cache");
    fs::write(state.join("fixture.test.cookies.json"), b"ignored").expect("cookie fixture");
    let db = profile.join("library.db").display().to_string();
    link_book(&db, 1);
    sqlite::evict_path(&db);
    let before = fs::read(&db).expect("closed database");
    let expected = run(&db, BUDGET, &SLOTS).expect("direct path");
    assert!(expected.database_bytes > 0);
    assert_eq!(
        (expected.source_cache_files, expected.source_cache_bytes),
        (1, 5)
    );

    let alias = root.join("cache");
    symlink(&actual, &alias).expect("alias an ancestor");
    let selected = alias.join("profile/library.db").display().to_string();
    let counts = api::library_diagnostics(selected.clone(), false).expect("counts");
    assert_eq!(
        counts.status,
        crate::domain::diagnostics::LibraryHealth::Counted
    );
    assert_eq!(counts.counts.expect("counted").chapters, 2);
    assert_eq!(
        run(&selected, BUDGET, &SLOTS).expect("temporary ancestor"),
        expected
    );

    let direct = root.join("direct");
    symlink(&profile, &direct).expect("alias the profile itself");
    let rejected = direct.join("library.db").display().to_string();
    assert_eq!(
        run(&rejected, BUDGET, &SLOTS).expect_err("profile alias"),
        UNAVAILABLE
    );
    assert!(fs::read(&db).expect("unchanged") == before);
}

#[cfg(unix)]
#[test]
fn source_state_and_sqlite_links_never_redirect_the_probe() {
    use std::os::unix::fs::symlink;
    static SLOTS: Mutex<u8> = Mutex::new(0);
    let dir = tempfile::tempdir().expect("profile");
    let outside = tempfile::tempdir().expect("foreign profile");
    let db = dir.path().join("library.sqlite");
    let foreign = outside.path().join("private.db");
    fs::write(&foreign, b"Private data").expect("foreign file");
    symlink(&foreign, &db).expect("redirected DB");
    let path = db.display().to_string();
    assert_eq!(
        run(&path, BUDGET, &SLOTS).expect_err("expected read-only probe to reject the fixture"),
        "diagnostics.unavailable"
    );
    fs::remove_file(db).expect("remove test alias");
    link_book(&path, 1);
    sqlite::evict_path(&path);
    let state = dir.path().join("wasm_sources");
    fs::create_dir_all(outside.path().join("state")).expect("foreign state");
    fs::write(outside.path().join("state/x.http_cache.json"), b"private").expect("foreign cache");
    symlink(outside.path(), &state).expect("redirected state");
    let excluded = run(&path, BUDGET, &SLOTS).expect("partial metadata");
    assert_eq!(excluded.source_cache_files, 0);
    assert!(excluded.source_cache_truncated);
    symlink(&foreign, format!("{path}-journal")).expect("redirected journal");
    assert_eq!(
        run(&path, BUDGET, &SLOTS).expect_err("expected read-only probe to reject the fixture"),
        "diagnostics.unavailable"
    );
    assert_eq!(fs::read(foreign).expect("intact"), b"Private data");
}

#[test]
fn active_writer_and_hard_linked_sidecars_cannot_leak_or_mutate_a_probe() {
    static SLOTS: Mutex<u8> = Mutex::new(0);
    let home = tempfile::tempdir().expect("profile");
    let file = home.path().join("library.sqlite3");
    let db = file.display().to_string();
    let id = link_book(&db, 1);
    sqlite::evict_path(&db);
    let conn = Connection::open(&db).expect("writer");
    conn.execute_batch("BEGIN IMMEDIATE;").expect("begin");
    conn.execute("INSERT INTO download_jobs(book_id,link_revision,state,owner,failure) VALUES(?1,0,'paused',NULL,NULL)",[id]).expect("uncommitted job");
    let probe = || run(&db, BUDGET, &SLOTS).expect("diagnostics under WAL");
    assert_eq!(probe().paused_downloads, 0);
    conn.execute_batch("COMMIT;").expect("commit");
    assert_eq!(probe().paused_downloads, 1);
    drop(conn);
    let outside = home.path().join("unrelated");
    fs::write(&outside, b"Private data").expect("safe fixture");
    let journal = format!("{db}-journal");
    fs::hard_link(&outside, &journal).expect("hard link");
    assert_eq!(run(&db, BUDGET, &SLOTS).expect_err("alias"), UNAVAILABLE);
    assert_eq!(fs::read(outside).expect("untouched"), b"Private data");
    fs::remove_file(journal).expect("remove fixture alias");
    assert_eq!(probe().paused_downloads, 1);
}
