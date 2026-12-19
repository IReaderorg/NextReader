//! Server-owned platform storage for web/desktop-window mode:
//! - Shared device-bound cloud credentials and a file vault for app lock and trackers
//! - Atomic backup destination (`<data-dir>/backups/`)
//! - Content-addressed custom reader font storage (`<data-dir>/reader-fonts-v1/`)

use crate::ServerState;
use nextreader_engine::data::credentials as cloud;
use nextreader_engine::data::kv::{self, KvEntry, LegacySource};
use nextreader_source_host::runtime::sha256_hex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;

const MAX_VALUE_BYTES: usize = 64 * 1024;
const MAX_BACKUP_BYTES: usize = 128 * 1024 * 1024;
const MAX_FONT_BYTES: usize = 8 * 1024 * 1024;
const MAX_TRANSLATION_BYTES: usize = 2 * 1024 * 1024;
const CLOUD_NAMESPACE: &str = "nextreader_cloud";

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
    if value.is_empty() || value.len() > kv::MAX_KEY_BYTES || value.contains('\0') {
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
    // Never unlink a working vault to retry a failed atomic replacement.
    if let Err(e) = fs::rename(&tmp, path) {
        let _ = fs::remove_file(&tmp);
        return Err(format!("cannot commit file: {e}"));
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
    if namespace == CLOUD_NAMESPACE {
        prepare_cloud_vault(state)?;
        return cloud::read(&state.db_path(), key);
    }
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
    if let Some(ref v) = value {
        validate_vault_value(v)?;
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if namespace == CLOUD_NAMESPACE {
        prepare_cloud_vault(state)?;
        return cloud::replace(&state.db_path(), key, value);
    }
    let mut map = read_vault(&state.vault_path())?;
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
    write_vault(state, &map)
}

pub fn cloud_replace_if_unchanged(
    state: &ServerState,
    key: &str,
    expected: Option<String>,
    value: Option<String>,
) -> Result<bool, String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    prepare_cloud_vault(state)?;
    cloud::replace_if_unchanged(&state.db_path(), key, expected, value)
}

fn validate_vault_value(value: &str) -> Result<(), String> {
    if value.len() > MAX_VALUE_BYTES || value.contains('\0') {
        return Err("invalid vault value".into());
    }
    Ok(())
}

fn write_vault(state: &ServerState, map: &VaultMap) -> Result<(), String> {
    let encoded =
        serde_json::to_vec_pretty(map).map_err(|e| format!("cannot encode vault: {e}"))?;
    let sealed = crate::dpapi::protect_vault_bytes(&encoded)?;
    write_atomic_replace(&state.vault_path(), &sealed, state.next_upload_id())
}

// The caller holds platform_lock. Acquire db_lock in the same order as prefs_*.
// Migrate before a sign-out too, so a stale preference cannot revive a session.
fn prepare_cloud_vault(state: &ServerState) -> Result<(), String> {
    if !cfg!(target_os = "windows") {
        return Err("Encrypted cloud credential storage is unavailable on this server.".into());
    }
    if state.cloud_credentials_migrated.load(Ordering::Relaxed) && !state.prefs_path().exists() {
        return Ok(());
    }
    let _db_guard = state.db_lock.lock().unwrap_or_else(|e| e.into_inner());
    migrate_preferences(state, PreferenceAccess::Vault)?;
    Ok(())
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

fn read_prefs(path: &Path) -> Result<Option<PrefsMap>, String> {
    const INVALID: &str = "Cannot import legacy preferences. Repair the original file and retry.";
    let file = match fs::File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(INVALID.into()),
    };
    if file.metadata().map_err(|_| INVALID)?.len() > kv::MAX_LEGACY_BYTES as u64 {
        return Err(INVALID.into());
    }
    let mut raw = Vec::new();
    file.take(kv::MAX_LEGACY_BYTES as u64 + 1)
        .read_to_end(&mut raw)
        .map_err(|_| INVALID)?;
    if raw.len() > kv::MAX_LEGACY_BYTES {
        return Err(INVALID.into());
    }
    // The ordinary map decoder silently overwrites repeated keys. Validate
    // before consuming the original, including when cleanup is being retried.
    struct LegacyMap;
    impl<'de> serde::de::Visitor<'de> for LegacyMap {
        type Value = PrefsMap;
        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("a legacy preference map")
        }
        fn visit_map<A: serde::de::MapAccess<'de>>(
            self,
            mut entries: A,
        ) -> Result<PrefsMap, A::Error> {
            use serde::de::Error;
            let mut map = PrefsMap::new();
            while let Some(key) = entries.next_key::<String>()? {
                if map.len() >= kv::MAX_LEGACY_ENTRIES || map.contains_key(&key) {
                    return Err(A::Error::custom(INVALID));
                }
                let entry: PrefEntry = entries.next_value()?;
                // Credentials are stripped before the ordinary batch reaches
                // the engine, so check their legacy shape at this boundary.
                if is_cloud_credential(&key) {
                    let secret = entry
                        .value
                        .as_str()
                        .ok_or_else(|| A::Error::custom(INVALID))?;
                    if entry.kind != "String" || secret.is_empty() {
                        return Err(A::Error::custom(INVALID));
                    }
                    validate_vault_value(secret).map_err(A::Error::custom)?;
                }
                map.insert(key, entry);
            }
            Ok(map)
        }
    }
    let mut decoder = serde_json::Deserializer::from_slice(&raw);
    let map = serde::Deserializer::deserialize_map(&mut decoder, LegacyMap).map_err(|_| INVALID)?;
    decoder.end().map_err(|_| INVALID)?;
    Ok(Some(map))
}

fn is_cloud_credential(key: &str) -> bool {
    cloud::KEYS.contains(&key.strip_prefix("flutter.").unwrap_or(key))
}

/// The shared store wins over the file vault, app_kv and old preference file.
/// Each insert verifies the encrypted replacement before plaintext cleanup.
fn migrate_credentials(
    state: &ServerState,
    current: &mut PrefsMap,
    legacy: &mut PrefsMap,
) -> Result<bool, String> {
    let mut credentials = PrefsMap::new();
    let mut remove = Vec::new();
    for key in cloud::KEYS {
        for name in [format!("flutter.{key}"), key.to_owned()] {
            if let Some(entry) = current.remove(&name) {
                credentials.entry(key.to_owned()).or_insert(entry);
                remove.push(name);
            }
        }
        for name in [format!("flutter.{key}"), key.to_owned()] {
            if let Some(entry) = legacy.remove(&name) {
                credentials.entry(key.to_owned()).or_insert(entry);
            }
        }
    }
    // The non-Windows server lacks an encrypted vault. Keep the original
    // stores for recovery without exposing their secrets to prefs_get_all.
    if !cfg!(target_os = "windows") {
        return Ok(credentials.is_empty());
    }
    let path = state.vault_path();
    let mut vault = read_vault(&path)?;
    let db = state.db_path();
    let mut changed = false;
    if let Some(namespace) = vault.get_mut(CLOUD_NAMESPACE) {
        for key in cloud::KEYS {
            if let Some(value) = namespace.remove(key) {
                cloud::import(&db, key, value)?;
                credentials.remove(key);
                changed = true;
            }
        }
        if namespace.is_empty() {
            vault.remove(CLOUD_NAMESPACE);
        }
    }
    for (key, entry) in credentials {
        let Value::String(secret) = entry.value else {
            return Err("Invalid legacy cloud credential.".into());
        };
        cloud::import(&db, &key, secret)?;
    }
    if changed {
        write_vault(state, &vault)?;
    }
    if !remove.is_empty() {
        nextreader_engine::api::kv_clear(db, String::new(), Some(remove))?;
    }
    Ok(true)
}

fn stored_preferences(db: &str) -> Result<PrefsMap, String> {
    let mut map = PrefsMap::new();
    for entry in kv::get_all(db)? {
        let value = serde_json::from_str::<Value>(&entry.value_json)
            .map_err(|_| "Invalid stored preference.")?;
        map.insert(
            entry.key,
            PrefEntry {
                kind: entry.value_type,
                value,
            },
        );
    }
    Ok(map)
}

fn import_server_preferences(db: &str, legacy: PrefsMap) -> Result<(), String> {
    let mut entries = Vec::with_capacity(legacy.len());
    for (key, entry) in legacy {
        entries.push(KvEntry {
            key,
            value_type: entry.kind,
            value_json: serde_json::to_string(&entry.value)
                .map_err(|_| "Invalid legacy preferences.")?,
        });
    }
    kv::import_legacy(db, LegacySource::Server, entries)
}

#[derive(Clone, Copy, PartialEq)]
enum PreferenceAccess {
    ReadOrSet,
    Remove,
    Vault,
}

/// Caller holds platform_lock and db_lock. A broken legacy file must not lock
/// users out of current settings or block a credential revocation. Deletion
/// waits for the import marker to prevent a repaired file reviving removed keys.
fn migrate_preferences(state: &ServerState, access: PreferenceAccess) -> Result<PrefsMap, String> {
    state
        .cloud_credentials_migrated
        .store(false, Ordering::Relaxed);
    let db = state.db_path();
    let legacy_path = state.prefs_path();
    let legacy = match read_prefs(&legacy_path) {
        Ok(map) => map,
        Err(error)
            if access == PreferenceAccess::Remove && !kv::imported(&db, LegacySource::Server)? =>
        {
            return Err(error);
        }
        Err(_) => None,
    };
    let has_legacy = legacy.is_some();
    let mut legacy = legacy.unwrap_or_default();
    let mut map = stored_preferences(&db)?;
    let secured = match migrate_credentials(state, &mut map, &mut legacy) {
        Ok(secured) => secured,
        Err(_) if access == PreferenceAccess::Vault => {
            return Err("Could not migrate cloud credentials to the encrypted vault. Retry when the vault is available.".into());
        }
        Err(_) => false,
    };
    if has_legacy {
        match import_server_preferences(&db, legacy) {
            Ok(()) => {
                // Another client may have committed updates during import.
                map = stored_preferences(&db)?;
                map.retain(|key, _| !is_cloud_credential(key));
                if secured {
                    // A locked file is harmless. The durable import marker
                    // makes cleanup retryable without replaying old settings.
                    let _ = fs::remove_file(legacy_path);
                }
            }
            Err(_)
                if access == PreferenceAccess::Remove
                    && !kv::imported(&db, LegacySource::Server)? =>
            {
                return Err(
                    "Cannot remove preferences until legacy preferences can be imported.".into(),
                );
            }
            Err(_) => {} // Keep the old file and allow existing settings to load.
        }
    }
    state
        .cloud_credentials_migrated
        .store(secured, Ordering::Relaxed);
    Ok(map)
}

pub fn prefs_get_all(state: &ServerState) -> Result<PrefsMap, String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let _db_guard = state.db_lock.lock().unwrap_or_else(|e| e.into_inner());
    migrate_preferences(state, PreferenceAccess::ReadOrSet)
}

pub fn prefs_set(state: &ServerState, key: &str, kind: &str, value: Value) -> Result<(), String> {
    check_identifier("preference key", key)?;
    if is_cloud_credential(key) {
        return Err("Cloud credentials must be stored in the vault.".into());
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _db_guard = state
        .db_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if state.prefs_path().exists() {
        migrate_preferences(state, PreferenceAccess::ReadOrSet)?;
    }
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
    if is_cloud_credential(key) {
        return Err("Cloud credentials must be removed from the vault.".into());
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let _db_guard = state
        .db_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if state.prefs_path().try_exists().unwrap_or(true) {
        migrate_preferences(state, PreferenceAccess::Remove)?;
    }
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
    let visible = migrate_preferences(state, PreferenceAccess::Remove)?;
    let allowed = if state.cloud_credentials_migrated.load(Ordering::Relaxed) {
        allow_list.map(<[String]>::to_vec)
    } else {
        // A preferences reset must not discard credentials waiting for recovery.
        Some(
            visible
                .into_keys()
                .filter(|key| allow_list.is_none_or(|items| items.contains(key)))
                .collect(),
        )
    };
    nextreader_engine::api::kv_clear(state.db_path(), prefix.to_string(), allowed)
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
