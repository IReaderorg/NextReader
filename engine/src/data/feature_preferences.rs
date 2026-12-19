//! Retire whole-collection preferences in the same transaction that writes
//! their replacement rows. OS and server snapshots can arrive after the first
//! library open, including after a user has already deleted the last row.
use super::{category_rules, kv::KvEntry, quotes, reviews, sqlite::db_error};
use rusqlite::{Connection, OptionalExtension, params};
use serde_json::value::RawValue;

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
        let raw = conn
            .query_row(
                "SELECT value_type,value_json FROM app_kv WHERE key=?1",
                [&key],
                |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)),
            )
            .optional()
            .map_err(db_error)?;
        if let Some((kind, json)) = raw {
            let complete = decode(conn, import, &kind, &json)?;
            // Retain the original if any rows are unrecognized or orphaned.
            // Keep both copies for the rare store containing both spellings.
            conn.execute(
                "INSERT INTO feature_imports(name,original_key,from_sqlite,recovery_type,recovery_json)
                 VALUES(?1,?2,1,?3,?4)",
                params![name,key,(!complete).then_some(&kind),(!complete).then_some(&json)],
            ).map_err(db_error)?;
            conn.execute("DELETE FROM app_kv WHERE key=?1", [key])
                .map_err(db_error)?;
        }
    }
    Ok(())
}

fn decode(conn: &Connection, import: Import, kind: &str, json: &str) -> Result<bool, String> {
    if kind == "String"
        && json.len() <= super::kv::MAX_LEGACY_BYTES
        && let Ok(raw) = serde_json::from_str::<String>(json)
    {
        return import(conn, &raw);
    }
    Ok(false)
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
        && !decode(conn, import, &entry.value_type, &entry.value_json)?
    {
        conn.execute(
            "UPDATE feature_imports SET recovery_type=?2,recovery_json=?3 WHERE name=?1",
            params![name, entry.value_type, entry.value_json],
        )
        .map_err(db_error)?;
    }
    Ok(())
}
