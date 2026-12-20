//! Guarded position writes share the legacy position/history transaction.
use nextreader_engine::{
    api,
    domain::{Chapter, ReaderPosition},
};
use std::sync::Barrier;

fn library() -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("private fixture");
    let db = dir.path().join("library.db").display().to_string();
    let book = api::save_book(
        db.clone(),
        "Local".into(),
        "Writer".into(),
        vec![
            Chapter {
                title: "One".into(),
                text: "Original text".into(),
            },
            Chapter {
                title: "Two".into(),
                text: "Other text".into(),
            },
        ],
    )
    .expect("local book");
    (dir, db, book.id)
}

fn snapshot(db: &str, id: u32) -> ReaderPosition {
    api::reader_position(db.into(), id).expect("position")
}

#[test]
fn one_reader_can_chain_short_writes_without_stealing_another_clients_progress() {
    let (_dir, db, id) = library();
    let first = api::read_prepared_chapter(db.clone(), id, 1)
        .expect("prepared read")
        .position
        .expect("checkpoint");
    assert_eq!(first, snapshot(&db, id));
    assert_eq!(first.chapter, 0);
    assert_eq!(first.last_read, 0.0);
    let save = |before: &ReaderPosition, chapter, progress| {
        api::set_position_checked(db.clone(), id, chapter, progress, before.revision.clone())
            .expect("request")
    };
    api::bookmark(db.clone(), id, 1, true).expect("independent action");
    let opened = save(&first, 1, 0.0);
    assert!(opened.saved && opened.current.last_read > 0.0);
    let moved = save(&opened.current, 1, 0.5625);
    assert!(moved.saved);
    assert_eq!(moved.current.progress, 0.5625);
    let queued = api::cloud_load(db.clone(), "test".into()).expect("device");
    let queued = api::cloud_enqueue_snapshot(db.clone(), queued.revision).expect("queue");
    let stale = save(&first, 0, 1.0);
    assert!(!stale.saved);
    assert_eq!(stale.current, moved.current);
    assert_eq!(
        api::cloud_revision(db.clone()).expect("queue untouched"),
        queued.revision
    );
    let chapters = api::contents(db.clone(), id).expect("chapters");
    assert!(!chapters[0].was_read);
    assert!(chapters[1].bookmarked);
    assert_eq!(
        api::library_activity(db.clone(), true, 0, 20)
            .expect("visits")
            .len(),
        1
    );
    api::release_idle_library(db.clone());
    assert_eq!(snapshot(&db, id), moved.current);
    api::set_position(db.clone(), id, 0, 0.125).expect("legacy reader");
    let superseded = save(&stale.current, 1, 1.0);
    assert!(!superseded.saved);
    assert_eq!(superseded.current.progress, 0.125);
    let approved = save(&superseded.current, 1, 1.0);
    assert!(approved.saved);
    assert!(api::contents(db.clone(), id).expect("flags")[1].was_read);
}

#[test]
fn concurrent_checked_writes_with_one_revision_have_exactly_one_winner() {
    let (_dir, db, id) = library();
    let start = snapshot(&db, id);
    let latch = Barrier::new(2);
    let write = |chapter| {
        latch.wait();
        api::set_position_checked(db.clone(), id, chapter, 0.75, start.revision.clone())
            .expect("position")
    };
    let (a, b) = std::thread::scope(|scope| {
        let first = scope.spawn(|| write(0));
        let other = write(1);
        (first.join().expect("reader"), other)
    });
    assert_ne!(a.saved, b.saved);
    assert_eq!(a.current, b.current);
    assert_eq!(snapshot(&db, id), a.current);
    assert_eq!(
        api::library_activity(db, true, 0, 20)
            .expect("visits")
            .len(),
        1
    );
}

#[test]
fn clearing_history_prevents_an_older_reader_from_recreating_it() {
    let (_dir, db, id) = library();
    api::set_position(db.clone(), id, 0, 0.25).expect("position");
    let opened = snapshot(&db, id);
    api::clear_history(db.clone(), Some(id)).expect("clear");
    let result =
        api::set_position_checked(db.clone(), id, 0, 0.5, opened.revision).expect("review");
    assert!(!result.saved);
    assert_eq!(result.current.progress, 0.25);
    assert!(
        api::library_activity(db, true, 0, 20)
            .expect("history")
            .is_empty()
    );
}

#[test]
fn a_delayed_save_must_not_recreate_a_removed_library() {
    let (dir, db, id) = library();
    let before = snapshot(&db, id);
    api::release_idle_library(db.clone());
    std::fs::rename(&db, dir.path().join("moved.db")).expect("moved fixture");
    let update = api::set_position_checked(db.clone(), id, 1, 0.5, before.revision);
    assert_eq!(update.expect_err("vanished database"), "collection.storage");
    assert!(!std::path::Path::new(&db).exists());
}

#[test]
fn a_late_save_cannot_upgrade_an_unexpected_old_database() {
    let (dir, db, id) = library();
    let before = snapshot(&db, id);
    api::release_idle_library(db.clone());
    std::fs::rename(&db, dir.path().join("moved.db")).expect("moved fixture");
    let other = rusqlite::Connection::open(&db).expect("old replacement");
    other
        .execute_batch(include_str!("../src/data/library.sql"))
        .expect("schema one");
    assert!(api::set_position_checked(db.clone(), id, 1, 0.5, before.revision).is_err());
    let version: u32 = other
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .expect("unchanged");
    assert_eq!(version, 1);
    drop(other);
    assert!(
        api::list_books(db)
            .expect("normal startup upgrades")
            .is_empty()
    );
}

#[test]
fn invalid_inputs_and_interrupted_writes_are_safe_to_retry() {
    let (_dir, db, id) = library();
    let approved = snapshot(&db, id);
    let invalid_target = api::set_position_checked(
        db.clone(),
        id,
        approved.chapter_count,
        0.5,
        approved.revision.clone(),
    );
    assert_eq!(
        invalid_target.expect_err("outside chapter range"),
        "collection.invalid"
    );
    let write =
        |revision: String, value| api::set_position_checked(db.clone(), id, 1, value, revision);
    for invalid in [
        String::new(),
        "0".repeat(65),
        "A".repeat(64),
        "g".repeat(64),
    ] {
        assert_eq!(
            write(invalid, 0.25).expect_err("revision"),
            "collection.invalid"
        );
    }
    for value in [f64::NAN, -0.01, 1.01] {
        assert_eq!(
            write(approved.revision.clone(), value).expect_err("progress"),
            "collection.invalid"
        );
    }
    let connection = rusqlite::Connection::open(&db).expect("synthetic writer");
    connection
        .execute_batch(
            "CREATE TRIGGER stop_save AFTER UPDATE OF progress ON books
       BEGIN SELECT RAISE(FAIL,'private fixture diagnostic'); END;",
        )
        .expect("interrupt");
    assert_eq!(
        write(approved.revision.clone(), 1.0).expect_err("interrupted"),
        "collection.storage"
    );
    assert_eq!(snapshot(&db, id), approved);
    assert!(
        api::library_activity(db.clone(), true, 0, 20)
            .expect("no visit")
            .is_empty()
    );
    connection
        .execute_batch("DROP TRIGGER stop_save")
        .expect("repair");
    drop(connection);
    assert!(write(approved.revision.clone(), 1.0).expect("retry").saved);
    api::remove_book(db.clone(), id).expect("remove");
    assert_eq!(
        write(approved.revision, 0.5).expect_err("deleted"),
        "collection.missing"
    );
}
