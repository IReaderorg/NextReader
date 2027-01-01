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

#[cfg(test)]
const ACTIVE: usize = 2;
#[cfg(not(test))]
const ACTIVE: usize = 8;
#[cfg(test)]
const WAITING: usize = 32;
#[cfg(not(test))]
const WAITING: usize = 128;
#[cfg(test)]
const MAX_ENTRIES: usize = 48;
#[cfg(not(test))]
const MAX_ENTRIES: usize = 512;
#[cfg(test)]
const MAX_BYTES: usize = 4 * 1024 * 1024;
#[cfg(not(test))]
const MAX_BYTES: usize = 32 * 1024 * 1024;
const MAX_THUMBNAIL: usize = 1024 * 1024;
#[cfg(test)]
const LIFETIME: Duration = Duration::from_secs(300);
#[cfg(not(test))]
const LIFETIME: Duration = Duration::from_secs(24 * 60 * 60);
#[cfg(test)]
const MAX_WAIT: Duration = Duration::from_secs(12);
#[cfg(not(test))]
const MAX_WAIT: Duration = Duration::from_secs(45);

#[cfg(not(test))]
const DISK_TTL_SECS: u64 = 30 * 24 * 60 * 60;
#[cfg(not(test))]
const DISK_MAX_FILES: usize = 1024;
#[cfg(not(test))]
const DISK_MAX_BYTES: u64 = 64 * 1024 * 1024;
#[cfg(not(test))]
const DISK_SWEEP_EVERY: u64 = 32;
#[cfg(not(test))]
static DISK_WRITES: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

fn disk_cover_dir(dir: &str) -> std::path::PathBuf {
    std::path::Path::new(dir).join("state").join("cover_cache")
}

/// Inspect or clear the persistent cover image cache on disk (`<dir>/state/cover_cache`).
pub(super) fn disk_stats(dir: &str, clear: bool) -> (u32, u32) {
    let cache_dir = disk_cover_dir(dir);
    let Ok(entries) = std::fs::read_dir(&cache_dir) else {
        return (0, 0);
    };
    if clear {
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_file() {
                let _ = std::fs::remove_file(path);
            }
        }
        return (0, 0);
    }
    let mut files: u32 = 0;
    let mut total: u64 = 0;
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(meta) = std::fs::symlink_metadata(&path) else {
            continue;
        };
        if !meta.file_type().is_file() {
            continue;
        }
        let ext = path.extension().and_then(|e| e.to_str());
        if !matches!(ext, Some("thumb" | "full")) {
            continue;
        }
        files = files.saturating_add(1);
        total = total.saturating_add(meta.len());
    }
    (files, total.min(u32::MAX as u64) as u32)
}

#[cfg(not(test))]
fn disk_cover_path(dir: &str, id: &str, image: &str, preview: bool) -> std::path::PathBuf {
    let hash = super::sha256_hex(format!("{id}\0{image}").as_bytes());
    let ext = if preview { "thumb" } else { "full" };
    disk_cover_dir(dir).join(format!("{hash}.{ext}"))
}

pub(super) fn disk_load(dir: &str, id: &str, image: &str, preview: bool) -> Option<Vec<u8>> {
    #[cfg(test)]
    {
        let _ = (dir, id, image, preview);
        None
    }
    #[cfg(not(test))]
    {
        let path = disk_cover_path(dir, id, image, preview);
        let meta = std::fs::symlink_metadata(&path).ok()?;
        if !meta.file_type().is_file() || meta.len() == 0 || meta.len() > 4 * 1024 * 1024 {
            return None;
        }
        if let Ok(modified) = meta.modified()
            && let Ok(age) = modified.elapsed()
            && age.as_secs() > DISK_TTL_SECS
        {
            let _ = std::fs::remove_file(&path);
            return None;
        }
        let bytes = std::fs::read(&path).ok()?;
        if bytes.is_empty() {
            return None;
        }
        Some(bytes)
    }
}

pub(super) fn disk_store(dir: &str, id: &str, image: &str, preview: bool, bytes: &[u8]) {
    #[cfg(test)]
    {
        let _ = (dir, id, image, preview, bytes);
    }
    #[cfg(not(test))]
    {
        if bytes.is_empty() || bytes.len() > 4 * 1024 * 1024 {
            return;
        }
        let cache_dir = disk_cover_dir(dir);
        if std::fs::create_dir_all(&cache_dir).is_err() {
            return;
        }
        let seq = DISK_WRITES.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let path = disk_cover_path(dir, id, image, preview);
        let tmp = path.with_extension(format!("tmp.{seq}"));
        if std::fs::write(&tmp, bytes).is_ok() && std::fs::rename(&tmp, &path).is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        // Amortize LRU directory scans across writes so browsing a catalog does
        // not stat all 1,024 cached thumbnails on every downloaded cover.
        if !seq.is_multiple_of(DISK_SWEEP_EVERY) {
            return;
        }
        // Best-effort LRU eviction when directory grows past bounds.
        let Ok(entries) = std::fs::read_dir(&cache_dir) else {
            return;
        };
        let mut files = Vec::new();
        let mut total: u64 = 0;
        for entry in entries.flatten() {
            let Ok(meta) = entry.metadata() else { continue };
            if !meta.is_file() {
                continue;
            }
            let len = meta.len();
            total = total.saturating_add(len);
            let modified = meta.modified().unwrap_or(std::time::SystemTime::UNIX_EPOCH);
            files.push((modified, len, entry.path()));
        }
        if files.len() > DISK_MAX_FILES || total > DISK_MAX_BYTES {
            files.sort_by_key(|(modified, _, _)| *modified);
            let mut count = files.len();
            for (_, len, old_path) in files {
                if count <= DISK_MAX_FILES && total <= DISK_MAX_BYTES {
                    break;
                }
                if std::fs::remove_file(old_path).is_ok() {
                    count = count.saturating_sub(1);
                    total = total.saturating_sub(len);
                }
            }
        }
    }
}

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

    pub(super) fn all_memory_stats(&self, clear: bool) -> (u32, u32) {
        let mut state = self.lock();
        let now = Instant::now();
        let mut count: u32 = 0;
        let mut bytes: u64 = 0;
        state.ready.retain(|entry| {
            if now.saturating_duration_since(entry.created) >= LIFETIME {
                return false;
            }
            count = count.saturating_add(1);
            bytes = bytes.saturating_add(entry.bytes.len() as u64);
            !clear
        });
        if clear {
            for job in &state.jobs {
                let _ = job.result.set(Ok(None));
            }
            self.changed.notify_all();
            return (0, 0);
        }
        (count, bytes.min(u32::MAX as u64) as u32)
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
        if let Some(disk_bytes) = disk_load(request.dir, request.id, request.image, true)
            && disk_bytes.len() <= MAX_THUMBNAIL
        {
            let arc = Arc::<[u8]>::from(disk_bytes);
            state.keep(key, arc.clone(), Instant::now());
            if let Some(metrics) = metrics.as_deref_mut() {
                metrics.cache_hit = Some(true);
            }
            return Ok(Some(arc));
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
            disk_store(request.dir, request.id, request.image, true, bytes);
        }
        result
    }
}
