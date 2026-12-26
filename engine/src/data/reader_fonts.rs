//! Shared content-addressed reader font store. Old native files already
//! contain a marker. Old server files contain the exact SFNT bytes.
use super::sqlite::SqliteLibrary;
use crate::domain::reader_font::{MAX_BYTES, ReaderFontInfo, verified_name};
use nextreader_source_host::runtime::sha256_hex;
use rusqlite::{Connection, TransactionBehavior};
use std::collections::HashSet;
use std::fs::{self, File, Metadata, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;

pub(crate) mod google;

const INVALID: &str = "font.invalid";
const MISMATCH: &str = "font.mismatch";
const IO: &str = "font.storage";
const LIMIT: &str = "font.limit";
const MAX_RECORDS: usize = 32;
const MAX_TOTAL: u64 = 64 * 1024 * 1024;
const SCAN_LIMIT: usize = 4096;
const RECORD_DIR: &str = "reader-fonts-v1";
static WRITER: Mutex<()> = Mutex::new(());

fn valid_digest(digest: &str) -> bool {
    digest.len() == 64 && digest.bytes().all(|b| matches!(b,b'0'..=b'9'|b'a'..=b'f'))
}

fn plain(meta: &Metadata) -> bool {
    !super::ownership::link(meta)
}

fn metadata(path: &Path) -> Result<Option<Metadata>, String> {
    match path.symlink_metadata() {
        Ok(m) if plain(&m) => Ok(Some(m)),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
        _ => Err(IO.into()),
    }
}

fn directory(db: &str, create: bool) -> Result<Option<PathBuf>, String> {
    let path = Path::new(db);
    if db == ":memory:"
        || path.file_name().is_none()
        || path.components().any(|part| part == Component::ParentDir)
    {
        return Err(IO.into());
    }
    let root = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    if !metadata(root)?.is_some_and(|m| m.is_dir()) {
        return Err(IO.into());
    }
    let folder = root.join(RECORD_DIR);
    if create && metadata(&folder)?.is_none() {
        match fs::create_dir(&folder) {
            Ok(()) => {}
            Err(e) if e.kind() == ErrorKind::AlreadyExists => {}
            Err(_) => return Err(IO.into()),
        }
    }
    match metadata(&folder)? {
        Some(m) if m.is_dir() => Ok(Some(folder)),
        None if !create => Ok(None),
        _ => Err(IO.into()),
    }
}

fn open_regular(path: &Path, lock: bool) -> Result<File, String> {
    super::ownership::open_guarded(path, OpenOptions::new().read(true).write(lock).create(lock))
        .map_err(|_| IO.into())
}

// The server and native app can own this library in different processes.
// A competing writer can retry without changing a single byte.
fn lock(folder: &Path) -> Result<File, String> {
    let path = folder.join(".writer.lock");
    if metadata(&path)?.is_some_and(|m| !m.is_file()) {
        return Err(IO.into());
    }
    let file = open_regular(&path, true)?;
    file.try_lock().map_err(|_| IO)?;
    Ok(file)
}

fn marker(digest: &str) -> String {
    format!("NextReader font v1\n{digest}\n")
}

struct Record {
    data: Vec<u8>,
    marked: bool,
}

fn record(path: &Path, digest: &str) -> Result<Option<Record>, String> {
    let Some(info) = metadata(path)? else {
        return Ok(None);
    };
    let prefix = marker(digest);
    let limit = (MAX_BYTES + prefix.len()) as u64;
    if !info.is_file() || info.len() > limit {
        return Err(INVALID.into());
    }
    let file = open_regular(path, false)?;
    let mut bytes = Vec::with_capacity(info.len() as usize);
    file.take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| IO)?;
    if bytes.len() as u64 != info.len() {
        return Err(IO.into());
    }
    let marked = bytes.starts_with(prefix.as_bytes());
    if marked {
        bytes.drain(..prefix.len());
    }
    Ok(Some(Record {
        data: bytes,
        marked,
    }))
}

fn publish(path: &Path, digest: &str, data: &[u8], replace: bool) -> Result<(), String> {
    let folder = path.parent().ok_or(IO)?;
    if !metadata(folder)?.is_some_and(|m| m.is_dir()) {
        return Err(IO.into());
    }
    let mut temp = tempfile::Builder::new()
        .prefix(".pending-")
        .tempfile_in(folder)
        .map_err(|_| IO)?;
    temp.write_all(marker(digest).as_bytes()).map_err(|_| IO)?;
    temp.write_all(data).map_err(|_| IO)?;
    temp.as_file().sync_all().map_err(|_| IO)?;
    if replace {
        temp.persist(path).map_err(|_| IO)?;
    } else {
        temp.persist_noclobber(path).map_err(|_| IO)?;
    }
    #[cfg(unix)]
    File::open(folder)
        .and_then(|dir| dir.sync_all())
        .map_err(|_| IO)?;
    Ok(())
}

fn inventory(folder: &Path) -> Result<Vec<(String, Metadata)>, String> {
    let mut rows = Vec::new();
    for (index, entry) in fs::read_dir(folder).map_err(|_| IO)?.enumerate() {
        if index >= SCAN_LIMIT {
            return Err(LIMIT.into());
        }
        let file = entry.map_err(|_| IO)?;
        let file_name = file.file_name();
        let Some(id) = file_name
            .to_str()
            .and_then(|name| name.strip_suffix(".nrf"))
            .filter(|id| valid_digest(id))
        else {
            continue;
        };
        let meta = file.metadata().map_err(|_| IO)?;
        if meta.is_file() && plain(&meta) {
            rows.push((id.to_owned(), meta));
        }
    }
    Ok(rows)
}

fn check_quota(folder: &Path, digest: &str, bytes: usize) -> Result<(), String> {
    let mut count = 1;
    // Legacy files have no marker. Count actual disk bytes for both formats
    // so an unknown record cannot hide space behind an assumed header.
    let mut total = (bytes + marker(digest).len()) as u64;
    for (id, meta) in inventory(folder)? {
        if id == digest {
            continue;
        }
        count += 1;
        total = total.saturating_add(meta.len());
        if count > MAX_RECORDS || total > MAX_TOTAL {
            return Err(LIMIT.into());
        }
    }
    Ok(())
}

pub fn save(db: &str, data: &[u8], digest: Option<&str>) -> Result<ReaderFontInfo, String> {
    save_with(db, data, digest, |_| Ok(()))
}

// Publish the shelf entry while holding the same cross-process lock as collection.
fn save_with(
    db: &str,
    data: &[u8],
    digest: Option<&str>,
    remember: impl FnOnce(&ReaderFontInfo) -> Result<(), String>,
) -> Result<ReaderFontInfo, String> {
    if data.is_empty() || data.len() > MAX_BYTES || digest.is_some_and(|id| !valid_digest(id)) {
        return Err(INVALID.into());
    }
    let _writer = WRITER.lock().map_err(|_| IO)?;
    let id = sha256_hex(data);
    if digest.is_some_and(|expected| expected != id) {
        return Err(MISMATCH.into());
    }
    let name = verified_name(data).ok_or(INVALID)?;
    let face = ReaderFontInfo {
        digest: id,
        name,
        size: data.len() as u32,
    };
    let folder = directory(db, true)?.ok_or(IO)?;
    let _lock = lock(&folder)?;
    let path = folder.join(format!("{}.nrf", face.digest));
    let replace = if let Some(old) = record(&path, &face.digest)? {
        if old.marked && old.data == data {
            remember(&face)?;
            return Ok(face);
        }
        // Explicit reimport can repair a damaged marked record. Unmarked
        // legacy files must already match the validated bytes exactly.
        if !old.marked && old.data != data {
            return Err(INVALID.into());
        }
        true
    } else {
        false
    };
    check_quota(&folder, &face.digest, data.len())?;
    publish(&path, &face.digest, data, replace)?;
    remember(&face)?;
    Ok(face)
}

pub fn read(
    db: &str,
    digest: &str,
    name: Option<&str>,
    size: Option<u32>,
) -> Result<Option<Vec<u8>>, String> {
    if !valid_digest(digest) {
        return Err(INVALID.into());
    }
    let _guard = WRITER.lock().map_err(|_| IO)?;
    let Some(folder) = directory(db, false)? else {
        return Ok(None);
    };
    let path = folder.join(format!("{digest}.nrf"));
    let Some(saved) = record(&path, digest)? else {
        return Ok(None);
    };
    if size.is_some_and(|n| n as usize != saved.data.len()) || sha256_hex(&saved.data) != digest {
        return Err(MISMATCH.into());
    }
    let checked = verified_name(&saved.data).ok_or(INVALID)?;
    if name.is_some_and(|expected| expected != checked) {
        return Err(MISMATCH.into());
    }
    if !saved.marked {
        // Read-only libraries can still use a verified legacy font. Failed
        // conversion leaves the old bytes intact so the next open retries.
        if let Ok(_lock) = lock(&folder)
            && check_quota(&folder, digest, saved.data.len()).is_ok()
            && let Ok(Some(old)) = record(&path, digest)
            && !old.marked
            && old.data == saved.data
        {
            let _ = publish(&path, digest, &saved.data, true);
        }
    }
    Ok(Some(saved.data))
}

/// Removing a font in an older window must not clear a newer selection.
/// The app preference is a JSON string containing the encoded font record.
/// Compare and remove with one statement, keeping unrelated keys untouched.
pub fn deselect(db: &str, digest: &str) -> Result<(), String> {
    if !valid_digest(digest) {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open(db).map_err(|_| IO)?;
    library
        .connection()
        .execute(
            "DELETE FROM app_kv
             WHERE key='flutter.readerFont.v1' AND value_type='String'
               AND CASE WHEN octet_length(value_json)<=8192
                   THEN json_extract(json_extract(value_json, '$'), '$.digest') END = ?1",
            [digest],
        )
        .map_err(|_| IO)?;
    Ok(())
}

// Verify ownership before the short SQLite transaction. Refuse to delete a
// file if another client changed the selected face since this request began.
fn active(conn: &Connection, keep: &mut HashSet<String>) -> Result<(), String> {
    let mut stmt = conn
        .prepare(
            "SELECT CASE WHEN value_type='String' AND octet_length(value_json)<=8192
                    THEN value_json END
             FROM app_kv WHERE key IN ('flutter.readerFont.v1','readerFont.v1')",
        )
        .map_err(|_| IO)?;
    let rows = stmt
        .query_map([], |r| r.get::<_, String>(0))
        .map_err(|_| IO)?;
    for row in rows {
        let text: String = serde_json::from_str(&row.map_err(|_| IO)?).map_err(|_| IO)?;
        let face: ReaderFontInfo = serde_json::from_str(&text).map_err(|_| IO)?;
        keep.insert(face.digest);
    }
    Ok(())
}

fn owned(path: &Path, digest: &str) -> Result<Record, String> {
    let file = record(path, digest)?.ok_or(IO)?;
    if !file.marked || sha256_hex(&file.data) != digest || verified_name(&file.data).is_none() {
        return Err(INVALID.into());
    }
    Ok(file)
}

fn remove_unchanged(path: &Path, info: &Metadata) -> Result<bool, String> {
    if let Some(now) = metadata(path)?
        && now.is_file()
        && info.len() == now.len()
        && info.modified().map_err(|_| IO)? == now.modified().map_err(|_| IO)?
    {
        fs::remove_file(path).map_err(|_| IO)?;
        return Ok(true);
    }
    Ok(false)
}

pub fn collect(db: &str, keep: &[String]) -> Result<(), String> {
    if keep.len() > MAX_RECORDS || keep.iter().any(|d| !valid_digest(d)) {
        return Err(INVALID.into());
    }
    let mut retained: HashSet<String> = keep.iter().cloned().collect();
    let _writer = WRITER.lock().map_err(|_| IO)?;
    let Some(folder) = directory(db, false)? else {
        return Ok(());
    };
    let _lock = lock(&folder)?;
    let mut library = if metadata(Path::new(db))?.is_some() {
        Some(SqliteLibrary::open(db).map_err(|_| IO)?)
    } else {
        None
    };
    if let Some(lib) = library.as_mut() {
        google::retain_downloads(lib.connection(), &mut retained)?;
    }
    let mut candidates = Vec::new();
    let mut budget = 2 * MAX_TOTAL;
    for (id, info) in inventory(&folder)? {
        if retained.contains(&id) {
            continue;
        }
        budget = budget.checked_sub(info.len()).ok_or(LIMIT)?;
        let path = folder.join(format!("{id}.nrf"));
        if owned(&path, &id).is_ok() {
            candidates.push((id, path, info));
        }
    }
    if candidates.is_empty() {
        return Ok(());
    }
    let transaction = library
        .as_mut()
        .map(|lib| {
            lib.connection()
                .transaction_with_behavior(TransactionBehavior::Immediate)
        })
        .transpose()
        .map_err(|_| IO)?;
    if let Some(tx) = &transaction {
        active(tx, &mut retained)?;
    }
    for (id, path, info) in candidates {
        if !retained.contains(&id) {
            remove_unchanged(&path, &info)?;
        }
    }
    if let Some(tx) = transaction {
        tx.commit().map_err(|_| IO)?;
    }
    Ok(())
}
