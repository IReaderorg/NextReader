use super::*;
use crate::data::{health, sqlite};

const ORIGINAL: &str = "Brief.";
const COMPLETE: &str =
    "A complete replacement with enough readable material to pass the offline chapter check.";

fn connection(lib: &Library) -> Connection {
    let conn = Connection::open(&lib.db).expect("library");
    conn.execute_batch("PRAGMA foreign_keys=ON").expect("keys");
    conn
}

fn flagged(lib: &Library, name: &str) -> u32 {
    let id = lib.enqueue(name, &[0]);
    let db = connection(lib);
    db.execute(
        "UPDATE chapters SET body=?2,available=1,was_read=1,bookmarked=1
         WHERE book_id=?1 AND ordinal=0",
        params![id, ORIGINAL],
    )
    .expect("local text");
    db.execute("UPDATE books SET progress=0.75 WHERE id=?1", [id])
        .expect("progress");
    id
}

fn token(lib: &Library, id: u32) -> String {
    let report = health::scan(&lib.db, id, 0).expect("inspect");
    assert_eq!(report.issues.len(), 1);
    let issue = &report.issues[0];
    assert!(issue.can_repair);
    assert_eq!(issue.index, 0);
    let token = issue.repair_token.clone().expect("exact text identity");
    assert_eq!(token.len(), 64);
    assert!(
        !serde_json::to_string(&report)
            .expect("reply")
            .contains(ORIGINAL)
    );
    token
}

fn queue(lib: &Library, id: u32) {
    downloads::repair(&lib.db, id, vec![0], vec![token(lib, id)]).expect("repair");
}

fn check_copy(lib: &Library, id: u32, text: &str) {
    assert_eq!(lib.body(id, 0), text);
    let flags: (bool, bool, bool, f64) = connection(lib)
        .query_row(
            "SELECT available,was_read,bookmarked,progress
             FROM chapters c JOIN books b ON c.book_id=b.id WHERE b.id=?1 AND ordinal=0",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .expect("flags");
    assert_eq!(flags, (true, true, true, 0.75));
}

#[test]
fn reviewed_updates_cannot_enqueue_a_replacement_edition_or_a_partial_selection() {
    let lib = Library::new();
    let id = lib.enqueue("updates", &[2]);
    downloads::control(&lib.db, Action::Cancel, Some(id)).expect("empty queue");
    let conn = connection(&lib);
    conn.execute("UPDATE chapters SET added_at=1234 WHERE book_id=?", [id])
        .expect("visible updates");
    let displayed =
        || crate::data::activity::reviewed_updates(&conn, &[(id, 0), (id, 1)]).expect("updates");
    let old = displayed();
    conn.execute(
        "UPDATE books SET link_revision=link_revision+1 WHERE id=?",
        [id],
    )
    .expect("change edition without renumbering");
    assert_eq!(
        downloads::add_reviewed_updates(&lib.db, old).expect_err("wrong edition"),
        "downloads.stale"
    );
    let stale = displayed();
    conn.execute(
        "UPDATE chapters SET bookmarked=1 WHERE book_id=? AND ordinal=1",
        [id],
    )
    .expect("change one reviewed row");
    assert_eq!(
        downloads::add_reviewed_updates(&lib.db, stale).expect_err("one changed row"),
        "downloads.stale"
    );
    assert!(downloads::load(&lib.db).expect("unchanged").jobs.is_empty());
    downloads::add_reviewed_updates(&lib.db, displayed()).expect("reviewed chapters");
    assert_eq!(
        downloads::pending_chapters(&lib.db, id).expect("pending"),
        [0, 1]
    );
}

#[test]
fn eviction_binds_the_copies_and_repairs_and_rolls_back_the_whole_selection() {
    let lib = Library::new();
    let id = flagged(&lib, "eviction");
    let conn = connection(&lib);
    conn.execute(
        "UPDATE chapters SET body=?2,available=1 WHERE book_id=?1 AND ordinal=1",
        params![id, COMPLETE],
    )
    .expect("second copy");
    let catalog = crate::data::annotations::chapter_catalog(&lib.db, id).expect("display");
    let review = || {
        downloads::review_eviction(&lib.db, id, vec![0, 1], &catalog.read_revision)
            .expect("review both")
    };
    let apply = |token: &str| downloads::evict_reviewed(&lib.db, id, vec![0, 1], token);
    let before_repair = review();
    queue(&lib, id);
    assert_eq!(
        apply(&before_repair).expect_err("new repair"),
        "downloads.stale"
    );
    downloads::add(&lib.db, id, vec![2]).expect("unrelated pending chapter");
    let before_edit = review();
    let edited = COMPLETE.to_ascii_uppercase();
    conn.execute(
        "UPDATE chapters SET body=?2 WHERE book_id=?1 AND ordinal=1",
        params![id, edited],
    )
    .expect("same-length change");
    assert_eq!(
        apply(&before_edit).expect_err("new copy"),
        "downloads.stale"
    );
    let approved = review();
    assert_eq!(
        downloads::evict_reviewed(&lib.db, id, vec![0], &approved).expect_err("changed selection"),
        "downloads.stale"
    );
    let before = downloads::load(&lib.db).expect("before");
    conn.execute_batch(
        "CREATE TRIGGER reject_eviction BEFORE UPDATE OF available ON chapters
         WHEN OLD.ordinal=1 BEGIN SELECT RAISE(ABORT,'test'); END;",
    )
    .expect("interrupt eviction");
    assert!(apply(&approved).is_err());
    assert_eq!(downloads::load(&lib.db).expect("unchanged"), before);
    assert_eq!(
        downloads::pending_chapters(&lib.db, id).expect("pending"),
        [0, 2]
    );
    check_copy(&lib, id, ORIGINAL);
    assert_eq!(lib.body(id, 1), edited);
    conn.execute_batch("DROP TRIGGER reject_eviction")
        .expect("allow");
    apply(&approved).expect("remove the two copies");
    assert_eq!(
        downloads::pending_chapters(&lib.db, id).expect("pending"),
        [2]
    );
    assert!(lib.body(id, 0).is_empty());
    assert!(lib.body(id, 1).is_empty());
    assert_eq!(
        apply(&approved).expect_err("already removed"),
        "downloads.stale"
    );
}

#[test]
fn stale_or_partial_reports_never_clear_text_or_displace_an_active_job() {
    let lib = Library::new();
    let id = flagged(&lib, "original");
    let key = token(&lib, id);
    for keys in [vec![], vec![String::new()], vec!["x".repeat(64)]] {
        assert!(downloads::repair(&lib.db, id, vec![0], keys).is_err());
    }
    assert!(downloads::repair(&lib.db, id, vec![0, 0], vec![key.clone(); 2]).is_err());
    assert!(downloads::repair(&lib.db, id, vec![0, 1], vec![key.clone(); 2]).is_err());
    assert!(downloads::load(&lib.db).expect("unchanged").jobs.is_empty());
    check_copy(&lib, id, ORIGINAL);
    connection(&lib)
        .execute(
            "UPDATE chapters SET body='Edited' WHERE book_id=?1 AND ordinal=0",
            [id],
        )
        .expect("same size edit");
    assert_eq!(
        downloads::repair(&lib.db, id, vec![0], vec![key]).expect_err("old report"),
        "downloads.stale"
    );
    let key = token(&lib, id);
    downloads::add(&lib.db, id, vec![1]).expect("ordinary pending chapter");
    lib.run(&|_, active| {
        let before = downloads::load(&lib.db).expect("before");
        assert_eq!(
            downloads::repair(&lib.db, id, vec![0], vec![key.clone()]).expect_err("busy"),
            "downloads.paused"
        );
        assert_eq!(downloads::load(&lib.db).expect("untouched"), before);
        assert!(active());
        Ok("Normal chapter".into())
    });
    check_copy(&lib, id, "Edited");
    assert_eq!(lib.body(id, 1), "Normal chapter");
}

#[test]
fn failed_inserts_and_interrupted_checkpoints_roll_back_and_only_valid_text_commits() {
    let lib = Library::new();
    let id = flagged(&lib, "retry");
    let conn = connection(&lib);
    conn.execute_batch(
        "CREATE TRIGGER reject_insert AFTER INSERT ON download_pending
         BEGIN SELECT RAISE(ABORT,'test'); END;",
    )
    .expect("inject");
    assert!(downloads::repair(&lib.db, id, vec![0], vec![token(&lib, id)]).is_err());
    check_copy(&lib, id, ORIGINAL);
    assert!(
        downloads::load(&lib.db)
            .expect("rolled back")
            .jobs
            .is_empty()
    );
    conn.execute_batch("DROP TRIGGER reject_insert")
        .expect("remove");
    queue(&lib, id);
    check_copy(&lib, id, ORIGINAL);
    for issue in [Failure::Unavailable, Failure::Content, Failure::Storage] {
        lib.run(&|_, _| match issue {
            Failure::Unavailable => Err(issue.into()),
            Failure::Content => Ok("Still short".into()),
            _ => {
                conn.execute_batch(
                    "CREATE TRIGGER reject_text AFTER UPDATE OF body ON chapters
                     BEGIN SELECT RAISE(ABORT,'test'); END;",
                )
                .expect("inject checkpoint failure");
                Ok(COMPLETE.into())
            }
        });
        let result = downloads::load(&lib.db).expect("retryable");
        assert_eq!(result.jobs[0].failure, Some(issue));
        assert_eq!(result.jobs[0].completed, 0);
        check_copy(&lib, id, ORIGINAL);
        conn.execute_batch("DROP TRIGGER IF EXISTS reject_text")
            .expect("remove");
        downloads::control(&lib.db, Action::Resume, Some(id)).expect("retry");
    }
    lib.run(&|_, _| Ok(COMPLETE.into()));
    check_copy(&lib, id, COMPLETE);
    assert!(downloads::load(&lib.db).expect("complete").jobs.is_empty());
    assert!(
        health::scan(&lib.db, id, 0)
            .expect("fresh")
            .issues
            .is_empty()
    );
}

#[test]
fn identical_legacy_delivery_does_not_complete_the_reviewed_repair() {
    let lib = Library::new();
    let id = flagged(&lib, "duplicate");
    queue(&lib, id);
    lib.run(&|task, active| {
        assert_eq!((task.book_id, task.ordinal), (id, 0));
        let pending = downloads::load(&lib.db).expect("repair in flight");
        crate::api::store_download(lib.db.clone(), id, task.url.clone(), ORIGINAL.into())
            .expect("same delivery retried");
        assert_eq!(downloads::load(&lib.db).expect("still queued"), pending);
        assert!(active());
        check_copy(&lib, id, ORIGINAL);
        Ok(COMPLETE.into())
    });
    crate::api::release_idle_library(lib.db.clone());
    assert!(downloads::load(&lib.db).expect("reopen").jobs.is_empty());
    check_copy(&lib, id, COMPLETE);
}


#[test]
fn cancellation_changed_link_and_body_only_edit_reject_in_flight_replacements() {
    let lib = Library::new();
    let id = flagged(&lib, "changes");
    queue(&lib, id);
    lib.run(&|_, active| {
        downloads::control(&lib.db, Action::Cancel, Some(id)).expect("cancel");
        assert!(!active());
        Ok(COMPLETE.into())
    });
    check_copy(&lib, id, ORIGINAL);
    let old = token(&lib, id);
    queue(&lib, id);
    lib.run(&|_, active| {
        connection(&lib)
            .execute(
                "UPDATE books SET link_revision=link_revision+1 WHERE id=?1",
                [id],
            )
            .expect("changed identity");
        assert!(!active());
        Ok(COMPLETE.into())
    });
    check_copy(&lib, id, ORIGINAL);
    assert_eq!(
        downloads::load(&lib.db).expect("stale").jobs[0].failure,
        Some(Failure::Changed)
    );
    downloads::control(&lib.db, Action::Cancel, Some(id)).expect("clear stale");
    assert_eq!(
        downloads::repair(&lib.db, id, vec![0], vec![old]).expect_err("old revision"),
        "downloads.stale"
    );
    queue(&lib, id);
    downloads::add(&lib.db, id, vec![1]).expect("additional ordinary request");
    let called = Cell::new(0);
    lib.run(&|task, active| {
        called.set(called.get() + 1);
        assert!(active());
        if task.ordinal == 0 {
            // Retain available=1, revision, URL, title and even the byte count.
            connection(&lib)
                .execute(
                    "UPDATE chapters SET body='Edited' WHERE book_id=?1 AND ordinal=0",
                    [id],
                )
                .expect("concurrent edit");
            assert!(!active());
            let left = downloads::load(&lib.db).expect("other request survives");
            assert_eq!((left.jobs[0].completed, left.jobs[0].total), (1, 2));
            Ok(COMPLETE.into())
        } else {
            Ok("ordinary".into())
        }
    });
    assert_eq!(called.get(), 2);
    check_copy(&lib, id, "Edited");
    assert_eq!(lib.body(id, 1), "ordinary");
}

#[test]
fn the_copy_is_guarded_on_commit_and_resume_even_without_the_edit_trigger() {
    let lib = Library::new();
    let id = flagged(&lib, "missing-trigger");
    queue(&lib, id);
    let conn = connection(&lib);
    conn.execute_batch("DROP TRIGGER download_repair_replaced")
        .expect("simulate lost trigger");
    lib.run(&|_, active| {
        conn.execute(
            "UPDATE chapters SET body='Edited' WHERE book_id=?1 AND ordinal=0",
            [id],
        )
        .expect("same size edit");
        assert!(active());
        Ok(COMPLETE.into())
    });
    let failed = || {
        check_copy(&lib, id, "Edited");
        let jobs = downloads::load(&lib.db).expect("retryable").jobs;
        assert_eq!(jobs[0].failure, Some(Failure::Changed));
    };
    failed();
    downloads::control(&lib.db, Action::Resume, Some(id)).expect("retry");
    lib.run(&|_, _| panic!("stale repair must not dispatch"));
    failed();
}

#[test]
fn a_resumed_repair_never_retries_a_changed_copy_without_the_edit_trigger() {
    let lib = Library::new();
    let id = flagged(&lib, "interrupted-repair");
    queue(&lib, id);
    connection(&lib)
        .execute("UPDATE download_jobs SET owner='previous-session'", [])
        .expect("simulate restart");
    sqlite::evict_path(&lib.db);
    lib.run(&|_, _| panic!("the previous session cannot dispatch"));
    downloads::control(&lib.db, Action::Resume, Some(id)).expect("resume");
    let conn = connection(&lib);
    conn.execute_batch("DROP TRIGGER download_repair_replaced")
        .expect("simulate lost trigger");
    let requests = Cell::new(0);
    lib.run(&|_, active| {
        requests.set(requests.get() + 1);
        conn.execute(
            "UPDATE chapters SET body='Edited' WHERE book_id=?1 AND ordinal=0",
            [id],
        )
        .expect("same size edit");
        assert!(active());
        Err(Failure::Network.into())
    });
    assert_eq!(requests.get(), 1);
    check_copy(&lib, id, "Edited");
    let jobs = downloads::load(&lib.db).expect("stale repair").jobs;
    assert_eq!(jobs[0].failure, Some(Failure::Changed));
}

#[test]
fn old_owner_waits_for_explicit_resume_and_backups_preserve_text_and_normal_choices() {
    let lib = Library::new();
    let id = flagged(&lib, "mixed");
    let second = flagged(&lib, "repair-only");
    queue(&lib, id);
    downloads::add(&lib.db, id, vec![1]).expect("ordinary");
    queue(&lib, second);
    let path = archive(&lib, "mixed.nrb");
    let restored = lib._tmp.path().join("restored.db").display().to_string();
    crate::api::restore_backup(restored.clone(), path, true).expect("restore");
    let status = downloads::load(&restored).expect("restored");
    assert_eq!(status.jobs.len(), 1);
    let job = &status.jobs[0];
    assert_eq!((job.state, job.total, job.completed), (State::Paused, 1, 0));
    let copies: u32 = Connection::open(&restored)
        .expect("new profile")
        .query_row(
            "SELECT count(*) FROM chapters WHERE body=?1 AND available=1",
            [ORIGINAL],
            |row| row.get(0),
        )
        .expect("copies");
    assert_eq!(copies, 2);
    connection(&lib)
        .execute("UPDATE download_jobs SET owner='previous-session'", [])
        .expect("simulate restart");
    sqlite::evict_path(&lib.db);
    lib.run(&|_, _| panic!("unapproved restart"));
    check_copy(&lib, id, ORIGINAL);
    assert_eq!(
        downloads::load(&lib.db).expect("interrupted").jobs[0].state,
        State::Paused
    );
    downloads::control(&lib.db, Action::Resume, Some(id)).expect("approved");
    lib.run(&|_, _| Ok(COMPLETE.into()));
    check_copy(&lib, id, COMPLETE);
    check_copy(&lib, second, ORIGINAL);
    assert_eq!(lib.body(id, 1), COMPLETE);
}

#[test]
fn revoked_approval_between_fetch_and_checkpoint_never_replaces_offline_text() {
    let lib = Library::new();
    let module = std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    ))
    .expect("compiled fixture");
    let source = wasm_sources::install_from_bytes(
        &lib.dir,
        &module,
        vec!["https://books.example".into()],
        vec![],
    )
    .expect("fixture");
    let id = flagged(&lib, "revoked");
    connection(&lib)
        .execute(
            "UPDATE linked_books SET source_id=?2 WHERE book_id=?1",
            params![id, source.id],
        )
        .expect("fixture identity");
    queue(&lib, id);
    lib.run(&|task, active| {
        assert!(active());
        assert_eq!(task.source_id, source.id);
        wasm_sources::set_source_enabled(&lib.dir, &source.id, false).expect("disable");
        assert!(!active());
        Ok(COMPLETE.into())
    });
    check_copy(&lib, id, ORIGINAL);
    assert_eq!(
        downloads::load(&lib.db).expect("disabled").jobs[0].failure,
        Some(Failure::Changed)
    );
}

#[test]
fn v23_upgrade_preserves_prior_choices_across_rollback_restart_and_repeated_open() {
    for pending in [false, true] {
        let lib = Library::new();
        let id = flagged(&lib, "upgrade");
        if pending {
            downloads::add(&lib.db, id, vec![1]).expect("old choice");
            downloads::control(&lib.db, Action::Pause, Some(id)).expect("pause");
        }
        let before = downloads::load(&lib.db).expect("old state");
        sqlite::evict_path(&lib.db);
        let conn = connection(&lib);
        conn.execute_batch(
            "DROP TRIGGER download_repair_replaced;
             ALTER TABLE download_pending DROP COLUMN repair_token;
             PRAGMA user_version=23;
             ALTER TABLE chapters RENAME TO chapters_held;",
        )
        .expect("historical database");
        // Creating the checkpoint trigger must fail after adding the column.
        assert!(SqliteLibrary::open(&lib.db).is_err());
        let state: (u32, u32) = conn
            .query_row(
                "SELECT (SELECT user_version FROM pragma_user_version),count(*)
                 FROM pragma_table_info('download_pending') WHERE name='repair_token'",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .expect("rollback");
        assert_eq!(state, (23, 0));
        conn.execute_batch("ALTER TABLE chapters_held RENAME TO chapters")
            .expect("restore table");
        for _ in 0..2 {
            sqlite::evict_path(&lib.db);
            assert_eq!(downloads::load(&lib.db).expect("reopen"), before);
            let version: u32 = conn
                .query_row("PRAGMA user_version", [], |row| row.get(0))
                .expect("version");
            assert_eq!(version, sqlite::SCHEMA_VERSION);
            let protected: u32 = conn
                .query_row(
                    "SELECT count(repair_token) FROM download_pending",
                    [],
                    |row| row.get(0),
                )
                .expect("original rows");
            assert_eq!(protected, 0);
            check_copy(&lib, id, ORIGINAL);
        }
        if pending {
            downloads::control(&lib.db, Action::Resume, Some(id)).expect("resume");
            lib.run(&|_, _| Ok(COMPLETE.into()));
            assert_eq!(lib.body(id, 1), COMPLETE);
        }
        queue(&lib, id);
        lib.run(&|_, _| Ok(COMPLETE.into()));
        check_copy(&lib, id, COMPLETE);
    }
}

#[test]
fn restoration_during_dispatch_blocks_both_commit_and_stale_admission() {
    let lib = Library::new();
    let id = flagged(&lib, "legacy");
    let old = token(&lib, id);
    queue(&lib, id);
    lib.run(&|_, _| {
        let db = connection(&lib);
        db.execute_batch(crate::data::restore::LEGACY_SCHEMA)
            .expect("restore tables");
        db.execute(
            "INSERT INTO legacy_books(source_id,book_key,book_id,title,author,
                                      description,cover_url,category_names)
             VALUES(7,'legacy',?1,'','','','','')",
            [id],
        )
        .expect("historical book");
        db.execute(
            "INSERT INTO legacy_chapters VALUES(?1,0,'first',0,NULL,0,0,0)",
            [id],
        )
        .expect("historical copy");
        Ok(COMPLETE.into())
    });
    check_copy(&lib, id, ORIGINAL);
    downloads::control(&lib.db, Action::Cancel, Some(id)).expect("clear stale repair");
    assert_eq!(
        downloads::repair(&lib.db, id, vec![0], vec![old]).expect_err("protected copy"),
        "downloads.stale"
    );
    check_copy(&lib, id, ORIGINAL);
}

#[test]
fn conflicting_checkpoint_trigger_rolls_back_the_upgrade_and_preserves_the_queue() {
    let lib = Library::new();
    let id = flagged(&lib, "trigger-collision");
    downloads::add(&lib.db, id, vec![1]).expect("ordinary request");
    let before = downloads::load(&lib.db).expect("old queue");
    sqlite::evict_path(&lib.db);
    let conn = connection(&lib);
    conn.execute_batch(
        "DROP TRIGGER download_repair_replaced;
         ALTER TABLE download_pending DROP COLUMN repair_token;
         CREATE TRIGGER download_repair_replaced AFTER UPDATE OF body ON chapters
         BEGIN SELECT 1; END;
         PRAGMA user_version=23;",
    )
    .expect("conflicting trigger");
    assert!(SqliteLibrary::open(&lib.db).is_err());
    let state: (u32, u32) = conn
        .query_row(
            "SELECT (SELECT user_version FROM pragma_user_version),count(*)
             FROM pragma_table_info('download_pending') WHERE name='repair_token'",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .expect("upgrade rolled back");
    assert_eq!(state, (23, 0));
    check_copy(&lib, id, ORIGINAL);
    conn.execute_batch("DROP TRIGGER download_repair_replaced")
        .expect("remove fixture collision");
    assert_eq!(downloads::load(&lib.db).expect("retry upgrade"), before);
}

#[test]
fn a_conflicting_v23_column_cannot_convert_ordinary_downloads_to_repair_intents() {
    let lib = Library::new();
    let id = flagged(&lib, "collision");
    downloads::add(&lib.db, id, vec![1]).expect("ordinary pending request");
    sqlite::evict_path(&lib.db);
    let conn = connection(&lib);
    conn.execute_batch(
        "DROP TRIGGER download_repair_replaced;
         ALTER TABLE download_pending DROP COLUMN repair_token;
         ALTER TABLE download_pending ADD COLUMN repair_token TEXT DEFAULT 'stale';
         PRAGMA user_version=23;",
    )
    .expect("unrelated field");
    assert!(SqliteLibrary::open(&lib.db).is_err());
    let current: (u32, u32) = conn
        .query_row(
            "SELECT (SELECT user_version FROM pragma_user_version),count(*) FROM download_pending",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .expect("original choices");
    assert_eq!(current, (23, 1));
    check_copy(&lib, id, ORIGINAL);
}
