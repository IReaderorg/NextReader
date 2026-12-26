//! Explicitly approved progressive saves. A save holds the selected source's
//! revocable grant while running. Only a fresh ticket can resume one, and
//! completed copies belong to the local profile independent of the source.
use super::{Asset, Player, VideoAsset, current, register};
use crate::data::{ownership, wasm_sources::video::VideoStream};
use crate::domain::offline_media::{OfflineEdition, OfflineEpisode, OfflineMedia};
use crate::domain::video::{VideoCue, VideoTimeline};
use nextreader_source_host::runtime::sha256_hex;
use std::{
    fs::OpenOptions,
    path::PathBuf,
    sync::{
        Arc, Weak,
        atomic::{AtomicBool, Ordering},
    },
};

mod captions;
mod personal;
mod sidecar;
mod store;
mod worker;
pub use captions::{caption_list, remove_caption, save_caption, save_subtitle};
pub use personal::{personal_load, personal_revision, personal_save};
use store::{Entry, Record, State, Store};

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
    !value.trim().is_empty()
        && value.len() <= max
        && !value.chars().any(char::is_control)
        && !value.contains("://")
        && !value.contains("//")
        && !(value.contains('=') && value.contains(['?', '&']))
}

// Supplemental labels are optional. Drop suspicious display data without
// changing whether the original, approved media itself can be saved.
fn display_label(value: &str, max: usize) -> bool {
    if value.len() > max
        || !label(value, max)
        || value.contains(['\\', '@', '='])
        || value
            .chars()
            .any(|c| matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
    {
        return false;
    }
    let lower = value.trim().to_ascii_lowercase();
    if lower
        .trim_matches(['[', ']'])
        .parse::<std::net::Ipv6Addr>()
        .is_ok()
        || lower.contains("::")
        || lower.starts_with('/')
    {
        return false;
    }
    if [
        "http:",
        "https:",
        "file:",
        "data:",
        "blob:",
        "javascript:",
        "bearer ",
        "authorization:",
        "password:",
        "cookie:",
        "secret:",
        "token:",
        "%2f",
        "%5c",
        "%3a",
    ]
    .iter()
    .any(|part| lower.contains(*part))
    {
        return false;
    }
    !lower
        .split(|c: char| !c.is_alphanumeric() && !matches!(c, '.' | '-' | '_'))
        .any(|part| {
            let word = part.trim_matches('.');
            word == "localhost"
                || word.parse::<std::net::Ipv4Addr>().is_ok()
                || (word.len() >= 32 && word.bytes().all(|b| b.is_ascii_hexdigit()))
                || word.rsplit_once('.').is_some_and(|(host, suffix)| {
                    !host.is_empty()
                        && suffix.len() >= 2
                        && suffix.bytes().all(|b| b.is_ascii_alphabetic())
                })
        })
}

fn display_edition(mut details: OfflineEdition, audio_only: bool) -> Option<OfflineEdition> {
    if !display_label(&details.episode.work_title, 512) {
        return None;
    }
    details.episode.work_title = details.episode.work_title.trim().to_owned();
    details.language = details.language.filter(|value| {
        value.len() <= 64
            && value.split(['-', '_']).all(|part| {
                (1..=8).contains(&part.len()) && part.bytes().all(|b| b.is_ascii_alphanumeric())
            })
    });
    details.edition = details.edition.filter(|value| display_label(value, 256));
    details.codec = details.codec.filter(|value| {
        display_label(value, 64)
            && value
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b" .,_-+()".contains(&b))
    });
    details.resolution = details
        .resolution
        .filter(|n| !audio_only && (1..=65536).contains(n));
    Some(details)
}

fn selected(dir: &str, ticket: &str) -> Result<(Arc<VideoAsset>, String), String> {
    let player = current(ticket)?;
    let Asset::Remote(asset) = &player.asset else {
        return Err(PERMISSION.into());
    };
    let identity = asset.offline_identity(dir).map_err(|e| issue(&e))?;
    let quality = asset.quality();
    if quality
        .format
        .as_deref()
        .and_then(VideoStream::progressive_mime)
        .is_none()
    {
        return Err(UNSUPPORTED.into());
    }
    if !player.active() {
        return Err(STALE.into());
    }
    Ok((Arc::clone(asset), identity))
}

pub fn list(dir: &str) -> Result<Vec<OfflineMedia>, String> {
    let Some(store) = Store::load(dir, false)? else {
        return Ok(Vec::new());
    };
    let state = store.lock()?;
    Ok(state
        .rows
        .iter()
        .rev()
        .filter(|row| !row.removed)
        .map(|row| row.entry.item.clone())
        .collect())
}

pub fn library(
    db: &str,
    dir: &str,
    incognito: bool,
) -> Result<Vec<crate::domain::offline_media::OfflineMediaStatus>, String> {
    use crate::domain::offline_media::OfflineMediaStatus;

    let Some(store) = Store::load(dir, false)? else {
        return Ok(Vec::new());
    };
    // Snapshot the bounded index and release its mutex before opening SQLite.
    // Download progress can continue while we populate the visible rows.
    let items = {
        let state = store.lock()?;
        state
            .rows
            .iter()
            .rev()
            .filter(|row| !row.removed)
            .map(|row| {
                let item = &row.entry.item;
                let key = if !incognito && item.state == "ready" {
                    row.entry.progress_key.clone()
                } else {
                    None
                };
                (item.clone(), row.entry.details.clone(), key)
            })
            .collect::<Vec<_>>()
    };
    let keys = items
        .iter()
        .filter_map(|(_, _, key)| key.as_deref())
        .collect::<Vec<_>>();
    let positions = super::progress::saved_positions(db, &keys)?;
    Ok(items
        .into_iter()
        .map(|(media, details, key)| {
            let (resume_ms, duration_ms) = key
                .as_ref()
                .and_then(|key| positions.get(key))
                .copied()
                .unwrap_or_default();
            OfflineMediaStatus {
                media,
                resume_ms,
                duration_ms,
                details,
            }
        })
        .collect())
}

pub fn matching(dir: &str, ticket: &str) -> Result<Option<OfflineMedia>, String> {
    let (_, identity) = selected(dir, ticket)?;
    let Some(store) = Store::load(dir, false)? else {
        return Ok(None);
    };
    let state = store.lock()?;
    Ok(state
        .rows
        .iter()
        .find(|row| !row.removed && row.identity == identity)
        .map(|row| row.entry.item.clone()))
}

pub fn start(
    dir: &str,
    ticket: &str,
    title: &str,
    approved: bool,
    incognito: bool,
) -> Result<OfflineMedia, String> {
    start_with(dir, ticket, title, approved, incognito, None)
}

pub fn start_episode(
    dir: &str,
    ticket: &str,
    title: &str,
    approved: bool,
    incognito: bool,
    episode: OfflineEpisode,
) -> Result<OfflineMedia, String> {
    start_with(dir, ticket, title, approved, incognito, Some(episode))
}

fn start_with(
    dir: &str,
    ticket: &str,
    title: &str,
    approved: bool,
    incognito: bool,
    episode: Option<OfflineEpisode>,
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
    let public = |value: &str| {
        let value = value.trim();
        value != quality.id.as_str() && !value.eq_ignore_ascii_case(&quality.host)
    };
    let field = |value: &Option<String>| value.as_ref().filter(|s| public(s)).cloned();
    let details = episode
        .filter(|e| e.work_title.len() <= 512 && public(&e.work_title))
        .and_then(|episode| {
            display_edition(
                OfflineEdition {
                    episode,
                    language: field(&quality.language),
                    edition: field(&quality.edition),
                    codec: field(&quality.codec),
                    resolution: quality.resolution,
                },
                quality.audio_only,
            )
        });
    let entry = Entry {
        item,
        progress_key: asset.progress_key(),
        timeline_file: None,
        subtitle_file: None,
        extra_subtitles: Vec::new(),
        caption_nonce: None,
        personal_file: None,
        details,
    };
    let mut row = Record {
        entry,
        identity,
        validator: None,
        checksum: None,
        removed: false,
    };
    let active = || {
        current(ticket).is_ok_and(
            |player| matches!(&player.asset, Asset::Remote(live) if Arc::ptr_eq(live, &asset)),
        )
    };
    if let Err(error) = state.edit_while(|rows| rows.push(row.clone()), active) {
        // Optional context must not displace a media row near the index cap.
        if error != LIMIT || row.entry.details.take().is_none() {
            return Err(error);
        }
        state.edit_while(|rows| rows.push(row.clone()), active)?;
    }
    slot.launch(&store, &mut state, asset, row)
}

pub fn resume(
    dir: &str,
    id: &str,
    ticket: &str,
    approved: bool,
    incognito: bool,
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
    if state.rows[index].entry.item.state == "downloading"
        && let Some(cancel) = state.jobs.get(id)
    {
        cancel.store(true, Ordering::Release);
        state.edit(|rows| rows[index].entry.item.state = "paused".into())?;
    }
    Ok(())
}

pub fn suspend(dir: &str) -> Result<(), String> {
    let Some(store) = Store::load(dir, false)? else {
        return Ok(());
    };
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
            for row in rows
                .iter_mut()
                .filter(|row| row.entry.item.state == "downloading")
            {
                row.entry.item.state = "paused".into();
            }
        })?;
    }
    Ok(())
}

pub fn remove(dir: &str, id: &str) -> Result<(), String> {
    let store = Store::existing(dir)?;
    let mut state = store.lock()?;
    let index = state
        .rows
        .iter()
        .position(|row| row.entry.item.id == id)
        .ok_or(STALE)?;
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

fn local<T>(
    dir: &str,
    ticket: &str,
    incognito: bool,
    run: impl FnOnce(&Player, &Saved) -> Result<T, String>,
) -> Result<T, String> {
    if incognito {
        return Err(PERMISSION.into());
    }
    let player = current(ticket)?;
    let Asset::Local(saved) = &player.asset else {
        return Err(PERMISSION.into());
    };
    if player.destination.is_some() || !Arc::ptr_eq(&saved.store, &Store::existing(dir)?) {
        return Err(PERMISSION.into());
    }
    run(&player, saved)
}

fn ready(state: &State, player: &Player, saved: &Saved) -> Result<usize, String> {
    let at = state.position(&saved.id)?;
    let item = &state.rows[at].entry.item;
    let lease = state
        .readers
        .get(&saved.id)
        .and_then(Weak::upgrade)
        .ok_or(STALE)?;
    if !player.active()
        || !Arc::ptr_eq(&lease, &saved.revoked)
        || item.state != "ready"
        || item.total as u64 != saved.total
        || state.path(&item.id) != saved.file
    {
        return Err(STALE.into());
    }
    Ok(at)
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
    captions: captions::Snapshot,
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
        let Some(info) = &self.timeline_file else {
            return Ok(VideoTimeline::default());
        };
        let timeline = sidecar::timeline(&self.file, info)?;
        if !self.active() {
            return Err(STALE.into());
        }
        Ok(timeline)
    }

    pub(super) fn subtitles(&self, index: usize) -> Result<Vec<VideoCue>, String> {
        if !self.active() {
            return Err(STALE.into());
        }
        let cues = self.captions.subtitles(&self.file, index)?;
        if !self.active() {
            return Err(STALE.into());
        }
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
    let captions = captions::Snapshot::new(entry)?;
    let revoked = state
        .readers
        .get(id)
        .and_then(Weak::upgrade)
        .unwrap_or_default();
    state.readers.insert(id.into(), Arc::downgrade(&revoked));
    let saved = Saved {
        store: Arc::clone(&store),
        id: id.to_owned(),
        progress,
        file: state.path(id),
        total,
        mime,
        revoked,
        timeline_file,
        captions,
    };
    // Detect a missing or truncated copy before issuing a playback ticket.
    saved.open(None)?;
    register(Asset::Local(Box::new(saved)))
}
