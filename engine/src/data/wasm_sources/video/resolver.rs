//! A network lookup is a separate, reviewed operation. Discovery, ordinary
//! previews, playback and downloads can consume a result but cannot initiate it.
use super::{DENIED, EXPIRED, INVALID, LIMIT, STALE, Grant, WasmSourceSelection, resolve, sha256_hex};
use super::super::{health, jobs};
use crate::domain::video::{VideoQualityPage, VideoResolutionReview};
use nextreader_source_host::content::Response;
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex, atomic::{AtomicBool, Ordering}},
    time::{Duration, Instant},
};

const MAX_BYTES: usize = 8 * 1024 * 1024;
const TTL: Duration = Duration::from_secs(10 * 60);

struct Cached {
    binding: String,
    key: String,
    when: Instant,
    bytes: Arc<[u8]>,
}

// Cache individual pages, not an entire source or a live account session.
// Nothing here is written to the library or sent to diagnostics.
static PAGES: Mutex<VecDeque<Cached>> = Mutex::new(VecDeque::new());

fn digest(value: &impl serde::Serialize) -> Result<String, String> {
    Ok(sha256_hex(&serde_json::to_vec(value).map_err(|_| INVALID)?))
}

fn cached(key: &str) -> Result<Option<Response>, String> {
    let bytes = {
        let mut pages = PAGES.lock().map_err(|_| STALE)?;
        pages.retain(|entry| entry.when.elapsed() < TTL);
        pages.iter().find(|entry| entry.key == key).map(|p| Arc::clone(&p.bytes))
    };
    bytes.map(|b| serde_json::from_slice(&b).map_err(|_| INVALID.to_owned())).transpose()
}

fn remember(binding: &str, key: String, result: &Response) -> Result<(), String> {
    let bytes: Arc<[u8]> = serde_json::to_vec(result).map_err(|_| INVALID)?.into();
    if bytes.len() > MAX_BYTES { return Err(LIMIT.into()); }
    let mut pages = PAGES.lock().map_err(|_| STALE)?;
    pages.retain(|entry| entry.when.elapsed() < TTL && entry.key != key);
    let mut bytes_used = bytes.len() + pages.iter().map(|p| p.bytes.len()).sum::<usize>();
    while pages.len() >= 24 || bytes_used > MAX_BYTES {
        bytes_used -= pages.pop_front().ok_or(LIMIT)?.bytes.len();
    }
    pages.push_back(Cached { binding: binding.into(), key, when: Instant::now(), bytes });
    Ok(())
}

pub(super) fn clear(profile: &str) {
    if let Ok(mut pages) = PAGES.lock() {
        let binding = sha256_hex(profile.as_bytes());
        pages.retain(|entry| entry.binding != binding);
    }
}

#[derive(Default)]
pub(super) enum Lookup {
    #[default]
    Passive,
    Review(Option<VideoResolutionReview>),
    Approved {
        token: String,
        page: u32,
        started: Instant,
        cancelled: Arc<AtomicBool>,
    },
}

impl Lookup {
    /// Returns true if this call is only collecting the user's review.
    pub(super) fn inspect(
        &mut self, owner: &Grant, provider: &Grant, choice: &str, network: bool,
    ) -> Result<bool, String> {
        if let Self::Review(result) = self {
            if network {
                *result = Some(VideoResolutionReview {
                    token: authority(owner, provider, choice)?,
                    source_id: provider.source_id.clone(),
                    origins: provider.policy.approved_origins.clone(),
                });
            }
            return Ok(true);
        }
        if let Self::Approved { token, .. } = self
            && (!network || *token != authority(owner, provider, choice)?)
        {
            return Err(STALE.into());
        }
        Ok(false)
    }

    pub(super) fn load(
        &self, owner: &Grant, provider: &Grant, choice: &str, index: u32, cursor: Option<&str>,
        load: impl FnOnce(Arc<AtomicBool>) -> Result<Response, String>,
    ) -> Result<Response, String> {
        let token = authority(owner, provider, choice)?;
        let key = digest(&(&token, index, cursor))?;
        let refresh = matches!(self, Self::Approved { page, .. } if index == *page);
        if !refresh && let Some(result) = cached(&key)? { return Ok(result); }
        let Self::Approved { token: approved, page, started, cancelled } = self else {
            return Err(EXPIRED.into());
        };
        if *approved != token || index > *page { return Err(DENIED.into()); }
        if started.elapsed() > Duration::from_secs(12) { return Err("source.timeout".into()); }
        if cancelled.load(Ordering::Acquire) { return Err("source.cancelled".into()); }
        owner.current()?;
        provider.current()?;
        let result = load(Arc::clone(cancelled))?;
        owner.current()?;
        provider.current()?;
        if cancelled.load(Ordering::Acquire) { return Err("source.cancelled".into()); }
        remember(&sha256_hex(owner.profile.as_bytes()), key, &result)?;
        Ok(result)
    }
}

fn authority(owner: &Grant, provider: &Grant, choice: &str) -> Result<String, String> {
    digest(&("resolve/v1", &owner.profile, &owner.source_id, &owner.revision, choice,
        &provider.source_id, &provider.revision, &provider.policy.approved_origins))
}

pub fn review(
    dir: &str, selection: &WasmSourceSelection, book: &str, id: &str,
) -> Result<Option<VideoResolutionReview>, String> {
    if id.len() != 64 || !id.bytes().all(|b| b.is_ascii_hexdigit()) { return Err(INVALID.into()); }
    let mut lookup = Lookup::Review(None);
    resolve(dir, selection, book, Some(id), None, &mut lookup)?;
    let Lookup::Review(review) = lookup else { return Err(STALE.into()) };
    Ok(review)
}

pub fn fetch(
    dir: &str, selection: &WasmSourceSelection, book: &str, id: &str, page: u32,
    token: &str, operation: &str, consent: bool,
) -> Result<VideoQualityPage, String> {
    if !consent || token.len() != 64 { return Err(DENIED.into()); }
    if !matches!(id.len(), 64 | 128) || !id.bytes().all(|b| b.is_ascii_hexdigit()) || page >= 8 {
        return Err(INVALID.into());
    }
    let job = jobs::Job::start(dir, selection, operation)?;
    let started = Instant::now();
    let mut lookup = Lookup::Approved {
        token: token.to_owned(), page, started, cancelled: Arc::clone(&job.0),
    };
    let mut result = VideoQualityPage::default();
    let output = resolve(dir, selection, book, Some(id), Some((page, &mut result)), &mut lookup)
        .and_then(|(_, asset)| {
            job.current()?;
            if result.choices.is_empty() {
                result.choices.push(asset.filter(|_| page == 0).ok_or(STALE)?.quality);
            }
            Ok(result)
        });
    health::record(dir, &selection.source_id, &selection.expected_sha256, "source_playback",
        output.as_ref().err().map(String::as_str), started.elapsed());
    output
}

pub fn cancel(dir: &str, selection: &WasmSourceSelection, operation: &str) -> Result<(), String> {
    jobs::cancel(dir, selection, operation)
}
