use omnira_engine::{
    api,
    data::{
        diagnostics::{library_diagnostics, source_diagnostics},
        sqlite::{SCHEMA_VERSION, evict_path},
    },
    domain::{
        Chapter,
        diagnostics::{LibraryDiagnosticCounts, LibraryHealth},
    },
};
use rusqlite::Connection;
use serde_json::{Value, json};
use std::{
    fs,
    sync::{Mutex, MutexGuard},
};

// These fixtures assert database health, so don't saturate the shared pair of
// diagnostic workers. The engine tests saturation with a separate worker pool.
fn reserve_diagnostics() -> MutexGuard<'static, ()> {
    static PROBES: Mutex<()> = Mutex::new(());
    PROBES.lock().unwrap_or_else(|e| e.into_inner())
}

fn library(db: &str) {
    api::save_book(
        db.to_owned(),
        "Private title".into(),
        "Private name".into(),
        vec![
            Chapter {
                title: "Private introduction".into(),
                text: "Private body".into(),
            },
            Chapter {
                title: "Private ending".into(),
                text: "Private conclusion".into(),
            },
        ],
    )
    .expect("book");
    evict_path(db);
}

#[test]
fn counts_are_distinct_from_verification_and_damaged_relationships_are_detected() {
    let _probes = reserve_diagnostics();
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("private-path.sqlite").display().to_string();
    library(&db);
    let writes = Connection::open(&db).expect("edit fixture");
    writes
        .execute_batch(
            "INSERT INTO categories(name) VALUES ('Private category');
         UPDATE chapters SET was_read=1 WHERE ordinal=0;
         UPDATE chapters SET available=0 WHERE ordinal=1;",
        )
        .expect("fixture");
    let revision = || {
        writes
            .query_row("PRAGMA data_version", [], |row| row.get::<_, i64>(0))
            .expect("data version")
    };
    let initial = revision();
    for (check, expected) in [
        (false, LibraryHealth::Counted),
        (true, LibraryHealth::Healthy),
    ] {
        let report = library_diagnostics(&db, check).expect("report");
        assert_eq!(report.status, expected);
        assert_eq!(report.schema_version, SCHEMA_VERSION);
        assert_eq!(
            report.counts,
            Some(LibraryDiagnosticCounts {
                books: 1,
                linked_books: 0,
                chapters: 2,
                downloaded_chapters: 1,
                unread_chapters: 1,
                categories: 1,
                queued_downloads: 0
            })
        );
        let json = serde_json::to_string(&report).expect("wire");
        assert!(!json.to_lowercase().contains("private"));
        assert_eq!(revision(), initial);
    }
    // SQLite's INTEGER affinity can still retain a fractional ordinal. Both
    // values below are within the valid numeric range but cannot be indexed.
    for (break_ordinal, repair) in [
        (
            "UPDATE chapters SET ordinal=0.5 WHERE ordinal=1",
            "UPDATE chapters SET ordinal=1 WHERE ordinal=0.5",
        ),
        ("UPDATE books SET chapter=0.5", "UPDATE books SET chapter=0"),
    ] {
        writes
            .execute_batch(break_ordinal)
            .expect("fractional position");
        assert_eq!(
            library_diagnostics(&db, true)
                .expect("verify ordinal")
                .status,
            LibraryHealth::Inconsistent
        );
        assert_eq!(revision(), initial);
        writes.execute_batch(repair).expect("restore fixture");
    }
    assert_eq!(
        library_diagnostics(&db, true).expect("repaired").status,
        LibraryHealth::Healthy
    );
    writes
        .execute_batch("UPDATE books SET chapter_count=3")
        .expect("logical damage");
    assert_eq!(
        library_diagnostics(&db, true).expect("inconsistent").status,
        LibraryHealth::Inconsistent
    );
    writes
        .execute_batch(
            "PRAGMA foreign_keys=OFF;
        UPDATE books SET chapter_count=2;
        INSERT INTO membership(book_id,category_id) VALUES(999,1);",
        )
        .expect("dangling link");
    assert_eq!(
        library_diagnostics(&db, true).expect("foreign key").status,
        LibraryHealth::Inconsistent
    );
    writes
        .execute_batch(
            "DELETE FROM membership;
        PRAGMA ignore_check_constraints=ON;
        UPDATE books SET chapter_count=0;",
        )
        .expect("damaged constraint");
    // SQLite can skip CHECK constraint expressions on read-only handles.
    // The application also checks the progression and chapter invariants.
    assert_eq!(
        library_diagnostics(&db, true)
            .expect("chapter consistency")
            .status,
        LibraryHealth::Inconsistent
    );
    writes
        .execute_batch("UPDATE books SET chapter_count=2,progress=2")
        .expect("bad progress");
    assert_eq!(
        library_diagnostics(&db, true).expect("position").status,
        LibraryHealth::Inconsistent
    );
    drop(writes);

    // Corrupt an otherwise unrelated B-tree page of the isolated fixture.
    // Neither counts nor chapter joins visit it. Only quick_check catches it.
    let conn = Connection::open(&db).expect("fixture");
    conn.execute_batch("UPDATE books SET progress=0; PRAGMA wal_checkpoint(TRUNCATE);")
        .expect("checkpoint");
    let page: usize = conn
        .query_row(
            "SELECT rootpage FROM sqlite_schema WHERE name='annotations'",
            [],
            |row| row.get::<_, u32>(0),
        )
        .expect("root page") as usize;
    let size: usize = conn
        .query_row("PRAGMA page_size", [], |row| row.get::<_, u32>(0))
        .expect("page size") as usize;
    drop(conn);
    assert!(page > 1);
    let mut broken = fs::read(&db).expect("fixture bytes");
    broken[(page - 1) * size] = 0xff;
    fs::write(&db, &broken).expect("invalid B-tree page");
    assert_eq!(
        library_diagnostics(&db, false).expect("counts only").status,
        LibraryHealth::Counted
    );
    assert_eq!(
        library_diagnostics(&db, true)
            .expect("SQLite quick check")
            .status,
        LibraryHealth::Damaged
    );
    assert_eq!(fs::read(&db).expect("preserved"), broken);
}

#[test]
fn absent_corrupt_old_and_future_libraries_are_never_created_migrated_or_repaired() {
    let _probes = reserve_diagnostics();
    let dir = tempfile::tempdir().expect("library");
    let db = dir
        .path()
        .join("sensitive-profile.sqlite")
        .display()
        .to_string();
    let check = |status| {
        let report = library_diagnostics(&db, true).expect("report");
        assert_eq!(report.status, status);
        assert!(report.counts.is_none());
        assert!(
            !serde_json::to_string(&report)
                .expect("wire")
                .contains("sensitive")
        );
    };
    check(LibraryHealth::Missing);
    assert!(!std::path::Path::new(&db).exists());
    let debris = b"sensitive diagnostic content";
    fs::write(&db, debris).expect("corrupt source");
    check(LibraryHealth::Damaged);
    assert_eq!(fs::read(&db).expect("preserved"), debris);
    fs::write(&db, b"").expect("truncated");
    check(LibraryHealth::Damaged);
    assert_eq!(fs::metadata(&db).expect("zero length").len(), 0);
    for (version, expected) in [
        (1, LibraryHealth::NeedsUpgrade),
        (SCHEMA_VERSION + 1, LibraryHealth::NewerSchema),
    ] {
        let conn = Connection::open(&db).expect("historical");
        conn.execute_batch("CREATE TABLE IF NOT EXISTS books(id INTEGER PRIMARY KEY)")
            .expect("legacy");
        conn.pragma_update(None, "user_version", version)
            .expect("version");
        drop(conn);
        let before = fs::read(&db).expect("backup");
        check(expected);
        assert_eq!(fs::read(&db).expect("preserved"), before);
    }
}

fn metadata() -> Value {
    json!({
        "id":"fiction.example","name":"Secret account","lang":"pt-BR","version":8,"abi":1,
        "nsfw":false,"enabled":true,"sha256":"a".repeat(64),
        "approved_origins":["https://user:secret@Example.ORG:8443/books?q=secret#secret",
            "https://example.org:8443/other","https://127.0.0.1/private",
            "https://[::1]:9090/private","http://localhost/private","file:///secret","https://printer.local/path"],
        "cover_origins":["https://cover.example/art?token=secret"],
        "repository_url":"https://repo.example/path/index.json?token=secret#fragment",
        "wasm_filename":"secret-file.wasm","description":"secret description"
    })
}

#[test]
fn only_validated_metadata_and_public_origins_survive_projection() {
    let dir = tempfile::tempdir().expect("isolated registry");
    let root = dir.path().display().to_string();
    let path = dir.path().join("registry.json");
    let project = || source_diagnostics(&root, "fiction.example".into());
    let save = |source: Value| {
        fs::write(
            &path,
            json!({"version":1,"repositories":["secret"],"sources":[source]}).to_string(),
        )
        .expect("metadata")
    };
    save(metadata());
    let out = project().expect("report");
    assert_eq!(out.id, "fiction.example");
    assert_eq!(out.language, "pt-BR");
    assert_eq!(out.base_origin.as_deref(), Some("https://example.org:8443"));
    assert_eq!(
        out.approved_origins,
        [
            "https://example.org:8443",
            "https://127.0.0.1",
            "https://[::1]:9090",
            "http://localhost",
            "https://printer.local",
        ]
    );
    assert_eq!(out.cover_origins, ["https://cover.example"]);
    assert_eq!(
        out.repository_origin.as_deref(),
        Some("https://repo.example")
    );
    assert!(!out.local_install);
    assert_eq!(out.sha256, "a".repeat(64));
    let wire = serde_json::to_string(&out).expect("wire");
    assert!(!wire.to_lowercase().contains("secret"));
    for marker in ["@", "/path", "?", "#", "/books", "/art", "private"] {
        assert!(!wire.contains(marker));
    }
    let mut bad = metadata();
    bad["lang"] = json!("secret account https://user");
    bad["sha256"] = json!("secret");
    bad["repository_url"] = json!("file:///private/secret");
    save(bad.clone());
    let report = project().expect("redacted");
    assert!(report.repository_origin.is_none() && !report.local_install);
    assert!(report.language.is_empty() && report.sha256.is_empty());
    bad["lang"] = json!("en-secret");
    bad["approved_origins"] = json!([
        "file:///etc/passwd",
        "blob:https://example.org/secret",
        "javascript:alert(1)"
    ]);
    bad["repository_url"] = Value::Null;
    save(bad.clone());
    let local = project().expect("local");
    assert!(local.local_install);
    assert!(
        local.language.is_empty()
            && local.base_origin.is_none()
            && local.approved_origins.is_empty()
    );
    bad["cover_origins"] = json!(vec!["https://safe.example"; 33]);
    save(bad);
    assert_eq!(
        project().expect_err("too many origins"),
        "diagnostics.limit"
    );
}

#[test]
fn invalid_ids_missing_records_and_excessive_registry_data_fail_privately() {
    let dir = tempfile::tempdir().expect("isolated registry");
    let root = dir.path().display().to_string();
    let path = dir.path().join("registry.json");
    let project = |id: &str| source_diagnostics(&root, id.into()).expect_err("invalid");
    assert_eq!(project("../private"), "diagnostics.invalidSource");
    assert!(!path.exists());
    fs::write(&path, b"private malformed file").expect("broken");
    assert_eq!(project("book"), "diagnostics.unavailable");
    fs::write(&path, br#"{"version":1,"repositories":[],"sources":[]}"#).expect("empty");
    assert_eq!(project("book"), "diagnostics.invalidSource");
    for (version, sources) in [(1, vec![metadata(), metadata()]), (2, vec![metadata()])] {
        fs::write(
            &path,
            json!({"version":version,"repositories":[],"sources":sources}).to_string(),
        )
        .expect("unusable registry");
        assert_eq!(project("fiction.example"), "diagnostics.unavailable");
    }
    fs::File::create(&path)
        .expect("sparse file")
        .set_len(4 * 1024 * 1024 + 1)
        .expect("length");
    assert_eq!(project("book"), "diagnostics.limit");
}

#[test]
fn recovery_and_first_open_preserve_an_orphaned_database_journal() {
    let _probes = reserve_diagnostics();
    for suffix in ["-wal", "-shm", "-journal"] {
        let root = tempfile::tempdir().expect("private library");
        let db_path = root.path().join("library.sqlite3");
        let db = db_path.display().to_string();
        let file = root.path().join(format!("library.sqlite3{suffix}"));
        fs::write(&file, b"retained").expect("journal");
        for check in [false, true] {
            let report = library_diagnostics(&db, check).expect("recovery report");
            assert_eq!(report.status, LibraryHealth::Damaged);
            assert!(report.counts.is_none());
            assert!(!db_path.exists());
        }
        assert_eq!(
            api::list_books(db.clone()).expect_err("no automatic recreation"),
            "profile.damaged"
        );
        assert_eq!(fs::read(&file).expect("journal"), b"retained");
        assert!(!db_path.exists());
        fs::remove_file(file).expect("simulate explicit recovery");
        assert!(
            api::list_books(db.clone())
                .expect("fresh after recovery")
                .is_empty()
        );
        evict_path(&db);
    }
}

#[test]
fn diagnostics_reject_aliases_to_unrelated_databases_and_journals() {
    let _probes = reserve_diagnostics();
    let dir = tempfile::tempdir().expect("private library");
    let other = dir.path().join("external.sqlite");
    library(&other.display().to_string());
    let original = fs::read(&other).expect("original");
    let db = dir.path().join("library.sqlite3");
    fs::hard_link(&other, &db).expect("alias");
    let probe = || library_diagnostics(&db.display().to_string(), true).expect("diagnostic report");
    assert_eq!(probe().status, LibraryHealth::Unavailable);
    fs::remove_file(&db).expect("detach alias");
    let journal = dir.path().join("library.sqlite3-journal");
    fs::hard_link(&other, &journal).expect("alias");
    assert_eq!(probe().status, LibraryHealth::Unavailable);
    assert_eq!(fs::read(&other).expect("unchanged"), original);
}
