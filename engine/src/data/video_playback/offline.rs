//! Explicitly approved progressive saves. A save holds the selected source's
//! revocable grant while running. Only a fresh ticket can resume one, and
//! completed copies belong to the local profile independent of the source.
use super::{Asset, VideoAsset, current, register};
use crate::data::{ownership, wasm_sources::video::VideoStream};
use crate::domain::offline_media::OfflineMedia;
use nextreader_source_host::runtime::sha256_hex;
use std::{
    fs::OpenOptions,
    path::PathBuf,
    sync::{Arc, Weak, atomic::{AtomicBool, Ordering}},
};

mod store;
mod worker;
use store::{Record, Store};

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
        "video.range" | UNSUPPORTED => UNSUPPORTED,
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
    Ok(state.rows.iter().rev().filter(|row| !row.removed).map(|row| row.item.clone()).collect())
}

pub fn matching(dir: &str, ticket: &str) -> Result<Option<OfflineMedia>, String> {
    let (_, identity) = selected(dir, ticket)?;
    let Some(store) = Store::load(dir, false)? else { return Ok(None) };
    let state = store.lock()?;
    Ok(state.rows.iter().find(|row| !row.removed && row.identity == identity)
        .map(|row| row.item.clone()))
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
    };
    let store = Store::load(dir, true)?.ok_or(STORAGE)?;
    let mut state = store.lock()?;
    if let Some(row) = state.rows.iter().find(|r| r.identity == identity) {
        if row.removed {
            return Err(BUSY.into());
        }
        return Ok(row.item.clone());
    }
    let slot = worker::Slot::reserve()?;
    let row = Record { item, identity, validator: None, checksum: None, removed: false };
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
    if state.jobs.contains_key(id) || state.rows[index].item.state == "ready" {
        return Err(BUSY.into());
    }
    let slot = worker::Slot::reserve()?;
    state.edit(|rows| {
        rows[index].item.state = "downloading".into();
        rows[index].item.issue = None;
    })?;
    let row = state.rows[index].clone();
    slot.launch(&store, &mut state, asset, row)
}

pub fn pause(dir: &str, id: &str) -> Result<(), String> {
    let store = Store::existing(dir)?;
    let mut state = store.lock()?;
    let index = state.position(id)?;
    if state.rows[index].item.state == "downloading" && let Some(cancel) = state.jobs.get(id) {
        cancel.store(true, Ordering::Release);
        state.edit(|rows| rows[index].item.state = "paused".into())?;
    }
    Ok(())
}

pub fn suspend(dir: &str) -> Result<(), String> {
    let Some(store) = Store::load(dir, false)? else { return Ok(()) };
    let mut state = store.lock()?;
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
            for row in rows.iter_mut().filter(|row| row.item.state == "downloading") {
                row.item.state = "paused".into();
            }
        })?;
    }
    Ok(())
}

pub fn remove(dir: &str, id: &str) -> Result<(), String> {
    let store = Store::existing(dir)?;
    let mut state = store.lock()?;
    let index = state.rows.iter().position(|row| row.item.id == id).ok_or(STALE)?;
    state.edit(|rows| rows[index].removed = true)?;
    if let Some(reader) = state.readers.remove(id).and_then(|w| w.upgrade()) {
        reader.store(true, Ordering::Release);
    }
    if let Some(cancel) = state.jobs.get(id) {
        cancel.store(true, Ordering::Release);
        return Ok(());
    }
    state.retire(id)
}

pub(super) struct Saved {
    _store: Arc<Store>,
    file: PathBuf,
    mime: &'static str,
    total: u64,
    revoked: Arc<AtomicBool>,
}

impl Saved {
    pub(super) fn active(&self) -> bool {
        !self.revoked.load(Ordering::Acquire)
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
    let item = &state.rows[state.position(id)?].item;
    if item.state != "ready" {
        return Err(BUSY.into());
    }
    let mime = VideoStream::progressive_mime(&item.format).ok_or(UNSUPPORTED)?;
    let total = item.total as u64;
    let revoked = state.readers.get(id).and_then(Weak::upgrade).unwrap_or_default();
    state.readers.insert(id.into(), Arc::downgrade(&revoked));
    let saved = Saved {
        _store: Arc::clone(&store), file: state.path(id), total, mime, revoked,
    };
    // Detect a missing or truncated copy before issuing a playback ticket.
    saved.open(None)?;
    register(Asset::Local(saved))
}
