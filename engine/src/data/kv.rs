//! Unified Rust SQLite key-value store (`app_kv`) backing Omnira app
//! preferences, category rules, sync configs, cloud sync queue, and
//! TTS profiles identically across Windows native, Android, and `nextreader-server`.

#[cfg(any(test, target_os = "android"))]
pub(crate) mod worker;

use super::feature_preferences;
use super::sqlite::{SqliteLibrary, db_error};
use rusqlite::{Connection, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashSet;

pub const MAX_KEY_BYTES: usize = 256;
pub const MAX_VALUE_JSON_BYTES: usize = 512 * 1024;
pub const MAX_LEGACY_BYTES: usize = 16 * 1024 * 1024;
pub const MAX_LEGACY_ENTRIES: usize = 16 * 1024;
// These profile-local rows are never client preferences.
pub(super) const LOCAL_ISSUES: &str = "private.localIssues.v1";
pub(super) const LOCAL_OPDS: &str = "private.opdsCatalogs.v1";

fn private_key(key: &str) -> bool {
    matches!(key, LOCAL_ISSUES | LOCAL_OPDS)
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct KvEntry {
    pub key: String,
    pub value_type: String,
    pub value_json: String,
}

#[derive(Clone, Copy)]
pub enum LegacySource {
    Native,
    Server,
}

impl LegacySource {
    fn id(self) -> &'static str {
        match self {
            Self::Native => "preferences.native.v1",
            Self::Server => "preferences.server.v1",
        }
    }
}

fn completed(conn: &Connection, source: LegacySource) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM preference_imports WHERE source=?1 AND completed_at IS NOT NULL)",
        [source.id()],
        |row| row.get(0),
    )
    .map_err(db_error)
}

pub fn imported(db: &str, source: LegacySource) -> Result<bool, String> {
    completed(SqliteLibrary::open(db)?.connection(), source)
}

/// Snapshot the old adapter's ownership decision before accessing the OS.
/// Unrelated writes during a keystore outage must not change it on restart.
pub fn native_previously_active(db: &str) -> Result<bool, String> {
    let mut library = SqliteLibrary::open(db)?;
    let conn = library.connection();
    let id = LegacySource::Native.id();
    conn.execute(
        "INSERT INTO preference_imports(source, previously_active, completed_at)
         VALUES (?1, EXISTS(SELECT 1 FROM app_kv WHERE key NOT IN (?2,?3)) OR
            EXISTS(SELECT 1 FROM feature_imports WHERE from_sqlite=1), NULL)
         ON CONFLICT(source) DO NOTHING",
        [id, LOCAL_ISSUES, LOCAL_OPDS],
    )
    .map_err(db_error)?;
    conn.query_row(
        "SELECT COALESCE(previously_active,1) FROM preference_imports WHERE source=?1",
        [id],
        |row| row.get(0),
    )
    .map_err(db_error)
}

/// An older build may have stopped between two writes. Only fill missing
/// keys, and commit this source's completion record in the same transaction.
pub fn import_legacy(db: &str, source: LegacySource, entries: Vec<KvEntry>) -> Result<(), String> {
    // Validate even a retry of a completed source. A caller may only retire
    // its original file after this function has accepted the entire payload.
    if entries.len() > MAX_LEGACY_ENTRIES {
        return Err("Too many legacy preferences.".into());
    }
    let mut seen = HashSet::with_capacity(entries.len());
    let mut remaining = MAX_LEGACY_BYTES;
    for entry in &entries {
        for field in [&entry.key, &entry.value_type, &entry.value_json] {
            remaining = remaining
                .checked_sub(field.len())
                .ok_or("Legacy preferences exceed the import limit.")?;
        }
        if private_key(&entry.key) {
            continue;
        }
        validate_key(&entry.key)?;
        let collection = feature_preferences::name(&entry.key);
        if !seen.insert(collection.unwrap_or(&entry.key)) {
            return Err("Duplicate legacy preference.".into());
        }
        let name = entry.key.strip_prefix("flutter.").unwrap_or(&entry.key);
        if super::credentials::KEYS.contains(&name) {
            return Err("Cloud credentials must use the encrypted vault.".into());
        }
        // Collections are split directly into typed rows, still subject to
        // the total import budget. Never allow larger ordinary preferences.
        if collection.is_some() && entry.value_type == "String" {
            serde_json::from_str::<String>(&entry.value_json)
                .map_err(|_| "Invalid legacy collection preference.")?;
        } else {
            validate_entry(&entry.value_type, &entry.value_json)?;
        }
    }
    #[cfg(any(test, target_os = "android"))]
    let _change = worker::changing(|key| seen.contains(key))?;
    let mut library = SqliteLibrary::open(db)?;
    let conn = library.connection();
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    // Another process may have completed the same migration during validation.
    if tx
        .execute(
            "INSERT INTO preference_imports(source) VALUES(?1)
             ON CONFLICT(source) DO UPDATE SET completed_at=excluded.completed_at
             WHERE preference_imports.completed_at IS NULL",
            [source.id()],
        )
        .map_err(db_error)?
        != 0
    {
        let mut insert = tx
            .prepare(
                "INSERT INTO app_kv(key,value_type,value_json)
            VALUES(?1,?2,?3) ON CONFLICT(key) DO NOTHING",
            )
            .map_err(db_error)?;
        for entry in entries {
            if private_key(&entry.key) {
                continue;
            }
            if let Some(name) = feature_preferences::name(&entry.key) {
                feature_preferences::import_missing(&tx, name, &entry)?;
                continue;
            }
            insert
                .execute(params![entry.key, entry.value_type, entry.value_json])
                .map_err(db_error)?;
        }
    }
    tx.commit().map_err(db_error)
}

fn validate_key(key: &str) -> Result<(), String> {
    if key.is_empty() || key.len() > MAX_KEY_BYTES || key.contains('\0') || private_key(key) {
        return Err("invalid preference key".into());
    }
    Ok(())
}

pub fn validate_entry(value_type: &str, value_json: &str) -> Result<(), String> {
    if value_json.len() > MAX_VALUE_JSON_BYTES {
        return Err("preference value exceeds size limit".into());
    }
    let parsed: Value = serde_json::from_str(value_json)
        .map_err(|_| format!("invalid JSON for preference type '{value_type}'"))?;
    let valid = match value_type {
        "Bool" => parsed.is_boolean(),
        "Int" => parsed.is_i64() || parsed.is_u64(),
        "Double" => parsed.is_f64() || parsed.is_i64() || parsed.is_u64(),
        "String" => parsed.is_string(),
        "StringList" => parsed
            .as_array()
            .is_some_and(|items| items.iter().all(Value::is_string)),
        _ => false,
    };
    if !valid {
        return Err(format!("invalid preference value for type '{value_type}'"));
    }
    Ok(())
}

pub fn get_all(db: &str) -> Result<Vec<KvEntry>, String> {
    let mut library = SqliteLibrary::open(db)?;
    entries(
        library.connection(),
        "SELECT key, value_type, value_json FROM app_kv WHERE key NOT IN (?1,?2) ORDER BY key",
        [LOCAL_ISSUES, LOCAL_OPDS],
    )
}

/// The native reader normally needs both the completed-import marker and
/// the Flutter preferences before its first frame. Read one SQLite snapshot.
/// None requests migration, whereas Some([]) is an intentionally empty profile.
pub fn native_initial(db: &str) -> Result<Option<Vec<KvEntry>>, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let values = if completed(&tx, LegacySource::Native)? {
        Some(entries(
            &tx,
            "SELECT key, value_type, value_json FROM app_kv
             WHERE key GLOB 'flutter.*' AND key NOT IN ('flutter.' || ?1, 'flutter.' || ?2)
             ORDER BY key",
            super::credentials::KEYS,
        )?)
    } else {
        None
    };
    tx.commit().map_err(db_error)?;
    Ok(values)
}

fn entries(
    conn: &Connection,
    sql: &str,
    excluded: impl rusqlite::Params,
) -> Result<Vec<KvEntry>, String> {
    let mut stmt = conn.prepare(sql).map_err(db_error)?;
    stmt.query_map(excluded, |row| {
        Ok(KvEntry {
            key: row.get(0)?,
            value_type: row.get(1)?,
            value_json: row.get(2)?,
        })
    })
    .map_err(db_error)?
    .collect::<rusqlite::Result<_>>()
    .map_err(db_error)
}

pub fn set(db: &str, key: String, value_type: String, value_json: String) -> Result<(), String> {
    validate_key(&key)?;
    if feature_preferences::name(&key).is_some() {
        return Err("This collection is now stored in the library.".into());
    }
    validate_entry(&value_type, &value_json)?;
    #[cfg(any(test, target_os = "android"))]
    let _change = worker::changing(|setting| key == setting)?;
    let mut library = SqliteLibrary::open(db)?;
    library
        .connection()
        .execute(
            "INSERT INTO app_kv(key, value_type, value_json, updated_at)
             VALUES (?1, ?2, ?3, unixepoch('subsec'))
             ON CONFLICT(key) DO UPDATE SET
               value_type = excluded.value_type,
               value_json = excluded.value_json,
               updated_at = excluded.updated_at",
            params![key, value_type, value_json],
        )
        .map_err(db_error)?;
    Ok(())
}

pub fn remove(db: &str, key: String) -> Result<(), String> {
    validate_key(&key)?;
    #[cfg(any(test, target_os = "android"))]
    let _change = worker::changing(|setting| key == setting)?;
    let mut library = SqliteLibrary::open(db)?;
    library
        .connection()
        .execute("DELETE FROM app_kv WHERE key = ?1", params![key])
        .map_err(db_error)?;
    Ok(())
}

pub fn clear(db: &str, prefix: String, allow_list: Option<Vec<String>>) -> Result<(), String> {
    #[cfg(any(test, target_os = "android"))]
    let _change = worker::changing(|setting| {
        setting.starts_with(&prefix)
            && allow_list
                .as_ref()
                .is_none_or(|keys| keys.iter().any(|k| k == setting))
    })?;
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    if let Some(keys) = allow_list {
        let mut delete = tx
            .prepare("DELETE FROM app_kv WHERE key=?1")
            .map_err(db_error)?;
        for key in keys {
            if !private_key(&key) && key.starts_with(&prefix) {
                delete.execute([key]).map_err(db_error)?;
            }
        }
    } else {
        tx.execute(
            "DELETE FROM app_kv WHERE instr(key,?1)=1 AND key NOT IN (?2,?3)",
            params![prefix, LOCAL_ISSUES, LOCAL_OPDS],
        )
        .map_err(db_error)?;
    }
    tx.commit().map_err(db_error)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sqlite_app_kv_round_trip_and_filtered_clear() {
        let tmp = tempfile::tempdir().expect("tempdir");
        let db = tmp.path().join("library.db").to_string_lossy().into_owned();

        set(
            &db,
            "flutter.display.name".into(),
            "String".into(),
            "\"Reader\"".into(),
        )
        .expect("set name");
        set(
            &db,
            "flutter.sync.enabled".into(),
            "Bool".into(),
            "true".into(),
        )
        .expect("set bool");
        set(&db, "other.key".into(), "Int".into(), "42".into()).expect("set other");

        let all = get_all(&db).expect("get_all");
        assert_eq!(all.len(), 3);

        clear(
            &db,
            "flutter.".into(),
            Some(vec!["flutter.display.name".into()]),
        )
        .expect("filtered clear");
        let after = get_all(&db).expect("after clear");
        assert_eq!(after.len(), 2);
        assert!(after.iter().all(|e| e.key != "flutter.display.name"));

        remove(&db, "other.key".into()).expect("remove");
        assert_eq!(get_all(&db).expect("final").len(), 1);
    }
}
