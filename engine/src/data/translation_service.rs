//! Translation coordinator. Each open library has one foreground worker and
//! one sequential background worker. Keep process-only data separate from
//! resumable work. A database transaction never spans a provider request.
mod provider;
mod queue;
mod worker;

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
    collections::HashMap,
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

#[derive(Default)]
struct Session {
    owner: String,
    active: [bool; 2],
    failed: [bool; 2],
    permits: HashMap<String, Arc<Permit>>,
    views: HashMap<String, Foreground>,
}

type Shared = Arc<Mutex<Session>>;

impl Session {
    fn maintain(&mut self, conn: &mut Connection) -> Result<(), Issue> {
        if self.owner.is_empty() {
            self.owner =
                conn.query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))?;
        }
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

    fn authorize(&mut self, id: String, key: Arc<Zeroizing<String>>, trace: Option<&Trace>) {
        if let Some(view) = self.views.get_mut(&id) {
            view.settled = None;
        }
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
                    !s.permits.is_empty() || s.views.values().any(|v| !v.expired())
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

pub fn start(db: &str, mut request: Request) -> Result<State, String> {
    let key = secret(std::mem::take(&mut request.api_key)).map_err(Issue::public)?;
    let foreground = request.text.is_some();
    if !request.approved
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
        let submitted = queue::enqueue(&tx, &local.owner, &request)?;
        let state = queue::snapshot(&tx, &local.owner, submitted.ids)?;
        if !submitted.added.is_empty() && (foreground || !state.paused) {
            worker::launch(db, shared, local, foreground)?;
        }
        tx.commit()?;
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
            local.authorize(id, key.clone(), trace.as_ref());
        }
        local.prune(&state);
        Ok(state)
    })
}

pub fn state(db: &str) -> Result<State, String> {
    access(db, |conn, _, local| {
        let tx = conn.transaction()?;
        let state = queue::snapshot(&tx, &local.owner, vec![])?;
        tx.commit()?;
        local.prune(&state);
        Ok(state)
    })
}

pub fn control(
    db: &str,
    action: Action,
    id: Option<String>,
    api_key: Option<String>,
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
                tx.execute(
                    "UPDATE translation_jobs SET status='cancelled',issue='cancelled'
                     WHERE id=?1 AND status IN ('queued','running')",
                    [id],
                )?;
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
                let foreground = queue::retry(&tx, &local.owner, id, speech)?;
                if foreground || !queue::paused(&tx)? {
                    worker::launch(db, shared, local, foreground)?;
                }
                retry = Some(id.to_owned());
            }
        }
        let state = queue::snapshot(&tx, &local.owner, vec![])?;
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
            local.authorize(id, key, trace.as_ref());
        }
        local.prune(&state);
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
