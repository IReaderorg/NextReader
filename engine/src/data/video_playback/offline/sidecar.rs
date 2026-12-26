//! Only parsed plain-text cues and timing data belong here. The selected
//! stream's network locations, raw subtitle file and credentials stay out.
use super::{
    INVALID, LIMIT, STORAGE, VideoCue, VideoTimeline, ownership, sha256_hex,
    store::{self, State},
};
use serde::{Deserialize, Serialize};
use std::{
    fs::OpenOptions,
    io::{Read, Write},
    path::{Path, PathBuf},
};

// The original source response / caption file is capped at 2 MiB. JSON
// escaping and per-cue timestamps can expand a parsed subtitle at rest.
const MAX_BYTES: usize = 5 * 1024 * 1024;
pub(super) const MAX_CUES: usize = 6000;

#[derive(Clone, Copy)]
pub(super) enum Kind {
    Guide,
    Caption,
    Extra(ExtraSlot),
    Personal,
}

// Physical slots stay fixed as the ordered list changes. No path or suffix
// from a provider, a client or the on-disk index is passed to the filesystem.
#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(super) enum ExtraSlot {
    A,
    B,
    C,
}

impl ExtraSlot {
    pub const ALL: [Self; 3] = [Self::A, Self::B, Self::C];
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct ExtraCaption {
    pub language: String,
    pub slot: ExtraSlot,
    pub file: FileRef,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct FileRef {
    second: bool,
    bytes: u32,
    digest: String,
}

impl FileRef {
    pub fn size(&self) -> Result<i64, String> {
        if !(1..=MAX_BYTES).contains(&(self.bytes as usize)) || !store::digest(&self.digest) {
            return Err(STORAGE.into());
        }
        Ok(i64::from(self.bytes))
    }

    pub(super) fn revision(&self) -> &str {
        &self.digest
    }

    pub(super) fn read(&self, media: &Path, kind: Kind) -> Result<Vec<u8>, String> {
        let path = path(media, kind, self.second);
        store::ensure_media_path(&path)?;
        let size = self.size()? as u64;
        let file =
            ownership::open_single(&path, OpenOptions::new().read(true)).map_err(|_| STORAGE)?;
        let mut bytes = Vec::with_capacity(size as usize);
        file.take(size + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| STORAGE)?;
        if bytes.len() as u64 != size || sha256_hex(&bytes) != self.digest {
            return Err(STORAGE.into());
        }
        Ok(bytes)
    }
}

fn path(media: &Path, kind: Kind, second: bool) -> PathBuf {
    media.with_extension(match (kind, second) {
        (Kind::Caption, false) => "caption0",
        (Kind::Caption, true) => "caption1",
        (Kind::Extra(ExtraSlot::A), false) => "caption-a0",
        (Kind::Extra(ExtraSlot::A), true) => "caption-a1",
        (Kind::Extra(ExtraSlot::B), false) => "caption-b0",
        (Kind::Extra(ExtraSlot::B), true) => "caption-b1",
        (Kind::Extra(ExtraSlot::C), false) => "caption-c0",
        (Kind::Extra(ExtraSlot::C), true) => "caption-c1",
        (Kind::Guide, false) => "guide0",
        (Kind::Guide, true) => "guide1",
        (Kind::Personal, false) => "personal0",
        (Kind::Personal, true) => "personal1",
    })
}

pub(super) fn retire(media: &Path) -> Result<(), String> {
    for kind in [Kind::Guide, Kind::Caption, Kind::Personal] {
        retire_pair(media, kind)?;
    }
    for slot in ExtraSlot::ALL {
        retire_pair(media, Kind::Extra(slot))?;
    }
    Ok(())
}

pub(super) fn retire_pair(media: &Path, kind: Kind) -> Result<(), String> {
    for second in [false, true] {
        store::remove_single(&path(media, kind, second))?;
    }
    Ok(())
}

fn text_only(cue: &VideoCue) -> bool {
    cue.end_ms > cue.start_ms
        && safe_text(&cue.text, crate::domain::video::subtitles::MAX_CUE_BYTES)
}

pub(super) fn safe_text(text: &str, max_bytes: usize) -> bool {
    text.len() <= max_bytes
        && !text.trim().is_empty()
        && !text
            .chars()
            .any(|c| c.is_control() && !matches!(c, '\n' | '\r' | '\t'))
        && !text.contains("://")
        && !text.contains("//")
        && !(text.contains('=') && text.contains(['?', '&']))
}

fn valid_guide(timeline: &VideoTimeline) -> bool {
    timeline.preview_interval_ms.is_none()
        && timeline.markers.len() <= 256
        && timeline.transcript.len() <= MAX_CUES
        && timeline.transcript.iter().all(text_only)
        && timeline.markers.iter().all(|m| {
            m.end_ms > m.start_ms
                && matches!(
                    m.kind.as_str(),
                    "intro" | "outro" | "recap" | "preview" | "chapter" | "ad" | "highlight"
                )
        })
}

// Translated lines and JSON escapes can be much larger than the original
// track. Stop the encoder at the byte ceiling rather than allocating it all.
pub(super) fn serialize<T: Serialize + ?Sized>(value: &T) -> Result<Vec<u8>, String> {
    struct Bounded(Vec<u8>);
    impl Write for Bounded {
        fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
            if buf.len() > MAX_BYTES - self.0.len() {
                return Err(std::io::ErrorKind::WriteZero.into());
            }
            self.0.extend_from_slice(buf);
            Ok(buf.len())
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let mut bytes = Bounded(Vec::new());
    serde_json::to_writer(&mut bytes, value)
        .map_err(|error| if error.is_io() { LIMIT } else { STORAGE })?;
    Ok(bytes.0)
}

pub(super) fn guide(timeline: &VideoTimeline) -> Result<Option<Vec<u8>>, String> {
    if timeline.markers.is_empty() && timeline.transcript.is_empty() {
        return Ok(None);
    }
    // A storyboard is an online-only destination. Preserve the local marker
    // positions and timed text without preview controls or link-bearing cues.
    let mut local = timeline.clone();
    local.preview_interval_ms = None;
    local.transcript.retain(text_only);
    if local.markers.is_empty() && local.transcript.is_empty() {
        return Ok(None);
    }
    if !valid_guide(&local) {
        return Err(INVALID.into());
    }
    serialize(&local).map(Some)
}

pub(super) fn timeline(media: &Path, info: &FileRef) -> Result<VideoTimeline, String> {
    let timeline = serde_json::from_slice(&info.read(media, Kind::Guide)?).map_err(|_| STORAGE)?;
    if !valid_guide(&timeline) {
        return Err(STORAGE.into());
    }
    Ok(timeline)
}

pub(super) fn valid_caption(cues: &[VideoCue]) -> bool {
    (1..=MAX_CUES).contains(&cues.len())
        && cues.iter().all(text_only)
        && cues.is_sorted_by_key(|cue| cue.start_ms)
}

pub(super) fn caption(cues: &[VideoCue]) -> Result<Vec<u8>, String> {
    if !valid_caption(cues) {
        return Err(INVALID.into());
    }
    serialize(cues)
}

pub(super) fn subtitles(media: &Path, kind: Kind, info: &FileRef) -> Result<Vec<VideoCue>, String> {
    let cues: Vec<VideoCue> =
        serde_json::from_slice(&info.read(media, kind)?).map_err(|_| STORAGE)?;
    if !valid_caption(&cues) {
        return Err(STORAGE.into());
    }
    Ok(cues)
}

pub(super) fn publish_guide(state: &mut State, at: usize, payload: Vec<u8>) -> Result<(), String> {
    publish_to(state, at, Kind::Guide, payload, |state, info| {
        state.edit(|rows| {
            let entry = &mut rows[at].entry;
            entry.timeline_file = Some(info);
            entry.item.has_timeline = true;
        })
    })
}

pub(super) fn publish_personal(
    state: &mut State,
    at: usize,
    payload: Option<Vec<u8>>,
    current: impl FnOnce() -> bool,
) -> Result<Option<String>, String> {
    if let Some(payload) = payload {
        publish_to(state, at, Kind::Personal, payload, |state, info| {
            state.edit_while(|rows| rows[at].entry.personal_file = Some(info), current)
        })?;
        Ok(state.rows[at]
            .entry
            .personal_file
            .as_ref()
            .map(|file| file.digest.clone()))
    } else {
        let media = state.path(&state.rows[at].entry.item.id);
        state.edit_while(|rows| rows[at].entry.personal_file = None, current)?;
        for second in [false, true] {
            let _ = store::remove_single(&path(&media, Kind::Personal, second));
        }
        Ok(None)
    }
}

/// The index is the single publication point. Never truncate a referenced
/// file. A crash before the atomic index swap leaves the previous slot valid;
/// the next replacement or removal reclaims either unreferenced slot.
pub(super) fn publish_to(
    state: &mut State,
    at: usize,
    kind: Kind,
    payload: Vec<u8>,
    commit: impl FnOnce(&mut State, FileRef) -> Result<(), String>,
) -> Result<(), String> {
    let entry = &state.rows[at].entry;
    let media = state.path(&entry.item.id);
    let previous = match kind {
        Kind::Caption => entry.subtitle_file.as_ref(),
        Kind::Extra(slot) => entry
            .extra_subtitles
            .iter()
            .find(|track| track.slot == slot)
            .map(|track| &track.file),
        Kind::Guide => entry.timeline_file.as_ref(),
        Kind::Personal => entry.personal_file.as_ref(),
    };
    let old_slot = previous.map(|old| old.second);
    let second = old_slot == Some(false);
    let target = path(&media, kind, second);
    let info = FileRef {
        second,
        bytes: u32::try_from(payload.len()).map_err(|_| LIMIT)?,
        digest: sha256_hex(&payload),
    };
    info.size()?;
    store::remove_single(&target)?;
    let mut file = ownership::open_single(&target, OpenOptions::new().create_new(true).write(true))
        .map_err(|_| STORAGE)?;
    let written = file.write_all(&payload).and_then(|_| file.sync_all());
    drop(file);
    let result = written
        .map_err(|_| STORAGE.to_owned())
        .and_then(|()| commit(state, info));
    if result.is_err() {
        let _ = store::remove_single(&target);
    } else if let Some(old) = old_slot {
        let _ = store::remove_single(&path(&media, kind, old));
    }
    result
}
