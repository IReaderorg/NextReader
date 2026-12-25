//! Cancellation and continuation handles stay local to the current process.
//! Keep only bounded identifiers. Never store a user's query or book URL.
use super::{CANCELLED, INVALID, STALE, WasmSourceSelection, sha256_hex};
use nextreader_source_host::discovery::Query;
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex, atomic::{AtomicBool, Ordering}},
    time::{Duration, Instant},
};

const LIMIT: &str = "source.limit";

fn operation(dir: &str, selection: &WasmSourceSelection, id: &str) -> Result<String, String> {
    if !(1..=96).contains(&id.len()) || !id.bytes().all(|c| {
        c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_')
    }) {
        return Err(INVALID.into());
    }
    Ok(sha256_hex(&serde_json::to_vec(&(dir, selection, id)).map_err(|_| INVALID)?))
}

struct Running {
    jobs: Vec<(String, Arc<AtomicBool>)>,
    cancelled: VecDeque<(String, Instant)>,
}

static RUNNING: Mutex<Running> = Mutex::new(Running {
    jobs: Vec::new(),
    cancelled: VecDeque::new(),
});

pub(super) struct Job(pub Arc<AtomicBool>);

impl Job {
    pub fn start(
        dir: &str, selection: &WasmSourceSelection, operation_id: &str,
    ) -> Result<Self, String> {
        let key = operation(dir, selection, operation_id)?;
        let mut running = RUNNING.lock().map_err(|_| STALE)?;
        running.cancelled.retain(|(_, at)| at.elapsed() < Duration::from_secs(30));
        if running.cancelled.iter().any(|(id, _)| id == &key) {
            return Err(CANCELLED.into());
        }
        if running.jobs.iter().any(|(id, _)| id == &key) {
            return Err("source.conflict".into());
        }
        if running.jobs.len() >= 4 {
            return Err("source.rate_limited".into());
        }
        let flag = Arc::new(AtomicBool::new(false));
        running.jobs.push((key, Arc::clone(&flag)));
        Ok(Self(flag))
    }

    pub fn current(&self) -> Result<(), String> {
        if self.0.load(Ordering::Acquire) {
            return Err(CANCELLED.into());
        }
        Ok(())
    }
}

impl Drop for Job {
    fn drop(&mut self) {
        if let Ok(mut running) = RUNNING.lock() {
            running.jobs.retain(|(_, flag)| !Arc::ptr_eq(flag, &self.0));
        }
    }
}

pub(super) fn cancel(
    dir: &str, selection: &WasmSourceSelection, operation_id: &str,
) -> Result<(), String> {
    let key = operation(dir, selection, operation_id)?;
    let mut running = RUNNING.lock().map_err(|_| STALE)?;
    if let Some((_, flag)) = running.jobs.iter().find(|(id, _)| id == &key) {
        flag.store(true, Ordering::Release);
    } else {
        // A superseding keystroke can reach the server before its query.
        if running.cancelled.len() >= 64 {
            running.cancelled.pop_front();
        }
        running.cancelled.push_back((key, Instant::now()));
    }
    Ok(())
}

struct Cursor {
    id: String,
    binding: String,
    revision: String,
    value: String,
    visited: Vec<String>,
    issued: Instant,
}

static CURSORS: Mutex<VecDeque<Cursor>> = Mutex::new(VecDeque::new());

pub(super) struct Continuation {
    binding: String,
    visited: Vec<String>,
}

impl Continuation {
    /// Resolve a UI receipt only after validating the query's fields against
    /// the current schema. A change to filters, work or profile starts over.
    pub fn begin(
        dir: &str,
        selection: &WasmSourceSelection,
        query: &mut Query,
        revision: impl FnOnce() -> Result<String, String>,
    ) -> Result<Self, String> {
        let token = query.cursor.take();
        let binding = sha256_hex(&serde_json::to_vec(&(dir, selection, &*query)).map_err(|_| INVALID)?);
        let mut visited = Vec::new();
        if let Some(id) = token {
            let revision = revision()?;
            let mut cursors = CURSORS.lock().map_err(|_| STALE)?;
            cursors.retain(|c| c.issued.elapsed() < Duration::from_secs(600));
            let cursor = cursors.iter().find(|c| c.id == id && c.binding == binding
                && c.revision == revision).ok_or(STALE)?;
            query.cursor = Some(cursor.value.clone());
            visited.clone_from(&cursor.visited);
        }
        Ok(Self { binding, visited })
    }

    pub fn issue(mut self, value: String, revision: String) -> Result<String, String> {
        if self.visited.len() >= 32 {
            return Err(LIMIT.into());
        }
        let fingerprint = sha256_hex(value.as_bytes());
        if self.visited.contains(&fingerprint) {
            return Err("source.invalid_response".into());
        }
        self.visited.push(fingerprint);
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).map_err(|_| STALE)?;
        let id = sha256_hex(&nonce);
        let mut cursors = CURSORS.lock().map_err(|_| STALE)?;
        if cursors.len() >= 64 {
            cursors.pop_front();
        }
        cursors.push_back(Cursor {
            id: id.clone(), binding: self.binding, revision, value,
            visited: self.visited, issued: Instant::now(),
        });
        Ok(id)
    }
}
