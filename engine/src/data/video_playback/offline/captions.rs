//! Reviewed provider tracks. A provider index is used for one approved fetch.
//! Local playback always uses the ordered, immutable manifest from its ticket.
use super::{
    Asset, BUSY, Entry, INVALID, LIMIT, OfflineMedia, PERMISSION, STALE, STORAGE, State, Store,
    VideoCue, current, issue, label, local, ready, selected, sha256_hex,
    sidecar::{self, ExtraCaption, ExtraSlot, FileRef, Kind},
    worker,
};
use crate::domain::offline_media::OfflineCaptionList;
use std::{
    path::Path,
    sync::{
        Arc, Weak,
        atomic::{AtomicBool, Ordering},
    },
};

fn tracks(entry: &Entry) -> impl Iterator<Item = (&str, Kind, &FileRef)> {
    entry
        .item
        .subtitle
        .as_deref()
        .zip(entry.subtitle_file.as_ref())
        .into_iter()
        .map(|(language, file)| (language, Kind::Caption, file))
        .chain(entry.extra_subtitles.iter().map(|track| {
            (
                track.language.as_str(),
                Kind::Extra(track.slot),
                &track.file,
            )
        }))
}

fn revision(entry: &Entry) -> Result<String, String> {
    // Exclude progress, personal files and download state. A nonce prevents
    // an old approval matching a deleted and re-added set of identical cues.
    let bytes = serde_json::to_vec(&(
        "provider-captions-v1",
        &entry.item.id,
        entry.caption_nonce,
        &entry.item.subtitle,
        &entry.subtitle_file,
        &entry.extra_subtitles,
    ))
    .map_err(|_| STORAGE)?;
    Ok(sha256_hex(&bytes))
}

fn nonce() -> Result<[u8; 16], String> {
    let mut value = [0; 16];
    getrandom::fill(&mut value).map_err(|_| super::super::UNAVAILABLE)?;
    Ok(value)
}

fn describe(entry: &Entry) -> Result<OfflineCaptionList, String> {
    Ok(OfflineCaptionList {
        languages: tracks(entry).map(|(name, _, _)| name.to_owned()).collect(),
        revision: revision(entry)?,
    })
}

pub(super) struct Snapshot {
    review: OfflineCaptionList,
    files: Vec<(Kind, FileRef)>,
}

impl Snapshot {
    pub(super) fn new(entry: &Entry) -> Result<Self, String> {
        Ok(Self {
            review: describe(entry)?,
            files: tracks(entry)
                .map(|(_, kind, file)| (kind, file.clone()))
                .collect(),
        })
    }

    pub(super) fn subtitles(&self, media: &Path, index: usize) -> Result<Vec<VideoCue>, String> {
        let (kind, file) = self.files.get(index).ok_or("video.caption")?;
        sidecar::subtitles(media, *kind, file)
    }
}

pub fn caption_list(
    dir: &str,
    id: &str,
    ticket: Option<&str>,
) -> Result<OfflineCaptionList, String> {
    if let Some(ticket) = ticket {
        return local(dir, ticket, false, |player, saved| {
            if saved.id != id {
                return Err(PERMISSION.into());
            }
            let state = saved.store.lock()?;
            ready(&state, player, saved)?;
            Ok(saved.captions.review.clone())
        });
    }
    let store = Store::existing(dir)?;
    let state = store.lock()?;
    describe(&state.rows[state.position(id)?].entry)
}

// An append preserves every previously assigned index. Replacing or deleting
// a file would invalidate a player's snapshot, even with an identical label.
fn editable(state: &State, id: &str, destructive: bool) -> Result<(), String> {
    if destructive
        && state
            .readers
            .get(id)
            .and_then(Weak::upgrade)
            .is_some_and(|reader| !reader.load(Ordering::Acquire))
    {
        return Err(BUSY.into());
    }
    Ok(())
}

fn claim(state: &mut State, id: &str, destructive: bool) -> Result<Arc<AtomicBool>, String> {
    editable(state, id, destructive)?;
    state.subtitle_jobs.retain(|_, job| job.strong_count() > 0);
    if state.subtitle_jobs.contains_key(id) {
        return Err(BUSY.into());
    }
    let cancelled = Arc::new(AtomicBool::new(false));
    state
        .subtitle_jobs
        .insert(id.to_owned(), Arc::downgrade(&cancelled));
    Ok(cancelled)
}

fn checked(
    state: &State,
    id: &str,
    expected: &str,
    cancelled: &AtomicBool,
    destructive: bool,
) -> Result<usize, String> {
    let at = state.position(id)?;
    if cancelled.load(Ordering::Acquire) || revision(&state.rows[at].entry)? != expected {
        return Err(STALE.into());
    }
    editable(state, id, destructive)?;
    Ok(at)
}

// The primary remains in the original caption0/1 pair for older clients.
fn destination(entry: &Entry, replace: Option<usize>) -> Result<Option<ExtraSlot>, String> {
    match replace {
        Some(0) => entry
            .subtitle_file
            .as_ref()
            .map(|_| None)
            .ok_or_else(|| STALE.into()),
        Some(index) => entry
            .extra_subtitles
            .get(index - 1)
            .map(|track| Some(track.slot))
            .ok_or_else(|| STALE.into()),
        None if entry.subtitle_file.is_none() => Ok(None),
        None => ExtraSlot::ALL
            .into_iter()
            .find(|slot| {
                !entry
                    .extra_subtitles
                    .iter()
                    .any(|track| track.slot == *slot)
            })
            .map(Some)
            .ok_or_else(|| LIMIT.into()),
    }
}

/// Compatibility entry point: only the primary track is addressable.
pub fn save_subtitle(
    dir: &str,
    id: &str,
    ticket: &str,
    index: usize,
    reviewed_language: &str,
    approved: bool,
    incognito: bool,
) -> Result<OfflineMedia, String> {
    save(
        dir,
        id,
        ticket,
        index,
        reviewed_language,
        None,
        approved && !incognito,
    )
    .map(|(media, _)| media)
}

pub fn save_caption(
    dir: &str,
    id: &str,
    request: crate::domain::offline_media::OfflineCaptionSave,
    approved: bool,
    incognito: bool,
) -> Result<OfflineCaptionList, String> {
    save(
        dir,
        id,
        &request.ticket,
        request.index as usize,
        &request.language,
        Some((&request.revision, request.replace.map(|i| i as usize))),
        approved && !incognito,
    )
    .map(|(_, list)| list)
}

fn save(
    dir: &str,
    id: &str,
    ticket: &str,
    index: usize,
    reviewed_language: &str,
    review: Option<(&str, Option<usize>)>,
    allowed: bool,
) -> Result<(OfflineMedia, OfflineCaptionList), String> {
    if !allowed {
        return Err(PERMISSION.into());
    }
    let (asset, identity) = selected(dir, ticket)?;
    if !asset.downloadable_subtitle(index) {
        return Err(PERMISSION.into());
    }
    let language = asset
        .quality()
        .subtitles
        .get(index)
        .filter(|s| label(s, 256))
        .ok_or(INVALID)?;
    if language != reviewed_language {
        return Err(STALE.into());
    }
    let _slot = worker::Slot::subtitle()?;
    let store = Store::existing(dir)?;
    let (before, media, replace, extra, cancelled) = {
        let mut state = store.lock()?;
        let row = &state.rows[state.position(id)?];
        if row.identity != identity {
            return Err(STALE.into());
        }
        if !matches!(row.entry.item.state.as_str(), "ready" | "downloading") {
            return Err(BUSY.into());
        }
        let before = Snapshot::new(&row.entry)?;
        let replace = match review {
            Some((expected, _)) if expected != before.review.revision => return Err(STALE.into()),
            Some((_, replace)) => replace,
            None => row.entry.subtitle_file.is_some().then_some(0),
        };
        let extra = destination(&row.entry, replace)?;
        let cancelled = claim(&mut state, id, replace.is_some())?;
        (before, state.path(id), replace, extra, cancelled)
    };
    let active = || {
        !cancelled.load(Ordering::Acquire)
            && asset.downloadable_subtitle(index)
            && asset.still_allowed()
            && current(ticket).is_ok_and(|player| {
                player.destination.is_none()
                    && matches!(&player.asset, Asset::Remote(live) if Arc::ptr_eq(live, &asset))
            })
    };
    if !active() {
        return Err(STALE.into());
    }
    // One approved request, using the existing bounded remote parser. No
    // profile mutex is held across network I/O or verification of old bytes.
    let cues = super::super::subtitles(ticket, index).map_err(|e| issue(&e))?;
    if !active() {
        return Err(STALE.into());
    }
    let payload = sidecar::caption(&cues)?;
    drop(cues);
    let digest = sha256_hex(&payload);
    let mut unchanged = false;
    if let Some((i, (kind, file))) = before
        .files
        .iter()
        .enumerate()
        .find(|(_, (_, file))| file.revision() == digest)
    {
        if replace != Some(i) || before.review.languages[i] != *language {
            return Err(if review.is_some() {
                "video.duplicateCaption"
            } else {
                INVALID
            }
            .into());
        }
        // A missing or damaged file can be repaired by an explicit replacement.
        unchanged = file.read(&media, *kind).is_ok();
    }
    let mut state = store.lock()?;
    let at = checked(
        &state,
        id,
        &before.review.revision,
        &cancelled,
        replace.is_some(),
    )?;
    if !active()
        || state.rows[at].identity != identity
        || !matches!(
            state.rows[at].entry.item.state.as_str(),
            "ready" | "downloading"
        )
    {
        return Err(STALE.into());
    }
    if unchanged {
        return Ok((state.rows[at].entry.item.clone(), before.review));
    }
    let generation = nonce()?;
    let kind = extra.map_or(Kind::Caption, Kind::Extra);
    sidecar::publish_to(&mut state, at, kind, payload, |state, file| {
        state.edit_while(
            |rows| {
                let entry = &mut rows[at].entry;
                entry.caption_nonce = Some(generation);
                if let Some(slot) = extra {
                    let track = ExtraCaption {
                        slot,
                        language: language.clone(),
                        file,
                    };
                    if let Some(previous) =
                        entry.extra_subtitles.iter_mut().find(|t| t.slot == slot)
                    {
                        *previous = track;
                    } else {
                        entry.extra_subtitles.push(track);
                    }
                } else {
                    entry.item.subtitle = Some(language.clone());
                    entry.subtitle_file = Some(file);
                }
            },
            active,
        )
    })?;
    let entry = &state.rows[at].entry;
    Ok((entry.item.clone(), describe(entry)?))
}

pub fn remove_caption(
    dir: &str,
    id: &str,
    index: usize,
    revision: &str,
    approved: bool,
    incognito: bool,
) -> Result<OfflineCaptionList, String> {
    if !approved || incognito {
        return Err(PERMISSION.into());
    }
    let _slot = worker::Slot::subtitle()?;
    let store = Store::existing(dir)?;
    let (cancelled, media, retired, next) = {
        let mut state = store.lock()?;
        let entry = &state.rows[state.position(id)?].entry;
        if describe(entry)?.revision != revision {
            return Err(STALE.into());
        }
        let (_, kind, _) = tracks(entry).nth(index).ok_or(STALE)?;
        let next = if index == 0 {
            entry.extra_subtitles.first().cloned()
        } else {
            None
        };
        let retired = next.as_ref().map_or(kind, |track| Kind::Extra(track.slot));
        (claim(&mut state, id, true)?, state.path(id), retired, next)
    };
    // Promote through the unused primary slot. The old primary and every
    // extra file remain untouched until the single index swap succeeds.
    let promoted = if let Some(next) = next {
        let cues = sidecar::subtitles(&media, retired, &next.file)?;
        Some(sidecar::caption(&cues)?)
    } else {
        None
    };
    let mut state = store.lock()?;
    let at = checked(&state, id, revision, &cancelled, true)?;
    let generation = nonce()?;
    let active = || !cancelled.load(Ordering::Acquire);
    if let Some(payload) = promoted {
        sidecar::publish_to(&mut state, at, Kind::Caption, payload, |state, file| {
            state.edit_while(
                |rows| {
                    let entry = &mut rows[at].entry;
                    entry.caption_nonce = Some(generation);
                    entry.item.subtitle = Some(entry.extra_subtitles.remove(0).language);
                    entry.subtitle_file = Some(file);
                },
                active,
            )
        })?;
    } else {
        state.edit_while(
            |rows| {
                let entry = &mut rows[at].entry;
                entry.caption_nonce = Some(generation);
                if index == 0 {
                    entry.item.subtitle = None;
                    entry.subtitle_file = None;
                } else {
                    entry.extra_subtitles.remove(index - 1);
                }
            },
            active,
        )?;
    }
    let _ = sidecar::retire_pair(&media, retired);
    describe(&state.rows[at].entry)
}
