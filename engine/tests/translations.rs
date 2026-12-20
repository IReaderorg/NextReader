use nextreader_engine::{
    api,
    data::{
        sqlite::evict_path,
        translations::{delete, get, list, migrate, save, upsert_if_newer},
    },
    domain::translations::TranslationRecord,
};
use rusqlite::Connection;
use std::{
    fs,
    path::{Path, PathBuf},
};

const ORIGINAL: &str = "🌊 Harbor footbridge 海";

fn book(db: &str, parent: &Path, name: &str, count: u32) -> u32 {
    let path = parent.join(format!("{name}.txt"));
    let chapters = (0..count)
        .map(|i| format!("Chapter {i}\n{ORIGINAL}\n"))
        .collect::<String>();
    fs::write(&path, chapters).expect("book");
    api::import_file(db.to_owned(), path.display().to_string())
        .expect("import")
        .id
}

fn fixture() -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let id = book(&db, dir.path(), "Harbor", 8);
    (dir, db, id)
}

fn record(book_id: u32, chapter_index: u32) -> TranslationRecord {
    TranslationRecord {
        book_id,
        chapter_index,
        title: format!("Chapter {chapter_index}"),
        source_lang: "auto".into(),
        target_lang: "fr".into(),
        source_hash: "7c036a594ef76b12:22".into(),
        text: "🌊 à".into(),
        updated_at_ms: 100,
    }
}

fn legacy(dir: &Path, entry: &TranslationRecord) -> PathBuf {
    let directory = dir.join("translations").join(entry.book_id.to_string());
    fs::create_dir_all(&directory).expect("legacy directory");
    let path = directory.join(format!("{}.json", entry.chapter_index));
    fs::write(&path, serde_json::to_vec(entry).expect("legacy JSON")).expect("legacy file");
    path
}

#[test]
fn opening_a_chapter_binds_its_saved_text_and_keeps_prefetch_read_only() {
    let (dir, db, id) = fixture();
    let open = || api::open_reader_chapter(db.clone(), id, 0).expect("open");
    let empty = open();
    assert_eq!(empty.reading.original, ORIGINAL);
    assert!(empty.translation.is_none() && !empty.translation_unavailable);
    let before = empty.reading.position.expect("position");
    let legacy_file = legacy(dir.path(), &record(id, 0));
    api::read_prepared_chapter(db.clone(), id, 0).expect("prefetch");
    assert!(legacy_file.exists());
    let first = open();
    assert!(!legacy_file.exists());
    assert_eq!(first.translation.as_deref(), Some("🌊 à"));
    assert!(!first.translation_unavailable);
    assert_eq!(first.reading.position, Some(before));
    let sql = Connection::open(&db).expect("SQL");
    sql.execute(
        "UPDATE chapters SET body='New harbor' WHERE book_id=? AND ordinal=0",
        [id],
    )
    .expect("refresh");
    let changed = open();
    assert_eq!(changed.reading.original, "New harbor");
    assert!(changed.translation.is_none() && !changed.translation_unavailable);
    let mut next = record(id, 0);
    next.text = "Nouveau port".into();
    next.updated_at_ms += 1;
    save(&db, next, Some("New harbor".into())).expect("new edition");
    assert_eq!(open().translation.as_deref(), Some("Nouveau port"));
    assert_eq!(first.reading.original, ORIGINAL);
    assert_eq!(first.translation.as_deref(), Some("🌊 à"));
    assert!(api::open_reader_chapter(db, id, 8).is_err());
}

#[test]
fn invalid_translation_data_keeps_the_chapter_readable_without_returning_private_bytes() {
    let (_dir, db, id) = fixture();
    save(&db, record(id, 0), Some(ORIGINAL.into())).expect("save");
    let sql = Connection::open(&db).expect("SQL");
    sql.execute_batch("PRAGMA ignore_check_constraints=ON")
        .expect("simulate damaged storage");
    for (field, bytes) in [
        (
            "text",
            nextreader_engine::domain::translations::MAX_TEXT_BYTES + 1,
        ),
        ("title", 2049),
        ("source_lang", 33),
        ("target_lang", 33),
        ("source_hash", 129),
        ("text", 0),
    ] {
        sql.execute(
            &format!("UPDATE saved_translations SET {field}=?1 WHERE book_id=?2 AND ordinal=0"),
            rusqlite::params!["x".repeat(bytes), id],
        )
        .expect("corrupt translation");
        let opened = api::open_reader_chapter(db.clone(), id, 0).expect("offline reading");
        assert_eq!(opened.reading.original, ORIGINAL);
        assert!(opened.translation.is_none() && opened.translation_unavailable);
        assert!(get(&db, id, 0, false).is_err());
        save(&db, record(id, 0), Some(ORIGINAL.into())).expect("replace corruption");
    }
    sql.execute(
        "UPDATE saved_translations SET updated_at_ms='invalid' WHERE book_id=? AND ordinal=0",
        [id],
    )
    .expect("damaged timestamp");
    let opened = api::open_reader_chapter(db, id, 0).expect("original remains available");
    assert_eq!(opened.reading.original, ORIGINAL);
    assert!(opened.translation.is_none() && opened.translation_unavailable);
}

#[test]
fn persists_sha256_and_metadata_without_returning_stale_translations() {
    let (dir, db, id) = fixture();
    let other = book(&db, dir.path(), "Other", 1);
    let mut first = record(id, 0);
    first.source_hash.clear();
    save(&db, first.clone(), Some(ORIGINAL.into())).expect("new translation");
    save(&db, record(other, 0), Some(ORIGINAL.into())).expect("other translation");
    let mut later = record(id, 1);
    later.updated_at_ms = 110;
    save(&db, later, Some(ORIGINAL.into())).expect("later translation");
    evict_path(&db);
    let saved = get(&db, id, 0, true)
        .expect("load")
        .expect("saved translation");
    assert_eq!(saved.source_hash.len(), 64);
    assert!(
        saved
            .source_hash
            .chars()
            .all(|ch| ch.is_ascii_hexdigit() && !ch.is_uppercase())
    );
    assert!(saved.matches(ORIGINAL));
    assert!(!saved.matches("changed"));
    let rows = list(&db, None).expect("all metadata");
    assert_eq!(
        rows.iter()
            .map(|row| (row.book_id, row.chapter_index))
            .collect::<Vec<_>>(),
        [(id, 1), (id, 0), (other, 0)]
    );
    assert_eq!(rows[0].char_count, 4);
    let json = serde_json::to_value(&rows[0]).expect("serialize");
    assert!(json.get("text").is_none() && json.get("sourceHash").is_none());
    assert_eq!(list(&db, Some(id)).expect("per book").len(), 2);
    let sql = Connection::open(&db).expect("SQL");
    sql.execute(
        "UPDATE chapters SET body='different' WHERE book_id=? AND ordinal=0",
        [id],
    )
    .expect("refresh");
    assert_eq!(get(&db, id, 0, true).expect("mismatch"), None);
    assert_eq!(
        get(&db, id, 0, false).expect("legacy raw"),
        Some(saved.clone())
    );
    assert!(save(&db, first, Some(ORIGINAL.into())).is_err());
    assert_eq!(get(&db, id, 0, false).expect("unchanged"), Some(saved));
    delete(&db, id, Some(0)).expect("delete one");
    assert_eq!(list(&db, Some(id)).expect("remaining").len(), 1);
    delete(&db, id, None).expect("delete book translations");
    assert_eq!(list(&db, None).expect("other remains").len(), 1);
    api::remove_book(db.clone(), other).expect("remove other book");
    assert!(list(&db, None).expect("cascade").is_empty());
}

#[test]
fn legacy_native_and_browser_hashes_match_only_the_original_utf16_source() {
    let mut data = record(1, 0);
    for hash in ["7c036a594ef76b12:22", "95d0b8e40da418d0:22"] {
        data.source_hash = hash.into();
        assert!(data.matches(ORIGINAL), "{hash}");
        assert!(!data.matches("🌊 Harbor footbridge 水"));
    }
    // Captured from the previous Dart VM and compiled web implementations.
    for (text, native, web) in [
        ("abc", "1a47e90b42777e7c:3", "3852a5a043778010:3"),
        ("A🛥z", "eeab9f18ebf59486:4", "bb1741b6ebf59488:4"),
        (
            "503 Service Unavailable",
            "c798fc843bf7d1f3:23",
            "32588b80f38c92b0:23",
        ),
    ] {
        for hash in [native, web] {
            data.source_hash = hash.to_string();
            assert!(data.matches(text), "{hash}");
        }
    }
    data.source_hash.clear();
    assert!(data.matches(ORIGINAL));
}

#[test]
fn a_new_database_cannot_claim_files_left_by_an_unrelated_library() {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let mut previous = record(1, 0);
    previous.source_hash.clear();
    let orphan = legacy(dir.path(), &previous);
    assert_eq!(book(&db, dir.path(), "New", 1), 1);
    assert!(list(&db, None).expect("new library").is_empty());
    assert!(orphan.exists());
}

#[test]
fn upgrading_existing_v12_books_preserves_their_legacy_translations() {
    let (dir, db, id) = fixture();
    evict_path(&db);
    Connection::open(&db)
        .expect("SQL")
        .execute_batch(
            "DROP TABLE saved_translations;
             DROP TABLE translation_import;
             PRAGMA user_version=12;",
        )
        .expect("simulate a library from before SQLite translations");
    let file = legacy(dir.path(), &record(id, 0));
    assert_eq!(
        get(&db, id, 0, true).expect("migrate v12"),
        Some(record(id, 0))
    );
    assert!(!file.exists());
}

#[test]
fn malformed_or_stale_files_do_not_block_valid_files_or_reappear_after_delete() {
    let (dir, db, id) = fixture();
    let known = legacy(dir.path(), &record(id, 0));
    let js = legacy(
        dir.path(),
        &TranslationRecord {
            source_hash: "95d0b8e40da418d0:22".into(),
            ..record(id, 1)
        },
    );
    let stale = legacy(
        dir.path(),
        &TranslationRecord {
            source_hash: "a19742f2baff1829:23".into(),
            ..record(id, 2)
        },
    );
    let malformed = legacy(dir.path(), &record(id, 3));
    fs::write(&malformed, b"{").expect("truncate");
    let wrong_id = legacy(dir.path(), &record(id, 4));
    fs::write(&wrong_id, serde_json::to_vec(&record(id, 3)).expect("JSON")).expect("wrong id");
    let oversized = legacy(dir.path(), &record(id, 5));
    fs::File::create(&oversized)
        .expect("open oversized")
        .set_len(3 * 1024 * 1024)
        .expect("oversized");
    let unverified = legacy(
        dir.path(),
        &TranslationRecord {
            source_hash: String::new(),
            title: "Not the chapter".into(),
            ..record(id, 6)
        },
    );
    let empty = legacy(
        dir.path(),
        &TranslationRecord {
            source_hash: String::new(),
            ..record(id, 7)
        },
    );
    let orphan = legacy(dir.path(), &record(id + 1, 0));
    let unrelated = known.with_file_name("readme.json");
    fs::write(&unrelated, b"leave me alone").expect("unrelated");
    let rows = list(&db, None).expect("migrate on first use");
    assert_eq!(
        rows.iter().map(|r| r.chapter_index).collect::<Vec<_>>(),
        [0, 1, 7]
    );
    for file in [&known, &js, &empty] {
        assert!(!file.exists(), "committed file cleaned");
    }
    for file in [
        &stale,
        &malformed,
        &oversized,
        &wrong_id,
        &unverified,
        &orphan,
        &unrelated,
    ] {
        assert!(
            file.exists(),
            "preserve unrelated or unrecoverable originals"
        );
    }
    assert!(get(&db, id, 1, true).expect("JS match").is_some());
    let upgraded = get(&db, id, 7, true).expect("hash").expect("translation");
    assert_eq!(upgraded.source_hash.len(), 64);
    assert!(!upgraded.matches("different"));
    delete(&db, id, None).expect("delete all for book");
    legacy(dir.path(), &record(id, 0));
    legacy(dir.path(), &record(id, 3));
    evict_path(&db);
    assert!(list(&db, None).expect("no replay").is_empty());
    assert!(known.exists());
}

#[test]
fn missing_downloads_wait_for_matching_text_and_do_not_resurrect_stale_copies() {
    let (dir, db, id) = fixture();
    let sql = Connection::open(&db).expect("SQL");
    let original_file = legacy(dir.path(), &record(id, 0));
    sql.execute(
        "UPDATE chapters SET body='',available=0 WHERE book_id=? AND ordinal=0",
        [id],
    )
    .expect("evict");
    assert!(
        get(&db, id, 0, true)
            .expect("offline unavailable")
            .is_none()
    );
    assert!(get(&db, id, 0, false).expect("legacy retained").is_some());
    assert!(!original_file.exists());
    sql.execute(
        "UPDATE chapters SET body=?,available=1 WHERE book_id=? AND ordinal=0",
        rusqlite::params![ORIGINAL, id],
    )
    .expect("restore");
    assert_eq!(
        get(&db, id, 0, true).expect("restored"),
        Some(record(id, 0))
    );
    assert!(
        !upsert_if_newer(
            &sql,
            &TranslationRecord {
                updated_at_ms: 99,
                text: "older".into(),
                ..record(id, 0)
            }
        )
        .expect("stale restore")
    );
    assert_eq!(
        get(&db, id, 0, true).expect("unchanged"),
        Some(record(id, 0))
    );
}

#[cfg(any(windows, unix))]
#[test]
fn translation_import_never_follows_file_or_directory_links() {
    #[cfg(unix)]
    use std::os::unix::fs::{symlink as symlink_dir, symlink as symlink_file};
    #[cfg(windows)]
    use std::os::windows::fs::{symlink_dir, symlink_file};
    let (dir, db, id) = fixture();
    let other = book(&db, dir.path(), "Other", 2);
    let outside = dir.path().join("unrelated");
    fs::create_dir(&outside).expect("outside");
    let target = outside.join("0.json");
    fs::write(&target, serde_json::to_vec(&record(id, 0)).expect("valid")).expect("outside file");
    let authorized = legacy(dir.path(), &record(id, 1));
    let linked = authorized.with_file_name("0.json");
    if let Err(error) = symlink_file(&target, &linked) {
        // Some Windows hosts do not grant the test process symbolic link privilege.
        if cfg!(windows) && error.raw_os_error() == Some(1314) {
            return;
        }
        panic!("could not make test symlink: {error}");
    }
    let outside_dir = dir.path().join("unrelated-books");
    fs::create_dir(&outside_dir).expect("unrelated book folder");
    let external = outside_dir.join("0.json");
    fs::write(
        &external,
        serde_json::to_vec(&record(other, 0)).expect("valid"),
    )
    .expect("outside book");
    let linked_dir = dir.path().join("translations").join(other.to_string());
    symlink_dir(&outside_dir, &linked_dir).expect("linked folder");
    assert_eq!(list(&db, None).expect("safe migration").len(), 1);
    assert!(target.exists() && external.exists() && linked.is_symlink() && linked_dir.is_symlink());
    assert!(!authorized.exists());
}

#[test]
fn failed_import_rolls_back_rows_and_marker_then_retries_without_overwrites() {
    let (dir, db, id) = fixture();
    let sql = Connection::open(&db).expect("SQL");
    let fresh = TranslationRecord {
        updated_at_ms: 200,
        text: "newer".into(),
        ..record(id, 2)
    };
    assert!(upsert_if_newer(&sql, &fresh).expect("newer row"));
    let paths = (0..3)
        .map(|index| legacy(dir.path(), &record(id, index)))
        .collect::<Vec<_>>();
    sql.execute_batch("CREATE TRIGGER fail_translation BEFORE INSERT ON saved_translations
        WHEN (SELECT count(*) FROM saved_translations) > 1 BEGIN SELECT RAISE(ABORT,'interrupted'); END;").expect("fault injection");
    assert!(migrate(&db).is_err());
    assert_eq!(
        sql.query_row("SELECT count(*) FROM saved_translations", [], |row| row
            .get::<_, i64>(0))
            .expect("rolled back"),
        1
    );
    assert!(paths.iter().all(|path| path.exists()));
    sql.execute_batch("DROP TRIGGER fail_translation")
        .expect("recover");
    sql.execute_batch(
        "CREATE TRIGGER ignored_write BEFORE INSERT ON saved_translations
        BEGIN SELECT RAISE(IGNORE); END;",
    )
    .expect("incomplete import");
    assert!(migrate(&db).is_err());
    assert!(paths.iter().all(|path| path.exists()));
    sql.execute_batch("DROP TRIGGER ignored_write")
        .expect("recover");
    sql.execute_batch(
        "CREATE TRIGGER ignored_marker BEFORE INSERT ON translation_import
        BEGIN SELECT RAISE(IGNORE); END;",
    )
    .expect("incomplete import");
    assert!(migrate(&db).is_err());
    assert!(paths.iter().all(|path| path.exists()));
    sql.execute_batch("DROP TRIGGER ignored_marker")
        .expect("recover");
    evict_path(&db);
    migrate(&db).expect("retry");
    assert_eq!(list(&db, None).expect("all rows").len(), 3);
    assert_eq!(get(&db, id, 2, false).expect("keep newer"), Some(fresh));
    assert!(!paths[0].exists() && !paths[1].exists() && paths[2].exists());
}

#[test]
fn rejects_excessive_or_invalid_records_without_changing_newer_content() {
    let (_dir, db, id) = fixture();
    let valid = record(id, 0);
    save(&db, valid.clone(), None).expect("legacy RPC");
    for invalid in [
        TranslationRecord {
            text: " ".into(),
            ..valid.clone()
        },
        TranslationRecord {
            text: "海".repeat(700_000),
            ..valid.clone()
        },
        TranslationRecord {
            title: "x".repeat(2049),
            ..valid.clone()
        },
        TranslationRecord {
            target_lang: "x\0".into(),
            ..valid.clone()
        },
        TranslationRecord {
            source_hash: "x".repeat(129),
            ..valid.clone()
        },
        TranslationRecord {
            updated_at_ms: 9_007_199_254_740_992,
            ..valid.clone()
        },
        TranslationRecord {
            updated_at_ms: -1,
            ..valid.clone()
        },
        TranslationRecord {
            book_id: id + 100,
            ..valid.clone()
        },
        TranslationRecord {
            chapter_index: 999,
            ..valid.clone()
        },
    ] {
        assert!(save(&db, invalid, None).is_err());
    }
    assert_eq!(get(&db, id, 0, false).expect("unchanged"), Some(valid));
}
