//! One non-blocking file lock protects the recording header and all committed lines.
//! A newline commits a record. Incomplete writes cannot become events on the next append.
use super::{Event, FILE_NAME, Level, MAX_BYTES, Recording, VERSION, fresh_id, valid_id};
use crate::data::ownership::{link, open_single};
use serde::{Deserialize, Serialize};
use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Seek, SeekFrom, Write},
    path::Path,
};

const STORAGE: &str = "trace.storage";
const UNSAFE: &str = "trace.unsafe";
const BUSY: &str = "trace.busy";
const CORRUPT: &str = "trace.corrupt";
const MAX_LINE: usize = 1024;
const OFF_SIZE: u64 = b"{\"nextreaderTrace\":1,\"level\":\"off\"}\n".len() as u64;

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Header {
    nextreader_trace: u8,
    level: Level,
    #[serde(skip_serializing_if = "Option::is_none")]
    generation: Option<String>,
}

fn storage(error: io::Error) -> &'static str {
    match error.kind() {
        io::ErrorKind::PermissionDenied => UNSAFE,
        io::ErrorKind::AlreadyExists | io::ErrorKind::WouldBlock => BUSY,
        _ => STORAGE,
    }
}

fn open(root: &Path, write: bool) -> Result<Option<File>, &'static str> {
    let dir = root.symlink_metadata().map_err(storage)?;
    if !dir.is_dir() || link(&dir) {
        return Err(UNSAFE);
    }
    let path = root.join(FILE_NAME);
    let file = match open_single(&path, OpenOptions::new().read(true).write(write)) {
        Ok(file) => file,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(storage(e)),
    };
    if write {
        file.try_lock().map_err(|_| BUSY)?;
    } else {
        file.try_lock_shared().map_err(|_| BUSY)?;
    }
    Ok(Some(file))
}

fn line(value: &impl Serialize) -> Result<Vec<u8>, &'static str> {
    let mut bytes = serde_json::to_vec(value).map_err(|_| CORRUPT)?;
    if bytes.len() >= MAX_LINE {
        return Err(CORRUPT);
    }
    bytes.push(b'\n');
    Ok(bytes)
}

fn header(file: &mut File) -> Result<(Header, u64), &'static str> {
    let mut bytes = Vec::new();
    file.take(128).read_to_end(&mut bytes).map_err(storage)?;
    let end = bytes.iter().position(|&b| b == b'\n').ok_or(CORRUPT)? + 1;
    let state: Header = serde_json::from_slice(&bytes[..end]).map_err(|_| CORRUPT)?;
    let valid = match state.level {
        Level::Off => state.generation.is_none(),
        _ => state.generation.as_deref().is_some_and(valid_id),
    };
    if !valid || state.nextreader_trace != VERSION || line(&state)? != bytes[..end] {
        return Err(CORRUPT);
    }
    Ok((state, end as u64))
}

/// Changing levels invalidates outstanding scopes and clears the previous recording.
pub fn configure(root: &Path, level: Level) -> Result<(), String> {
    configure_checked(root, level, true)
}

/// Check the previous level under the same lease used for changing it so
/// concurrent commands cannot clear a recording without confirmation.
pub fn configure_checked(root: &Path, level: Level, allow_clear: bool) -> Result<(), String> {
    let mut current = open(root, true)?;
    if let Some(file) = &mut current {
        let (old, start) = header(file)?;
        let len = file.metadata().map_err(storage)?.len();
        if level == old.level && len <= MAX_BYTES as u64 && (level != Level::Off || len == start) {
            return Ok(());
        }
        if !allow_clear && (old.level != Level::Off || len > start) {
            return Err("trace.confirmation".into());
        }
    } else if level == Level::Off {
        return Ok(());
    }
    let next = Header {
        nextreader_trace: VERSION,
        level,
        generation: (level != Level::Off).then(fresh_id).transpose()?,
    };
    let record = line(&next)?;
    let mut file = match current {
        Some(file) => file,
        None => {
            let file = open_single(
                &root.join(FILE_NAME),
                OpenOptions::new().read(true).write(true).create_new(true),
            )
            .map_err(storage)?;
            file.try_lock().map_err(|_| BUSY)?;
            file
        }
    };
    file.rewind().map_err(storage)?;
    file.set_len(0).map_err(storage)?;
    file.write_all(&record).map_err(storage)?;
    file.sync_data().map_err(storage)?;
    Ok(())
}

pub(super) fn active(root: &Path) -> Option<(Level, String)> {
    // Default and disabled profiles stop after a single metadata lookup.
    let entry = root.join(FILE_NAME).symlink_metadata().ok()?;
    if !entry.is_file() || link(&entry) || entry.len() <= OFF_SIZE || entry.len() > MAX_BYTES as u64
    {
        return None;
    }
    let mut file = open(root, false).ok()??;
    let (state, _) = header(&mut file).ok()?;
    Some((state.level, state.generation?))
}

pub fn level(root: &Path) -> Level {
    active(root).map_or(Level::Off, |(level, _)| level)
}

fn body(file: &mut File, start: u64) -> Result<Vec<u8>, &'static str> {
    file.seek(SeekFrom::Start(start)).map_err(storage)?;
    let budget = MAX_BYTES as u64 - start;
    let mut raw = Vec::new();
    file.take(budget + 1)
        .read_to_end(&mut raw)
        .map_err(storage)?;
    if raw.len() as u64 > budget {
        return Err(CORRUPT);
    }
    Ok(raw)
}

fn records(raw: &[u8], level: Level) -> impl Iterator<Item = Event> + '_ {
    raw.split_inclusive(|&byte| byte == b'\n')
        .filter_map(move |line| {
            if line.len() > MAX_LINE || line.first() != Some(&b'{') || line.last() != Some(&b'\n') {
                return None;
            }
            serde_json::from_slice::<Event>(line)
                .ok()
                .filter(|row| row.valid(level))
        })
}

/// Return committed, validated events in append order. Read the bounded snapshot
/// under the lease, then release it before deserializing individual records.
pub fn events(root: &Path, id: Option<&str>) -> Result<Vec<Event>, String> {
    read(root, id).map(|(_, rows)| rows)
}

pub fn snapshot(root: &Path) -> Result<(Level, Vec<Event>), String> {
    read(root, None)
}

fn read(root: &Path, id: Option<&str>) -> Result<(Level, Vec<Event>), String> {
    if id.is_some_and(|id| !valid_id(id)) {
        return Err("trace.invalid".into());
    }
    let Some(mut file) = open(root, false)? else {
        return Ok((Level::Off, Vec::new()));
    };
    let (state, start) = header(&mut file)?;
    if state.level == Level::Off {
        return Ok((Level::Off, Vec::new()));
    }
    let raw = body(&mut file, start)?;
    drop(file);
    Ok((
        state.level,
        records(&raw, state.level)
            .filter(|row| id.is_none_or(|id| row.id == id))
            .collect(),
    ))
}

/// Only the rare rollover or interrupted append re-reads older lines. Re-encode
/// validated events, never copy an untrusted tail verbatim into a new recording.
fn compact(file: &mut File, start: u64, level: Level) -> Result<(), &'static str> {
    let raw = body(file, start)?;
    let cut = raw.len().saturating_sub(MAX_BYTES / 2);
    let from = if cut == 0 {
        0
    } else {
        raw[cut..]
            .iter()
            .position(|&b| b == b'\n')
            .map_or(raw.len(), |i| cut + i + 1)
    };
    let mut clean = Vec::new();
    for row in records(&raw[from..], level) {
        let bytes = line(&row)?;
        if clean.len() + bytes.len() > MAX_BYTES / 2 {
            break;
        }
        clean.extend_from_slice(&bytes);
    }
    file.set_len(start).map_err(storage)?;
    file.seek(SeekFrom::Start(start)).map_err(storage)?;
    file.write_all(&clean).map_err(storage)?;
    Ok(())
}

pub(super) fn append(recording: &Recording, event: &Event) -> Result<(), &'static str> {
    let Some(mut file) = open(&recording.root, true)? else {
        return Ok(());
    };
    let (state, start) = header(&mut file)?;
    if state.generation.as_ref() != Some(&recording.generation) || state.level != recording.level {
        return Ok(());
    }
    if !event.valid(state.level) {
        return Err(CORRUPT);
    }
    let bytes = line(event)?;
    let size = file.metadata().map_err(storage)?.len();
    if size > MAX_BYTES as u64 {
        return Err(CORRUPT);
    }
    file.seek(SeekFrom::End(-1)).map_err(storage)?;
    let mut tail = [0];
    file.read_exact(&mut tail).map_err(storage)?;
    if tail[0] != b'\n' || size as usize + bytes.len() > MAX_BYTES {
        compact(&mut file, start, state.level)?;
    }
    file.write_all(&bytes).map_err(storage)
}
