//! Personal captions belong to a specific completed local copy. No client
//! path, source selection or provider track number can address this slot.
use super::super::{Asset, Player, UNAVAILABLE, current};
use super::{
    INVALID, LIMIT, PERMISSION, STALE, STORAGE, Saved, Store,
    sidecar::{self, FileRef, Kind},
    store::State,
    worker,
};
use crate::domain::{offline_media::PersonalCaptions, video::subtitles::MAX_CUE_BYTES};
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Weak};

const MAX_TRANSLATED_BYTES: usize = 4096;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Track {
    version: u8,
    // The verified file digest doubles as a revision. Give even a delete
    // and re-import of identical text a distinct review token.
    nonce: [u8; 16],
    captions: PersonalCaptions,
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
    let Asset::Local(saved) = &player.asset else { return Err(PERMISSION.into()) };
    if player.destination.is_some() || !Arc::ptr_eq(&saved.store, &Store::existing(dir)?) {
        return Err(PERMISSION.into());
    }
    run(&player, saved)
}

fn ready(state: &State, player: &Player, saved: &Saved) -> Result<usize, String> {
    let at = state.position(&saved.id)?;
    let item = &state.rows[at].entry.item;
    let lease = state.readers.get(&saved.id).and_then(Weak::upgrade).ok_or(STALE)?;
    if !player.active() || !Arc::ptr_eq(&lease, &saved.revoked)
        || item.state != "ready" || item.total as u64 != saved.total
        || state.path(&item.id) != saved.file
    {
        return Err(STALE.into());
    }
    Ok(at)
}

fn reviewed<'a>(
    state: &'a State, at: usize, revision: Option<&str>,
) -> Result<Option<&'a FileRef>, String> {
    let file = state.rows[at].entry.personal_file.as_ref();
    if file.map(FileRef::revision) != revision {
        return Err(STALE.into());
    }
    Ok(file)
}

// A picked file has already been decoded by the subtitle parser. A client
// may only send the resulting plain text, never track directives or tags.
fn plain(text: &str) -> bool {
    !text.contains("{\\") && !text.contains("-->") && !text.as_bytes().windows(2).any(|pair| {
        pair[0] == b'<' && (pair[1].is_ascii_alphabetic() || matches!(pair[1], b'/' | b'!' | b'?'))
    })
}

fn validate(track: &PersonalCaptions) -> Result<(), String> {
    if track.cues.len() > sidecar::MAX_CUES || track.translated.len() > sidecar::MAX_CUES
        || track.cues.iter().any(|cue| cue.text.len() > MAX_CUE_BYTES)
        || track.translated.iter().any(|text| text.len() > MAX_TRANSLATED_BYTES)
    {
        return Err(LIMIT.into());
    }
    if !(-5000..=5000).contains(&track.delay_ms) || !sidecar::valid_caption(&track.cues)
        || track.cues.iter().any(|cue| !plain(&cue.text))
    {
        return Err(INVALID.into());
    }
    if track.translated.is_empty() && track.target.is_none() {
        return Ok(());
    }
    let target = track.target.as_deref().ok_or(INVALID)?;
    if target.len() > 12 || !crate::data::reading_rules::language(&target.to_ascii_lowercase())
        || track.translated.len() != track.cues.len()
        // One entry per cue. Preserve the translator's plain-text line
        // breaks within each entry under the same rules as original cues.
        || track.translated.iter().any(|text| {
            !sidecar::safe_text(text, MAX_TRANSLATED_BYTES) || !plain(text)
        })
    {
        return Err(INVALID.into());
    }
    Ok(())
}

fn encode(captions: PersonalCaptions) -> Result<Vec<u8>, String> {
    validate(&captions)?;
    let mut nonce = [0; 16];
    getrandom::fill(&mut nonce).map_err(|_| UNAVAILABLE)?;
    sidecar::serialize(&Track { version: 1, nonce, captions })
}

fn decode(bytes: &[u8]) -> Result<PersonalCaptions, String> {
    let track: Track = serde_json::from_slice(bytes).map_err(|_| STORAGE)?;
    if track.version != 1 || validate(&track.captions).is_err() {
        return Err(STORAGE.into());
    }
    Ok(track.captions)
}

pub fn personal_revision(
    dir: &str, ticket: &str, incognito: bool,
) -> Result<Option<String>, String> {
    local(dir, ticket, incognito, |player, saved| {
        let state = saved.store.lock()?;
        let at = ready(&state, player, saved)?;
        Ok(state.rows[at].entry.personal_file.as_ref().map(|file| file.revision().to_owned()))
    })
}

pub fn personal_load(
    dir: &str, ticket: &str, revision: &str, incognito: bool,
) -> Result<PersonalCaptions, String> {
    local(dir, ticket, incognito, |player, saved| {
        let _slot = worker::Slot::subtitle()?;
        let file = {
            let state = saved.store.lock()?;
            let at = ready(&state, player, saved)?;
            reviewed(&state, at, Some(revision))?.cloned().ok_or(STALE)?
        };
        // Do not block playback, downloads or removal during a bounded read.
        // If a concurrent publication retired the file, report a stale review.
        let result = file.read(&saved.file, Kind::Personal).and_then(|bytes| decode(&bytes));
        let state = saved.store.lock()?;
        let at = ready(&state, player, saved)?;
        let _ = reviewed(&state, at, Some(revision))?;
        result
    })
}

pub fn personal_save(
    dir: &str,
    ticket: &str,
    revision: Option<&str>,
    captions: Option<PersonalCaptions>,
    approved: bool,
    incognito: bool,
) -> Result<Option<String>, String> {
    if !approved {
        return Err(PERMISSION.into());
    }
    local(dir, ticket, incognito, |player, saved| {
        if revision.is_none() && captions.is_none() {
            return Err(STALE.into());
        }
        let _slot = worker::Slot::subtitle()?;
        {
            let state = saved.store.lock()?;
            let at = ready(&state, player, saved)?;
            let _ = reviewed(&state, at, revision)?;
        }
        let payload = captions.map(encode).transpose()?;
        let mut state = saved.store.lock()?;
        let at = ready(&state, player, saved)?;
        let _ = reviewed(&state, at, revision)?;
        sidecar::publish_personal(&mut state, at, payload, || player.active())
    })
}
