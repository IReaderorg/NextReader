//! Only active workers and short-lived native challenges live in memory.
//! Do not hold the registry across disk, SQLite, network or WASM operations.
use super::{STORAGE, worker::Task};
use crate::data::ownership;
use crate::domain::downloads::DownloadChallenge;
use std::collections::{HashMap, VecDeque};
use std::fs::{File, OpenOptions};
use std::path::PathBuf;
use std::sync::{Arc, Condvar, LazyLock, Mutex, MutexGuard, OnceLock, Weak, atomic::Ordering};
use std::time::{Duration, Instant};

const MAX_WORKERS: usize = 2;
const MAX_CHALLENGES: usize = 64;
const EXPIRES: Duration = Duration::from_secs(5 * 60);
static CHANGED: Condvar = Condvar::new();

#[derive(Default)]
struct Registry {
    next: u64,
    workers: HashMap<PathBuf, Worker>,
    pending: VecDeque<Pending>,
}

struct Worker {
    id: u64,
    dir: PathBuf,
    drains_foreground: bool,
    version: u64,
    task: Option<Arc<Task>>,
    last_rate: Option<ChapterRate>,
}

#[derive(Clone)]
pub(super) struct ChapterRate {
    pub book_id: u32,
    pub generation: String,
    pub bytes_per_second: u32,
}

pub(super) fn last_rate(db: &str) -> Option<ChapterRate> {
    let key = path(db);
    registry().workers.get(&key)?.last_rate.clone()
}

struct Pending {
    key: PathBuf,
    dir: PathBuf,
    challenge: DownloadChallenge,
    created: Instant,
}

fn registry() -> MutexGuard<'static, Registry> {
    static STATE: OnceLock<Mutex<Registry>> = OnceLock::new();
    STATE
        .get_or_init(Mutex::default)
        .lock()
        .unwrap_or_else(|e| e.into_inner())
}

fn path(value: &str) -> PathBuf {
    std::fs::canonicalize(value)
        .or_else(|_| std::path::absolute(value))
        .unwrap_or_else(|_| PathBuf::from(value))
}

// Distinct databases may share an app root. Keep a nonblocking, per-DB
// descriptor for the whole worker lifetime and let its own controls borrow it.
// No registry or SQLite lock is held during acquisition. Status never takes it.
pub(super) fn database(db: &str) -> Result<Arc<File>, String> {
    static CLAIMS: LazyLock<Mutex<HashMap<PathBuf, Weak<File>>>> = LazyLock::new(Mutex::default);
    let mut key = path(db).into_os_string();
    key.push(".downloads.lock");
    let key = PathBuf::from(key);
    let mut claims = CLAIMS.lock().map_err(|_| STORAGE)?;
    if let Some(current) = claims.get(&key).and_then(Weak::upgrade) {
        return Ok(current);
    }
    claims.retain(|_, file| file.strong_count() > 0);
    let file = ownership::open_single(&key, OpenOptions::new().read(true).write(true).create(true))
        .map_err(|_| STORAGE)?;
    file.try_lock().map_err(|error| match error {
        std::fs::TryLockError::WouldBlock => "downloads.busy",
        std::fs::TryLockError::Error(_) => STORAGE,
    })?;
    let guard = Arc::new(file);
    claims.insert(key, Arc::downgrade(&guard));
    Ok(guard)
}

pub(super) fn idle_after(db: &str, delay: Duration) -> bool {
    let key = path(db);
    let (state, _) = CHANGED
        .wait_timeout_while(registry(), delay, |state| state.workers.contains_key(&key))
        .unwrap_or_else(|e| e.into_inner());
    !state.workers.contains_key(&key)
}

pub(super) struct Lease {
    key: PathBuf,
    id: u64,
    _claim: Arc<File>,
    _profile: Option<Arc<File>>,
}

impl Lease {
    pub fn acquire(db: &str, dir: &str) -> Result<Option<Self>, String> {
        Self::claim(db, dir, true)
    }

    #[cfg(any(test, target_os = "android"))]
    pub fn acquire_step(db: &str, dir: &str) -> Result<Option<Self>, String> {
        Self::claim(db, dir, false)
    }

    fn claim(db: &str, dir: &str, drains_foreground: bool) -> Result<Option<Self>, String> {
        let profile = ownership::database(db).map_err(super::public_error)?;
        let claim = database(db)?;
        let key = path(db);
        let dir = path(dir);
        let mut state = registry();
        if let Some(active) = state.workers.get_mut(&key) {
            // Only a drain loops back to observe a foreground nudge. An OS
            // step can still own the socket after opt-out and must never
            // accept work for a different owner. Surface retry to the UI.
            if active.dir != dir || (drains_foreground && !active.drains_foreground) {
                return Err("downloads.busy".into());
            }
            if drains_foreground {
                active.version = active.version.wrapping_add(1);
                CHANGED.notify_all();
            }
            return Ok(None);
        }
        if state.workers.len() >= MAX_WORKERS {
            return Err("downloads.busy".into());
        }
        state.next = state.next.wrapping_add(1);
        let id = state.next;
        state.workers.insert(
            key.clone(),
            Worker {
                id,
                dir,
                drains_foreground,
                version: 0,
                task: None,
                last_rate: None,
            },
        );
        Ok(Some(Self {
            key,
            id,
            _claim: claim,
            _profile: profile,
        }))
    }

    pub fn version(&self) -> u64 {
        registry().workers[&self.key].version
    }

    // A caller can enqueue while the worker is reading the last empty result.
    // Check its wakeup and relinquish the slot in the same critical section.
    pub fn finish_if_idle(&self, version: u64) -> bool {
        let mut state = registry();
        if state.workers[&self.key].version != version {
            return false;
        }
        state.workers.remove(&self.key);
        CHANGED.notify_all();
        true
    }

    pub fn begin(&self, task: &Arc<Task>) -> Result<(), String> {
        let mut state = registry();
        let active = state.workers.get_mut(&self.key).ok_or(STORAGE)?;
        active.task = Some(Arc::clone(task));
        Ok(())
    }

    // Retain a single sample per live worker. Keep source URLs,
    // chapter contents and the attempt token out of the rate sample.
    pub fn remember_rate(&self, task: &Task, bytes_per_second: Option<u32>) {
        let mut state = registry();
        if let Some(worker) = state.workers.get_mut(&self.key)
            && worker.id == self.id
        {
            worker.last_rate = bytes_per_second.map(|bytes_per_second| ChapterRate {
                book_id: task.book_id,
                generation: task.generation.clone(),
                bytes_per_second,
            });
        }
    }

    pub fn wait(&self, version: u64, delay: Duration) {
        let _wait = CHANGED.wait_timeout_while(registry(), delay, |state| {
            let active = &state.workers[&self.key];
            active.version == version
                && !active
                    .task
                    .as_ref()
                    .is_some_and(|t| t.cancelled.load(Ordering::Relaxed))
        });
    }

    pub fn publish(&self, challenge: DownloadChallenge) {
        let mut state = registry();
        let dir = state.workers[&self.key].dir.clone();
        state.pending.retain(|p| {
            p.created.elapsed() < EXPIRES
                && (p.key != self.key || p.challenge.book_id != challenge.book_id)
        });
        if state.pending.len() == MAX_CHALLENGES {
            state.pending.pop_front();
        }
        state.pending.push_back(Pending {
            key: self.key.clone(),
            dir,
            challenge,
            created: Instant::now(),
        });
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        let mut state = registry();
        if state
            .workers
            .get(&self.key)
            .is_some_and(|w| w.id == self.id)
        {
            state.workers.remove(&self.key);
            CHANGED.notify_all();
        }
    }
}

pub(super) fn notify(db: &str) {
    let key = path(db);
    let task = {
        let mut state = registry();
        let Some(active) = state.workers.get_mut(&key) else {
            return;
        };
        active.version = active.version.wrapping_add(1);
        CHANGED.notify_all();
        active.task.clone()
    };
    if let Some(task) = task
        && matches!(task.pending(db), Ok(false))
    {
        task.cancelled.store(true, Ordering::Relaxed);
    }
}

pub(super) fn release(db: &str) {
    let key = path(db);
    let mut state = registry();
    if !state.workers.contains_key(&key) {
        state.pending.retain(|p| p.key != key);
    }
}

pub(super) fn challenge(db: &str, jobs: &[(u32, String)]) -> Option<DownloadChallenge> {
    if jobs.is_empty() {
        return None;
    }
    let key = path(db);
    let mut state = registry();
    state.pending.retain(|p| p.created.elapsed() < EXPIRES);
    state
        .pending
        .iter()
        .find(|p| {
            p.key == key
                && jobs
                    .iter()
                    .any(|(id, token)| *id == p.challenge.book_id && *token == p.challenge.token)
        })
        .map(|p| p.challenge.clone())
}

pub(in crate::data) fn source_changed(dir: &str, id: &str) {
    let root = path(dir);
    let mut state = registry();
    state
        .pending
        .retain(|p| p.dir != root || p.challenge.source_id != id);
    for worker in state.workers.values_mut() {
        if worker.dir == root
            && let Some(task) = worker.task.as_ref()
            && task.source_id == id
        {
            task.cancelled.store(true, Ordering::Relaxed);
        }
    }
    CHANGED.notify_all();
}

#[cfg(test)]
pub(super) fn is_live(db: &str) -> bool {
    let file = path(db);
    let state = registry();
    state.workers.contains_key(&file) || state.pending.iter().any(|p| p.key == file)
}
