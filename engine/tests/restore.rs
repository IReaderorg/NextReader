use omnira_engine::{
    api,
    data::restore::{RestoreNoticeKind, restore},
};
use rusqlite::Connection;
#[path = "support/legacy.rs"]
mod legacy;
use legacy::{book, fixture};

#[test]
fn cancelled_restore_never_commits_and_a_fresh_review_can_retry()
-> Result<(), Box<dyn std::error::Error>> {
    use omnira_engine::data::restore::{PreparedRestore, job};
    let (_tmp, db, path) = fixture(vec![book("/cancelled")]);
    let picked = std::path::Path::new(&path);
    let id = "ca".repeat(16);
    let preview = PreparedRestore::path(picked)?.preview(&db)?;
    let waiting = PreparedRestore::path(picked)?;
    let cancelled = job::run(&db, &id, || {
        api::restore_backup_status(db.clone(), id.clone(), true)?;
        assert!(matches!(
            waiting.confirm(&db, &preview.preview_id),
            Err(code) if code == "restore.cancelled"
        ));
        Ok(())
    });
    assert_eq!(
        cancelled.expect_err("cancelled confirmation"),
        "restore.cancelled"
    );
    let prepared = PreparedRestore::path(picked)?.confirm(&db, &preview.preview_id)?;
    let result = job::run(&db, &id, || {
        api::restore_backup_status(db.clone(), id.clone(), true)?;
        prepared.apply()
    });
    assert_eq!(
        result.expect_err("cancelled before commit"),
        "restore.cancelled"
    );
    assert!(!std::path::Path::new(&db).exists());
    assert!(api::list_books(db.clone())?.is_empty());
    assert_eq!(
        api::restore_backup_status(db.clone(), id.clone(), false)?,
        0
    );
    let preview = api::restore_backup_job(db.clone(), path.clone(), id.clone(), None)?;
    let result = api::restore_backup_job(db.clone(), path, id, Some(preview.preview_id))?;
    assert_eq!(result.report.added, 1);
    assert_eq!(api::list_books(db)?.len(), 1);
    Ok(())
}

#[test]
fn restore_notices_cross_the_bridge_as_typed_counts() {
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    for apply in [false, true] {
        let report = restore(&db, &path, apply).expect("legacy report");
        let wire = serde_json::to_value(&report).expect("report");
        assert_eq!(
            wire["warnings"],
            serde_json::json!([
                { "kind":"missingOfflineText", "count":1 }
            ])
        );
    }
}

#[test]
fn dry_run_reports_impact_without_creating_or_mutating_a_database() {
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    let report = restore(&db, &path, false).expect("preview");
    assert_eq!(
        (report.added, report.duplicates, report.unavailable),
        (1, 0, 1)
    );
    assert!(!std::path::Path::new(&db).exists());
    assert!(
        report
            .warnings
            .iter()
            .any(|warning| warning.kind == RestoreNoticeKind::MissingOfflineText)
    );
    assert!(api::list_books(db.clone()).expect("initialize").is_empty());
    let schema = |db: &str| {
        Connection::open(db)
            .expect("open")
            .query_row("SELECT count(*) FROM sqlite_schema", [], |row| {
                row.get::<_, i64>(0)
            })
            .expect("schema rows")
    };
    let before = schema(&db);
    restore(&db, &path, false).expect("existing preview");
    assert_eq!(schema(&db), before);
    assert!(api::list_books(db).expect("shelf").is_empty());
}

#[test]
fn applies_text_history_categories_and_source_keys_and_keeps_newer_changes() {
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    let report = restore(&db, &path, true).expect("apply");
    assert_eq!(
        (report.added, report.duplicates, report.unavailable),
        (1, 0, 1)
    );
    let restored = api::list_books(db.clone()).expect("shelf");
    assert_eq!(restored.len(), 1);
    let book = &restored[0];
    assert!(book.favorite);
    assert_eq!(book.chapter, 1);
    assert_eq!(book.progress, 0.625);
    assert_eq!(book.last_read, 1_700_000_000.0);
    assert_eq!(
        api::read_chapter(db.clone(), book.id, 1)
            .expect("offline")
            .text,
        "From the sea."
    );
    assert!(api::contents(db.clone(), book.id).expect("chapter list")[1].bookmarked);
    let conn = Connection::open(&db).expect("inspect");
    let missing: (bool, bool, String) = conn
        .query_row(
            "SELECT available, was_read, body FROM chapters WHERE book_id=? AND ordinal=0",
            [book.id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .expect("chapter metadata");
    assert_eq!(missing, (false, true, String::new()));
    let source:(i64,String,String,i64)=conn.query_row("SELECT source_id,book_key,chapter_key,last_page_read FROM legacy_books JOIN legacy_chapters USING(book_id) WHERE ordinal=1",[],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).expect("legacy keys");
    assert_eq!(source, (-21, "/harbour".into(), "/two".into(), 4));
    let category:String=conn.query_row("SELECT name FROM membership JOIN categories ON category_id=categories.id WHERE book_id=?",[book.id],|r|r.get(0)).expect("category");
    assert_eq!(category, "Adventure");
    api::set_position(db.clone(), book.id, 1, 0.875).expect("advance");
    api::bookmark(db.clone(), book.id, 1, false).expect("clear bookmark");
    for apply in [false, true] {
        let duplicate = restore(&db, &path, apply).expect("reimport");
        assert_eq!(
            (duplicate.added, duplicate.duplicates, duplicate.unavailable),
            (0, 1, 0)
        );
    }
    let records = api::list_books(db.clone()).expect("shelf");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].progress, 0.875);
    assert!(!api::contents(db, book.id).expect("chapters")[1].bookmarked);
}

#[test]
fn aborting_a_late_chapter_rolls_back_the_entire_restore_and_all_metadata() {
    let mut second = book("/other");
    second.chapters[1].title = "Interrupt".into();
    let (_tmp, db, path) = fixture(vec![book("/harbour"), second]);
    let before = api::save_book(
        db.clone(),
        "Already here".into(),
        "A".into(),
        vec![omnira_engine::domain::Chapter {
            title: "Initial".into(),
            text: "Existing content.".into(),
        }],
    )
    .expect("seed");
    let conn = Connection::open(&db).expect("open");
    conn.execute_batch(
        "CREATE TRIGGER fail_import BEFORE INSERT ON chapters
        WHEN NEW.title='Interrupt' BEGIN SELECT RAISE(ABORT, 'injected failure'); END;",
    )
    .expect("install failure");
    assert!(restore(&db, &path, true).is_err());
    let books = api::list_books(db.clone()).expect("existing library");
    assert_eq!(books.len(), 1);
    assert_eq!(books[0].id, before.id);
    assert_eq!(
        api::read_chapter(db.clone(), before.id, 0)
            .expect("still available")
            .text,
        "Existing content."
    );
    for query in [
        "SELECT count(*) FROM categories",
        "SELECT count(*) FROM membership",
        "SELECT count(*) FROM sqlite_schema WHERE name LIKE 'legacy_%'",
    ] {
        assert_eq!(
            conn.query_row(query, [], |row| row.get::<_, i64>(0))
                .expect("no residue"),
            0
        );
    }
    conn.execute_batch("DROP TRIGGER fail_import")
        .expect("clear failure");
    assert_eq!(restore(&db, &path, true).expect("retry").added, 2);
}

#[test]
fn two_writers_recheck_identity_under_the_same_lock() {
    use std::sync::Barrier;
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    api::list_books(db.clone()).expect("initialize");
    let barrier = Barrier::new(2);
    let (first, second) = std::thread::scope(|scope| {
        let run = || {
            barrier.wait();
            restore(&db, &path, true).expect("concurrent restore")
        };
        let a = scope.spawn(run);
        let b = scope.spawn(run);
        (a.join().expect("worker A"), b.join().expect("worker B"))
    });
    assert_eq!(first.added + second.added, 1);
    assert_eq!(first.duplicates + second.duplicates, 1);
    assert_eq!(api::list_books(db).expect("read").len(), 1);
}

#[test]
fn staged_metadata_never_creates_a_fake_chapter_and_later_accepts_content() {
    let mut empty = book("/harbour");
    empty.chapters.clear();
    let (_tmp, db, path) = fixture(vec![empty]);
    let pending = restore(&db, &path, true).expect("stage unavailable book");
    assert_eq!(pending.added, 0);
    assert!(
        pending
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::PendingBooks && w.count == 1)
    );
    assert!(api::list_books(db.clone()).expect("empty shelf").is_empty());
    assert_eq!(restore(&db, &path, true).expect("repeat").duplicates, 1);
    let (_other, _, full) = fixture(vec![book("/harbour")]);
    assert_eq!(restore(&db, &full, true).expect("promote").added, 1);
    assert_eq!(api::list_books(db.clone()).expect("full shelf").len(), 1);
    assert_eq!(restore(&db, &full, true).expect("again").duplicates, 1);
}

#[test]
fn both_restore_previews_refuse_unusable_profiles_without_replacement() {
    let (source, source_db, legacy) = fixture(vec![book("/harbour")]);
    restore(&source_db, &legacy, true).expect("source");
    let portable = source.path().join("archive.nrb");
    std::fs::write(
        &portable,
        api::backup_library(source_db.clone()).expect("export"),
    )
    .expect("portable");
    for unknown in [false, true] {
        let target = tempfile::tempdir().expect("target");
        let path = target.path().join("library.sqlite3");
        if unknown {
            Connection::open(&path)
                .expect("unrelated")
                .execute_batch("CREATE TABLE originals (id INTEGER)")
                .expect("foreign schema");
        } else {
            std::fs::File::create_new(&path).expect("truncated");
        }
        let before = std::fs::read(&path).expect("original");
        for archive in [&legacy, &portable.display().to_string()] {
            for apply in [false, true] {
                let result =
                    api::restore_backup(path.display().to_string(), archive.to_owned(), apply);
                assert_eq!(result.expect_err("recovery required"), "profile.damaged");
                assert_eq!(std::fs::read(&path).expect("unchanged"), before);
            }
        }
    }
    api::release_idle_library(source_db);
}

#[test]
fn prepared_restores_hold_the_validated_input_and_replan_after_intervening_edits() {
    use omnira_engine::data::restore::PreparedRestore;
    let (source, source_db, legacy) = fixture(vec![book("/harbour")]);
    restore(&source_db, &legacy, true).expect("source");
    let portable = source.path().join("archive.nrb");
    std::fs::write(
        &portable,
        api::backup_library(source_db.clone()).expect("export"),
    )
    .expect("write fixture");
    for (archive, old) in [
        (std::path::Path::new(&legacy), true),
        (portable.as_path(), false),
    ] {
        let target = tempfile::tempdir().expect("target");
        let db_path = target.path().join("library.sqlite3");
        let db = db_path.display().to_string();
        let prepare = || {
            PreparedRestore::read(std::fs::File::open(archive).expect("archive"), old)
                .expect("validated")
        };
        let preview = prepare().merge(&db, false).expect("preview");
        assert_eq!(preview.added, 1);
        assert!(!db_path.exists());
        let approved = prepare();
        let concurrent = prepare().merge(&db, true).expect("concurrent restore");
        assert_eq!(
            serde_json::to_value(&concurrent).expect("report"),
            serde_json::to_value(&preview).expect("report")
        );
        let id = api::list_books(db.clone()).expect("shelf")[0].id;
        api::set_position(db.clone(), id, 1, 0.25).expect("newer progress");
        api::bookmark(db.clone(), id, 1, false).expect("newer bookmark");
        std::fs::write(archive, b"different file").expect("input replaced after validation");
        let applied = approved
            .merge(&db, true)
            .expect("replan under the write lock");
        assert_eq!((applied.added, applied.duplicates), (0, 1));
        assert_eq!(api::list_books(db.clone()).expect("shelf").len(), 1);
        let row = api::list_books(db.clone()).expect("preserved").remove(0);
        assert_eq!(row.progress, 0.25);
        assert!(!api::contents(db.clone(), id).expect("contents")[1].bookmarked);
        assert_eq!(
            api::read_chapter(db.clone(), id, 1).expect("saved").text,
            "From the sea."
        );
        api::release_idle_library(db);
    }
    api::release_idle_library(source_db);
}
