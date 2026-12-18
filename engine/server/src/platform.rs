//! Server-owned platform storage for web/desktop-window mode:
//! - Namespaced key-value vault (`<data-dir>/vault.json`) for app lock and trackers
//! - Atomic backup destination (`<data-dir>/backups/`)
//! - Content-addressed custom reader font storage (`<data-dir>/reader-fonts-v1/`)

use crate::ServerState;
use nextreader_source_host::runtime::sha256_hex;
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

const MAX_KEY_BYTES: usize = 256;
const MAX_VALUE_BYTES: usize = 64 * 1024;
const MAX_BACKUP_BYTES: usize = 128 * 1024 * 1024;
const MAX_FONT_BYTES: usize = 8 * 1024 * 1024;

type VaultMap = BTreeMap<String, BTreeMap<String, String>>;

fn check_identifier(label: &str, value: &str) -> Result<(), String> {
    if value.is_empty() || value.len() > MAX_KEY_BYTES || value.contains('\0') {
        return Err(format!("invalid {label}"));
    }
    Ok(())
}

fn check_digest(digest: &str) -> Result<(), String> {
    if digest.len() != 64
        || !digest
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        return Err("invalid font digest".into());
    }
    Ok(())
}

fn check_backup_name(name: &str) -> Result<(), String> {
    let Some(rest) = name.strip_prefix("NextReader-") else {
        return Err("invalid backup name".into());
    };
    let Some(stamp) = rest.strip_suffix(".nrb") else {
        return Err("invalid backup name".into());
    };
    if !(15..=32).contains(&stamp.len())
        || !stamp
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'T' | b'-'))
    {
        return Err("invalid backup name".into());
    }
    Ok(())
}

fn write_atomic_replace(path: &Path, bytes: &[u8], nonce: u64) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("cannot prepare directory: {e}"))?;
    }
    let tmp = path.with_extension(format!("tmp.{nonce}"));
    let write_res = (|| -> std::io::Result<()> {
        let mut file = OpenOptions::new().write(true).create_new(true).open(&tmp)?;
        file.write_all(bytes)?;
        file.sync_all()?;
        Ok(())
    })();
    if let Err(e) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(format!("cannot write file: {e}"));
    }
    if let Err(e) = fs::rename(&tmp, path) {
        // Windows rename fails if the destination already exists.
        if path.exists() {
            let _ = fs::remove_file(path);
            if let Err(e2) = fs::rename(&tmp, path) {
                let _ = fs::remove_file(&tmp);
                return Err(format!("cannot replace file: {e2}"));
            }
        } else {
            let _ = fs::remove_file(&tmp);
            return Err(format!("cannot commit file: {e}"));
        }
    }
    Ok(())
}

fn read_vault(path: &Path) -> Result<VaultMap, String> {
    if !path.exists() {
        return Ok(BTreeMap::new());
    }
    let raw = fs::read_to_string(path).map_err(|e| format!("cannot read vault: {e}"))?;
    if raw.trim().is_empty() {
        return Ok(BTreeMap::new());
    }
    serde_json::from_str(&raw).map_err(|e| format!("corrupt vault: {e}"))
}

pub fn vault_read(
    state: &ServerState,
    namespace: &str,
    key: &str,
) -> Result<Option<String>, String> {
    check_identifier("namespace", namespace)?;
    check_identifier("key", key)?;
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let map = read_vault(&state.vault_path())?;
    Ok(map.get(namespace).and_then(|ns| ns.get(key)).cloned())
}

pub fn vault_replace(
    state: &ServerState,
    namespace: &str,
    key: &str,
    value: Option<String>,
) -> Result<(), String> {
    check_identifier("namespace", namespace)?;
    check_identifier("key", key)?;
    if let Some(ref v) = value
        && (v.len() > MAX_VALUE_BYTES || v.contains('\0'))
    {
        return Err("invalid vault value".into());
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let path = state.vault_path();
    let mut map = read_vault(&path)?;
    match value {
        Some(v) => {
            map.entry(namespace.to_string())
                .or_default()
                .insert(key.to_string(), v);
        }
        None => {
            if let Some(ns) = map.get_mut(namespace) {
                ns.remove(key);
                if ns.is_empty() {
                    map.remove(namespace);
                }
            }
        }
    }
    let encoded =
        serde_json::to_vec_pretty(&map).map_err(|e| format!("cannot encode vault: {e}"))?;
    write_atomic_replace(&path, &encoded, state.next_upload_id())
}

pub fn storage_backup_dir(state: &ServerState) -> Result<(String, String), String> {
    let dir = state.backups_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("cannot prepare backups directory: {e}"))?;
    let id = dir.to_string_lossy().into_owned();
    let label = dir
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|s| !s.is_empty())
        .unwrap_or("backups")
        .to_string();
    Ok((id, label))
}

pub fn storage_write_backup(
    state: &ServerState,
    name: &str,
    data: &[u8],
) -> Result<String, String> {
    check_backup_name(name)?;
    if data.is_empty() || data.len() > MAX_BACKUP_BYTES {
        return Err("backup size is invalid".into());
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let dir = state.backups_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("cannot prepare backups directory: {e}"))?;
    let target = dir.join(name);
    if target.exists() {
        return Err("a backup file already has this name".into());
    }
    let tmp = dir.join(format!(".nextreader-{}.tmp", state.next_upload_id()));
    let write_res = (|| -> std::io::Result<()> {
        let mut file = OpenOptions::new().write(true).create_new(true).open(&tmp)?;
        file.write_all(data)?;
        file.sync_all()?;
        Ok(())
    })();
    if let Err(e) = write_res {
        let _ = fs::remove_file(&tmp);
        return Err(format!("cannot write backup: {e}"));
    }
    if target.exists() {
        let _ = fs::remove_file(&tmp);
        return Err("a backup file already has this name".into());
    }
    if let Err(e) = fs::rename(&tmp, &target) {
        let _ = fs::remove_file(&tmp);
        return Err(format!("cannot publish backup: {e}"));
    }
    Ok(target.to_string_lossy().into_owned())
}

fn font_file(dir: &Path, digest: &str) -> PathBuf {
    dir.join(format!("{digest}.nrf"))
}

pub fn font_save(state: &ServerState, digest: &str, data: &[u8]) -> Result<(), String> {
    check_digest(digest)?;
    if data.is_empty() || data.len() > MAX_FONT_BYTES {
        return Err("font size is invalid".into());
    }
    if sha256_hex(data) != digest {
        return Err("font digest mismatch".into());
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let dir = state.fonts_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("cannot prepare fonts directory: {e}"))?;
    let target = font_file(&dir, digest);
    if target.exists() {
        return Ok(());
    }
    write_atomic_replace(&target, data, state.next_upload_id())
}

pub fn font_read(state: &ServerState, digest: &str) -> Result<Option<Vec<u8>>, String> {
    check_digest(digest)?;
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let target = font_file(&state.fonts_dir(), digest);
    if !target.exists() {
        return Ok(None);
    }
    let meta = fs::metadata(&target).map_err(|e| format!("cannot inspect font: {e}"))?;
    if !meta.is_file() || meta.len() as usize > MAX_FONT_BYTES {
        return Err("saved font is invalid".into());
    }
    let data = fs::read(&target).map_err(|e| format!("cannot read font: {e}"))?;
    if sha256_hex(&data) != digest {
        return Err("saved font digest mismatch".into());
    }
    Ok(Some(data))
}

pub fn font_collect(state: &ServerState, keep: &[String]) -> Result<(), String> {
    let mut retained = HashSet::new();
    for digest in keep {
        check_digest(digest)?;
        retained.insert(format!("{digest}.nrf"));
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let dir = state.fonts_dir();
    if !dir.exists() {
        return Ok(());
    }
    let entries = fs::read_dir(&dir).map_err(|e| format!("cannot scan fonts directory: {e}"))?;
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(name_str) = name.to_str() else {
            continue;
        };
        if name_str.ends_with(".nrf") && !retained.contains(name_str) {
            let _ = fs::remove_file(entry.path());
        }
    }
    Ok(())
}
