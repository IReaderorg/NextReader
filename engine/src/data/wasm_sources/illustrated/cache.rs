//! Memory-only, per-plan images. A close or eviction revokes all outstanding
//! reads without holding an installation lock during guest execution or IO.
use super::{INVALID, STALE, Session};
use std::{
    collections::VecDeque,
    sync::{
        Arc, Mutex, Weak,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
};

static OPEN: Mutex<VecDeque<Arc<Session>>> = Mutex::new(VecDeque::new());
static DISCOVERY: Mutex<Vec<Pending>> = Mutex::new(Vec::new());
static REQUESTS: AtomicUsize = AtomicUsize::new(0);

// A review or plan is already cancellable before it has a public handle.
struct Pending {
    profile: String,
    source: String,
    extractors: Vec<String>,
    cancelled: Arc<AtomicBool>,
}

pub(super) struct Metadata {
    pub(super) cancelled: Arc<AtomicBool>,
    pub(super) reading: Option<super::selected::SelectedReading>,
}

impl Metadata {
    pub(super) fn start(
        dir: &str,
        source: &str,
        cancelled: Arc<AtomicBool>,
    ) -> Result<Self, String> {
        let mut active = DISCOVERY.lock().map_err(|_| STALE)?;
        if active.len() >= 8 {
            return Err("source.rate_limited".into());
        }
        active.push(Pending {
            profile: dir.to_owned(),
            source: source.to_owned(),
            extractors: Vec::new(),
            cancelled: Arc::clone(&cancelled),
        });
        Ok(Self {
            cancelled,
            reading: None,
        })
    }

    pub(super) fn pin(&self, id: &str) -> Result<(), String> {
        let mut active = DISCOVERY.lock().map_err(|_| STALE)?;
        self.current()?;
        let pending = active
            .iter_mut()
            .find(|p| Arc::ptr_eq(&p.cancelled, &self.cancelled))
            .ok_or(STALE)?;
        pending.extractors.push(id.to_owned());
        Ok(())
    }

    pub(super) fn current(&self) -> Result<(), String> {
        if self.cancelled.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        Ok(())
    }
}

impl Drop for Metadata {
    fn drop(&mut self) {
        let mut active = DISCOVERY.lock().unwrap_or_else(|e| e.into_inner());
        active.retain(|p| !Arc::ptr_eq(&p.cancelled, &self.cancelled));
    }
}

pub(super) struct Slot;

impl Slot {
    pub(super) fn page() -> Result<Self, String> {
        REQUESTS
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |n| {
                (n < 12).then_some(n + 1)
            })
            .map_err(|_| "source.rate_limited")?;
        Ok(Self)
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        REQUESTS.fetch_sub(1, Ordering::AcqRel);
    }
}

#[derive(Default)]
pub(super) struct PageReads(Mutex<Vec<Weak<AtomicBool>>>);

impl PageReads {
    pub(super) fn watch(
        &self,
        closed: &AtomicBool,
        request: &Arc<AtomicBool>,
    ) -> Result<(), String> {
        let mut active = self.0.lock().map_err(|_| STALE)?;
        if closed.load(Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        active.retain(|flag| flag.strong_count() > 0);
        active.push(Arc::downgrade(request));
        Ok(())
    }
}

impl Session {
    fn stop(&self) {
        self.cancelled.store(true, Ordering::Release);
        if let Ok(mut active) = self.reads.0.lock() {
            for flag in active.drain(..).filter_map(|weak| weak.upgrade()) {
                flag.store(true, Ordering::Release);
            }
        }
    }
}

pub(super) fn cancel_pending(dir: &str, id: Option<&str>) {
    // Signal builders first. Publishing checks that signal under the destination
    // lock, so the subsequent sweep cannot miss a late insertion.
    let active = DISCOVERY.lock().unwrap_or_else(|e| e.into_inner());
    for request in active.iter() {
        if request.profile == dir
            && id.is_none_or(|id| {
                request.source == id || request.extractors.iter().any(|other| other == id)
            })
        {
            request.cancelled.store(true, Ordering::Release);
        }
    }
}

pub(super) fn revoke(dir: &str, id: Option<&str>) {
    let mut open = OPEN.lock().unwrap_or_else(|e| e.into_inner());
    open.retain(|session| {
        if session.grant.profile == dir
            && id.is_none_or(|id| {
                session.grant.source_id == id || session.extractors.contains_key(id)
            })
        {
            session.stop();
            return false;
        }
        true
    });
}

pub(super) fn remember(session: Session, request: &Metadata) -> Result<(), String> {
    let mut open = OPEN.lock().map_err(|_| STALE)?;
    request.current()?;
    if open.len() >= 3
        && let Some(old) = open.pop_front()
    {
        old.stop();
    }
    open.push_back(Arc::new(session));
    Ok(())
}

pub(super) fn find(binding: &str, page_id: &str) -> Result<Arc<Session>, String> {
    if page_id.len() != 64 || !page_id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let mut open = OPEN.lock().map_err(|_| STALE)?;
    let index = open
        .iter()
        .position(|s| s.binding == binding && s.pages.contains_key(page_id))
        .ok_or(STALE)?;
    let session = open.remove(index).ok_or(STALE)?;
    open.push_back(Arc::clone(&session));
    Ok(session)
}

pub(super) fn close(binding: &str, page_id: &str) -> Result<(), String> {
    if page_id.len() != 64 {
        return Err(INVALID.into());
    }
    let mut open = OPEN.lock().map_err(|_| STALE)?;
    open.retain(|session| {
        if session.binding == binding && session.pages.contains_key(page_id) {
            session.stop();
            false
        } else {
            true
        }
    });
    Ok(())
}

const PNG_BYTES: usize = 16 * 1024 * 1024;

#[derive(Default)]
pub(super) struct Images(Mutex<VecDeque<Cached>>);

struct Cached {
    id: String,
    png: Arc<[u8]>,
    expires: Option<u64>,
}

impl Images {
    pub(super) fn get(&self, id: &str, now: u64) -> Option<Arc<[u8]>> {
        let images = self.0.lock().ok()?;
        images
            .iter()
            .find(|image| image.id == id && image.expires.is_none_or(|t| t > now))
            .map(|image| Arc::clone(&image.png))
    }

    pub(super) fn put(&self, id: &str, png: &[u8], expires: Option<u64>) {
        if png.len() > PNG_BYTES {
            return;
        }
        let Ok(mut images) = self.0.lock() else {
            return;
        };
        images.retain(|image| image.id != id);
        while images.len() >= 8
            || png.len() + images.iter().map(|entry| entry.png.len()).sum::<usize>() > PNG_BYTES
        {
            images.pop_front();
        }
        images.push_back(Cached {
            id: id.to_owned(),
            png: Arc::from(png),
            expires,
        });
    }
}
