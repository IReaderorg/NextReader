//! Portable reading rules refer to a 1-based position in the ordered book
//! frames. Provider addresses, prompts and account credentials stay local.
use super::{Frames, INVALID, Record, RestoreNotice, RestoreNoticeKind, RestoreReport};
use crate::data::{reading_rules as stored, restore::table_exists, sqlite::db_error};
use crate::domain::reading_rules::{self, RuleKind, TermType, TextRule};
use prost::Message;
use rusqlite::Connection;
use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};

#[derive(Message)]
struct BackupTextRule {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(uint32, optional, tag = "2")]
    book_number: Option<u32>,
    #[prost(string, tag = "3")]
    kind: String,
    #[prost(string, tag = "4")]
    source: String,
    #[prost(string, tag = "5")]
    target: String,
    #[prost(string, tag = "6")]
    term_type: String,
    #[prost(string, tag = "7")]
    note: String,
    #[prost(bool, tag = "8")]
    enabled: bool,
    #[prost(bool, tag = "9")]
    match_case: bool,
    #[prost(bool, tag = "10")]
    is_regex: bool,
}

impl Record for BackupTextRule {
    const MAX_BYTES: usize = 8 * 1024;
}

pub(super) fn write(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    rules: Vec<TextRule>,
) -> Result<(), String> {
    if rules.is_empty() {
        return Ok(());
    }
    reading_rules::validate(&rules)?;
    let mut numbers = HashMap::new();
    if rules.iter().any(|rule| rule.book_id.is_some()) {
        let mut books = conn
            .prepare("SELECT id FROM books ORDER BY id")
            .map_err(db_error)?;
        for (index, id) in books
            .query_map([], |r| r.get::<_, u32>(0))
            .map_err(db_error)?
            .enumerate()
        {
            numbers.insert(id.map_err(db_error)?, (index + 1) as u32);
        }
    }
    for entry in rules {
        let book_number = entry
            .book_id
            .map(|id| numbers.get(&id).copied().ok_or(INVALID))
            .transpose()?;
        out.put(&BackupTextRule {
            id: entry.id,
            book_number,
            kind: entry.kind.key().into(),
            source: entry.source,
            target: entry.target,
            term_type: entry.term_type.key().into(),
            note: entry.note,
            enabled: entry.enabled,
            match_case: entry.match_case,
            is_regex: entry.is_regex,
        })?;
    }
    Ok(())
}

pub(super) fn read(
    frames: &mut Frames<impl Read>,
    count: u32,
    books: usize,
) -> Result<Vec<TextRule>, String> {
    let mut rules = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let row: BackupTextRule = frames.get()?;
        if row
            .book_number
            .is_some_and(|v| v == 0 || v as usize > books)
        {
            return Err(INVALID.into());
        }
        rules.push(TextRule {
            id: row.id,
            book_id: row.book_number,
            kind: RuleKind::from_key(&row.kind).ok_or(INVALID)?,
            source: row.source,
            target: row.target,
            term_type: TermType::from_key(&row.term_type).ok_or(INVALID)?,
            note: row.note,
            enabled: row.enabled,
            match_case: row.match_case,
            is_regex: row.is_regex,
        });
    }
    if !rules.is_empty() {
        reading_rules::validate(&rules)?;
    }
    Ok(rules)
}

pub(super) fn merge(
    conn: &Connection,
    mut entries: Vec<TextRule>,
    mut books: Vec<Option<u32>>,
    apply: bool,
    report: &mut RestoreReport,
) -> Result<(), String> {
    if entries.is_empty() {
        return Ok(());
    }
    report.warnings.push(RestoreNotice::new(
        RestoreNoticeKind::ReadingRules,
        entries.len() as u32,
    ));
    if !apply {
        if !table_exists(conn, "reading_rules").map_err(db_error)? {
            return Ok(());
        }
        // A preview never inserts a book. Reserve distinct scope keys that
        // cannot collide with any rules in the destination.
        let mut used: HashSet<_> = stored::rules_in(conn, None)?
            .iter()
            .filter_map(|r| r.book_id)
            .collect();
        used.extend(books.iter().flatten().copied());
        let mut available = (1..=u32::MAX).rev().filter(|id| !used.contains(id));
        for id in &mut books {
            if id.is_none() {
                *id = available.next();
            }
        }
    }
    for rule in &mut entries {
        if let Some(number) = rule.book_id {
            let id = books
                .get(number as usize - 1)
                .copied()
                .flatten()
                .ok_or(INVALID)?;
            rule.book_id = Some(id);
        }
    }
    stored::merge_in(conn, entries, apply)
}
