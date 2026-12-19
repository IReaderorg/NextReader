//! A quote card snapshots titles and attribution. It has no dependency on a
//! live book, chapter or annotation and follows the archive's reading sessions.
use super::{Frames, INVALID, LIMIT, Record, RestoreReport, db_error, table_exists};
use crate::data::{feature_preferences, quotes as stored};
use crate::domain::quotes::{MAX_QUOTES, QuoteRecord, QuoteStyle};
use prost::Message;
use rusqlite::Connection;
use std::collections::HashSet;
use std::io::{Read, Write};

#[derive(Message)]
struct BackupQuote {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(string, tag = "2")]
    text: String,
    #[prost(string, tag = "3")]
    book_title: String,
    #[prost(string, tag = "4")]
    author: String,
    #[prost(string, tag = "5")]
    chapter_title: String,
    #[prost(string, tag = "6")]
    style: String,
    #[prost(int64, tag = "7")]
    created_at_ms: i64,
    #[prost(int64, tag = "8")]
    updated_at_ms: i64,
}

impl Record for BackupQuote {
    const MAX_BYTES: usize = 8 * 1024;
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
        out.put(&BackupQuote {
            id: record.id,
            text: record.text,
            book_title: record.book_title,
            author: record.author,
            chapter_title: record.chapter_title,
            style: record.style.key().into(),
            created_at_ms: record.created_at_ms,
            updated_at_ms: record.updated_at_ms,
        })?;
    }
    Ok(())
}

pub(super) fn read(input: &mut Frames<impl Read>, count: u32) -> Result<Vec<QuoteRecord>, String> {
    let mut records = Vec::new();
    let mut ids = HashSet::new();
    for _ in 0..count {
        let frame: BackupQuote = input.get()?;
        if !ids.insert(frame.id.clone()) {
            return Err(INVALID.into());
        }
        let entry = QuoteRecord {
            id: frame.id,
            text: frame.text,
            book_title: frame.book_title,
            author: frame.author,
            chapter_title: frame.chapter_title,
            style: QuoteStyle::from_key(&frame.style).ok_or(INVALID)?,
            created_at_ms: frame.created_at_ms,
            updated_at_ms: frame.updated_at_ms,
        };
        entry.validate()?;
        records.push(entry);
    }
    Ok(records)
}

pub(super) fn merge(
    conn: &Connection,
    records: Vec<QuoteRecord>,
    apply: bool,
    report: &mut RestoreReport,
) -> Result<(), String> {
    report.quotes = records.len() as u32;
    if records.is_empty() || (!apply && !table_exists(conn, "saved_quotes").map_err(db_error)?) {
        return Ok(());
    }
    // A full collection can still accept updates. Check distinct IDs in
    // preview and again under the restore transaction's write lock.
    if stored::count_in(conn)? as usize > MAX_QUOTES - records.len() {
        let mut ids: HashSet<_> = stored::list_in(conn)?
            .into_iter()
            .map(|card| card.id)
            .collect();
        ids.extend(records.iter().map(|card| card.id.clone()));
        if ids.len() > MAX_QUOTES {
            return Err(LIMIT.into());
        }
    }
    if apply {
        let mut changed = false;
        for record in records {
            changed |= stored::upsert_if_newer(conn, &record)?;
        }
        if changed {
            feature_preferences::mark_active(conn, stored::FEATURE_KEY)?;
        }
    }
    Ok(())
}
