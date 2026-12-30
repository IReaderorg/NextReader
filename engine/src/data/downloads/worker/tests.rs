mod queue_stress;
mod scheduled_tests;

use super::*;
use crate::data::downloads::{self, registry};
use crate::domain::{
    downloads::{DownloadAction as Action, DownloadState as State},
    linked::{LinkedChapter, LinkedDetails, link_book},
};
use std::cell::{Cell, RefCell};
use std::sync::{Mutex, MutexGuard, mpsc};
use std::thread;

mod images;
mod repair;

impl From<&str> for ChapterParts {
    fn from(value: &str) -> Self {
        Self {
            text: value.to_owned(),
            images: Vec::new(),
        }
    }
}

// These tests deliberately occupy the process-wide worker budget.
pub(super) struct Library {
    _guard: MutexGuard<'static, ()>,
    _tmp: tempfile::TempDir,
    pub(super) db: String,
    pub(super) dir: String,
}

impl Library {
    pub(super) fn new() -> Self {
        static ONLY: Mutex<()> = Mutex::new(());
        let guard = ONLY.lock().unwrap_or_else(|e| e.into_inner());
        let root = tempfile::tempdir().expect("temporary library");
        let db = root.path().join("library.sqlite3").display().to_string();
        let dir = root.path().display().to_string();
        Self {
            _guard: guard,
            _tmp: root,
            db,
            dir,
        }
    }
    fn enqueue(&self, name: &str, chapters: &[u32]) -> u32 {
        let id = link_book(
            &mut linked::open(&self.db).expect("library"),
            LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: "sample.example".into(),
                book_url: format!("https://books.example/{name}"),
                title: name.into(),
                author: String::new(),
                synopsis: String::new(),
                chapters: (1..=3)
                    .map(|n| LinkedChapter {
                        uploaded_at_ms: None,
                        title: format!("Chapter {n}"),
                        url: format!("https://books.example/{name}/{n}"),
                    })
                    .collect(),
            },
        )
        .expect("book")
        .id;
        downloads::add(&self.db, id, chapters.to_vec()).expect("enqueue");
        id
    }
    fn body(&self, id: u32, index: u32) -> String {
        Connection::open(&self.db)
            .expect("library")
            .query_row(
                "SELECT body FROM chapters WHERE book_id=?1 AND ordinal=?2",
                [id, index],
                |r| r.get(0),
            )
            .expect("chapter")
    }
    fn run(&self, fetch: &Fetch<'_>) {
        let lease = Lease::acquire(&self.db, &self.dir)
            .expect("capacity")
            .expect("worker");
        drain(&self.db, &lease, fetch).expect("drain");
    }
}

#[test]
fn download_delay_defaults_to_two_seconds_and_preserves_legacy_choices() {
    let library = Library::new();
    let db = &library.db;
    assert_eq!(downloads::delay(db), Ok(2_000));
    for ms in [0, 499, 10_001] {
        assert_eq!(
            downloads::set_delay(db, 2_000, ms),
            Err("downloads.invalid".into())
        );
    }
    assert_eq!(downloads::set_delay(db, 2_000, 500), Ok(()));
    assert_eq!(downloads::delay(db), Ok(500));
    assert_eq!(downloads::set_delay(db, 500, 10_000), Ok(()));
    assert_eq!(downloads::delay(db), Ok(10_000));
    // Before this release users could explicitly choose a shorter delay.
    Connection::open(db)
        .expect("open the existing download database")
        .execute("UPDATE download_pacing SET delay_ms=250", [])
        .expect("seed the previous explicit delay");
    assert_eq!(downloads::delay(db), Ok(250));
    assert_eq!(
        downloads::set_delay(db, 10_000, 500),
        Err("downloads.stale".into())
    );
    assert_eq!(downloads::set_delay(db, 250, 500), Ok(()));
}

#[test]
fn chapter_payload_rates_ignore_unmeasurable_attempts() {
    assert_eq!(payload_rate(2048, Duration::from_millis(500)), Some(4096));
    assert_eq!(payload_rate(0, Duration::from_secs(1)), None);
    assert_eq!(payload_rate(1, Duration::ZERO), None);
    assert_eq!(payload_rate(u64::MAX, Duration::from_nanos(1)), None);
}

#[test]
fn rates_are_local_to_one_live_job_and_do_not_survive_a_pause() {
    let lib = Library::new();
    let id = lib.enqueue("chapters", &[0, 1]);
    lib.enqueue("separate", &[1]);
    let lease = Lease::acquire(&lib.db, &lib.dir)
        .expect("claim")
        .expect("worker");
    let task = Arc::new(next(&lib.db).expect("query").expect("pending"));
    let snapshot = || downloads::load(&lib.db).expect("read queue").jobs;
    assert!(
        snapshot()
            .iter()
            .all(|job| job.last_chapter_bytes_per_second.is_none())
    );
    assert!(process(&lib.db, &lease, &task, &|_, _| Ok("chapter body".into())).expect("commit"));
    // Inject a known measurement instead of depending on the test clock.
    lease.remember_rate(&task, Some(4096));
    let rows = snapshot();
    assert_eq!(rows[0].book_id, id);
    assert_eq!(rows[0].last_chapter_bytes_per_second, Some(4096));
    assert_eq!(rows[1].last_chapter_bytes_per_second, None);
    downloads::control(&lib.db, Action::Pause, Some(id)).expect("pause");
    assert!(
        snapshot()
            .iter()
            .all(|job| job.last_chapter_bytes_per_second.is_none())
    );
    downloads::control(&lib.db, Action::Resume, Some(id)).expect("resume");
    assert!(
        snapshot()
            .iter()
            .all(|job| job.last_chapter_bytes_per_second.is_none())
    );
    drop(lease);
    assert!(registry::last_rate(&lib.db).is_none());
}

#[test]
fn an_external_worker_lock_allows_status_but_prevents_takeover() {
    let lib = Library::new();
    let id = lib.enqueue("held", &[1]);
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(format!("{}.downloads.lock", lib.db))
        .expect("sidecar");
    lock.try_lock().expect("other process");
    assert_eq!(downloads::load(&lib.db).expect("status").jobs.len(), 1);
    assert_eq!(
        downloads::control(&lib.db, Action::Cancel, Some(id)).expect_err("owner"),
        "downloads.busy"
    );
    assert!(matches!(Lease::acquire(&lib.db,&lib.dir),Err(ref code) if code=="downloads.busy"));
    drop(lock);
    let lease = Lease::acquire(&lib.db, &lib.dir)
        .expect("claim")
        .expect("worker");
    assert!(Lease::acquire(&lib.db, &lib.dir).expect("nudge").is_none());
    assert!(
        downloads::control(&lib.db, Action::Cancel, Some(id))
            .expect("same process")
            .jobs
            .is_empty()
    );
    drop(lease);
}

fn archive(lib: &Library, name: &str) -> String {
    let path = lib._tmp.path().join(name);
    std::fs::write(&path, crate::data::backup::export(&lib.db).expect("encode")).expect("archive");
    path.display().to_string()
}

#[test]
fn restored_choices_interrupt_the_in_flight_host_only_when_the_job_changes() {
    use crate::api;
    use std::sync::atomic::Ordering;
    let lib = Library::new();
    let id = lib.enqueue("restored", &[0]);
    let duplicate = archive(&lib, "duplicate.nrb");
    downloads::add(&lib.db, id, vec![2]).expect("extra choice");
    let extended = archive(&lib, "extended.nrb");
    downloads::control(&lib.db, Action::Cancel, Some(id)).expect("reset");
    downloads::add(&lib.db, id, vec![0]).expect("start again");

    // Interleave inside the actual fetch callback. The running source host
    // sees only the atomic token while SQLite already shows the paused job.
    let called = Cell::new(false);
    lib.run(&|task, active| {
        assert!(!called.replace(true));
        api::restore_backup(lib.db.clone(), duplicate.clone(), true).expect("unchanged job");
        assert!(active());
        assert!(!task.cancelled.load(Ordering::Relaxed));
        let review = api::restore_backup_preview(lib.db.clone(), extended.clone()).expect("review");
        assert!(!task.cancelled.load(Ordering::Relaxed));
        api::restore_backup_checked(lib.db.clone(), extended.clone(), review.preview_id)
            .expect("extend paused");
        assert!(!active());
        assert!(task.cancelled.load(Ordering::Relaxed));
        Ok("late response".into())
    });
    assert!(called.get());
    let queue = downloads::load(&lib.db).expect("updated");
    assert_eq!(queue.jobs.len(), 1);
    assert_eq!(
        (queue.jobs[0].state, queue.jobs[0].total),
        (State::Paused, 2)
    );
    assert_eq!(lib.body(id, 0), "");
}

#[test]
fn restore_respects_an_external_queue_owner_without_blocking_read_only_or_unrelated_work() {
    use crate::api;
    let lib = Library::new();
    let id = lib.enqueue("held", &[1]);
    let pending = archive(&lib, "pending.nrb");
    downloads::control(&lib.db, Action::Cancel, Some(id)).expect("remove");
    let unrelated = archive(&lib, "books.nrb");
    let before = downloads::add(&lib.db, id, vec![0]).expect("live");
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(format!("{}.downloads.lock", lib.db))
        .expect("sidecar");
    lock.try_lock().expect("external owner");

    api::restore_backup(lib.db.clone(), unrelated, true).expect("no queue edit");
    let review = api::restore_backup_preview(lib.db.clone(), pending.clone()).expect("read only");
    let apply =
        || api::restore_backup_checked(lib.db.clone(), pending.clone(), review.preview_id.clone());
    assert_eq!(apply().expect_err("held"), "profile.busy");
    assert_eq!(
        api::restore_backup(lib.db.clone(), pending.clone(), true).expect_err("old caller"),
        "profile.busy"
    );
    assert_eq!(downloads::load(&lib.db).expect("unchanged"), before);
    drop(lock);
    apply().expect("retry approved changes");
    let queue = downloads::load(&lib.db).expect("paused");
    assert_eq!(
        (queue.jobs[0].state, queue.jobs[0].total),
        (State::Paused, 2)
    );
}

#[test]
fn a_worker_claim_cannot_alias_an_unrelated_file() {
    let lib = Library::new();
    let id = lib.enqueue("claimed", &[0]);
    std::fs::hard_link(
        format!("{}.downloads.lock", lib.db),
        lib._tmp.path().join("unrelated"),
    )
    .expect("aliased lock");
    assert_eq!(
        downloads::control(&lib.db, Action::Cancel, Some(id)).expect_err("unsafe lock"),
        "downloads.storage"
    );
    assert_eq!(downloads::load(&lib.db).expect("status").jobs.len(), 1);
}

#[test]
fn extending_a_selection_cannot_transfer_an_active_job_between_ui_and_terminal() {
    let lib = Library::new();
    let id = lib.enqueue("mixed", &[0]);
    let ui = next(&lib.db).expect("query").expect("UI job");
    let terminal_add = || {
        write(&lib.db, |tx| {
            downloads::queue::add_books(tx, &[id], false, terminal_session()?)
        })
        .expect("selection")
    };
    assert_eq!(terminal_add(), (0, 1));
    assert!(ui.pending(&lib.db).expect("UI job retained"));
    downloads::add(&lib.db, id, vec![1]).expect("same UI extension");
    downloads::control(&lib.db, Action::Pause, Some(id)).expect("pause UI");
    write(&lib.db, |tx| {
        downloads::queue::control(tx, Action::Resume, Some(id), terminal_session()?)
    })
    .expect("explicit terminal resume");
    let terminal = next(&lib.db).expect("query").expect("terminal job");
    assert!(terminal.terminal);
    assert_eq!(
        downloads::add(&lib.db, id, vec![2]).expect_err("would change the owner"),
        "downloads.paused"
    );
    assert!(terminal.pending(&lib.db).expect("terminal job retained"));
    assert_eq!(terminal_add(), (3, 0));
    downloads::terminal::interrupt(&lib.db).expect("interrupt");
    let state = downloads::load(&lib.db).expect("queue");
    assert_eq!(state.jobs[0].state, State::Paused);
    assert_eq!(state.jobs[0].total, 3);
}

#[test]
fn terminal_interruption_preserves_completed_bodies_and_does_not_pause_other_sessions() {
    let lib = Library::new();
    let id = lib.enqueue("owned", &[0, 1]);
    let previous = lib.enqueue("previous", &[0]);
    write(&lib.db,|conn| {
        conn.execute("UPDATE download_jobs SET owner=CASE WHEN book_id=?1 THEN ?2 ELSE 'earlier-session' END",
            params![id,downloads::terminal_session()?]).map_err(db_error)?;
        Ok(())
    }).expect("mark selection");
    let lease = Lease::acquire(&lib.db, &lib.dir)
        .expect("claim")
        .expect("worker");
    let task = Arc::new(next(&lib.db).expect("query").expect("reserved"));
    process(
        &lib.db,
        &lease,
        &task,
        &|_, _| Ok("first checkpoint".into()),
    )
    .expect("checkpoint");
    let (begin, started) = mpsc::channel();
    let db = lib.db.clone();
    let worker = thread::spawn(move || {
        drain(&db, &lease, &|_, active| {
            begin.send(()).expect("start");
            let deadline = std::time::Instant::now() + Duration::from_secs(5);
            while active() && std::time::Instant::now() < deadline {
                thread::sleep(Duration::from_millis(5));
            }
            Ok("late body".into())
        })
        .expect("stop");
    });
    started.recv_timeout(Duration::from_secs(5)).expect("start");
    let result = downloads::terminal::wait(&lib.db, &lib.dir, &|| true, &mut |_| {});
    assert!(matches!(result,Err(ref message) if message=="downloads.cancelled"));
    worker.join().expect("worker");
    let queue = downloads::load(&lib.db).expect("queue");
    assert_eq!(queue.jobs[0].completed, 1);
    assert_eq!(queue.jobs[0].state, State::Paused);
    assert_eq!(lib.body(id, 0), "first checkpoint");
    assert_eq!(lib.body(id, 1), "");
    let owner: String = Connection::open(&lib.db)
        .expect("open")
        .query_row(
            "SELECT owner FROM download_jobs WHERE book_id=?1",
            [previous],
            |row| row.get(0),
        )
        .expect("other session");
    assert_eq!(owner, "earlier-session");
}

#[test]
fn pause_resume_or_cancel_while_in_flight_rejects_stale_body_and_stops_host_requests() {
    for resume in [false, true] {
        let lib = Library::new();
        let id = lib.enqueue("book", &[1]);
        let (begun, wait) = mpsc::channel();
        let (unblock, blocked) = mpsc::channel();
        let (db, dir) = (lib.db.clone(), lib.dir.clone());
        let handle = thread::spawn(move || {
            let lease = Lease::acquire(&db, &dir)
                .expect("capacity")
                .expect("worker");
            let first = Cell::new(true);
            drain(&db, &lease, &|task, active| {
                if first.replace(false) {
                    begun.send(()).expect("announce");
                    blocked
                        .recv_timeout(Duration::from_secs(5))
                        .expect("continue");
                    assert!(!active());
                    assert!(task.cancelled.load(std::sync::atomic::Ordering::Relaxed));
                    Ok("late".into())
                } else {
                    assert!(active());
                    Ok("fresh".into())
                }
            })
            .expect("drain");
        });
        wait.recv_timeout(Duration::from_secs(5)).expect("started");
        downloads::work(&lib.db, &lib.dir).expect("repeat start");
        downloads::release(&lib.db);
        assert!(registry::is_live(&lib.db));
        if resume {
            downloads::control(&lib.db, Action::Pause, Some(id)).expect("pause");
            downloads::control(&lib.db, Action::Resume, Some(id)).expect("resume");
        } else {
            downloads::control(&lib.db, Action::Cancel, None).expect("cancel");
        }
        unblock.send(()).expect("unblock");
        handle.join().expect("joined");
        assert_eq!(lib.body(id, 1), if resume { "fresh" } else { "" });
        assert!(downloads::load(&lib.db).expect("snapshot").jobs.is_empty());
        assert!(!registry::is_live(&lib.db));
    }
}

#[test]
fn stale_link_fails_once_and_leaves_the_next_book_runnable() {
    let lib = Library::new();
    let stale = lib.enqueue("stale", &[0, 1]);
    let fresh = lib.enqueue("fresh", &[2]);
    let lease = Lease::acquire(&lib.db, &lib.dir)
        .expect("capacity")
        .expect("worker");
    let task = Arc::new(next(&lib.db).expect("selection").expect("first task"));
    assert_eq!(task.book_id, stale);
    Connection::open(&lib.db)
        .expect("library")
        .execute(
            "UPDATE books SET link_revision=link_revision+1 WHERE id=?1",
            [stale],
        )
        .expect("replace link");

    // Run one iteration before draining so a regression fails without spinning.
    process(&lib.db, &lease, &task, &|_, _| panic!("stale fetch")).expect("reject stale task");
    let status = downloads::load(&lib.db).expect("rejected job");
    assert_eq!(status.jobs[0].failure, Some(Failure::Changed));
    assert_eq!(status.jobs[0].state, State::Failed);
    assert_eq!(status.jobs[0].total, 2);
    assert_eq!(status.jobs[1].state, State::Queued);

    drain(&lib.db, &lease, &|task, active| {
        assert_eq!(task.book_id, fresh);
        assert!(active());
        Ok("ready".into())
    })
    .expect("drain remaining work");
    assert_eq!(lib.body(stale, 0), "");
    assert_eq!(lib.body(fresh, 2), "ready");
    let queue = downloads::load(&lib.db).expect("finished");
    assert_eq!(queue.jobs.len(), 1);
    assert_eq!(queue.wake_after_ms, None);
}

#[test]
fn stale_task_cannot_fail_a_replacement_attempt_or_another_owner() {
    let lib = Library::new();
    let id = lib.enqueue("original", &[0]);
    let lease = Lease::acquire(&lib.db, &lib.dir)
        .expect("capacity")
        .expect("worker");
    let old = Arc::new(next(&lib.db).expect("selection").expect("first attempt"));
    downloads::control(&lib.db, Action::Pause, Some(id)).expect("pause");
    let resumed = downloads::control(&lib.db, Action::Resume, Some(id)).expect("resume");
    let new = Arc::new(next(&lib.db).expect("selection").expect("new attempt"));
    let conn = Connection::open(&lib.db).expect("library");
    conn.execute(
        "UPDATE books SET link_revision=link_revision+1 WHERE id=?1",
        [id],
    )
    .expect("replace link");
    let forbidden = |_: &Task, _: &(dyn Fn() -> bool + Sync)| panic!("stale fetch");
    process(&lib.db, &lease, &old, &forbidden).expect("discard old attempt");
    assert_eq!(downloads::load(&lib.db).expect("unchanged"), resumed);

    conn.execute(
        "UPDATE download_jobs SET owner='other' WHERE book_id=?1",
        [id],
    )
    .expect("transfer ownership");
    let transferred = downloads::load(&lib.db).expect("transferred");
    process(&lib.db, &lease, &new, &forbidden).expect("discard previous owner");
    assert_eq!(downloads::load(&lib.db).expect("unchanged"), transferred);
}

#[test]
fn fail_a_bounded_number_of_times_then_drain_the_other_book_in_user_order() {
    let lib = Library::new();
    use crate::data::telemetry::{self, Layer, Level};
    let root = lib._tmp.path();
    telemetry::configure(root, Level::Detailed).expect("enable");
    let first = lib.enqueue("first", &[0, 1]);
    let second = lib.enqueue("second", &[2, 0]);
    let attempts = RefCell::new(Vec::new());
    lib.run(&|task, _| {
        attempts.borrow_mut().push((task.book_id, task.ordinal));
        if task.book_id == first {
            Err(Failure::Network.into())
        } else {
            Ok("ready".into())
        }
    });
    assert_eq!(
        *attempts.borrow(),
        [(first, 0), (first, 0), (first, 0), (second, 2), (second, 0)]
    );
    assert_eq!(lib.body(second, 2), "ready");
    let rows = telemetry::events(root, None).expect("worker trace");
    let attempts = rows
        .iter()
        .filter(|row| row.layer == Layer::Worker && row.operation == "downloads")
        .map(|row| (row.retry_count, row.error.as_deref(), row.response_bytes))
        .collect::<Vec<_>>();
    assert_eq!(
        attempts,
        [
            (Some(0), Some("network"), None),
            (Some(1), Some("network"), None),
            (Some(2), Some("network"), None),
            (Some(0), None, Some(5)),
            (Some(0), None, Some(5)),
        ]
    );
    let json = serde_json::to_string(&rows).expect("safe rows");
    assert!(!json.contains("ready") && !json.contains("example"));
    let queue = downloads::load(&lib.db).expect("failure status");
    assert_eq!(queue.jobs.len(), 1);
    assert_eq!(queue.jobs[0].failure, Some(Failure::Network));
    assert_eq!(queue.wake_after_ms, None);
    assert!(!registry::is_live(&lib.db));
    downloads::control(&lib.db, Action::RetryFailed, None).expect("retry");
    lib.run(&|_, _| Ok("retry succeeded".into()));
    assert_eq!(lib.body(first, 1), "retry succeeded");
}

#[test]
fn source_revocation_cancels_host_and_blocks_late_checkpoint() {
    let lib = Library::new();
    let id = lib.enqueue("book", &[0]);
    lib.run(&|task, active| {
        assert!(active());
        downloads::source_changed(&lib.dir, "unrelated");
        assert!(active());
        downloads::source_changed(&lib.dir, &task.source_id);
        assert!(!active());
        assert!(task.cancelled.load(std::sync::atomic::Ordering::Relaxed));
        Ok("stale".into())
    });
    assert_eq!(lib.body(id, 0), "");
    assert_eq!(
        downloads::load(&lib.db).expect("status").jobs[0].failure,
        Some(Failure::Changed)
    );
}

#[test]
fn a_rejected_checkpoint_rolls_back_body_and_progress_then_recovers() {
    let lib = Library::new();
    let id = lib.enqueue("book", &[0, 1]);
    let conn = Connection::open(&lib.db).expect("library");
    conn.execute_batch("CREATE TRIGGER denied BEFORE DELETE ON download_pending BEGIN SELECT RAISE(ABORT,'denied'); END;").expect("trigger");
    lib.run(&|_, _| Ok("body".into()));
    let status = downloads::load(&lib.db).expect("status");
    assert_eq!(status.jobs[0].failure, Some(Failure::Storage));
    assert_eq!(status.jobs[0].completed, 0);
    assert_eq!(lib.body(id, 0), "");
    conn.execute_batch("DROP TRIGGER denied;")
        .expect("allow writes");
    downloads::control(&lib.db, Action::Resume, Some(id)).expect("resume");
    lib.run(&|_, _| Ok("correct".into()));
    assert_eq!(lib.body(id, 0), "correct");
    assert_eq!(lib.body(id, 1), "correct");
}

#[test]
fn challenges_are_scoped_in_memory_bound_to_one_job_generation_and_released_at_idle() {
    let lib = Library::new();
    let id = lib.enqueue("book", &[1]);
    let verification = |_: &Task, _: &(dyn Fn() -> bool + Sync)| {
        Err(Issue {
            failure: Failure::Verification,
            request: Some("temporary-webview-marker".into()),
        })
    };
    lib.run(&verification);
    let first = downloads::load(&lib.db)
        .expect("status")
        .challenge
        .expect("challenge");
    let redacted = downloads::terminal::poll(&lib.db, &lib.dir, -1)
        .expect("terminal status")
        .expect("snapshot");
    assert_eq!(redacted.jobs[0].failure, Some(Failure::Verification));
    assert!(redacted.jobs[0].title.is_empty());
    assert!(redacted.challenge.is_none());
    let wire = serde_json::to_string(&redacted).expect("terminal response");
    assert!(!wire.contains(&first.request) && !wire.contains(&first.token));
    let other = lib.enqueue("other", &[0]);
    downloads::control(&lib.db, Action::Cancel, Some(other)).expect("unrelated update");
    let state = downloads::resume_after_challenge(&lib.db, &first).expect("CAS");
    assert_eq!(state.jobs[0].state, State::Queued);
    assert!(state.challenge.is_none());
    lib.run(&verification);
    let second = downloads::load(&lib.db)
        .expect("new challenge")
        .challenge
        .expect("challenge");
    assert_eq!(second.book_id, id);
    assert_ne!(first.token, second.token);
    assert_eq!(
        downloads::resume_after_challenge(&lib.db, &first).expect_err("expired"),
        "downloads.stale"
    );
    let mut spoofed = second.clone();
    spoofed.source_id = "forged".into();
    assert!(downloads::resume_after_challenge(&lib.db, &spoofed).is_err());
    assert!(
        !std::fs::read(&lib.db)
            .expect("file")
            .windows(first.request.len())
            .any(|w| w == first.request.as_bytes())
    );
    downloads::release(&lib.db);
    assert!(!registry::is_live(&lib.db));
    let state = downloads::load(&lib.db).expect("idle");
    assert!(state.challenge.is_none());
    assert_eq!(state.jobs[0].failure, Some(Failure::Verification));
    assert!(downloads::resume_after_challenge(&lib.db, &second).is_err());
}

#[test]
fn an_idle_race_keeps_the_current_worker_and_a_late_drop_cannot_remove_its_replacement() {
    let lib = Library::new();
    let lease = Lease::acquire(&lib.db, &lib.dir)
        .expect("capacity")
        .expect("worker");
    let version = lease.version();
    assert!(
        Lease::acquire(&lib.db, &lib.dir)
            .expect("active worker")
            .is_none()
    );
    assert!(!lease.finish_if_idle(version));
    assert!(lease.finish_if_idle(lease.version()));
    let replacement = Lease::acquire(&lib.db, &lib.dir)
        .expect("capacity")
        .expect("replacement");
    drop(lease);
    assert!(registry::is_live(&lib.db));
    let other = format!("{}-other", lib.db);
    let another = Lease::acquire(&other, &lib.dir)
        .expect("second slot")
        .expect("worker");
    let excess = Lease::acquire(&format!("{other}-extra"), &lib.dir);
    assert!(matches!(excess,Err(ref s) if s=="downloads.busy"));
    drop((another, replacement));
    assert!(!registry::is_live(&lib.db));
}

fn compiled_fixture() -> Vec<u8> {
    let fixture = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    );
    std::fs::read(fixture).expect("build the release fixture_novel WASM before testing")
}

#[test]
fn compiled_source_reads_local_http_and_worker_checkpoints_text_offline() {
    use omnira_source_host::{
        http::UreqTransport,
        policy::NetworkPolicy,
        runtime::{SourceContext, WasmSourceHost},
        webview::WebViewChallengeCache,
    };
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::time::Instant;

    let lib = Library::new();
    let id = lib.enqueue("chapter", &[0]);
    let wasm = compiled_fixture();
    let socket = TcpListener::bind("127.0.0.1:0").expect("loopback fixture");
    socket.set_nonblocking(true).expect("nonblocking socket");
    let origin = format!("http://{}", socket.local_addr().expect("local address"));
    let server = thread::spawn(move || {
        let deadline = Instant::now() + Duration::from_secs(10);
        let mut stream = loop {
            match socket.accept() {
                Ok((stream, _)) => break stream,
                Err(e)
                    if e.kind() == std::io::ErrorKind::WouldBlock && Instant::now() < deadline =>
                {
                    thread::sleep(Duration::from_millis(5))
                }
                Err(e) => panic!("loopback fixture did not receive a request: {e}"),
            }
        };
        stream.set_nonblocking(false).expect("blocking socket");
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .expect("deadline");
        let mut request = BufReader::new(&stream).lines();
        assert!(
            request
                .next()
                .expect("GET")
                .expect("request")
                .starts_with("GET /chapter/1 ")
        );
        for line in request.take(64) {
            if line.expect("header").is_empty() {
                break;
            }
        }
        let body = r#"<html><body><div id="chapter-body"><p>First paragraph.</p><img src="https://8.8.8.8/panel.png"/><p>Second paragraph.</p></div></body></html>"#;
        write!(stream,"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",body.len()).expect("response");
    });
    let sha = images::permissions(&lib);
    let host = WasmSourceHost::new(
        Arc::new(images::FixtureTransport {
            local: url::Url::parse(&origin).expect("loopback").origin(),
            http: UreqTransport::new(),
        }),
        Arc::new(WebViewChallengeCache::default()),
    );
    lib.run(&|task, active| {
        assert!(active());
        // Only this test host allows local HTTP. Stored source identities and
        // the production host always retain the strict public HTTPS policy.
        let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![origin.clone()]));
        ctx.settings.insert("base_url".into(), origin.clone());
        ctx.cancelled = task.cancelled.clone();
        let key = url::Url::parse(&task.url).expect("chapter URL");
        let pages = host
            .chapter_content(&wasm, key.path(), &mut ctx)
            .expect("compiled fixture");
        wasm_sources::parts::assemble(
            wasm_sources::chapter_pages(pages),
            wasm_sources::parts::Access {
                dir: &lib.dir,
                source_id: &task.source_id,
                expected_sha256: &sha,
                chapter_key: &task.url,
                transport: host.transport(),
                current: active,
            },
        )
        .map_err(Issue::from)
    });
    server.join().expect("local fixture");
    assert_eq!(lib.body(id, 0), "First paragraph.\n\nSecond paragraph.");
    crate::data::sqlite::evict_path(&lib.db);
    let mut db = SqliteLibrary::open(&lib.db).expect("offline");
    let manifest =
        crate::data::chapter_images::manifest_in(db.connection(), id, 0, &lib.body(id, 0))
            .expect("read pages")
            .expect("image occurrence");
    assert_eq!(manifest.images.len(), 1);
    assert_eq!(manifest.images[0].sequence, 1);
    assert_eq!(
        manifest.images[0].text_offset,
        "First paragraph.".len() as u32
    );
    assert!(
        !crate::data::chapter_images::page(
            &lib.db,
            id,
            0,
            manifest.images[0].sequence,
            &manifest.revision
        )
        .expect("offline image")
        .is_empty()
    );
    assert!(downloads::load(&lib.db).expect("status").jobs.is_empty());
}
