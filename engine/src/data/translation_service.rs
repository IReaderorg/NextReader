//! Translation coordinator. Each open library has one foreground worker and
//! one sequential background worker. Keep process-only data separate from
//! resumable work. A database transaction never spans a provider request.
pub mod catalog;
mod following;
mod invocation;
pub mod models;
mod provider;
mod queue;
mod worker;

pub use following::{enqueue_next, review_next};
pub use invocation::{Invocation, cancel_invocation, poll_invocation};

use super::{
    sqlite::SqliteLibrary,
    telemetry::{Layer, Trace},
    trace_scope, translations,
};
use crate::domain::translation_service::{
    TranslationAction as Action, TranslationIssue as Issue, TranslationRequest as Request,
    TranslationState as State, TranslationTaskRecord as Task, TranslationTaskStatus as Status,
    validate_input,
};
use rusqlite::{Connection, TransactionBehavior, params};
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const MAX_TASKS: usize = 256;
const MAX_FOREGROUND: usize = 4;
const MAX_SESSIONS: usize = 16;
const RESULT_LIFETIME: Duration = Duration::from_secs(15 * 60);

impl From<rusqlite::Error> for Issue {
    fn from(_: rusqlite::Error) -> Self {
        Self::Storage
    }
}

struct Permit {
    key: Arc<Zeroizing<String>>,
    cancelled: AtomicBool,
    trace: Option<QueuedTrace>,
}

// A lane can outlive its submitter and run jobs from different requests.
// A resumed checkpoint is still the same attempt, not a second queue wait.
struct QueuedTrace {
    scope: Trace,
    queued: Instant,
    dispatched: OnceLock<()>,
}

#[derive(Default)]
struct Foreground {
    speech: Option<String>,
    fragments: Vec<String>,
    result: Option<String>,
    settled: Option<Instant>,
    queued_next: bool,
}

impl Foreground {
    fn expired(&self) -> bool {
        self.expired_at(Instant::now())
    }

    fn expired_at(&self, now: Instant) -> bool {
        self.settled
            .is_some_and(|at| now.saturating_duration_since(at) >= RESULT_LIFETIME)
    }
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
struct TaskDiagnostic {
    http_status: Option<u16>,
    detail: Option<String>,
}

#[derive(Default)]
struct Session {
    owner: String,
    active: [bool; 2],
    last_request: Option<Instant>,
    catalog: HashMap<String, Arc<catalog::Grant>>,
    failed: [bool; 2],
    permits: HashMap<String, Arc<Permit>>,
    // Retain the last receipt through completion, bounded by the queue.
    invocations: HashMap<String, String>,
    views: HashMap<String, Foreground>,
    // In-memory failure diagnostics only; never persisted to SQLite or telemetry.
    diagnostics: HashMap<String, TaskDiagnostic>,
}

type Shared = Arc<Mutex<Session>>;

impl Session {
    fn ensure_owner(&mut self, conn: &Connection) -> Result<(), Issue> {
        if self.owner.is_empty() {
            self.owner =
                conn.query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))?;
        }
        Ok(())
    }

    fn maintain(&mut self, conn: &mut Connection) -> Result<(), Issue> {
        self.catalog.retain(|_, grant| grant.valid());
        self.ensure_owner(conn)?;
        if !self.failed.contains(&true) && !self.views.values().any(Foreground::expired) {
            return Ok(());
        }
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        // A failed worker must leave a retryable task even if the operation
        // that reported the failure could not write to the database.
        for (lane, failed) in self.failed.iter().enumerate() {
            if *failed {
                tx.execute(
                    "UPDATE translation_jobs SET status='failed',issue='storage'
                     WHERE foreground=?1 AND status IN ('queued','running') AND owner=?2",
                    params![lane == 1, self.owner],
                )?;
            }
        }
        // An abruptly closed browser tab cannot send Dismiss. Expire only
        // settled foreground responses, never a request still in flight.
        for (id, view) in &self.views {
            if view.expired() {
                tx.execute(
                    "DELETE FROM translation_jobs WHERE id=?1 AND foreground=1
                     AND status NOT IN ('queued','running')",
                    [id],
                )?;
            }
        }
        let state = queue::snapshot(&tx, &self.owner, vec![])?;
        tx.commit()?;
        self.prune(&state);
        self.failed = [false; 2];
        Ok(())
    }

    fn authorize(
        &mut self,
        id: String,
        key: Arc<Zeroizing<String>>,
        trace: Option<&Trace>,
        invocation: Option<Invocation<'_>>,
    ) {
        if let Some(attempt) = invocation {
            self.invocations
                .insert(id.clone(), attempt.request_id.to_owned());
        } else {
            self.invocations.remove(&id);
        }
        if let Some(view) = self.views.get_mut(&id) {
            view.settled = None;
        }
        self.diagnostics.remove(&id);
        if let Some(previous) = self.permits.insert(
            id,
            Arc::new(Permit {
                key,
                cancelled: AtomicBool::new(false),
                trace: trace.map(|scope| QueuedTrace {
                    scope: scope.child(Layer::Worker, "translation"),
                    queued: Instant::now(),
                    dispatched: OnceLock::new(),
                }),
            }),
        ) {
            previous.cancelled.store(true, Ordering::Release);
        }
    }

    fn prune(&mut self, state: &State) {
        let records: HashMap<_, _> = state.tasks.iter().map(|t| (t.id.as_str(), t)).collect();
        self.invocations
            .retain(|id, _| records.contains_key(id.as_str()));
        self.diagnostics.retain(|id, _| {
            records
                .get(id.as_str())
                .is_some_and(|t| t.status == Status::Failed)
        });
        self.views.retain(|id, view| {
            let Some(task) = records.get(id.as_str()) else {
                return false;
            };
            if !matches!(task.status, Status::Running | Status::Queued) {
                view.settled.get_or_insert_with(Instant::now);
            }
            true
        });
        self.permits.retain(|id, permit| {
            let active = records
                .get(id.as_str())
                .is_some_and(|t| matches!(t.status, Status::Running | Status::Queued));
            if !active {
                permit.cancelled.store(true, Ordering::Release);
            }
            active
        });
    }

    fn attach_diagnostics(&self, state: &mut State) {
        if self.diagnostics.is_empty() {
            return;
        }
        for task in &mut state.tasks {
            if task.status == Status::Failed
                && let Some(diag) = self.diagnostics.get(&task.id)
            {
                task.http_status = diag.http_status;
                task.detail = diag.detail.clone();
            }
        }
    }
}

fn session(db: &str) -> Result<Shared, Issue> {
    static SESSIONS: OnceLock<Mutex<HashMap<PathBuf, Shared>>> = OnceLock::new();
    let path = std::fs::canonicalize(db).map_err(|_| Issue::Storage)?;
    let mut sessions = SESSIONS
        .get_or_init(Default::default)
        .lock()
        .map_err(|_| Issue::Storage)?;
    if let Some(value) = sessions.get(&path) {
        return Ok(value.clone());
    }
    if sessions.len() >= MAX_SESSIONS {
        sessions.retain(|_, entry| {
            Arc::strong_count(entry) > 1
                || entry.try_lock().map_or(true, |s| {
                    !s.permits.is_empty()
                        || s.views.values().any(|v| !v.expired())
                        || s.catalog.values().any(|v| v.valid())
                })
        });
    }
    if sessions.len() >= MAX_SESSIONS {
        return Err(Issue::Busy);
    }
    Ok(sessions.entry(path).or_default().clone())
}

fn access<T>(
    db: &str,
    action: impl FnOnce(&mut Connection, &Shared, &mut Session) -> Result<T, Issue>,
) -> Result<T, String> {
    let run = || {
        let mut library = SqliteLibrary::open(db).map_err(|_| Issue::Storage)?;
        let conn = library.connection();
        let shared = session(db)?;
        let mut local = shared.lock().map_err(|_| Issue::Storage)?;
        local.maintain(conn)?;
        action(conn, &shared, &mut local)
    };
    run().map_err(Issue::public)
}

fn secret(key: String) -> Result<Arc<Zeroizing<String>>, Issue> {
    let key = Zeroizing::new(key);
    if key.len() > 4096 || key.trim().chars().any(char::is_control) {
        return Err(Issue::Credentials);
    }
    Ok(Arc::new(key))
}

fn checked_id(value: Option<&str>) -> Result<&str, Issue> {
    value
        .filter(|id| id.len() == 32 && id.bytes().all(|c| c.is_ascii_hexdigit()))
        .ok_or(Issue::Rejected)
}

pub fn start(db: &str, request: Request) -> Result<State, String> {
    submit(db, request, None, None)
}

/// Submit one new background job. Never join or cancel a different client's task.
pub fn start_exclusive(
    db: &str,
    request: Request,
    replace_existing: bool,
) -> Result<State, String> {
    submit(db, request, Some(Exclusive::Single(replace_existing)), None)
}

#[derive(Clone, Copy)]
enum Exclusive<'a> {
    Single(bool),
    Following { job: &'a str, identity: &'a str },
}

fn submit(
    db: &str,
    mut request: Request,
    exclusive: Option<Exclusive<'_>>,
    invocation: Option<Invocation<'_>>,
) -> Result<State, String> {
    let key = secret(std::mem::take(&mut request.api_key)).map_err(Issue::public)?;
    let foreground = request.text.is_some();
    if !request.approved
        || (exclusive.is_some() && (foreground || request.chapter_indices.len() != 1))
        || request.book_id == 0
        || request.revision < 0
        || (foreground && request.chapter_indices.len() > 1)
        || (!foreground && request.chapter_indices.is_empty())
    {
        return Err(Issue::Rejected.public());
    }
    if request.chapter_indices.len() > MAX_TASKS {
        return Err(Issue::TooLarge.public());
    }
    if let Some(text) = &request.text {
        validate_input(text).map_err(Issue::public)?;
    }
    if !request.chapter_indices.is_empty() {
        translations::migrate(db).map_err(|_| Issue::Storage.public())?;
    }
    let trace = trace_scope::begin(db, Layer::Worker, "translation");
    access(db, |conn, shared, local| {
        if foreground && local.views.len() >= MAX_FOREGROUND {
            return Err(Issue::Busy);
        }
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if let Some(attempt) = invocation {
            attempt.check(local)?;
        }
        if let Some(mode) = exclusive {
            let replace = matches!(mode, Exclusive::Single(true));
            queue::exclusive_slot(&tx, request.book_id, request.chapter_indices[0], replace)?;
        }
        let submitted = queue::enqueue(&tx, &local.owner, &request)?;
        if exclusive.is_some() && submitted.added.len() != 1 {
            return Err(Issue::Busy);
        }
        if let Some(Exclusive::Following { job, identity }) = exclusive {
            following::authorize(&tx, local, job, identity, &submitted.added[0])?;
        }
        let mut state = queue::snapshot(&tx, &local.owner, submitted.ids)?;
        if !submitted.added.is_empty() && (foreground || !state.paused) {
            worker::launch(db, shared, local, foreground)?;
        }
        tx.commit()?;
        if let Some(Exclusive::Following { job, .. }) = exclusive
            && let Some(view) = local.views.get_mut(job)
        {
            // A cancellation or a deleted translation does not renew consent.
            view.queued_next = true;
        }
        for id in submitted.added {
            if foreground {
                let speech = if request.chapter_indices.is_empty() {
                    request.text.take()
                } else {
                    None
                };
                local.views.insert(
                    id.clone(),
                    Foreground {
                        speech,
                        ..Default::default()
                    },
                );
            }
            local.authorize(id, key.clone(), trace.as_ref(), invocation);
        }
        local.prune(&state);
        local.attach_diagnostics(&mut state);
        if let Some(attempt) = invocation {
            return attempt.acknowledge(conn, local, state);
        }
        Ok(state)
    })
}

pub fn inspect(
    db: &str,
    book_id: Option<u32>,
    chapter_index: Option<u32>,
    replace_existing: bool,
) -> Result<State, String> {
    let shared = session(db).map_err(Issue::public)?;
    let owner = shared
        .lock()
        .map_err(|_| Issue::Storage.public())?
        .owner
        .clone();
    // Keep typed queue outcomes separate from low-level SQLite failures.
    // The collection reader deliberately redacts arbitrary database errors.
    super::collection_page::read(db, |conn| {
        let slot = match (book_id, chapter_index) {
            (Some(book), Some(index)) if book > 0 => {
                queue::preview(conn, book, index, replace_existing).map(drop)
            }
            (None, None) => Ok(()),
            _ => Err(Issue::Rejected),
        };
        Ok(slot.and_then(|_| queue::snapshot(conn, &owner, vec![])))
    })?
    .map_err(Issue::public)
}

pub fn state(db: &str) -> Result<State, String> {
    access(db, |conn, _, local| {
        let tx = conn.transaction()?;
        let mut state = queue::snapshot(&tx, &local.owner, vec![])?;
        tx.commit()?;
        local.prune(&state);
        local.attach_diagnostics(&mut state);
        Ok(state)
    })
}

/// Remove only the settled background records the reader actually reviewed.
/// Skip general session maintenance here: expiring a foreground result or
/// settling an unrelated failed worker is outside this approval.
pub fn clear_reviewed(db: &str, tasks: Vec<Task>) -> Result<State, String> {
    let run = || {
        if tasks.is_empty() {
            return Err(Issue::Rejected);
        }
        if tasks.len() > MAX_TASKS {
            return Err(Issue::TooLarge);
        }
        let mut ids = HashSet::with_capacity(tasks.len());
        for task in &tasks {
            let id = checked_id(Some(&task.id))?;
            if task.foreground
                || matches!(task.status, Status::Queued | Status::Running)
                || task.issue == Some(Issue::Interrupted)
                || !ids.insert(id)
            {
                return Err(Issue::Rejected);
            }
        }
        let mut library = SqliteLibrary::open_existing(db).map_err(|_| Issue::Storage)?;
        let shared = session(db)?;
        let mut local = shared.lock().map_err(|_| Issue::Storage)?;
        let conn = library.connection();
        local.ensure_owner(conn)?;
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        queue::remove_reviewed(&tx, &tasks)?;
        let mut state = queue::snapshot(&tx, &local.owner, vec![])?;
        tx.commit()?;
        local.prune(&state);
        local.attach_diagnostics(&mut state);
        Ok(state)
    };
    run().map_err(Issue::public)
}

pub fn control(
    db: &str,
    action: Action,
    id: Option<String>,
    api_key: Option<String>,
) -> Result<State, String> {
    control_inner(db, action, id, api_key, None)
}

fn control_inner(
    db: &str,
    action: Action,
    id: Option<String>,
    api_key: Option<String>,
    invocation: Option<Invocation<'_>>,
) -> Result<State, String> {
    let key = secret(api_key.unwrap_or_default()).map_err(Issue::public)?;
    let trace = if action == Action::Retry {
        trace_scope::begin(db, Layer::Worker, "translation")
    } else {
        None
    };
    access(db, |conn, shared, local| {
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut retry = None;
        match action {
            Action::Pause | Action::Resume => {
                tx.execute(
                    "UPDATE translation_queue SET paused=?1 WHERE singleton=1",
                    [action == Action::Pause],
                )?;
            }
            Action::Clear => {
                tx.execute(
                    "DELETE FROM translation_jobs WHERE foreground=0 AND status NOT IN ('queued','running')",
                    [],
                )?;
            }
            Action::Cancel => {
                let id = checked_id(id.as_deref())?;
                queue::cancel(&tx, id, None)?;
            }
            Action::Dismiss => {
                let id = checked_id(id.as_deref())?;
                tx.execute(
                    "DELETE FROM translation_jobs WHERE id=?1 AND
                     (foreground=1 OR status NOT IN ('queued','running') OR owner<>?2)",
                    params![id, local.owner],
                )?;
            }
            Action::Retry => {
                let id = checked_id(id.as_deref())?;
                let speech = local.views.get(id).and_then(|v| v.speech.as_deref());
                if let Some(attempt) = invocation {
                    attempt.check(local)?;
                }
                let foreground = queue::retry(
                    &tx,
                    &local.owner,
                    id,
                    speech,
                    invocation.map(|a| a.replace_existing),
                )?;
                if foreground || !queue::paused(&tx)? {
                    worker::launch(db, shared, local, foreground)?;
                }
                retry = Some(id.to_owned());
            }
        }
        let submitted = if invocation.is_some() {
            retry.iter().cloned().collect()
        } else {
            vec![]
        };
        let mut state = queue::snapshot(&tx, &local.owner, submitted)?;
        if action == Action::Resume
            && state
                .tasks
                .iter()
                .any(|t| !t.foreground && t.status == Status::Queued)
        {
            worker::launch(db, shared, local, false)?;
        }
        tx.commit()?;
        if let Some(id) = retry {
            local.authorize(id, key, trace.as_ref(), invocation);
        }
        local.prune(&state);
        local.attach_diagnostics(&mut state);
        if let Some(attempt) = invocation {
            return attempt.acknowledge(conn, local, state);
        }
        Ok(state)
    })
}

pub fn result(db: &str, id: &str) -> Result<String, String> {
    let id = checked_id(Some(id)).map_err(Issue::public)?;
    access(db, |conn, _, local| {
        let job = queue::job(conn, id)?;
        if job.task.status != Status::Completed || !job.task.foreground {
            return Err(job.task.issue.unwrap_or(Issue::Busy));
        }
        local
            .views
            .get(id)
            .and_then(|view| view.result.clone())
            .ok_or(Issue::Interrupted)
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn abandoned_views_expire_only_after_their_task_settles() {
        let mut view = Foreground::default();
        assert!(!view.expired());
        let now = Instant::now();
        view.settled = Some(now);
        assert!(!view.expired());
        assert!(view.expired_at(now + RESULT_LIFETIME));
    }
}
