//! Process-local cancellation for foreground requests. Jobs from all source
//! operations share one limit. No raw search terms or work URLs are retained.
use super::{WasmSourceSelection, sha256_hex};
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex, atomic::{AtomicBool, Ordering}},
    time::{Duration, Instant},
};

const STALE: &str = "source.stale";
const INVALID: &str = "source.invalid";
const CANCELLED: &str = "source.cancelled";

pub(super) fn operation(dir: &str, selection: &WasmSourceSelection, id: &str) -> Result<String, String> {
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

pub(in crate::data) struct Job(pub Arc<AtomicBool>);

impl Job {
    pub fn start(
        dir: &str, selection: &WasmSourceSelection, operation_id: &str,
    ) -> Result<Self, String> {
        Self::start_scoped(operation(dir, selection, operation_id)?)
    }

    /// The caller has already derived an opaque key bound to its session.
    pub(in crate::data) fn start_scoped(key: String) -> Result<Self, String> {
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

pub(in crate::data) fn cancel(
    dir: &str, selection: &WasmSourceSelection, operation_id: &str,
) -> Result<(), String> {
    cancel_scoped(operation(dir, selection, operation_id)?)
}

pub(in crate::data) fn cancel_scoped(key: String) -> Result<(), String> {
    let mut running = RUNNING.lock().map_err(|_| STALE)?;
    if let Some((_, flag)) = running.jobs.iter().find(|(id, _)| id == &key) {
        flag.store(true, Ordering::Release);
    } else {
        // A cancellation can reach the server before its request.
        if running.cancelled.len() >= 64 {
            running.cancelled.pop_front();
        }
        running.cancelled.push_back((key, Instant::now()));
    }
    Ok(())
}

