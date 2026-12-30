use super::super::scheduled::{NoticeAction, Plan, Step, Stop};
use super::*;
use crate::data::wasm_sources::WasmInstalledSource;

fn installed() -> WasmInstalledSource {
    WasmInstalledSource {
        id: "sample.example".into(),
        name: "Fixture".into(),
        lang: "en".into(),
        abi: 1,
        version: 1,
        nsfw: false,
        enabled: true,
        sha256: "1".repeat(64),
        approved_origins: vec!["https://books.example".into()],
        cover_origins: vec![],
        repository_url: None,
        description: String::new(),
    }
}

fn approved(lib: &Library) -> Plan {
    let plan = Plan::new(37).expect("plan");
    assert!(plan.arm(&lib.db, &[installed()]).expect("arm"));
    plan
}

fn step(lib: &Library, plan: &Plan, stop: &Stop, fetch: &Fetch<'_>) -> Step {
    plan.step(&lib.db, &lib.dir, stop, fetch).expect("step")
}

fn forbidden(_: &Task, _: &(dyn Fn() -> bool + Sync)) -> Result<ChapterParts, Issue> {
    panic!("an unrelated or inactive job cannot reach the source")
}

#[test]
fn android_notice_resumes_only_its_unchanged_paused_selection() {
    let lib = Library::new();
    let book = lib.enqueue("scheduled", &[0, 1]);
    let manual = lib.enqueue("manual", &[0]);
    downloads::control(&lib.db, Action::Pause, Some(manual))
        .expect("pause the unrelated manual queue");
    let plan = approved(&lib);
    assert_eq!(
        step(&lib, &plan, &Stop::default(), &|_, _| Ok("saved".into())),
        Step::More
    );
    let notice = |plan: &Plan, run, action, installed: &[WasmInstalledSource]| {
        plan.notice(&lib.db, run, action, installed)
            .expect("apply a notification action")
    };
    assert!(notice(&plan, 12, NoticeAction::Pause, &[]));
    let reopened = Plan::new(37).expect("reopen the scheduled plan");
    assert!(!notice(&reopened, 13, NoticeAction::Resume, &[installed()]));
    assert!(!notice(
        &Plan::new(38).expect("create a different plan"),
        12,
        NoticeAction::Resume,
        &[installed()]
    ));
    let mut replaced = installed();
    replaced.version += 1;
    assert!(!notice(&reopened, 12, NoticeAction::Resume, &[replaced]));
    assert_eq!(
        step(&lib, &reopened, &Stop::default(), &forbidden),
        Step::Idle
    );
    assert!(notice(&reopened, 12, NoticeAction::Resume, &[installed()]));
    assert!(!notice(
        &reopened,
        12,
        NoticeAction::CancelPaused,
        &[installed()]
    ));
    assert!(notice(&reopened, 15, NoticeAction::Pause, &[]));
    assert!(!notice(&reopened, 12, NoticeAction::Resume, &[installed()]));
    assert!(notice(
        &reopened,
        15,
        NoticeAction::CancelPaused,
        &[installed()]
    ));
    assert_eq!(lib.body(book, 0), "saved");
    assert_eq!(lib.body(book, 1), "");
    let jobs = downloads::load(&lib.db).expect("inspect paused work").jobs;
    assert_eq!(jobs.len(), 1);
    assert_eq!(jobs[0].book_id, manual);
    assert_eq!(jobs[0].state, State::Paused);
}

#[test]
fn android_notice_cancels_only_live_enrolled_jobs_and_discards_late_results() {
    let lib = Library::new();
    let book = lib.enqueue("selected", &[0, 1]);
    let plan = approved(&lib);
    let unrelated = lib.enqueue("another", &[0]);
    assert_eq!(
        step(&lib, &plan, &Stop::default(), &|_, active| {
            assert!(
                plan.notice(&lib.db, 4, NoticeAction::Cancel, &[])
                    .expect("cancel the scheduled job")
            );
            assert!(!active());
            Ok("stale result".into())
        }),
        Step::More
    );
    assert_eq!(lib.body(book, 0), "");
    let jobs = downloads::load(&lib.db)
        .expect("reload surviving manual work")
        .jobs;
    assert_eq!(jobs.len(), 1);
    assert_eq!(jobs[0].book_id, unrelated);
}

#[test]
fn fresh_host_only_recovers_current_explicit_queued_generations() {
    let lib = Library::new();
    let scheduled = lib.enqueue("selected", &[0, 2]);
    let paused = lib.enqueue("paused", &[0]);
    let old = lib.enqueue("interrupted", &[1]);
    let failed = lib.enqueue("challenge", &[2]);
    let terminal = lib.enqueue("terminal", &[0]);
    downloads::control(&lib.db, Action::Pause, Some(paused)).expect("pause");
    write(&lib.db,|tx|{
        tx.execute("UPDATE download_jobs SET owner='previous-session' WHERE book_id=?1",[old]).expect("previous");
        tx.execute("UPDATE download_jobs SET state='failed',owner=NULL,failure='verification' WHERE book_id=?1",[failed]).expect("challenge");
        tx.execute("UPDATE download_jobs SET owner=?1 WHERE book_id=?2", params![terminal_session()?,terminal]).expect("terminal");
        Ok(())
    }).expect("fixture");
    let plan = approved(&lib);
    assert_eq!(
        next(&lib.db)
            .expect("interactive query")
            .expect("terminal")
            .book_id,
        terminal
    );
    let other = Plan::new(46).expect("other");
    assert_eq!(step(&lib, &other, &Stop::default(), &forbidden), Step::Idle);
    assert!(!other.pause(&lib.db, false).expect("stale action"));
    let fetch = |task: &Task, _: &(dyn Fn() -> bool + Sync)| {
        assert_eq!(task.book_id, scheduled);
        assert!(super::super::scheduled::approved(task, &installed()));
        Ok(ChapterParts {
            text: format!("chapter {}", task.ordinal),
            images: Vec::new(),
        })
    };
    assert_eq!(step(&lib, &plan, &Stop::default(), &fetch), Step::More);
    assert_eq!(lib.body(scheduled, 0), "chapter 0");
    // A cold host reuses only the opt-in epoch, never the transient UI session.
    let reopened = Plan::new(37).expect("new host");
    assert_eq!(step(&lib, &reopened, &Stop::default(), &fetch), Step::More);
    assert_eq!(
        step(&lib, &reopened, &Stop::default(), &forbidden),
        Step::Idle
    );
    assert_eq!(lib.body(scheduled, 2), "chapter 2");
    let jobs = downloads::load(&lib.db).expect("status").jobs;
    assert_eq!(jobs.len(), 4);
    assert_eq!(
        jobs.iter()
            .find(|j| j.book_id == failed)
            .expect("failed")
            .failure,
        Some(Failure::Verification)
    );
    assert_eq!(jobs.iter().filter(|j| j.state == State::Paused).count(), 2);
}

#[test]
fn foreground_upgrade_keeps_scheduled_progress_and_honors_pause() {
    use crate::data::sqlite::evict_path;

    let lib = Library::new();
    let id = lib.enqueue("upgrade", &[0, 1, 2]);
    let plan = approved(&lib);
    let stop = Stop::default();
    assert_eq!(
        step(&lib, &plan, &stop, &|_, _| Ok("saved".into())),
        Step::More
    );
    let before = downloads::load(&lib.db).expect("checkpoint");
    assert_eq!(before.jobs[0].completed, 1);
    let pattern = super::super::scheduled::visible_pattern().expect("approved epoch");
    let pending = next_for(&lib.db, Some(&pattern))
        .expect("query")
        .expect("remaining selection");

    // Reconstruct v53 without the two objects installed by migration 54.
    evict_path(&lib.db);
    Connection::open(&lib.db)
        .expect("fixture")
        .execute_batch(
            "DROP TRIGGER personal_bookmark_reset;
             DROP TABLE personal_bookmark_base;
             PRAGMA user_version=53;",
        )
        .expect("previous schema");
    assert!(SqliteLibrary::open_existing(&lib.db).is_err());
    assert_eq!(
        Connection::open(&lib.db)
            .expect("profile")
            .query_row("PRAGMA user_version", [], |row| row.get::<_, u32>(0))
            .expect("delayed open must not migrate"),
        53
    );

    drop(SqliteLibrary::open(&lib.db).expect("foreground upgrade"));
    evict_path(&lib.db);
    drop(SqliteLibrary::open_existing(&lib.db).expect("current schema"));
    assert_eq!(downloads::load(&lib.db).expect("reopened"), before);
    assert!(pending.pending(&lib.db).expect("same owner and generation"));
    assert!(next(&lib.db).expect("no foreground takeover").is_none());
    let reopened = Plan::new(37).expect("same installation");
    assert_eq!(
        step(&lib, &reopened, &stop, &|task, _| {
            assert_eq!((task.book_id, task.ordinal), (id, 1));
            assert!(super::super::scheduled::approved(task, &installed()));
            Ok("resumed".into())
        }),
        Step::More
    );
    assert!(reopened.pause(&lib.db, false).expect("explicit pause"));
    assert_eq!(step(&lib, &reopened, &stop, &forbidden), Step::Idle);
    let queue = downloads::load(&lib.db).expect("paused progress");
    assert_eq!(queue.jobs[0].state, State::Paused);
    assert_eq!(queue.jobs[0].completed, 2);
    assert_eq!(lib.body(id, 0), "saved");
    assert_eq!(lib.body(id, 1), "resumed");
    assert_eq!(lib.body(id, 2), "");
}

#[test]
fn stopped_work_keeps_its_exact_generation_and_can_resume_without_retrying_a_failure() {
    let lib = Library::new();
    let id = lib.enqueue("defer", &[0]);
    let plan = approved(&lib);
    let stop = Stop::default();
    let pending = downloads::load(&lib.db).expect("before");
    assert_eq!(pending.jobs[0].state, State::Queued);
    assert_eq!(
        step(&lib, &plan, &stop, &|task, active| {
            assert!(active());
            stop.defer();
            assert!(task.cancelled());
            assert!(!active());
            Ok("late body".into())
        }),
        Step::Deferred
    );
    assert_eq!(step(&lib, &plan, &stop, &forbidden), Step::Deferred);
    assert_eq!(lib.body(id, 0), "");
    assert_eq!(downloads::load(&lib.db).expect("after"), pending);
    assert_eq!(
        step(&lib, &plan, &Stop::default(), &|_, _| Ok("kept".into())),
        Step::Complete
    );
    assert_eq!(lib.body(id, 0), "kept");
}

#[test]
fn a_pause_cancels_the_active_host_and_future_registration_cannot_unpause_it() {
    let lib = Library::new();
    let id = lib.enqueue("pause", &[0, 1]);
    let plan = approved(&lib);
    assert_eq!(
        step(&lib, &plan, &Stop::default(), &|task, active| {
            assert!(plan.pause(&lib.db, false).expect("pause"));
            assert!(!active());
            assert!(task.cancelled());
            Ok("obsolete".into())
        }),
        Step::More
    );
    assert_eq!(lib.body(id, 0), "");
    assert!(!plan.arm(&lib.db, &[installed()]).expect("not rearmed"));
    assert_eq!(step(&lib, &plan, &Stop::default(), &forbidden), Step::Idle);
    assert_eq!(
        downloads::load(&lib.db).expect("state").jobs[0].state,
        State::Paused
    );
}

#[test]
fn same_hash_changes_in_grants_and_adult_flags_do_not_inherit_the_worker_approval() {
    let lib = Library::new();
    lib.enqueue("grants", &[1]);
    let plan = approved(&lib);
    let check = |task: &Task, _: &(dyn Fn() -> bool + Sync)| {
        for changed in [
            WasmInstalledSource {
                enabled: false,
                ..installed()
            },
            WasmInstalledSource {
                nsfw: true,
                ..installed()
            },
            WasmInstalledSource {
                version: 2,
                ..installed()
            },
            WasmInstalledSource {
                sha256: "2".repeat(64),
                ..installed()
            },
            WasmInstalledSource {
                approved_origins: vec!["https://other.example".into()],
                ..installed()
            },
            WasmInstalledSource {
                cover_origins: vec!["https://covers.example".into()],
                ..installed()
            },
        ] {
            assert!(!super::super::scheduled::approved(task, &changed));
        }
        Err(Failure::Changed.into())
    };
    assert_eq!(step(&lib, &plan, &Stop::default(), &check), Step::More);
    assert_eq!(
        downloads::load(&lib.db).expect("state").jobs[0].failure,
        Some(Failure::Changed)
    );
    downloads::control(&lib.db, Action::RetryFailed, None).expect("explicit retry");
    assert!(
        !plan
            .arm(
                &lib.db,
                &[WasmInstalledSource {
                    nsfw: true,
                    ..installed()
                }]
            )
            .expect("restricted")
    );
    assert!(next(&lib.db).expect("no manual fallback").is_none());
    assert_eq!(step(&lib, &plan, &Stop::default(), &forbidden), Step::Idle);
}

#[test]
fn restored_tags_do_not_look_live_and_revocation_catches_an_unarmed_handoff() {
    let lib = Library::new();
    lib.enqueue("granted", &[0]);
    let plan = approved(&lib);
    let other = Plan::new(89).expect("unrelated device");
    other.observe();
    let stale = downloads::load(&lib.db).expect("status");
    assert_eq!(stale.jobs[0].state, State::Paused);
    assert!(stale.wake_after_ms.is_none());
    plan.observe();
    let ui = lib.enqueue("handoff", &[1]);
    assert_eq!(next(&lib.db).expect("handoff").expect("UI job").book_id, ui);
    assert!(plan.pause(&lib.db, true).expect("withdraw permission"));
    assert!(next(&lib.db).expect("no fallback").is_none());
    assert_eq!(step(&lib, &plan, &Stop::default(), &forbidden), Step::Idle);
    assert!(
        downloads::load(&lib.db)
            .expect("paused")
            .jobs
            .iter()
            .all(|job| job.state == State::Paused)
    );
}

#[test]
fn extending_a_scheduled_book_keeps_its_original_grant_and_new_generation() {
    let lib = Library::new();
    let id = lib.enqueue("extend", &[0]);
    let plan = approved(&lib);
    let pattern = super::super::scheduled::visible_pattern().expect("registered epoch");
    let previous = next_for(&lib.db, Some(&pattern))
        .expect("query")
        .expect("task");
    downloads::add(&lib.db, id, vec![2]).expect("extend an active UI selection");
    assert!(!previous.pending(&lib.db).expect("stale worker"));
    downloads::control(&lib.db, Action::Resume, None).expect("UI resume all");
    assert!(next(&lib.db).expect("never unrestricted").is_none());
    let current = next_for(&lib.db, Some(&pattern))
        .expect("query")
        .expect("task");
    assert_eq!(current.owner, previous.owner);
    assert_ne!(current.generation, previous.generation);
    assert_eq!(downloads::load(&lib.db).expect("status").jobs[0].total, 2);
    assert!(plan.pause(&lib.db, false).expect("same plan"));
}

#[test]
fn resuming_in_the_foreground_after_opt_out_cannot_lose_the_start_request() {
    let lib = Library::new();
    let book = lib.enqueue("handoff", &[1]);
    let plan = approved(&lib);
    let stop = Stop::default();
    let result = step(&lib, &plan, &stop, &|task, active| {
        assert!(active());
        // Disabling Android scheduling interrupts the host and revokes its
        // grant. The socket may still be unwinding when the user resumes.
        stop.defer();
        assert!(plan.pause(&lib.db, true).expect("revoke"));
        let queue = downloads::control(&lib.db, Action::Resume, Some(book)).expect("resume");
        assert_eq!(queue.jobs[0].state, State::Queued);
        assert!(queue.wake_after_ms.is_some());
        assert!(!active());
        assert!(task.cancelled());
        // A step can never drain a foreground queue. The UI needs its
        // existing busy/retry signal instead of a successful, lost nudge.
        assert_eq!(
            downloads::work(&lib.db, &lib.dir).expect_err("step still owns the lease"),
            "downloads.busy"
        );
        Ok("late scheduled response".into())
    });
    assert_eq!(result, Step::Deferred);
    assert_eq!(lib.body(book, 1), "");
    assert!(!registry::is_live(&lib.db));
    assert_eq!(step(&lib, &plan, &Stop::default(), &forbidden), Step::Idle);
    lib.run(&|task, active| {
        assert_eq!((task.book_id, task.ordinal), (book, 1));
        assert!(active());
        Ok("explicit foreground retry".into())
    });
    assert_eq!(lib.body(book, 1), "explicit foreground retry");
    assert!(
        downloads::load(&lib.db)
            .expect("after retry")
            .jobs
            .is_empty()
    );
}

#[test]
fn invalid_epochs_and_an_existing_worker_never_start_another_guest() {
    assert!(Plan::new(0).is_err());
    assert!(Plan::new(-1).is_err());
    let lib = Library::new();
    lib.enqueue("busy", &[0]);
    let plan = approved(&lib);
    let _lease = Lease::acquire(&lib.db, &lib.dir)
        .expect("claim")
        .expect("worker");
    assert_eq!(step(&lib, &plan, &Stop::default(), &forbidden), Step::Busy);
}
