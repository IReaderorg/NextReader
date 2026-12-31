//! Process-local cancellation for foreground requests. Jobs from all source
//! operations share one limit. No raw search terms or work URLs are retained.
use super::{WasmSourceSelection, sha256_hex};
use std::{
    collections::VecDeque,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

const STALE: &str = "source.stale";
const INVALID: &str = "source.invalid";
const CANCELLED: &str = "source.cancelled";

pub(super) fn operation(
    dir: &str,
    selection: &WasmSourceSelection,
    id: &str,
) -> Result<String, String> {
    if !(1..=96).contains(&id.len())
        || !id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_'))
    {
        return Err(INVALID.into());
    }
    Ok(sha256_hex(
        &serde_json::to_vec(&(dir, selection, id)).map_err(|_| INVALID)?,
    ))
}

struct Scope {
    profile: String,
    owner: String,
    extractors: Vec<String>,
}

struct Active {
    key: String,
    stop: Arc<AtomicBool>,
    source: Option<Scope>,
}

struct Running {
    jobs: Vec<Active>,
    cancelled: VecDeque<(String, Instant)>,
}

static RUNNING: Mutex<Running> = Mutex::new(Running {
    jobs: Vec::new(),
    cancelled: VecDeque::new(),
});

pub(in crate::data) struct Job(pub Arc<AtomicBool>);

impl Job {
    pub fn start(
        dir: &str,
        selection: &WasmSourceSelection,
        operation_id: &str,
    ) -> Result<Self, String> {
        let key = operation(dir, selection, operation_id)?;
        Self::start_source(dir, &selection.source_id, key)
    }

    /// Catalog callers have no operation ID. Give each invocation its own
    /// lifetime while still letting profile pause and source revocation stop it.
    pub(super) fn start_catalog(dir: &str, source_id: &str) -> Result<Self, String> {
        let mut nonce = [0; 16];
        getrandom::fill(&mut nonce).map_err(|_| STALE)?;
        Self::start_source(dir, source_id, sha256_hex(&nonce))
    }

    fn start_source(dir: &str, source_id: &str, key: String) -> Result<Self, String> {
        Self::register(
            key,
            Some(Scope {
                profile: sha256_hex(dir.as_bytes()),
                owner: sha256_hex(source_id.as_bytes()),
                extractors: Vec::new(),
            }),
        )
    }

    /// The caller has already derived an opaque key bound to its session.
    pub(in crate::data) fn start_scoped(key: String) -> Result<Self, String> {
        Self::register(key, None)
    }

    fn register(key: String, source: Option<Scope>) -> Result<Self, String> {
        let mut running = RUNNING.lock().map_err(|_| STALE)?;
        running
            .cancelled
            .retain(|(_, at)| at.elapsed() < Duration::from_secs(30));
        if running.cancelled.iter().any(|(id, _)| id == &key) {
            return Err(CANCELLED.into());
        }
        if running.jobs.iter().any(|job| job.key == key) {
            return Err("source.conflict".into());
        }
        if running.jobs.len() >= 256 {
            return Err("source.rate_limited".into());
        }
        let flag = Arc::new(AtomicBool::new(false));
        running.jobs.push(Active {
            key,
            stop: Arc::clone(&flag),
            source,
        });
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
            running.jobs.retain(|job| !Arc::ptr_eq(&job.stop, &self.0));
        }
    }
}

/// Called before rechecking the selected provider and starting extraction.
/// Non-video operations retain their single-extractor limit.
pub(super) fn using_extractor(stop: &Arc<AtomicBool>, id: &str) -> Result<(), String> {
    register_extractor(stop, id, 1)
}

pub(super) fn using_video_extractor(stop: &Arc<AtomicBool>, id: &str) -> Result<(), String> {
    register_extractor(stop, id, omnira_source_host::dependencies::MAX_EXTRACTORS)
}

fn register_extractor(stop: &Arc<AtomicBool>, id: &str, limit: usize) -> Result<(), String> {
    let digest = sha256_hex(id.as_bytes());
    let mut running = RUNNING.lock().map_err(|_| STALE)?;
    let scope = running
        .jobs
        .iter_mut()
        .find(|job| Arc::ptr_eq(stop, &job.stop))
        .and_then(|job| job.source.as_mut())
        .ok_or(STALE)?;
    if stop.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    if digest != scope.owner && !scope.extractors.contains(&digest) {
        if scope.extractors.len() >= limit {
            return Err(STALE.into());
        }
        scope.extractors.push(digest);
    }
    Ok(())
}

/// Stop in-flight source requests before evicting their results. Operations
/// using the shared worker limit without a source (fonts, OPDS, etc.) survive.
pub(super) fn cancel_for(dir: &str, id: Option<&str>) {
    let profile = sha256_hex(dir.as_bytes());
    let source = id.map(|id| sha256_hex(id.as_bytes()));
    let running = RUNNING.lock().unwrap_or_else(|err| err.into_inner());
    for job in &running.jobs {
        if let Some(scope) = &job.source
            && scope.profile == profile
            && source
                .as_ref()
                .is_none_or(|id| &scope.owner == id || scope.extractors.contains(id))
        {
            job.stop.store(true, Ordering::Release);
        }
    }
}

pub(in crate::data) fn cancel(
    dir: &str,
    selection: &WasmSourceSelection,
    operation_id: &str,
) -> Result<(), String> {
    cancel_scoped(operation(dir, selection, operation_id)?)
}

pub(in crate::data) fn cancel_scoped(key: String) -> Result<(), String> {
    let mut running = RUNNING.lock().map_err(|_| STALE)?;
    if let Some(job) = running.jobs.iter().find(|job| job.key == key) {
        job.stop.store(true, Ordering::Release);
    } else {
        // A cancellation can reach the server before its request.
        if running.cancelled.len() >= 64 {
            running.cancelled.pop_front();
        }
        running.cancelled.push_back((key, Instant::now()));
    }
    Ok(())
}
