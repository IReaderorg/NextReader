//! Memory-only, per-plan images. A close or eviction revokes all outstanding
//! reads without holding an installation lock during guest execution or IO.
use super::{INVALID, STALE, Session, WasmSourceSelection};
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex, atomic::{AtomicUsize, Ordering}},
};

static ORDINARY: Mutex<VecDeque<(String, String)>> = Mutex::new(VecDeque::new());
static OPEN: Mutex<VecDeque<Arc<Session>>> = Mutex::new(VecDeque::new());
static DISCOVERY: AtomicUsize = AtomicUsize::new(0);
static REQUESTS: AtomicUsize = AtomicUsize::new(0);

pub(super) struct Slot(&'static AtomicUsize);

impl Slot {
    fn claim(count: &'static AtomicUsize) -> Result<Self, String> {
        count.fetch_update(Ordering::AcqRel, Ordering::Acquire, |n| (n < 2).then_some(n + 1))
            .map_err(|_| "source.rate_limited")?;
        Ok(Self(count))
    }

    pub(super) fn metadata() -> Result<Self, String> {
        Self::claim(&DISCOVERY)
    }

    pub(super) fn page() -> Result<Self, String> {
        Self::claim(&REQUESTS)
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

pub(super) fn known_ordinary(selection: &WasmSourceSelection) -> bool {
    ORDINARY.lock().is_ok_and(|known| known.iter()
        .any(|(source, digest)| *source == selection.source_id && *digest == selection.expected_sha256))
}

pub(super) fn ordinary(selection: &WasmSourceSelection) {
    if let Ok(mut known) = ORDINARY.lock() {
        if known.len() >= 32 {
            known.pop_front();
        }
        known.push_back((selection.source_id.clone(), selection.expected_sha256.clone()));
    }
}

pub(super) fn remember(session: Session) -> Result<(), String> {
    let mut open = OPEN.lock().map_err(|_| STALE)?;
    if open.len() >= 3 && let Some(old) = open.pop_front() {
        old.cancelled.store(true, Ordering::Release);
    }
    open.push_back(Arc::new(session));
    Ok(())
}

pub(super) fn find(binding: &str, page_id: &str) -> Result<Arc<Session>, String> {
    if page_id.len() != 64 || !page_id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let mut open = OPEN.lock().map_err(|_| STALE)?;
    let index = open.iter().position(|s| s.binding == binding && s.pages.contains_key(page_id))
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
            session.cancelled.store(true, Ordering::Release);
            false
        } else {
            true
        }
    });
    Ok(())
}

const PNG_BYTES: usize = 2 * 1024 * 1024;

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
        images.iter().find(|image| image.id == id && image.expires.is_none_or(|t| t > now))
            .map(|image| Arc::clone(&image.png))
    }

    pub(super) fn put(&self, id: &str, png: &[u8], expires: Option<u64>) {
        if png.len() > PNG_BYTES {
            return;
        }
        let Ok(mut images) = self.0.lock() else { return };
        images.retain(|image| image.id != id);
        while images.len() >= 2
            || png.len() + images.iter().map(|entry| entry.png.len()).sum::<usize>() > PNG_BYTES
        {
            images.pop_front();
        }
        images.push_back(Cached { id: id.to_owned(), png: Arc::from(png), expires });
    }
}
