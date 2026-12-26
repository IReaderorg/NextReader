//! Server-owned platform storage for web/desktop-window mode:
//! - Device-bound account migration and a separate file vault for app lock
//! - Atomic backup destination (`<data-dir>/backups/`)
//! - Content-addressed custom reader font storage (`<data-dir>/reader-fonts-v1/`)

use crate::ServerState;
use nextreader_engine::data::credentials as cloud;
use nextreader_engine::data::kv::{self, KvEntry, LegacySource};
use nextreader_engine::data::{library_access, reader_fonts};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::path::Path;
use std::sync::atomic::Ordering;

const MAX_VALUE_BYTES: usize = 64 * 1024;
const CLOUD_NAMESPACE: &str = "nextreader_cloud";
const TRACKING_NAMESPACE: &str = "nextreader_tracking";

type VaultMap = BTreeMap<String, BTreeMap<String, String>>;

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
    let Some(bytes) = library_access::open_server_vault(path)? else {
        return Ok(VaultMap::new());
    };
    // A duplicate namespace or key must never hide a saved lock or cause
    // credentials to disappear the next time we replace the file.
    let entries: UniqueEntries<UniqueEntries<String>> =
        serde_json::from_slice(&bytes).map_err(|_| "profile.locked")?;
    Ok(entries
        .0
        .into_iter()
        .map(|(name, values)| (name, values.0))
        .collect())
}

struct UniqueEntries<T>(BTreeMap<String, T>);

impl<'de, T: Deserialize<'de>> Deserialize<'de> for UniqueEntries<T> {
    fn deserialize<D: serde::Deserializer<'de>>(decoder: D) -> Result<Self, D::Error> {
        decoder.deserialize_map(Self(BTreeMap::new()))
    }
}

impl<'de, T: Deserialize<'de>> serde::de::Visitor<'de> for UniqueEntries<T> {
    type Value = Self;

    fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("a vault map with unique keys")
    }

    fn visit_map<A: serde::de::MapAccess<'de>>(mut self, mut entries: A) -> Result<Self, A::Error> {
        while let Some((key, value)) = entries.next_entry()? {
            if self.0.insert(key, value).is_some() {
                return Err(serde::de::Error::custom("duplicate vault entry"));
            }
        }
        Ok(self)
    }
}

// Old web bundles may still ask for raw account values. Reject those
// namespaces before opening either store, including on unsupported hosts.
fn check_vault_entry(namespace: &str, key: &str) -> Result<(), String> {
    match namespace {
        CLOUD_NAMESPACE => return Err("cloud.rejected".into()),
        TRACKING_NAMESPACE => return Err("tracking.rejected".into()),
        _ => {}
    }
    check_identifier("namespace", namespace)?;
    check_identifier("key", key)
}

pub fn vault_read(
    state: &ServerState,
    namespace: &str,
    key: &str,
) -> Result<Option<String>, String> {
    check_vault_entry(namespace, key)?;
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
    check_vault_entry(namespace, key)?;
    if let Some(ref v) = value {
        validate_vault_value(v)?;
    }
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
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

fn validate_vault_value(value: &str) -> Result<(), String> {
    if value.len() > MAX_VALUE_BYTES || value.contains('\0') {
        return Err("invalid vault value".into());
    }
    Ok(())
}

fn write_vault(state: &ServerState, map: &VaultMap) -> Result<(), String> {
    let encoded =
        serde_json::to_vec_pretty(map).map_err(|e| format!("cannot encode vault: {e}"))?;
    if encoded.len() as u64 > library_access::MAX_VAULT {
        return Err("vault.capacity".into());
    }
    let sealed = crate::dpapi::protect_vault_bytes(&encoded)?;
    if sealed.len() as u64 > library_access::MAX_VAULT {
        return Err("vault.capacity".into());
    }
    write_atomic_replace(&state.vault_path(), &sealed, state.next_upload_id())
}

// Take the same locks in the same order as prefs_* during migration.
// Migrate before sign-out too, so a stale preference cannot revive a session.
pub(crate) fn prepare_cloud_service(state: &ServerState) -> Result<(), String> {
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    prepare_cloud_vault(state).map_err(|_| "cloud.storage".into())
}

/// Serialize legacy reads and cleanup with other platform writers. A
/// successful import is idempotent if the process exits before replacement.
/// A damaged provider stays in the old vault until repaired or disconnected.
pub(crate) fn prepare_tracking_service(state: &ServerState) -> Result<(), String> {
    use nextreader_engine::domain::tracking::Tracker;
    const STORAGE: &str = "tracking.storage";
    let _guard = state
        .platform_lock
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    if state.tracking_credentials_migrated.load(Ordering::Relaxed) {
        return Ok(());
    }
    let mut vault = read_vault(&state.vault_path()).map_err(|_| STORAGE)?;
    let mut changed = false;
    let mut pending = false;
    if let Some(namespace) = vault.get_mut(TRACKING_NAMESPACE) {
        let _db_guard = state.db_lock.lock().unwrap_or_else(|e| e.into_inner());
        for tracker in Tracker::ALL {
            let key = format!("nextreader.tracking.v1.{}", tracker.key());
            if let Some(legacy) = namespace.get(&key) {
                if nextreader_engine::api::tracking_import(
                    state.db_path(),
                    tracker,
                    legacy.clone(),
                )? {
                    namespace.remove(&key);
                    changed = true;
                } else {
                    pending = true;
                }
            }
        }
        if namespace.is_empty() {
            vault.remove(TRACKING_NAMESPACE);
        }
    }
    if changed {
        write_vault(state, &vault).map_err(|_| STORAGE)?;
    }
    state
        .tracking_credentials_migrated
        .store(!pending, Ordering::Relaxed);
    Ok(())
}

fn prepare_cloud_vault(state: &ServerState) -> Result<(), String> {
    #[cfg(not(windows))]
    {
        let _db_guard = state.db_lock.lock().unwrap_or_else(|e| e.into_inner());
        let db = state.db_path();
        cloud::check_device_vault(&db)?;
        // A device key cannot migrate a Windows vault. Never fall back to
        // guest sync if any legacy credential store is still pending.
        for path in [state.vault_path(), state.prefs_path()] {
            if !matches!(path.symlink_metadata(), Err(e) if e.kind() == std::io::ErrorKind::NotFound)
            {
                return Err("cloud.storage".into());
            }
        }
        if stored_preferences(&db)?
            .keys()
            .any(|k| is_cloud_credential(k))
        {
            return Err("cloud.storage".into());
        }
        Ok(())
    }
    #[cfg(windows)]
    {
        if state.cloud_credentials_migrated.load(Ordering::Relaxed) && !state.prefs_path().exists()
        {
            return Ok(());
        }
        let _db_guard = state.db_lock.lock().unwrap_or_else(|e| e.into_inner());
        migrate_preferences(state, PreferenceAccess::Vault)?;
        Ok(())
    }
}

pub fn backup_directory(state: &ServerState) -> Result<String, String> {
    let root = fs::canonicalize(&state.config.data_dir).map_err(|_| "backup.folder")?;
    let dir = root.join("backups");
    fs::create_dir_all(&dir).map_err(|_| "backup.folder")?;
    // Keep the intended directory underneath the server data root. A
    // replaced symlink or junction must never redirect future exports.
    if fs::canonicalize(&dir).map_err(|_| "backup.folder")? != dir {
        return Err("backup.folder".into());
    }
    dir.into_os_string()
        .into_string()
        .map_err(|_| "backup.folder".into())
}

pub fn storage_backup_dir(state: &ServerState) -> Result<(String, String), String> {
    backup_directory(state)?;
    Ok(("server-backups".into(), "backups".into()))
}

// Retained for pre-streaming web bundles. Only this legacy method accepts
// archive bytes and returns the original path-shaped response.
pub fn storage_write_backup(
    state: &ServerState,
    name: &str,
    data: &[u8],
) -> Result<String, String> {
    let directory = backup_directory(state)?;
    nextreader_engine::data::backup::write_to_folder(&directory, name, data).map_err(|code| {
        match code.as_str() {
            "backup.name" => "invalid backup name",
            "backup.exists" => "a backup file already has this name",
            "backup.size" => "backup size is invalid",
            _ => "cannot write backup",
        }
    })?;
    Ok(state
        .backups_dir()
        .join(name)
        .to_string_lossy()
        .into_owned())
}

// Older web bundles send the digest separately and expect a null save result.
pub fn font_save(state: &ServerState, digest: &str, data: &[u8]) -> Result<(), String> {
    reader_fonts::save(&state.db_path(), data, Some(digest)).map(|_| ())
}

pub fn font_read(state: &ServerState, digest: &str) -> Result<Option<Vec<u8>>, String> {
    reader_fonts::read(&state.db_path(), digest, None, None)
}

pub fn font_collect(state: &ServerState, keep: &[String]) -> Result<(), String> {
    reader_fonts::collect(&state.db_path(), keep)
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
