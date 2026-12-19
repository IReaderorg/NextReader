//! Rules reference the archive's category IDs. A target's numeric IDs are local.
use super::{
    Frames, INVALID, Record, RestoreNotice, RestoreNoticeKind, RestoreReport, check_merge_limit,
};
use crate::data::{
    category_rules as stored, feature_preferences, restore::table_exists, sqlite::db_error,
};
use crate::domain::category_rules::{CategoryRuleKind, CategoryRuleRecord, MAX_RULES};
use prost::Message;
use rusqlite::Connection;
use std::collections::{HashMap, HashSet, hash_map::Entry};
use std::io::{Read, Write};

#[derive(Message)]
struct BackupRule {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(uint32, tag = "2")]
    category_id: u32,
    #[prost(string, tag = "3")]
    kind: String,
    #[prost(string, tag = "4")]
    value: String,
    #[prost(bool, tag = "5")]
    enabled: bool,
    #[prost(int64, tag = "6")]
    updated_at_ms: i64,
}

impl Record for BackupRule {
    const MAX_BYTES: usize = 4 * 1024;
}

pub(super) fn write(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    count: u32,
) -> Result<(), String> {
    if count == 0 {
        return Ok(());
    }
    let records = stored::list_in(conn)?;
    if records.len() != count as usize {
        return Err(INVALID.into());
    }
    for record in records {
        record.validate()?;
        out.put(&BackupRule {
            id: record.id,
            category_id: record.category_id,
            kind: record.kind.key().into(),
            value: record.value,
            enabled: record.enabled,
            updated_at_ms: record.updated_at_ms,
        })?;
    }
    Ok(())
}

pub(super) fn read(
    input: &mut Frames<impl Read>,
    count: u32,
    categories: &HashMap<u32, String>,
) -> Result<Vec<CategoryRuleRecord>, String> {
    let mut records = Vec::new();
    let mut ids = HashSet::new();
    for _ in 0..count {
        let row: BackupRule = input.get()?;
        if !categories.contains_key(&row.category_id) || !ids.insert(row.id.clone()) {
            return Err(INVALID.into());
        }
        let record = CategoryRuleRecord {
            id: row.id,
            category_id: row.category_id,
            kind: CategoryRuleKind::from_key(&row.kind).ok_or(INVALID)?,
            value: row.value,
            enabled: row.enabled,
            updated_at_ms: row.updated_at_ms,
        };
        record.validate()?;
        records.push(record);
    }
    Ok(records)
}

/// Resolve each referenced name once, inside the same transaction as membership restoration.
pub(super) fn remap(
    conn: &Connection,
    rules: &mut [CategoryRuleRecord],
    categories: &HashMap<u32, String>,
) -> rusqlite::Result<()> {
    if rules.is_empty() {
        return Ok(());
    }
    let mut find = conn.prepare("SELECT id FROM categories WHERE name=?1")?;
    let mut destination = HashMap::new();
    for rule in rules {
        rule.category_id = match destination.entry(rule.category_id) {
            Entry::Occupied(found) => *found.get(),
            Entry::Vacant(slot) => {
                let name = categories
                    .get(&rule.category_id)
                    .ok_or(rusqlite::Error::QueryReturnedNoRows)?;
                *slot.insert(find.query_row([name], |r| r.get(0))?)
            }
        };
    }
    Ok(())
}

pub(super) fn merge(
    conn: &Connection,
    records: Vec<CategoryRuleRecord>,
    apply: bool,
    report: &mut RestoreReport,
) -> Result<(), String> {
    if records.is_empty() {
        return Ok(());
    }
    report.warnings.push(RestoreNotice::new(
        RestoreNoticeKind::CategoryRules,
        records.len() as u32,
    ));
    if !apply && !table_exists(conn, "category_rules").map_err(db_error)? {
        return Ok(());
    }
    check_merge_limit(
        conn,
        &records,
        MAX_RULES,
        stored::count_in,
        stored::list_in,
        |entry| &entry.id,
    )?;
    if apply {
        for record in records {
            stored::upsert_if_newer(conn, &record)?;
        }
        feature_preferences::mark_active(conn, stored::FEATURE_KEY)?;
    }
    Ok(())
}
