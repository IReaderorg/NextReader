//! Unified Rust SQLite key-value store (`app_kv`) backing NextReader app
//! preferences, reviews, category rules, sync configs, cloud sync queue, and
//! TTS profiles identically across Windows native, Android, and `nextreader-server`.

use super::sqlite::{SqliteLibrary, db_error};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use serde_json::Value;

const MAX_KEY_BYTES: usize = 256;
const MAX_VALUE_JSON_BYTES: usize = 512 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct KvEntry {
    pub key: String,
    pub value_type: String,
    pub value_json: String,
}

fn validate_key(key: &str) -> Result<(), String> {
    if key.is_empty() || key.len() > MAX_KEY_BYTES || key.contains('\0') {
        return Err("invalid preference key".into());
    }
    Ok(())
}

fn validate_entry(value_type: &str, value_json: &str) -> Result<(), String> {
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
    let conn = library.connection();
    let mut stmt = conn
        .prepare("SELECT key, value_type, value_json FROM app_kv ORDER BY key")
        .map_err(db_error)?;
    let rows = stmt
        .query_map([], |row| {
            Ok(KvEntry {
                key: row.get(0)?,
                value_type: row.get(1)?,
                value_json: row.get(2)?,
            })
        })
        .map_err(db_error)?;
    let mut out = Vec::new();
    for row in rows {
        out.push(row.map_err(db_error)?);
    }
    Ok(out)
}

pub fn set(db: &str, key: String, value_type: String, value_json: String) -> Result<(), String> {
    validate_key(&key)?;
    validate_entry(&value_type, &value_json)?;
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
    let mut library = SqliteLibrary::open(db)?;
    library
        .connection()
        .execute("DELETE FROM app_kv WHERE key = ?1", params![key])
        .map_err(db_error)?;
    Ok(())
}

pub fn clear(db: &str, prefix: String, allow_list: Option<Vec<String>>) -> Result<(), String> {
    let mut library = SqliteLibrary::open(db)?;
    let entries = {
        let conn = library.connection();
        let mut stmt = conn.prepare("SELECT key FROM app_kv").map_err(db_error)?;
        let rows = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(db_error)?;
        let mut keys = Vec::new();
        for row in rows {
            keys.push(row.map_err(db_error)?);
        }
        keys
    };
    let tx = library.connection().transaction().map_err(db_error)?;
    for key in entries {
        let matches_prefix = key.starts_with(&prefix);
        let matches_allow = allow_list
            .as_ref()
            .is_none_or(|allowed| allowed.iter().any(|candidate| candidate == &key));
        if matches_prefix && matches_allow {
            tx.execute("DELETE FROM app_kv WHERE key = ?1", params![key])
                .map_err(db_error)?;
        }
    }
    tx.commit().map_err(db_error)?;
    Ok(())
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
            "flutter.reviews.v1".into(),
            "String".into(),
            "\"great book\"".into(),
        )
        .expect("set review");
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
            Some(vec!["flutter.reviews.v1".into()]),
        )
        .expect("filtered clear");
        let after = get_all(&db).expect("after clear");
        assert_eq!(after.len(), 2);
        assert!(after.iter().all(|e| e.key != "flutter.reviews.v1"));

        remove(&db, "other.key".into()).expect("remove");
        assert_eq!(get_all(&db).expect("final").len(), 1);
    }
}
