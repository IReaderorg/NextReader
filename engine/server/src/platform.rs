//! Server-owned platform storage for web/desktop-window mode:
//! - Namespaced key-value vault (`<data-dir>/vault.json`) for app lock and trackers
//! - Atomic backup destination (`<data-dir>/backups/`)
//! - Content-addressed custom reader font storage (`<data-dir>/reader-fonts-v1/`)

use crate::ServerState;
use nextreader_source_host::runtime::sha256_hex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};

const MAX_KEY_BYTES: usize = 256;
const MAX_VALUE_BYTES: usize = 64 * 1024;
const MAX_PREF_VALUE_BYTES: usize = 512 * 1024;
const MAX_BACKUP_BYTES: usize = 128 * 1024 * 1024;
const MAX_FONT_BYTES: usize = 8 * 1024 * 1024;
const MAX_TRANSLATION_BYTES: usize = 2 * 1024 * 1024;

type VaultMap = BTreeMap<String, BTreeMap<String, String>>;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SavedTranslation {
    pub book_id: u32,
    pub chapter_index: u32,
    pub title: String,
    pub source_lang: String,
    pub target_lang: String,
    pub source_hash: String,
    pub text: String,
    pub updated_at_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SavedTranslationSummary {
    pub book_id: u32,
    pub chapter_index: u32,
    pub title: String,
    pub source_lang: String,
    pub target_lang: String,
    pub updated_at_ms: i64,
    pub char_count: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PrefEntry {
    #[serde(rename = "type")]
    pub kind: String,
    pub value: Value,
}

type PrefsMap = BTreeMap<String, PrefEntry>;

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
    let raw = fs::read(path).map_err(|e| format!("cannot read vault: {e}"))?;
    if raw.is_empty() {
        return Ok(BTreeMap::new());
    }
    let decrypted = crate::dpapi::unprotect_vault_bytes(&raw)?;
    let text = String::from_utf8(decrypted).map_err(|e| format!("corrupt vault utf8: {e}"))?;
    if text.trim().is_empty() {
        return Ok(BTreeMap::new());
    }
    serde_json::from_str(&text).map_err(|e| format!("corrupt vault: {e}"))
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
    let sealed = crate::dpapi::protect_vault_bytes(&encoded)?;
    write_atomic_replace(&path, &sealed, state.next_upload_id())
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

fn read_prefs(path: &Path) -> Result<PrefsMap, String> {
    if !path.exists() {
        return Ok(BTreeMap::new());
    }
    let raw = fs::read_to_string(path).map_err(|e| format!("cannot read preferences: {e}"))?;
    if raw.trim().is_empty() {
        return Ok(BTreeMap::new());
    }
    serde_json::from_str(&raw).map_err(|e| format!("corrupt preferences: {e}"))
}

fn validate_pref(kind: &str, value: &Value) -> Result<(), String> {
    let valid = match kind {
        "Bool" => value.is_boolean(),
        "Int" => value.is_i64() || value.is_u64(),
        "Double" => value.is_f64() || value.is_i64() || value.is_u64(),
        "String" => value.is_string(),
        "StringList" => value
            .as_array()
            .is_some_and(|items| items.iter().all(Value::is_string)),
        _ => false,
    };
    if !valid {
        return Err(format!("invalid preference value for type '{kind}'"));
    }
    let encoded_len = serde_json::to_vec(value)
        .map(|v| v.len())
        .unwrap_or(usize::MAX);
    if encoded_len > MAX_PREF_VALUE_BYTES {
        return Err("preference value exceeds size limit".into());
    }
    Ok(())
}

fn migrate_legacy_prefs_to_sqlite(state: &ServerState) -> Result<(), String> {
    let legacy_path = state.prefs_path();
    if !legacy_path.exists() {
        return Ok(());
    }
    let db = state.db_path();
    let existing = nextreader_engine::api::kv_get_all(db.clone())?;
    if !existing.is_empty() {
        return Ok(());
    }
    let legacy = read_prefs(&legacy_path)?;
    for (key, entry) in legacy {
        let Ok(json) = serde_json::to_string(&entry.value) else {
            continue;
        };
        let _ = nextreader_engine::api::kv_set(db.clone(), key, entry.kind, json);
    }
    let _ = fs::remove_file(&legacy_path);
    Ok(())
}

pub fn prefs_get_all(state: &ServerState) -> Result<PrefsMap, String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _db_guard = state
        .db_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    migrate_legacy_prefs_to_sqlite(state)?;
    let entries = nextreader_engine::api::kv_get_all(state.db_path())?;
    let mut map = BTreeMap::new();
    for entry in entries {
        if let Ok(value) = serde_json::from_str::<Value>(&entry.value_json) {
            map.insert(
                entry.key,
                PrefEntry {
                    kind: entry.value_type,
                    value,
                },
            );
        }
    }
    Ok(map)
}

pub fn prefs_set(state: &ServerState, key: &str, kind: &str, value: Value) -> Result<(), String> {
    check_identifier("preference key", key)?;
    validate_pref(kind, &value)?;
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _db_guard = state
        .db_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    migrate_legacy_prefs_to_sqlite(state)?;
    let value_json =
        serde_json::to_string(&value).map_err(|e| format!("cannot encode preference: {e}"))?;
    nextreader_engine::api::kv_set(
        state.db_path(),
        key.to_string(),
        kind.to_string(),
        value_json,
    )
}

pub fn prefs_remove(state: &ServerState, key: &str) -> Result<(), String> {
    check_identifier("preference key", key)?;
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _db_guard = state
        .db_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    migrate_legacy_prefs_to_sqlite(state)?;
    nextreader_engine::api::kv_remove(state.db_path(), key.to_string())
}

pub fn prefs_clear(
    state: &ServerState,
    prefix: &str,
    allow_list: Option<&[String]>,
) -> Result<(), String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _db_guard = state
        .db_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    migrate_legacy_prefs_to_sqlite(state)?;
    nextreader_engine::api::kv_clear(
        state.db_path(),
        prefix.to_string(),
        allow_list.map(|items| items.to_vec()),
    )
}

fn translation_file(state: &ServerState, book_id: u32, chapter_index: u32) -> PathBuf {
    state
        .translations_dir()
        .join(book_id.to_string())
        .join(format!("{chapter_index}.json"))
}

pub fn translation_save(state: &ServerState, entry: SavedTranslation) -> Result<(), String> {
    if entry.text.trim().is_empty() || entry.text.len() > MAX_TRANSLATION_BYTES {
        return Err("saved translation text is invalid or too large".into());
    }
    if entry.source_lang.len() > 32
        || entry.target_lang.len() > 32
        || entry.title.len() > 2048
        || entry.source_hash.len() > 128
    {
        return Err("saved translation metadata is invalid".into());
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let path = translation_file(state, entry.book_id, entry.chapter_index);
    let encoded =
        serde_json::to_vec(&entry).map_err(|e| format!("cannot encode saved translation: {e}"))?;
    if encoded.len() > MAX_TRANSLATION_BYTES + 16 * 1024 {
        return Err("saved translation exceeds size limit".into());
    }
    write_atomic_replace(&path, &encoded, state.next_upload_id())
}

pub fn translation_get(
    state: &ServerState,
    book_id: u32,
    chapter_index: u32,
) -> Result<Option<SavedTranslation>, String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let path = translation_file(state, book_id, chapter_index);
    if !path.exists() {
        return Ok(None);
    }
    let raw = fs::read(&path).map_err(|e| format!("cannot read saved translation: {e}"))?;
    if raw.len() > MAX_TRANSLATION_BYTES + 16 * 1024 {
        return Err("saved translation file exceeds size limit".into());
    }
    serde_json::from_slice(&raw)
        .map(Some)
        .map_err(|e| format!("corrupt saved translation: {e}"))
}

pub fn translation_list(
    state: &ServerState,
    book_id: Option<u32>,
) -> Result<Vec<SavedTranslationSummary>, String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let root = state.translations_dir();
    if !root.exists() {
        return Ok(Vec::new());
    }
    let book_dirs: Vec<PathBuf> = match book_id {
        Some(id) => {
            let dir = root.join(id.to_string());
            if dir.is_dir() { vec![dir] } else { Vec::new() }
        }
        None => fs::read_dir(&root)
            .map_err(|e| format!("cannot scan translations directory: {e}"))?
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.is_dir())
            .collect(),
    };
    let mut items = Vec::new();
    for dir in book_dirs {
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        for file in entries.flatten() {
            let path = file.path();
            if path.extension().and_then(|s| s.to_str()) != Some("json") {
                continue;
            }
            let Ok(raw) = fs::read(&path) else {
                continue;
            };
            if raw.len() > MAX_TRANSLATION_BYTES + 16 * 1024 {
                continue;
            }
            let Ok(entry) = serde_json::from_slice::<SavedTranslation>(&raw) else {
                continue;
            };
            items.push(SavedTranslationSummary {
                book_id: entry.book_id,
                chapter_index: entry.chapter_index,
                title: entry.title,
                source_lang: entry.source_lang,
                target_lang: entry.target_lang,
                updated_at_ms: entry.updated_at_ms,
                char_count: entry.text.chars().count() as u32,
            });
        }
    }
    items.sort_by(|a, b| {
        b.updated_at_ms
            .cmp(&a.updated_at_ms)
            .then_with(|| a.book_id.cmp(&b.book_id))
            .then_with(|| a.chapter_index.cmp(&b.chapter_index))
    });
    Ok(items)
}

pub fn translation_delete(
    state: &ServerState,
    book_id: u32,
    chapter_index: Option<u32>,
) -> Result<(), String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    match chapter_index {
        Some(index) => {
            let path = translation_file(state, book_id, index);
            if path.exists() {
                fs::remove_file(&path)
                    .map_err(|e| format!("cannot delete saved translation: {e}"))?;
            }
        }
        None => {
            let dir = state.translations_dir().join(book_id.to_string());
            if dir.exists() {
                fs::remove_dir_all(&dir)
                    .map_err(|e| format!("cannot delete book translations: {e}"))?;
            }
        }
    }
    Ok(())
}
