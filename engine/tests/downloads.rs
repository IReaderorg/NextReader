use nextreader_engine::{
    data::{
        backup, downloads as queue,
        kv::{self, KvEntry, LegacySource},
        linked,
    },
    domain::{
        downloads::{DownloadAction as Action, DownloadState as State},
        linked::{LinkedChapter, LinkedDetails, link_book, save_download},
    },
};
use rusqlite::Connection;
use serde_json::{Value, json};

const KEY: &str = "downloads.v1";

fn library() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("directory");
    let db = dir.path().join("library.sqlite3").display().to_string();
    (dir, db)
}

fn details(name: &str, chapters: &[u32]) -> LinkedDetails {
    LinkedDetails {
        source_id: "sample.external".into(),
        book_url: format!("https://books.example/{name}"),
        title: name.into(),
        author: "Test".into(),
        synopsis: String::new(),
        chapters: chapters
            .iter()
            .map(|i| LinkedChapter {
                title: format!("Chapter {i}"),
                url: format!("https://books.example/{name}/{i}"),
            })
            .collect(),
    }
}

fn book(db: &str, name: &str) -> u32 {
    link_book(
        &mut linked::open(db).expect("library"),
        details(name, &[1, 2, 3]),
    )
    .expect("book")
    .id
}

fn entry(jobs: Value) -> KvEntry {
    KvEntry {
        key: format!("flutter.{KEY}"),
        value_type: "String".into(),
        value_json: serde_json::to_string(&jobs.to_string()).expect("legacy queue"),
    }
}

#[test]
fn oversized_legacy_snapshot_is_retired_and_retained_without_becoming_work() {
    let (_dir, db) = library();
    let id = book(&db, "Large");
    let old = entry(json!([{
        "id":id,"title":"Large","state":"failed","chapters":[0],"completed":0,
        "failure":"z".repeat(512*1024)
    }]));
    let length = old.value_json.len();
    kv::import_legacy(&db, LegacySource::Native, vec![old]).expect("migrate oversized preference");
    assert!(queue::load(&db).expect("no active job").jobs.is_empty());
    let stored = Connection::open(&db)
        .expect("library")
        .query_row(
            "SELECT length(recovery_json) FROM feature_imports WHERE name=?1",
            [KEY],
            |r| r.get::<_, u32>(0),
        )
        .expect("original retained");
    assert_eq!(stored as usize, length);
}

fn pending(db: &str, id: u32) -> Vec<u32> {
    let conn = Connection::open(db).expect("library");
    conn.prepare("SELECT ordinal FROM download_pending WHERE book_id=?1 ORDER BY position")
        .expect("statement")
        .query_map([id], |r| r.get(0))
        .expect("pending")
        .collect::<Result<_, _>>()
        .expect("ordinals")
}

#[test]
fn portable_downloads_are_remapped_by_chapter_key_and_wait_for_explicit_resume() {
    let (storage, db) = library();
    let id = book(&db, "Book");
    queue::add(&db, id, vec![2, 1, 0]).expect("queue");
    save_download(
        &mut linked::open(&db).expect("library"),
        id,
        "https://books.example/Book/3",
        "Saved",
    )
    .expect("checkpoint");
    let path = storage.path().join("queue.nrb").display().to_string();
    let bytes = backup::export(&db).expect("export");
    assert!(bytes.starts_with(b"NextReader\x1a\x0b"));
    std::fs::write(&path, bytes).expect("save");
    let (_target, dest) = library();
    let preview = backup::restore(&dest, &path, false).expect("preview");
    assert!(!std::path::Path::new(&dest).exists());
    assert_eq!(preview.warnings.last().expect("intent notice").count, 1);
    let other = book(&dest, "Other");
    let to = link_book(
        &mut linked::open(&dest).expect("library"),
        details("Book", &[3, 1, 2]),
    )
    .expect("linked")
    .id;
    assert_ne!(id, to);
    queue::add(&dest, other, vec![2]).expect("queue another");
    queue::add(&dest, to, vec![0]).expect("queue existing");
    let before = queue::load(&dest).expect("live");
    backup::restore(&dest, &path, false).expect("preview existing");
    assert_eq!(queue::load(&dest).expect("unchanged"), before);
    backup::restore(&dest, &path, true).expect("restore");
    let after = queue::load(&dest).expect("restored");
    assert_eq!(after.jobs[0].state, State::Queued);
    assert_eq!(after.jobs[1].state, State::Paused);
    assert_eq!(after.jobs[1].completed, 0);
    assert_eq!(pending(&dest, to), [0, 2, 1]);
    let running = queue::control(&dest, Action::Resume, Some(to)).expect("resume");
    backup::restore(&dest, &path, true).expect("idempotent");
    assert_eq!(queue::load(&dest).expect("unchanged"), running);
    queue::control(&db, Action::Cancel, None).expect("cancel");
    assert!(
        backup::export(&db)
            .expect("export")
            .starts_with(b"NextReader\x1a\x02")
    );
}

#[test]
fn disabled_or_absent_installed_source_does_not_retry_or_report_arbitrary_errors() {
    let (storage, db) = library();
    let id = book(&db, "Absent");
    let queue = queue::add(&db, id, vec![0]).expect("queue");
    assert!(queue::poll(&db, queue.revision).expect("poll").is_none());
    queue::work(&db, storage.path().to_str().expect("dir")).expect("start");
    let limit = std::time::Instant::now() + std::time::Duration::from_secs(5);
    loop {
        if let Some(result) = queue::poll(&db, queue.revision).expect("progress") {
            assert_eq!(result.jobs[0].state, State::Failed);
            assert_eq!(
                result.jobs[0].failure,
                Some(nextreader_engine::domain::downloads::DownloadFailure::Unavailable)
            );
            assert!(result.wake_after_ms.is_none());
            break;
        }
        assert!(std::time::Instant::now() < limit);
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
}

#[test]
fn legacy_queue_is_a_paused_library_checkpoint_not_an_editable_preference() {
    for origin in [LegacySource::Native, LegacySource::Server] {
        let (_dir, db) = library();
        let id = book(&db, "Sea");
        let old = entry(
            json!([{"id":id,"state":"queued","title":"Sea","chapters":[1,2,0],"completed":1}]),
        );
        kv::import_legacy(&db, origin, vec![old]).expect("migrate");
        assert!(kv::get_all(&db).expect("retired").is_empty());
        assert!(kv::set(&db, KEY.into(), "String".into(), "\"[]\"".into()).is_err());
        let conn = Connection::open(&db).expect("library");
        let job: (String, u32) = conn
            .query_row(
                "SELECT state,completed FROM download_jobs WHERE book_id=?1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .expect("checkpoint");
        assert_eq!(job, ("paused".to_owned(), 1));
        let chapters: Vec<u32> = conn
            .prepare("SELECT ordinal FROM download_pending WHERE book_id=?1 ORDER BY position")
            .expect("statement")
            .query_map([id], |r| r.get(0))
            .expect("pending")
            .collect::<Result<_, _>>()
            .expect("ordinals");
        assert_eq!(chapters, [2, 0]);
    }
}

#[test]
fn damaged_legacy_rows_do_not_consume_new_book_ids_or_discard_valid_neighbors() {
    let (_dir, db) = library();
    let ok = book(&db, "Good");
    let reused = book(&db, "Other");
    let invalid = book(&db, "Bounds");
    let raw = entry(json!([
        {"id":reused,"title":"Old","state":"queued","chapters":[1],"completed":0},
        {"id":invalid,"title":"Bounds","state":"queued","chapters":[3,1],"completed":1},
        {"id":ok,"title":"Good","state":"failed","chapters":[2,0],"completed":0,"failure":"private site error"},
        {"id":ok,"title":"Good","state":"paused","chapters":[1],"completed":0},
        {"id":4294967297_u64,"title":"Good","state":"queued","chapters":[0],"completed":0},
        {"id":2,"title":"Other","state":"queued","chapters":[0,0],"completed":0}
    ]));
    let prior = raw.value_json.clone();
    kv::import_legacy(&db, LegacySource::Native, vec![raw]).expect("migration");
    let snapshot = queue::load(&db).expect("load");
    assert_eq!(snapshot.jobs.len(), 1);
    assert_eq!(snapshot.jobs[0].book_id, ok);
    assert_eq!(snapshot.jobs[0].state, State::Failed);
    assert_eq!(pending(&db, ok), [2, 0]);
    assert!(
        !serde_json::to_string(&snapshot)
            .expect("status")
            .contains("private site error")
    );
    let conn = Connection::open(&db).expect("db");
    let recovery: String = conn
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name=?1",
            [KEY],
            |r| r.get(0),
        )
        .expect("recovery");
    assert_eq!(recovery, prior);
    queue::control(&db, Action::Cancel, None).expect("cancel");
    kv::import_legacy(
        &db,
        LegacySource::Server,
        vec![entry(json!([
            {"id":ok,"title":"Good","state":"queued","chapters":[1],"completed":0}
        ]))],
    )
    .expect("late import");
    assert!(queue::load(&db).expect("no revival").jobs.is_empty());
}

#[test]
fn prior_process_work_waits_for_resume_and_deletion_releases_all_rows() {
    let (_dir, db) = library();
    let id = book(&db, "Reopen");
    let initial = queue::add(&db, id, vec![2, 1, 1, 0]).expect("schedule");
    assert_eq!(initial.jobs[0].total, 3);
    assert!(queue::add(&db, id, vec![0, 3]).is_err());
    assert_eq!(queue::load(&db).expect("rollback"), initial);
    let conn = Connection::open(&db).expect("db");
    conn.execute_batch(
        "PRAGMA foreign_keys=ON; UPDATE download_jobs SET owner='previous-process';",
    )
    .expect("simulate restart");
    let paused = queue::load(&db).expect("recover");
    assert_eq!(paused.jobs[0].state, State::Paused);
    assert_eq!(paused.wake_after_ms, None);
    assert_eq!(queue::work(&db, "unused").expect("no worker"), paused);
    assert_eq!(
        queue::control(&db, Action::RetryFailed, None).expect("ignore paused"),
        paused
    );
    let edited = queue::exclude(&db, id, vec![1]).expect("exclude");
    assert_eq!(edited.jobs[0].total, 2);
    assert_eq!(pending(&db, id), [2, 0]);
    let resumed = queue::control(&db, Action::Resume, None).expect("resume");
    assert!(resumed.wake_after_ms.is_some());
    save_download(
        &mut linked::open(&db).expect("library"),
        id,
        "https://books.example/Reopen/1",
        "Saved",
    )
    .expect("reader checkpoint");
    let state = queue::load(&db).expect("progress");
    assert_eq!((state.jobs[0].completed, state.jobs[0].total), (1, 2));
    assert_eq!(pending(&db, id), [2]);
    conn.execute("DELETE FROM books WHERE id=?1", [id])
        .expect("delete");
    assert!(
        queue::poll(&db, state.revision)
            .expect("changed")
            .expect("snapshot")
            .jobs
            .is_empty()
    );
    assert!(pending(&db, id).is_empty());
}

#[test]
fn v17_queue_upgrade_rolls_back_and_can_be_retried() {
    let (_dir, db) = library();
    let id = book(&db, "Upgrade");
    let old =
        entry(json!([{"id":id,"title":"Upgrade","state":"queued","completed":0,"chapters":[1,2]}]));
    let conn = Connection::open(&db).expect("library");
    conn.execute_batch(
        "DROP TRIGGER download_checkpoint; DROP TABLE download_pending; DROP TABLE download_jobs;
       DROP TABLE download_clock; PRAGMA user_version=17;
       CREATE TRIGGER interrupted BEFORE DELETE ON app_kv BEGIN SELECT RAISE(ABORT,'failed'); END;",
    )
    .expect("v17");
    conn.execute(
        "INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,?2,?3)",
        rusqlite::params![old.key, old.value_type, old.value_json],
    )
    .expect("preference");
    assert_eq!(
        queue::load(&db).expect_err("interrupted import"),
        "downloads.storage"
    );
    let count = |sql: &str| {
        conn.query_row(sql, [], |r| r.get::<_, u32>(0))
            .expect("count")
    };
    assert_eq!(count("PRAGMA user_version"), 17);
    assert_eq!(count("SELECT count(*) FROM app_kv"), 1);
    assert_eq!(
        count("SELECT count(*) FROM sqlite_schema WHERE name='download_jobs'"),
        0
    );
    conn.execute_batch("DROP TRIGGER interrupted;")
        .expect("repair");
    let imported = queue::load(&db).expect("retry");
    assert_eq!(imported.jobs[0].state, State::Paused);
    assert_eq!(pending(&db, id), [1, 2]);
    assert_eq!(
        count("PRAGMA user_version"),
        nextreader_engine::data::sqlite::SCHEMA_VERSION
    );
    assert_eq!(count("SELECT count(*) FROM app_kv"), 0);
}
