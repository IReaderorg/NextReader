//! Retire whole-collection preferences in the same transaction that writes
//! their replacement rows. OS and server snapshots can arrive after the first
//! library open, including after a user has already deleted the last row.
use super::speech_profiles;
use super::sync_config;
use super::{
    category_rules, cloud_sync, downloads, kv::KvEntry, quotes, reading_rules, reviews,
    sqlite::db_error,
};
use rusqlite::{Connection, OptionalExtension, params};
use serde_json::value::RawValue;
use std::borrow::Cow;

type Import = fn(&Connection, &str) -> Result<bool, String>;

// Keep SQL errors distinct from malformed input. Parsing finishes before
// writing a group, and at most one bounded array of borrowed slices is kept.
pub(super) struct LegacyRows;
impl<'de> serde::de::Visitor<'de> for LegacyRows {
    type Value = Vec<&'de RawValue>;
    fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("an array of legacy rows")
    }
    fn visit_seq<A: serde::de::SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
        let mut rows = Vec::new();
        while let Some(raw) = seq.next_element::<&RawValue>()? {
            if rows.len() >= super::kv::MAX_LEGACY_ENTRIES {
                return Err(serde::de::Error::custom("Too many legacy rows"));
            }
            rows.push(raw);
        }
        Ok(rows)
    }
}

fn importer(name: &str) -> Option<Import> {
    match name {
        reviews::FEATURE_KEY => Some(reviews::import_legacy),
        quotes::FEATURE_KEY => Some(quotes::import_legacy),
        category_rules::FEATURE_KEY => Some(category_rules::import_legacy),
        reading_rules::FEATURE_KEY => Some(reading_rules::import_legacy),
        downloads::FEATURE_KEY => Some(downloads::import_legacy),
        cloud_sync::FEATURE_KEY => Some(cloud_sync::import_legacy),
        sync_config::FEATURE_KEY => Some(sync_config::import_legacy),
        speech_profiles::PROFILES => Some(speech_profiles::import_legacy),
        speech_profiles::ACTIVE => Some(speech_profiles::import_active),
        _ => None,
    }
}

pub(super) fn name(key: &str) -> Option<&str> {
    let name = key.strip_prefix("flutter.").unwrap_or(key);
    importer(name).map(|_| name)
}

pub(super) fn mark_active(conn: &Connection, name: &str) -> Result<(), String> {
    conn.execute(
        "INSERT INTO feature_imports(name) SELECT ?1
         WHERE NOT EXISTS (SELECT 1 FROM feature_imports WHERE name=?1)",
        [name],
    )
    .map_err(db_error)?;
    Ok(())
}

/// Called during a versioned schema upgrade. The prefixed form was used by
/// Flutter. Accept the unprefixed form from older stores as well.
pub(super) fn upgrade(conn: &Connection, name: &str) -> Result<(), String> {
    let import = importer(name).ok_or("Unknown collection preference.")?;
    for key in [format!("flutter.{name}"), name.to_owned()] {
        // Damaged SQLite TEXT can contain non-UTF-8 bytes or even a BLOB.
        // Keep such values in SQLite so they cannot block a library upgrade.
        let raw = conn
            .query_row(
                "SELECT CASE WHEN value_type='String' AND octet_length(value_json)<=?2
                 THEN value_json END FROM app_kv WHERE key=?1",
                params![key, super::kv::MAX_LEGACY_BYTES as i64],
                |row| Ok(row.get_ref(0)?.as_str().ok().map(str::to_owned)),
            )
            .optional()
            .map_err(db_error)?;
        if let Some(raw) = raw {
            let (complete, safe) = match raw.as_deref() {
                Some(json) if decode(conn, name, import, "String", json)? => (true, None),
                Some(json) => (false, Some(recovery(name, json))),
                // A corrupt account snapshot cannot be safely redacted.
                None if name == sync_config::FEATURE_KEY => {
                    sync_config::import_legacy(conn, "")?;
                    (false, Some(Cow::Borrowed("\"{}\"")))
                }
                None if name == speech_profiles::PROFILES || name == speech_profiles::ACTIVE => {
                    (false, Some(Cow::Borrowed("\"[]\"")))
                }
                None if name == cloud_sync::FEATURE_KEY => (false, Some(Cow::Borrowed("\"{}\""))),
                None => (false, None),
            };
            // Retain the original if any rows are unrecognized or orphaned.
            // Keep both copies for the rare store containing both spellings.
            conn.execute(
                "INSERT INTO feature_imports(name,original_key,from_sqlite,recovery_type,recovery_json)
                 SELECT ?1,key,1,CASE WHEN NOT ?3 THEN value_type END,
                    CASE WHEN NOT ?3 THEN coalesce(?4,value_json) END FROM app_kv WHERE key=?2",
                params![name,key,complete,safe],
            ).map_err(db_error)?;
            conn.execute("DELETE FROM app_kv WHERE key=?1", [key])
                .map_err(db_error)?;
        }
    }
    Ok(())
}

fn decode(
    conn: &Connection,
    name: &str,
    import: Import,
    kind: &str,
    json: &str,
) -> Result<bool, String> {
    if kind == "String"
        && json.len() <= super::kv::MAX_LEGACY_BYTES
        && let Ok(raw) = serde_json::from_str::<String>(json)
    {
        return import(conn, &raw);
    }
    if name == sync_config::FEATURE_KEY {
        return import(conn, "");
    }
    Ok(false)
}

fn recovery<'a>(name: &str, json: &'a str) -> Cow<'a, str> {
    if name == reading_rules::FEATURE_KEY {
        reading_rules::recovery_json(json)
    } else if name == cloud_sync::FEATURE_KEY {
        cloud_sync::recovery_json(json)
    } else if name == sync_config::FEATURE_KEY {
        sync_config::recovery_json(json)
    } else if name == speech_profiles::PROFILES {
        speech_profiles::recovery_json(json)
    } else if name == speech_profiles::ACTIVE {
        Cow::Borrowed("\"\"")
    } else {
        Cow::Borrowed(json)
    }
}

/// This is the first snapshot of a retired key only if there was no prior
/// SQLite snapshot, restore or edit. The caller holds an IMMEDIATE transaction.
pub(super) fn import_missing(conn: &Connection, name: &str, entry: &KvEntry) -> Result<(), String> {
    let import = importer(name).ok_or("Unknown collection preference.")?;
    if conn
        .execute(
            "INSERT INTO feature_imports(name,original_key) SELECT ?1,?2
                     WHERE NOT EXISTS (SELECT 1 FROM feature_imports WHERE name=?1)",
            params![name, entry.key],
        )
        .map_err(db_error)?
        == 1
        && !decode(conn, name, import, &entry.value_type, &entry.value_json)?
    {
        conn.execute(
            "UPDATE feature_imports SET recovery_type=?2,recovery_json=?3 WHERE name=?1",
            params![name, entry.value_type, recovery(name, &entry.value_json)],
        )
        .map_err(db_error)?;
    }
    Ok(())
}
