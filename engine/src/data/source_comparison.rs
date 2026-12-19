//! Short-lived comparisons shared by the native and HTTP transports.
//! Only selected installation identities are eligible to see the query.
mod runtime;
#[cfg(test)]
mod tests;

use super::wasm_sources;
use crate::domain::{
    linked::valid_title,
    source_comparison::{
        ComparisonChallenge, ComparisonEntry, ComparisonSource, SourceComparison, TitleQuery, rank,
    },
};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use nextreader_source_host::repository::is_valid_source_id;
use std::{
    collections::{HashMap, HashSet, VecDeque},
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};

const MAX_SOURCES: usize = 128;
const WORKERS: usize = 3;
const MAX_JOBS: usize = 3;
const IDLE_TIMEOUT: Duration = Duration::from_secs(3 * 60);
const INVALID: &str = "comparison.invalid";
const STALE: &str = "comparison.stale";
const BUSY: &str = "comparison.busy";
const FAILED: &str = "comparison.failed";

static JOBS: Mutex<Vec<Arc<Job>>> = Mutex::new(Vec::new());

fn token() -> Result<String, String> {
    let mut bytes = [0; 24];
    getrandom::fill(&mut bytes).map_err(|_| FAILED)?;
    Ok(URL_SAFE_NO_PAD.encode(bytes))
}

struct ApprovedOrigins {
    adult: bool,
    network: Vec<String>,
    covers: Vec<String>,
}

struct Job {
    // Keep approval stable from selection through guest dispatch, verification
    // and publication, even if another installation has the same digest.
    approvals: HashMap<String, ApprovedOrigins>,
    terminal: bool,
    id: String,
    dir: String,
    query: String,
    title: TitleQuery,
    sources: Vec<ComparisonSource>,
    current: Option<String>,
    cancelled: Arc<AtomicBool>,
    progress: Mutex<Progress>,
}

struct Progress {
    touched: Instant,
    next: usize,
    done: u32,
    entries: Vec<ComparisonEntry>,
    unavailable: Vec<String>,
    pending: VecDeque<(ComparisonChallenge, mpsc::Sender<bool>)>,
}

impl Job {
    fn new(
        dir: &str,
        query: &str,
        sources: Vec<ComparisonSource>,
        current: Option<String>,
    ) -> Result<Self, String> {
        let mut ids = HashSet::new();
        if !valid_title(query)
            || current.as_ref().is_some_and(|id| id.len() > 4096)
            || sources.len() > MAX_SOURCES
            || sources.iter().any(|source| {
                !is_valid_source_id(&source.id)
                    || !ids.insert(&source.id)
                    || source.sha256.len() != 64
                    || !source
                        .sha256
                        .bytes()
                        .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
            })
        {
            return Err(INVALID.into());
        }
        Ok(Self {
            approvals: HashMap::new(),
            terminal: false,
            id: token()?,
            dir: dir.into(),
            query: query.trim().into(),
            title: TitleQuery::new(query),
            sources,
            current,
            cancelled: Arc::default(),
            progress: Mutex::new(Progress {
                touched: Instant::now(),
                next: 0,
                done: 0,
                entries: Vec::new(),
                unavailable: Vec::new(),
                pending: VecDeque::new(),
            }),
        })
    }

    fn terminal(
        dir: &str,
        query: &str,
        selected: Vec<wasm_sources::WasmInstalledSource>,
    ) -> Result<Self, String> {
        if selected.is_empty() || selected.len() > MAX_SOURCES {
            return Err(INVALID.into());
        }
        let mut sources = Vec::with_capacity(selected.len());
        for row in &selected {
            if !row.enabled || row.nsfw || row.approved_origins.is_empty() {
                return Err("source.permission".into());
            }
            sources.push(ComparisonSource {
                id: row.id.clone(),
                sha256: row.sha256.clone(),
            });
        }
        let mut job = Self::new(dir, query, sources, None)?;
        job.terminal = true;
        job.bind(selected);
        Ok(job)
    }

    fn bind(&mut self, installed: Vec<wasm_sources::WasmInstalledSource>) {
        let selected = self
            .sources
            .iter()
            .map(|s| (s.id.as_str(), s.sha256.as_str()))
            .collect::<HashSet<_>>();
        let mut approvals = HashMap::new();
        for row in installed {
            if row.enabled && selected.contains(&(row.id.as_str(), row.sha256.as_str())) {
                approvals.insert(
                    row.id,
                    ApprovedOrigins {
                        adult: row.nsfw,
                        network: row.approved_origins,
                        covers: row.cover_origins,
                    },
                );
            }
        }
        self.approvals = approvals;
    }

    fn adult(&self, id: &str) -> bool {
        self.approvals.get(id).is_some_and(|grant| grant.adult)
    }

    fn approved(&self, id: &str, origins: &[String], covers: &[String]) -> bool {
        self.approvals.get(id).is_some_and(|grant| {
            grant.network.as_slice() == origins && grant.covers.as_slice() == covers
        })
    }

    fn progress(&self) -> MutexGuard<'_, Progress> {
        self.progress.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn active(&self) -> bool {
        !self.cancelled.load(Ordering::Relaxed) && self.progress().touched.elapsed() < IDLE_TIMEOUT
    }

    fn stop(&self) {
        self.cancelled.store(true, Ordering::Relaxed);
        // Disconnect waiting workers, including queued native verifications.
        self.progress().pending.clear();
    }

    fn verify(&self, source_id: &str, marker: String) -> bool {
        let Ok(id) = token() else { return false };
        let (sender, receiver) = mpsc::channel();
        {
            let mut state = self.progress();
            if self.cancelled.load(Ordering::Relaxed) {
                return false;
            }
            state.pending.push_back((
                ComparisonChallenge {
                    id: id.clone(),
                    source_id: source_id.into(),
                    marker,
                },
                sender,
            ));
        }
        // At most one outstanding verification per worker. No registry,
        // installation or progress lock is held while a human responds.
        match receiver.recv_timeout(IDLE_TIMEOUT) {
            Ok(verified) => verified,
            Err(_) => {
                self.progress()
                    .pending
                    .retain(|(challenge, _)| challenge.id != id);
                false
            }
        }
    }

    fn run(&self, compare: impl Fn(&ComparisonSource) -> Result<Option<ComparisonEntry>, ()>) {
        while self.active() {
            let source = {
                let mut state = self.progress();
                let Some(source) = self.sources.get(state.next) else {
                    break;
                };
                state.next += 1;
                source
            };
            let result = compare(source);
            let mut state = self.progress();
            match result {
                Ok(Some(item)) => state.entries.push(item),
                Ok(None) => {}
                Err(()) => state.unavailable.push(source.id.clone()),
            }
            state.done += 1;
            if state.done as usize == self.sources.len() {
                rank(&mut state.entries);
                state.unavailable.sort_unstable();
            }
        }
    }

    fn snapshot(&self, reply: Option<(String, bool)>) -> Result<SourceComparison, String> {
        let mut state = self.progress();
        if self.cancelled.load(Ordering::Relaxed) || state.touched.elapsed() >= IDLE_TIMEOUT {
            return Err(STALE.into());
        }
        if let Some((id, approved)) = reply {
            if state.pending.front().is_none_or(|(c, _)| c.id != id) {
                return Err(STALE.into());
            }
            if let Some((_, sender)) = state.pending.pop_front() {
                sender.send(approved).map_err(|_| STALE)?;
            }
        }
        state.touched = Instant::now();
        let finished = state.done as usize == self.sources.len();
        Ok(SourceComparison {
            done: state.done,
            total: self.sources.len() as u32,
            finished,
            entries: if finished {
                state.entries.clone()
            } else {
                Vec::new()
            },
            unavailable: if finished {
                state.unavailable.clone()
            } else {
                Vec::new()
            },
            challenge: state
                .pending
                .front()
                .map(|(challenge, _)| challenge.clone()),
        })
    }
}

fn jobs() -> MutexGuard<'static, Vec<Arc<Job>>> {
    let mut jobs = JOBS.lock().unwrap_or_else(|e| e.into_inner());
    jobs.retain(|job| {
        if job.active() {
            return true;
        }
        job.stop();
        // A cancelled in-flight HTTP request may still be unwinding. It
        // counts against capacity until the last worker has actually exited.
        Arc::strong_count(job) > 1
    });
    jobs
}

pub fn start(
    dir: &str,
    query: &str,
    sources: Vec<ComparisonSource>,
    current_source_id: Option<String>,
) -> Result<String, String> {
    let mut job = Job::new(dir, query, sources, current_source_id)?;
    {
        let _guard = wasm_sources::source_guard();
        job.bind(wasm_sources::list_sources(dir).map_err(|_| FAILED)?);
    }
    launch(job)
}

pub fn start_terminal(
    dir: &str,
    query: &str,
    selected: Vec<wasm_sources::WasmInstalledSource>,
) -> Result<String, String> {
    launch(Job::terminal(dir, query, selected)?)
}

fn launch(job: Job) -> Result<String, String> {
    let job = Arc::new(job);
    {
        let mut jobs = jobs();
        if jobs.len() >= MAX_JOBS {
            return Err(BUSY.into());
        }
        jobs.push(job.clone());
    }
    for _ in 0..job.sources.len().min(WORKERS) {
        let worker = job.clone();
        if thread::Builder::new()
            .name("source-comparison".into())
            .spawn(move || worker.run(|source| runtime::compare(&worker, source)))
            .is_err()
        {
            job.stop();
            return Err(BUSY.into());
        }
    }
    Ok(job.id.clone())
}

pub fn poll(
    dir: &str,
    token: &str,
    challenge_id: Option<String>,
    verified: Option<bool>,
) -> Result<SourceComparison, String> {
    if challenge_id.is_some() != verified.is_some() {
        return Err(INVALID.into());
    }
    let job = lookup(dir, token, false).ok_or(STALE)?;
    snapshot(&job, challenge_id.zip(verified))
}

pub fn poll_terminal(dir: &str, token: &str) -> Result<SourceComparison, String> {
    let job = lookup(dir, token, true).ok_or(STALE)?;
    let state = snapshot(&job, None)?;
    if state.challenge.is_some() {
        return Err("catalog.verification".into());
    }
    Ok(state)
}

fn lookup(dir: &str, token: &str, terminal: bool) -> Option<Arc<Job>> {
    jobs()
        .iter()
        .find(|job| job.dir == dir && job.id == token && job.terminal == terminal)
        .cloned()
}

fn snapshot(job: &Job, reply: Option<(String, bool)>) -> Result<SourceComparison, String> {
    let mut state = job.snapshot(reply)?;
    // A fast source can be removed or replaced while other sources finish.
    // Reauthorize before revealing matches or asking for verification.
    if !state.entries.is_empty() || state.challenge.is_some() {
        let _guard = wasm_sources::source_guard();
        let installed = wasm_sources::list_sources(&job.dir).map_err(|_| FAILED)?;
        let valid = |id: &str| {
            job.sources.iter().any(|source| {
                source.id == id
                    && installed.iter().any(|row| {
                        row.enabled
                            && row.id == id
                            && row.sha256 == source.sha256
                            && job.adult(id) == row.nsfw
                            && job.approved(id, &row.approved_origins, &row.cover_origins)
                    })
            })
        };
        state.entries.retain(|entry| {
            if valid(&entry.source_id) {
                true
            } else {
                state.unavailable.push(entry.source_id.clone());
                false
            }
        });
        if let Some(challenge) = &state.challenge
            && !valid(&challenge.source_id)
        {
            job.snapshot(Some((challenge.id.clone(), false)))?;
            state.challenge = None;
        }
    }
    Ok(state)
}

pub fn cancel(dir: &str, token: &str) -> Result<(), String> {
    if let Some(job) = lookup(dir, token, false) {
        job.stop();
    }
    Ok(())
}

pub fn cancel_terminal(dir: &str, token: &str) {
    if let Some(job) = lookup(dir, token, true) {
        job.stop();
    }
}
