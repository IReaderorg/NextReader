//! Admission and storage are process-wide. The first two owners do the work
//! on their existing bridge threads. Identical callers share a result.
use super::{Key, Request, UNAVAILABLE};
use crate::data::{
    telemetry::{Layer, Metrics},
    trace_scope,
};
use std::collections::VecDeque;
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

#[cfg(test)]
mod tests;

const ACTIVE: usize = 2;
const WAITING: usize = 32;
const MAX_ENTRIES: usize = 48;
const MAX_BYTES: usize = 4 * 1024 * 1024;
const MAX_THUMBNAIL: usize = 1024 * 1024;
const LIFETIME: Duration = Duration::from_secs(300);
const MAX_WAIT: Duration = Duration::from_secs(12);

type Outcome = Result<Option<Arc<[u8]>>, &'static str>;

struct Stored {
    key: Key,
    bytes: Arc<[u8]>,
    created: Instant,
}

struct Job {
    key: Key,
    result: OnceLock<Outcome>,
}

#[derive(Default)]
struct State {
    ready: VecDeque<Stored>,
    jobs: VecDeque<Arc<Job>>,
    clients: usize,
}

impl State {
    fn get(&mut self, key: &Key, now: Instant) -> Option<Arc<[u8]>> {
        self.ready
            .retain(|entry| now.saturating_duration_since(entry.created) < LIFETIME);
        let index = self.ready.iter().position(|entry| entry.key == *key)?;
        let hit = self.ready.remove(index)?;
        let bytes = hit.bytes.clone();
        self.ready.push_back(hit);
        Some(bytes)
    }

    fn keep(&mut self, key: Key, bytes: Arc<[u8]>, created: Instant) {
        let mut size = self
            .ready
            .iter()
            .map(|entry| entry.bytes.len())
            .sum::<usize>();
        while self.ready.len() >= MAX_ENTRIES || size + bytes.len() > MAX_BYTES {
            let Some(entry) = self.ready.pop_front() else {
                return;
            };
            size -= entry.bytes.len();
        }
        self.ready.push_back(Stored {
            key,
            bytes,
            created,
        });
    }

    fn remove(&mut self, job: &Arc<Job>) {
        self.jobs.retain(|entry| !Arc::ptr_eq(entry, job));
    }
}

#[derive(Default)]
pub(super) struct Cache {
    state: Mutex<State>,
    changed: Condvar,
}

// Drop after releasing any cache guard, including on an aborted operation.
struct Client<'a> {
    cache: &'a Cache,
    owner: Option<Arc<Job>>,
}

impl Drop for Client<'_> {
    fn drop(&mut self) {
        let mut state = self.cache.lock();
        state.clients -= 1;
        if let Some(job) = &self.owner {
            let _ = job.result.set(Err(UNAVAILABLE));
            state.remove(job);
            self.cache.changed.notify_all();
        }
    }
}

impl Cache {
    pub(super) fn library_bytes(&self, library: &str, clear: bool) -> u32 {
        let mut state = self.lock();
        let now = Instant::now();
        let mut bytes = 0;
        state.ready.retain(|entry| {
            if now.saturating_duration_since(entry.created) >= LIFETIME {
                return false;
            }
            if entry.key.library != library {
                return true;
            }
            bytes += entry.bytes.len();
            !clear
        });
        if clear {
            // In-flight owners cannot repopulate the cache on completion.
            for job in &state.jobs {
                if job.key.library == library {
                    let _ = job.result.set(Ok(None));
                }
            }
            self.changed.notify_all();
        }
        bytes as u32 // bounded by MAX_BYTES
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn admit(&self) -> Option<Client<'_>> {
        let mut state = self.lock();
        if state.clients >= ACTIVE + WAITING {
            return None;
        }
        state.clients += 1;
        Some(Client {
            cache: self,
            owner: None,
        })
    }

    // Called with the installation write guard. Active owners retain their
    // slot until the current network hop or decode returns.
    pub(super) fn invalidate(&self, source: &str) {
        let mut state = self.lock();
        state.ready.retain(|item| item.key.source != source);
        for job in &state.jobs {
            if job.key.source == source {
                let _ = job.result.set(Ok(None));
            }
        }
        self.changed.notify_all();
    }

    // The caller holds the source guard. A save must never start a request
    // or wait on a download which did not finish while browsing.
    pub(super) fn cached(&self, key: &Key) -> Option<Arc<[u8]>> {
        self.lock().get(key, Instant::now())
    }

    pub(super) fn preview(&self, request: &Request<'_>, db: &str) -> Outcome {
        let trace = trace_scope::begin(db, Layer::Cache, "cover_preview");
        let mut metrics = Metrics::default();
        let outcome = trace_scope::during(trace.as_ref(), || {
            self.resolve(request, db, trace.as_ref().map(|_| &mut metrics))
        });
        if let Some(trace) = trace {
            let error = match &outcome {
                Ok(Some(bytes)) => {
                    metrics.response_bytes = Some(bytes.len() as u64);
                    None
                }
                Ok(None) | Err(_) => Some("unavailable"),
            };
            trace.finish(error, metrics);
        }
        outcome
    }

    fn resolve(
        &self,
        request: &Request<'_>,
        db: &str,
        mut metrics: Option<&mut Metrics>,
    ) -> Outcome {
        // Acquire in this order on every path. Never retain either guard
        // during a wait, a network operation, or an image decode.
        let installed = super::source_guard();
        let Some(mut client) = self.admit() else {
            return Ok(None);
        };
        let key = request.key(db)?;
        let mut state = self.lock();
        let cached = state.get(&key, Instant::now());
        if let Some(metrics) = metrics.as_deref_mut() {
            metrics.cache_hit = Some(cached.is_some());
        }
        if let Some(bytes) = cached {
            return Ok(Some(bytes));
        }
        let existing = state
            .jobs
            .iter()
            .find(|job| job.key == key && job.result.get().is_none());
        let job = match existing {
            Some(job) => job.clone(),
            None => {
                let job = Arc::new(Job {
                    key,
                    result: OnceLock::new(),
                });
                state.jobs.push_back(job.clone());
                client.owner = Some(job.clone());
                job
            }
        };
        let owner = client.owner.is_some();
        #[cfg(test)]
        self.changed.notify_all();
        drop(installed);
        let queued = metrics.as_ref().map(|_| Instant::now());
        let (state, _) = self
            .changed
            .wait_timeout_while(state, MAX_WAIT, |state| {
                job.result.get().is_none()
                    && !(owner && state.jobs.iter().take(ACTIVE).any(|j| Arc::ptr_eq(j, &job)))
            })
            .unwrap_or_else(|e| e.into_inner());
        if let Some(metrics) = metrics {
            metrics.queue_us =
                queued.map(|at| u64::try_from(at.elapsed().as_micros()).unwrap_or(u64::MAX));
        }
        if !owner {
            drop(state);
            let result = job.result.get().cloned().unwrap_or(Ok(None))?;
            if result.is_some() {
                let _guard = super::source_guard();
                request.check(&job.key.session)?;
            }
            return Ok(result);
        }
        let active = state.jobs.iter().take(ACTIVE).any(|j| Arc::ptr_eq(j, &job));
        drop(state);
        let current = || job.result.get().is_none();
        let outcome = if active && current() {
            request
                .thumbnail(&job.key.session, &current)
                .and_then(|bytes| {
                    if bytes.is_empty() || bytes.len() > MAX_THUMBNAIL {
                        Err(UNAVAILABLE)
                    } else {
                        Ok(Some(Arc::<[u8]>::from(bytes)))
                    }
                })
        } else {
            Ok(None)
        };

        let _guard = super::source_guard();
        let outcome = outcome.and_then(|bytes| {
            if bytes.is_some() {
                request.check(&job.key.session)?;
            }
            Ok(bytes)
        });
        let mut state = self.lock();
        let result = job.result.get_or_init(|| outcome).clone();
        if let Ok(Some(bytes)) = &result {
            state.keep(job.key.clone(), bytes.clone(), Instant::now());
        }
        result
    }
}
