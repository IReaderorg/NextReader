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
        genres: None,
        publication_status: None,
        source_id: "sample.external".into(),
        book_url: format!("https://books.example/{name}"),
        title: name.into(),
        author: "Test".into(),
        synopsis: String::new(),
        chapters: chapters
            .iter()
            .map(|i| LinkedChapter {
                uploaded_at_ms: None,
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
fn shelf_download_rolls_back_earlier_merges_on_storage_error() {
    let (_dir, db) = library();
    let first = book(&db, "First");
    let second = book(&db, "Second");
    queue::add(&db, first, vec![2]).expect("prior selection");
    let before = queue::control(&db, Action::Pause, Some(first)).expect("pause");
    let conn = Connection::open(&db).expect("fixture");
    conn.execute_batch(&format!(
        "CREATE TRIGGER stop_batch BEFORE INSERT ON download_pending
         WHEN new.book_id={second} AND new.ordinal=1
         BEGIN SELECT RAISE(ABORT,'interrupted'); END;"
    ))
    .expect("interrupt the second book");

    let outcome = queue::add_books(&db, vec![first, second], false);
    assert_eq!(outcome.expect_err("rollback"), "downloads.storage");
    assert_eq!(queue::load(&db).expect("reopen"), before);
    assert_eq!(pending(&db, first), [2]);
    assert!(pending(&db, second).is_empty());

    conn.execute_batch("DROP TRIGGER stop_batch")
        .expect("repair");
    let retried = queue::add_books(&db, vec![first, second], false).expect("retry");
    assert_eq!((retried.selected, retried.failed), (6, 0));
    assert_eq!(pending(&db, first), [2, 0, 1]);
    assert_eq!(pending(&db, second), [0, 1, 2]);
    assert_eq!(queue::load(&db).expect("persisted"), retried.queue);
}

#[test]
fn shelf_download_respects_order_read_flags_and_sparse_links() {
    let (_dir, db) = library();
    let a = book(&db, "Alpha");
    let b = book(&db, "Beta");
    let local = book(&db, "Local");
    let gone = book(&db, "Gone");
    save_download(
        &mut linked::open(&db).expect("library"),
        a,
        "https://books.example/Alpha/3",
        "Offline",
    )
    .expect("save one offline chapter");
    let conn = Connection::open(&db).expect("fixture");
    conn.execute_batch("PRAGMA foreign_keys=ON;").expect("keys");
    conn.execute("DELETE FROM books WHERE id=?1", [gone])
        .expect("disappeared");
    conn.execute("DELETE FROM linked_books WHERE book_id=?1", [local])
        .expect("local");
    conn.execute(
        "DELETE FROM linked_chapters WHERE book_id=?1 AND ordinal=1",
        [b],
    )
    .expect("unmapped");
    conn.execute(
        "UPDATE chapters SET was_read=1 WHERE book_id=?1 AND ordinal=0",
        [a],
    )
    .expect("read");

    let unread = queue::add_books(&db, vec![b, local, gone, a], true).expect("unread");
    assert_eq!((unread.selected, unread.failed), (3, 0));
    assert_eq!(
        unread
            .queue
            .jobs
            .iter()
            .map(|j| j.book_id)
            .collect::<Vec<_>>(),
        [b, a]
    );
    assert_eq!(pending(&db, b), [0, 2]);
    assert_eq!(pending(&db, a), [1]);
    assert_eq!(unread.queue, queue::load(&db).expect("persisted"));

    queue::control(&db, Action::Pause, None).expect("pause");
    let all = queue::add_books(&db, vec![a, b], false).expect("all missing");
    assert_eq!((all.selected, all.failed), (4, 0));
    assert_eq!(pending(&db, a), [1, 0]);
    assert_eq!(pending(&db, b), [0, 2]);
    assert_eq!(all.queue.jobs[0].book_id, b);
    assert!(all.queue.jobs.iter().all(|job| job.state == State::Queued));
    assert_eq!(
        queue::add_books(&db, vec![b, a], false).expect("repeat"),
        all
    );
    assert!(
        queue::poll(&db, all.queue.revision)
            .expect("current")
            .is_none()
    );
}

#[test]
fn shelf_download_resumes_only_eligible_interrupted_work_without_losing_progress() {
    let (_dir, db) = library();
    let id = book(&db, "Paused");
    queue::add(&db, id, vec![0, 1]).expect("initial");
    save_download(
        &mut linked::open(&db).expect("library"),
        id,
        "https://books.example/Paused/1",
        "Checkpoint",
    )
    .expect("checkpoint");
    let conn = Connection::open(&db).expect("fixture");
    conn.execute_batch(
        "UPDATE chapters SET was_read=1;
         UPDATE download_jobs SET owner='previous-process';",
    )
    .expect("simulate restart");
    let paused = queue::load(&db).expect("paused");
    assert_eq!(paused.jobs[0].state, State::Paused);
    let no_op = queue::add_books(&db, vec![id], true).expect("no eligible rows");
    assert_eq!((no_op.selected, no_op.failed), (0, 0));
    assert_eq!(no_op.queue, paused);

    conn.execute("UPDATE chapters SET was_read=0 WHERE ordinal=1", [])
        .expect("unread");
    let resumed = queue::add_books(&db, vec![id], true).expect("resume pending");
    let job = &resumed.queue.jobs[0];
    assert_eq!((resumed.selected, resumed.failed), (1, 0));
    assert_eq!((job.state, job.completed, job.total), (State::Queued, 1, 2));
    assert_eq!(pending(&db, id), [1]);

    conn.execute_batch("UPDATE download_jobs SET owner=NULL,state='failed',failure='network';")
        .expect("interrupted");
    let retried = queue::add_books(&db, vec![id], false).expect("retry with new work");
    let job = &retried.queue.jobs[0];
    assert_eq!((retried.selected, retried.failed), (2, 0));
    assert_eq!(
        (job.state, job.failure, job.completed),
        (State::Queued, None, 0)
    );
    assert_eq!(pending(&db, id), [1, 2]);
}

#[test]
fn shelf_unread_cannot_resume_paused_chapters_outside_the_selection() {
    let (_dir, db) = library();
    let mixed = book(&db, "Mixed");
    let read = book(&db, "Read");
    let active = book(&db, "Active");
    queue::add(&db, mixed, vec![0, 1, 2]).expect("mixed selection");
    queue::add(&db, read, vec![0]).expect("read only");
    queue::control(&db, Action::Pause, None).expect("pause");
    queue::add(&db, active, vec![0]).expect("active selection");
    let conn = Connection::open(&db).expect("fixture");
    conn.execute("UPDATE chapters SET was_read=1 WHERE ordinal=0", [])
        .expect("read");
    conn.execute(
        "UPDATE download_jobs SET state='queued', owner='prior-process' WHERE book_id=?1",
        [mixed],
    )
    .expect("old session");
    let subset = queue::add_books(&db, vec![mixed, read, active], true).expect("select unread");
    assert_eq!((subset.selected, subset.failed), (2, 2));
    assert_eq!(subset.queue.jobs[0].state, State::Paused);
    assert_eq!(subset.queue.jobs[1].state, State::Paused);
    assert_eq!(subset.queue.jobs[2].state, State::Queued);
    assert_eq!(pending(&db, mixed), [0, 1, 2]);
    assert_eq!(pending(&db, read), [0]);
    assert_eq!(pending(&db, active), [0, 1, 2]);
    assert_eq!(
        queue::add(&db, mixed, vec![1, 2]).expect_err("explicit subset"),
        "downloads.paused"
    );
    assert_eq!(
        queue::add(&db, read, vec![1]).expect_err("new chapter"),
        "downloads.paused"
    );
    assert_eq!(queue::load(&db).expect("unchanged"), subset.queue);
    queue::add(&db, mixed, vec![2, 0, 1]).expect("explicitly select all");
    let all = queue::add_books(&db, vec![read], false).expect("all missing");
    assert_eq!((all.selected, all.failed), (3, 0));
    assert!(all.queue.jobs.iter().all(|job| job.state == State::Queued));
}

#[test]
fn shelf_download_rejects_malformed_pages_and_skips_stale_jobs() {
    let (_dir, db) = library();
    let stale = book(&db, "Old-edition");
    let broken = book(&db, "Broken");
    let good = book(&db, "Good");
    queue::add(&db, stale, vec![2]).expect("prior selection");
    let before = queue::control(&db, Action::Pause, None).expect("pause");
    for ids in [vec![], vec![good, 0], vec![good, good], (1..=129).collect()] {
        assert_eq!(
            queue::add_books(&db, ids, false).expect_err("invalid"),
            "downloads.invalid"
        );
    }
    assert_eq!(queue::load(&db).expect("unchanged"), before);
    let conn = Connection::open(&db).expect("fixture");
    conn.execute(
        "UPDATE books SET link_revision=link_revision+1 WHERE id=?1",
        [stale],
    )
    .expect("stale");
    conn.execute("UPDATE books SET chapter_count=1 WHERE id=?1", [broken])
        .expect("invalid ordinals");

    let result = queue::add_books(&db, vec![broken, stale, good], false).expect("remaining books");
    assert_eq!((result.selected, result.failed), (3, 2));
    assert_eq!(result.queue.jobs[0], before.jobs[0]);
    assert_eq!(pending(&db, stale), [2]);
    assert!(pending(&db, broken).is_empty());
    assert_eq!(pending(&db, good), [0, 1, 2]);
}

fn synthetic_shelf(db: &str, books: u32, chapters: u32) -> Connection {
    queue::load(db).expect("schema");
    let conn = Connection::open(db).expect("fixture");
    conn.execute_batch(&format!(
        "PRAGMA foreign_keys=ON;
         BEGIN;
         WITH RECURSIVE ids(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM ids WHERE i<{books})
         INSERT INTO books(id,digest,title,author,chapter_count)
         SELECT i,randomblob(32),printf('Volume %04d',i),'Test',{chapters} FROM ids;
         INSERT INTO linked_books(book_id,source_id,book_url,synopsis)
         SELECT id,'sample.external',printf('https://books.example/%d',id),'' FROM books;
         WITH RECURSIVE pages(n) AS (VALUES(0) UNION ALL SELECT n+1 FROM pages WHERE n+1<{chapters})
         INSERT INTO chapters(book_id,ordinal,title,body,available,added_at)
         SELECT id,n,'Chapter','',0,1 FROM books CROSS JOIN pages;
         INSERT INTO linked_chapters(book_id,ordinal,chapter_url)
         SELECT book_id,ordinal,printf('https://books.example/%d/%d',book_id,ordinal) FROM chapters;
         COMMIT;"
    ))
    .expect("synthetic links");
    conn
}

#[test]
fn shelf_download_full_job_list_still_accepts_an_existing_book() {
    use nextreader_engine::domain::downloads::MAX_JOBS;
    let (_dir, db) = library();
    let extra = MAX_JOBS as u32 + 1;
    let conn = synthetic_shelf(&db, extra, 2);
    conn.execute_batch(&format!(
        "INSERT INTO download_jobs(book_id,link_revision,state)
         SELECT id,link_revision,'paused' FROM books WHERE id<{extra} ORDER BY id;
         INSERT INTO download_pending(book_id,ordinal) SELECT book_id,1 FROM download_jobs;"
    ))
    .expect("fill jobs");
    let report = queue::add_books(&db, vec![extra, 1], false).expect("existing book");
    assert_eq!((report.selected, report.failed), (2, 1));
    assert_eq!(report.queue.jobs.len(), MAX_JOBS);
    assert_eq!(report.queue.jobs[0].state, State::Queued);
    assert!(pending(&db, extra).is_empty());
    assert_eq!(pending(&db, 1), [1, 0]);
}

#[test]
fn shelf_download_five_hundred_books_keep_last_slot_for_a_smaller_selection() {
    use nextreader_engine::domain::{downloads::MAX_PENDING, shelf_query::MAX_PAGE};
    let (_dir, db) = library();
    let conn = synthetic_shelf(&db, 500, 200);
    conn.execute(
        "UPDATE chapters SET available=1,body='Offline' WHERE book_id=500 AND ordinal>=198",
        [],
    )
    .expect("two offline chapters");
    let ids = (1..=500).collect::<Vec<_>>();
    let started = std::time::Instant::now();
    let mut total = 0;
    let mut bytes = 0;
    for batch in ids.chunks(MAX_PAGE) {
        let report = queue::add_books(&db, batch.to_vec(), false).expect("shelf page");
        total += report.selected as usize;
        assert_eq!(report.failed, 0);
        assert_eq!(
            report.queue.jobs.len(),
            *batch.last().expect("nonempty") as usize
        );
        bytes += serde_json::to_vec(&report).expect("wire response").len();
    }
    eprintln!(
        "500 books × 200 chapters, {} calls, {total} selected, {bytes} JSON bytes in {:?}",
        ids.chunks(MAX_PAGE).len(),
        started.elapsed()
    );
    assert_eq!(total, MAX_PENDING - 2);

    let large = book(&db, "Large");
    let small = book(&db, "Small");
    queue::add(&db, large, vec![2]).expect("one pending");
    queue::control(&db, Action::Pause, Some(large)).expect("pause");
    conn.execute(
        "UPDATE chapters SET was_read=1 WHERE book_id=?1 AND ordinal>0",
        [small],
    )
    .expect("one unread chapter");
    let report = queue::add_books(&db, vec![large, small], true).expect("one place left");
    assert_eq!((report.selected, report.failed), (1, 1));
    assert_eq!(report.queue.jobs[500].state, State::Paused);
    assert_eq!(pending(&db, large), [2]);
    assert_eq!(pending(&db, small), [0]);
    let again = queue::add_books(&db, vec![small], true).expect("already pending at capacity");
    assert_eq!((again.selected, again.failed), (1, 0));
    assert_eq!(again.queue, report.queue);
}

#[test]
fn shelf_download_rejects_an_unreadable_snapshot_before_commit() {
    let (_dir, db) = library();
    let id = book(&db, "Damaged");
    let before = queue::load(&db).expect("empty");
    let conn = Connection::open(&db).expect("fixture");
    conn.execute_batch(
        "CREATE TRIGGER damage_title AFTER INSERT ON download_jobs
         BEGIN UPDATE books SET title=x'ff' WHERE id=new.book_id; END;",
    )
    .expect("simulate a snapshot read error");
    assert_eq!(
        queue::add_books(&db, vec![id], false).expect_err("snapshot failure"),
        "downloads.storage"
    );
    assert_eq!(queue::load(&db).expect("rolled back"), before);
    assert!(pending(&db, id).is_empty());
    conn.execute_batch("DROP TRIGGER damage_title")
        .expect("repair");
    let retried = queue::add_books(&db, vec![id], false).expect("retry");
    assert_eq!(retried.queue.jobs[0].title, "Damaged");
}

#[test]
fn portable_downloads_are_remapped_by_chapter_key_and_wait_for_explicit_resume() {
    portable_downloads_round_trip(true);
    portable_downloads_round_trip(false);
}

fn portable_downloads_round_trip(legacy: bool) {
    let (storage, db) = library();
    let id = book(&db, "Book");
    if legacy {
        Connection::open(&db)
            .expect("test library")
            .execute("UPDATE books SET last_updated=0", [])
            .expect("simulate a pre-27 source link");
    }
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
    let current = b"NextReader\x1a\x0f";
    assert!(bytes.starts_with(if legacy {
        b"NextReader\x1a\x0b"
    } else {
        current
    }));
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
    let after_cancel = backup::export(&db).expect("export");
    assert!(after_cancel.starts_with(if legacy {
        b"NextReader\x1a\x02"
    } else {
        current
    }));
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
fn late_legacy_checkpoint_cannot_follow_a_replaced_source() {
    use nextreader_engine::{api, domain::migration::MigrationDraft};

    let (_dir, db) = library();
    let id = book(&db, "Sea");
    save_download(
        &mut linked::open(&db).expect("library"),
        id,
        "https://books.example/Sea/1",
        "Saved",
    )
    .expect("first chapter");
    let old =
        entry(json!([{"id":id,"title":"Sea","state":"queued","chapters":[0,1],"completed":1}]));
    let prior = old.value_json.clone();

    let mut target = details("Reprint", &[3, 1, 2]);
    target.title = "Sea".into();
    target.source_id = "other.external".into();
    let draft = MigrationDraft {
        book_id: id,
        target,
        choices: vec![],
    };
    let plan = api::preview_migration(db.clone(), draft.clone()).expect("preview");
    api::apply_migration(db.clone(), draft, plan.token).expect("replace source");
    kv::import_legacy(&db, LegacySource::Native, vec![old]).expect("late import");

    assert!(queue::load(&db).expect("queue").jobs.is_empty());
    let retained: String = Connection::open(&db)
        .expect("library")
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name=?1",
            [KEY],
            |r| r.get(0),
        )
        .expect("original snapshot");
    assert_eq!(retained, prior);
    queue::add(&db, id, vec![0, 1]).expect("explicit selection");
    assert_eq!(pending(&db, id), [1]);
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
        "DROP TRIGGER download_repair_replaced; DROP TRIGGER download_checkpoint;
       DROP TABLE download_pending; DROP TABLE download_jobs;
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
