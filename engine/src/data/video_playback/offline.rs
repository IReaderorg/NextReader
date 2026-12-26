//! Explicitly approved progressive saves. A save holds the selected source's
//! revocable grant while running. Only a fresh ticket can resume one, and
//! completed copies belong to the local profile independent of the source.
use super::{Asset, VideoAsset, current, register};
use crate::data::{ownership, wasm_sources::video::VideoStream};
use crate::domain::offline_media::OfflineMedia;
use crate::domain::video::{VideoCue, VideoTimeline};
use nextreader_source_host::runtime::sha256_hex;
use std::{
    fs::OpenOptions,
    path::PathBuf,
    sync::{Arc, Weak, atomic::{AtomicBool, Ordering}},
};

mod personal;
mod sidecar;
mod store;
mod worker;
pub use personal::{personal_load, personal_revision, personal_save};
use store::{Entry, Record, Store};

const STORAGE: &str = "video.storage";
const INVALID: &str = "video.invalid";
const UNSUPPORTED: &str = "video.unsupported";
const PERMISSION: &str = "video.permission";
const BUSY: &str = "video.busy";
const LIMIT: &str = "video.limit";
const STALE: &str = "video.stale";
const NETWORK: &str = "video.network";

fn issue(error: &str) -> &'static str {
    match error {
        "video.expired" => "video.expired",
        "video.unavailable" => "video.unavailable",
        "video.range" | "video.caption" | UNSUPPORTED => UNSUPPORTED,
        "source.permission" | PERMISSION => PERMISSION,
        "source.stale" | STALE => STALE,
        STORAGE => STORAGE,
        LIMIT => LIMIT,
        INVALID => INVALID,
        BUSY => BUSY,
        _ => NETWORK,
    }
}

fn label(value: &str, max: usize) -> bool {
    !value.trim().is_empty() && value.len() <= max && !value.chars().any(char::is_control)
        && !value.contains("://") && !value.contains("//")
        && !(value.contains('=') && value.contains(['?', '&']))
}

fn selected(dir: &str, ticket: &str) -> Result<(Arc<VideoAsset>, String), String> {
    let player = current(ticket)?;
    let Asset::Remote(asset) = &player.asset else { return Err(PERMISSION.into()) };
    let identity = asset.offline_identity(dir).map_err(|e| issue(&e))?;
    let quality = asset.quality();
    if quality.format.as_deref().and_then(VideoStream::progressive_mime).is_none() {
        return Err(UNSUPPORTED.into());
    }
    if !player.active() {
        return Err(STALE.into());
    }
    Ok((Arc::clone(asset), identity))
}

pub fn list(dir: &str) -> Result<Vec<OfflineMedia>, String> {
    let Some(store) = Store::load(dir, false)? else { return Ok(Vec::new()) };
    let state = store.lock()?;
    Ok(state.rows.iter().rev().filter(|row| !row.removed).map(|row| row.entry.item.clone()).collect())
}

pub fn library(
    db: &str,
    dir: &str,
    incognito: bool,
) -> Result<Vec<crate::domain::offline_media::OfflineMediaStatus>, String> {
    use crate::domain::offline_media::OfflineMediaStatus;

    let Some(store) = Store::load(dir, false)? else { return Ok(Vec::new()) };
    // Snapshot the bounded index and release its mutex before opening SQLite.
    // Download progress can continue while we populate the visible rows.
    let items = {
        let state = store.lock()?;
        state.rows.iter().rev().filter(|row| !row.removed).map(|row| {
            let item = &row.entry.item;
            let key = if !incognito && item.state == "ready" {
                row.entry.progress_key.clone()
            } else {
                None
            };
            (item.clone(), key)
        }).collect::<Vec<_>>()
    };
    let keys = items.iter().filter_map(|(_, key)| key.as_deref()).collect::<Vec<_>>();
    let positions = super::progress::saved_positions(db, &keys)?;
    Ok(items.into_iter().map(|(media, key)| {
        let (resume_ms, duration_ms) = key
            .as_ref()
            .and_then(|key| positions.get(key))
            .copied()
            .unwrap_or_default();
        OfflineMediaStatus { media, resume_ms, duration_ms }
    }).collect())
}

pub fn matching(dir: &str, ticket: &str) -> Result<Option<OfflineMedia>, String> {
    let (_, identity) = selected(dir, ticket)?;
    let Some(store) = Store::load(dir, false)? else { return Ok(None) };
    let state = store.lock()?;
    Ok(state.rows.iter().find(|row| !row.removed && row.identity == identity)
        .map(|row| row.entry.item.clone()))
}

pub fn start(
    dir: &str, ticket: &str, title: &str, approved: bool, incognito: bool,
) -> Result<OfflineMedia, String> {
    if !approved || incognito {
        return Err(PERMISSION.into());
    }
    let (asset, identity) = selected(dir, ticket)?;
    let quality = asset.quality();
    if !label(title, 512) || !label(&quality.label, 256) {
        return Err(INVALID.into());
    }
    let mut random = [0; 32];
    getrandom::fill(&mut random).map_err(|_| super::UNAVAILABLE)?;
    let item = OfflineMedia {
        id: sha256_hex(&random),
        title: title.trim().to_owned(),
        quality: quality.label.clone(),
        format: quality.format.clone().ok_or(UNSUPPORTED)?,
        audio_only: quality.audio_only,
        state: "downloading".into(),
        received: 0,
        total: 0,
        issue: None,
        subtitle: None,
        has_timeline: false,
    };
    let store = Store::load(dir, true)?.ok_or(STORAGE)?;
    let mut state = store.lock()?;
    if let Some(row) = state.rows.iter().find(|r| r.identity == identity) {
        if row.removed {
            return Err(BUSY.into());
        }
        return Ok(row.entry.item.clone());
    }
    let slot = worker::Slot::reserve()?;
    let entry = Entry {
        item, progress_key: asset.progress_key(), timeline_file: None, subtitle_file: None,
        personal_file: None,
    };
    let row = Record { entry, identity, validator: None, checksum: None, removed: false };
    state.edit(|rows| rows.push(row.clone()))?;
    slot.launch(&store, &mut state, asset, row)
}

pub fn resume(
    dir: &str, id: &str, ticket: &str, approved: bool, incognito: bool,
) -> Result<OfflineMedia, String> {
    if !approved || incognito {
        return Err(PERMISSION.into());
    }
    let (asset, identity) = selected(dir, ticket)?;
    let store = Store::existing(dir)?;
    let mut state = store.lock()?;
    let index = state.position(id)?;
    if state.rows[index].identity != identity {
        return Err(STALE.into());
    }
    if state.jobs.contains_key(id) || state.rows[index].entry.item.state == "ready" {
        return Err(BUSY.into());
    }
    let slot = worker::Slot::reserve()?;
    state.edit(|rows| {
        rows[index].entry.item.state = "downloading".into();
        rows[index].entry.item.issue = None;
    })?;
    let row = state.rows[index].clone();
    slot.launch(&store, &mut state, asset, row)
}

pub fn pause(dir: &str, id: &str) -> Result<(), String> {
    let store = Store::existing(dir)?;
    let mut state = store.lock()?;
    let index = state.position(id)?;
    if let Some(cancel) = state.subtitle_jobs.remove(id).and_then(|job| job.upgrade()) {
        cancel.store(true, Ordering::Release);
    }
    if state.rows[index].entry.item.state == "downloading" && let Some(cancel) = state.jobs.get(id) {
        cancel.store(true, Ordering::Release);
        state.edit(|rows| rows[index].entry.item.state = "paused".into())?;
    }
    Ok(())
}

pub fn suspend(dir: &str) -> Result<(), String> {
    let Some(store) = Store::load(dir, false)? else { return Ok(()) };
    let mut state = store.lock()?;
    for (_, job) in state.subtitle_jobs.drain() {
        if let Some(cancel) = job.upgrade() {
            cancel.store(true, Ordering::Release);
        }
    }
    for (_, reader) in state.readers.drain() {
        if let Some(cancel) = reader.upgrade() {
            cancel.store(true, Ordering::Release);
        }
    }
    for cancel in state.jobs.values() {
        cancel.store(true, Ordering::Release);
    }
    if !state.jobs.is_empty() {
        state.edit(|rows| {
            for row in rows.iter_mut().filter(|row| row.entry.item.state == "downloading") {
                row.entry.item.state = "paused".into();
            }
        })?;
    }
    Ok(())
}

pub fn remove(dir: &str, id: &str) -> Result<(), String> {
    let store = Store::existing(dir)?;
    let mut state = store.lock()?;
    let index = state.rows.iter().position(|row| row.entry.item.id == id).ok_or(STALE)?;
    state.edit(|rows| rows[index].removed = true)?;
    if let Some(cancel) = state.subtitle_jobs.remove(id).and_then(|job| job.upgrade()) {
        cancel.store(true, Ordering::Release);
    }
    if let Some(reader) = state.readers.remove(id).and_then(|w| w.upgrade()) {
        reader.store(true, Ordering::Release);
    }
    if let Some(cancel) = state.jobs.get(id) {
        cancel.store(true, Ordering::Release);
        return Ok(());
    }
    state.retire(id)
}

/// Saving a caption requires its own live source grant and reader selection.
/// A fresh ticket may add or replace the caption on a previously saved copy.
pub fn save_subtitle(
    dir: &str, id: &str, ticket: &str, index: usize, reviewed_language: &str,
    approved: bool, incognito: bool,
) -> Result<OfflineMedia, String> {
    if !approved || incognito {
        return Err(PERMISSION.into());
    }
    let (asset, identity) = selected(dir, ticket)?;
    if !asset.downloadable_subtitle(index) {
        return Err(PERMISSION.into());
    }
    let language = asset.quality().subtitles.get(index)
        .filter(|s| label(s, 256)).ok_or(INVALID)?;
    if language != reviewed_language { return Err(STALE.into()); }
    let _slot = worker::Slot::subtitle()?;
    let store = Store::existing(dir)?;
    let cancelled = Arc::new(AtomicBool::new(false));
    {
        let mut state = store.lock()?;
        let at = state.position(id)?;
        let row = &state.rows[at];
        if row.identity != identity {
            return Err(STALE.into());
        }
        state.subtitle_jobs.retain(|_, job| job.strong_count() > 0);
        if !matches!(state.rows[at].entry.item.state.as_str(), "ready" | "downloading")
            || state.subtitle_jobs.contains_key(id)
        {
            return Err(BUSY.into());
        }
        state.subtitle_jobs.insert(id.into(), Arc::downgrade(&cancelled));
    }
    // Never hold the profile mutex across a network request. Reuse playback's
    // constrained fetcher and plain-text parser. Never persist the raw file.
    if cancelled.load(Ordering::Acquire) {
        return Err(STALE.into());
    }
    let cues = super::subtitles(ticket, index).map_err(|e| issue(&e))?;
    let payload = sidecar::caption(&cues)?;
    if cancelled.load(Ordering::Acquire) || !asset.still_allowed()
        || !asset.downloadable_subtitle(index)
    {
        return Err(STALE.into());
    }
    let mut state = store.lock()?;
    let at = state.position(id)?;
    if cancelled.load(Ordering::Acquire) || !current(ticket)?.active()
        || state.rows[at].identity != identity
        || !matches!(state.rows[at].entry.item.state.as_str(), "ready" | "downloading")
    {
        return Err(STALE.into());
    }
    sidecar::publish(&mut state, at, Some(language), payload)?;
    Ok(state.rows[at].entry.item.clone())
}

pub(super) struct Saved {
    store: Arc<Store>,
    id: String,
    progress: Option<String>,
    file: PathBuf,
    mime: &'static str,
    total: u64,
    revoked: Arc<AtomicBool>,
    timeline_file: Option<sidecar::FileRef>,
    subtitle_file: Option<sidecar::FileRef>,
}

impl Saved {
    pub(super) fn progress_key(&self, dir: &str) -> Result<Option<String>, String> {
        if !self.active() || !Arc::ptr_eq(&self.store, &Store::existing(dir)?) {
            return Err(PERMISSION.into());
        }
        Ok(self.progress.clone())
    }

    pub(super) fn active(&self) -> bool {
        !self.revoked.load(Ordering::Acquire)
    }

    pub(super) fn timeline(&self) -> Result<VideoTimeline, String> {
        let Some(info) = &self.timeline_file else { return Ok(VideoTimeline::default()) };
        let timeline = sidecar::timeline(&self.file, info)?;
        if !self.active() { return Err(STALE.into()); }
        Ok(timeline)
    }

    pub(super) fn subtitles(&self, index: usize) -> Result<Vec<VideoCue>, String> {
        let info = self.subtitle_file.as_ref().filter(|_| index == 0).ok_or("video.caption")?;
        let cues = sidecar::subtitles(&self.file, info)?;
        if !self.active() { return Err(STALE.into()); }
        Ok(cues)
    }

    pub(super) fn open(&self, range: Option<&str>) -> Result<VideoStream, String> {
        if !self.active() {
            return Err(STALE.into());
        }
        store::ensure_media_path(&self.file)?;
        let file = ownership::open_single(&self.file, OpenOptions::new().read(true))
            .map_err(|_| STORAGE)?;
        VideoStream::saved(file, self.total, self.mime, range)
    }
}

pub fn play(dir: &str, id: &str) -> Result<String, String> {
    let store = Store::existing(dir)?;
    let mut state = store.lock()?;
    let entry = &state.rows[state.position(id)?].entry;
    let item = &entry.item;
    if item.state != "ready" {
        return Err(BUSY.into());
    }
    let mime = VideoStream::progressive_mime(&item.format).ok_or(UNSUPPORTED)?;
    let total = item.total as u64;
    let progress = entry.progress_key.clone();
    let timeline_file = entry.timeline_file.clone();
    let subtitle_file = entry.subtitle_file.clone();
    let revoked = state.readers.get(id).and_then(Weak::upgrade).unwrap_or_default();
    state.readers.insert(id.into(), Arc::downgrade(&revoked));
    let saved = Saved {
        store: Arc::clone(&store), id: id.to_owned(), progress, file: state.path(id),
        total, mime, revoked,
        timeline_file, subtitle_file,
    };
    // Detect a missing or truncated copy before issuing a playback ticket.
    saved.open(None)?;
    register(Asset::Local(saved))
}
