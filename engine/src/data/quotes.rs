//! Standalone saved quotes shared by native and server clients.
use super::{
    feature_preferences,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::quotes::{
    MAX_QUOTES, MAX_TEXT_UNITS, MAX_TIMESTAMP, QuoteRecord, QuoteStyle, trimmed, validate_id,
};
use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use serde::{Deserialize, Deserializer};
use std::time::{SystemTime, UNIX_EPOCH};

pub(super) const FEATURE_KEY: &str = "reading.quotes.v1";
pub(super) const CONFLICT: &str = "The quote changed or was deleted. Reload saved quotes.";
const FULL: &str = "The saved quote limit has been reached.";

fn record(row: &Row<'_>) -> rusqlite::Result<QuoteRecord> {
    let key: String = row.get(5)?;
    let style = QuoteStyle::from_key(&key).ok_or_else(|| {
        rusqlite::Error::FromSqlConversionFailure(
            5,
            rusqlite::types::Type::Text,
            "Unsupported quote style.".into(),
        )
    })?;
    Ok(QuoteRecord {
        id: row.get(0)?,
        text: row.get(1)?,
        book_title: row.get(2)?,
        author: row.get(3)?,
        chapter_title: row.get(4)?,
        style,
        created_at_ms: row.get(6)?,
        updated_at_ms: row.get(7)?,
    })
}

fn find(conn: &Connection, id: &str) -> Result<Option<QuoteRecord>, String> {
    conn.prepare_cached(
        "SELECT id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms
             FROM saved_quotes WHERE id=?1",
    )
    .map_err(db_error)?
    .query_row([id], record)
    .optional()
    .map_err(db_error)
}

pub fn get(db: &str, id: &str) -> Result<QuoteRecord, String> {
    validate_id(id)?;
    find(SqliteLibrary::open(db)?.connection(), id)?.ok_or_else(|| CONFLICT.into())
}

pub(crate) fn count_in(conn: &Connection) -> Result<u32, String> {
    conn.query_row("SELECT count(*) FROM saved_quotes", [], |row| row.get(0))
        .map_err(db_error)
}

pub fn count(db: &str) -> Result<u32, String> {
    count_in(SqliteLibrary::open(db)?.connection())
}

pub(crate) fn list_in(conn: &Connection) -> Result<Vec<QuoteRecord>, String> {
    search_in(conn, None)
}

pub fn list(db: &str, query: Option<String>) -> Result<Vec<QuoteRecord>, String> {
    search_in(SqliteLibrary::open(db)?.connection(), query.as_deref())
}

pub(super) fn search_in(
    conn: &Connection,
    query: Option<&str>,
) -> Result<Vec<QuoteRecord>, String> {
    let query = trimmed(query.unwrap_or_default());
    if query.len() > 3 * MAX_TEXT_UNITS {
        return Ok(Vec::new());
    }
    // SQLite's lower() only handles ASCII. Keep Unicode substring matching
    // literal, including percent and underscore.
    let query = query.to_lowercase();
    let mut stmt = conn
        .prepare(
            "SELECT id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms
         FROM saved_quotes ORDER BY created_at_ms DESC,id LIMIT ?1",
        )
        .map_err(db_error)?;
    let rows = stmt
        .query_map([(MAX_QUOTES + 1) as u32], record)
        .map_err(db_error)?;
    let mut quotes = Vec::new();
    for (index, row) in rows.enumerate() {
        // Count and decode every stored row, even when it won't be returned.
        if index == MAX_QUOTES {
            return Err(FULL.into());
        }
        let quote = row.map_err(db_error)?;
        if query.is_empty()
            || [&quote.text, &quote.book_title, &quote.author, &quote.chapter_title]
                .into_iter()
                .any(|field| field.to_lowercase().contains(&query))
        {
            quotes.push(quote);
        }
    }
    Ok(quotes)
}

fn write(conn: &Connection, entry: &QuoteRecord, expected: Option<i64>) -> Result<(), String> {
    let changed = match expected {
        Some(previous) => conn
            .prepare_cached(
                "UPDATE saved_quotes SET text=?2,book_title=?3,author=?4,chapter_title=?5,
                    style=?6,created_at_ms=?7,updated_at_ms=?8
                 WHERE id=?1 AND updated_at_ms=?9",
            )
            .map_err(db_error)?
            .execute(params![
                entry.id,
                entry.text,
                entry.book_title,
                entry.author,
                entry.chapter_title,
                entry.style.key(),
                entry.created_at_ms,
                entry.updated_at_ms,
                previous,
            ]),
        None => conn
            .prepare_cached(
                "INSERT INTO saved_quotes(
                    id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms
                 ) VALUES(?1,?2,?3,?4,?5,?6,?7,?8)",
            )
            .map_err(db_error)?
            .execute(params![
                entry.id,
                entry.text,
                entry.book_title,
                entry.author,
                entry.chapter_title,
                entry.style.key(),
                entry.created_at_ms,
                entry.updated_at_ms,
            ]),
    }
    .map_err(db_error)?;
    if changed != 1 {
        return Err(CONFLICT.into());
    }
    Ok(())
}

fn now_ms() -> Result<i64, String> {
    let elapsed = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "Invalid system time.")?;
    i64::try_from(elapsed.as_millis()).map_err(|_| "Invalid system time.".into())
}

pub fn save(db: &str, mut entry: QuoteRecord) -> Result<QuoteRecord, String> {
    entry.trim_editor_fields();
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let now = now_ms()?;
    let expected = if entry.id.is_empty() {
        if entry.created_at_ms != 0 || entry.updated_at_ms != 0 {
            return Err("A new quote cannot supply timestamps.".into());
        }
        if count_in(&tx)? >= MAX_QUOTES as u32 {
            return Err(FULL.into());
        }
        entry.id = tx
            .query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))
            .map_err(db_error)?;
        entry.created_at_ms = now;
        entry.updated_at_ms = now;
        None
    } else {
        validate_id(&entry.id)?;
        let old = find(&tx, &entry.id)?.ok_or(CONFLICT)?;
        if old.updated_at_ms != entry.updated_at_ms || old.updated_at_ms >= MAX_TIMESTAMP {
            return Err(CONFLICT.into());
        }
        entry.created_at_ms = old.created_at_ms;
        entry.updated_at_ms = now.max(old.updated_at_ms + 1);
        Some(old.updated_at_ms)
    };
    entry.validate()?;
    write(&tx, &entry, expected)?;
    feature_preferences::mark_active(&tx, FEATURE_KEY)?;
    tx.commit().map_err(db_error)?;
    Ok(entry)
}

pub fn delete(db: &str, id: &str, updated_at_ms: i64) -> Result<(), String> {
    validate_id(id)?;
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let changed = tx
        .execute(
            "DELETE FROM saved_quotes WHERE id=?1 AND updated_at_ms=?2",
            params![id, updated_at_ms],
        )
        .map_err(db_error)?;
    if changed != 1 {
        return Err(CONFLICT.into());
    }
    feature_preferences::mark_active(&tx, FEATURE_KEY)?;
    tx.commit().map_err(db_error)
}

enum Merge {
    Stored,
    Existing,
    Tie,
    Full,
}

fn merge(conn: &Connection, entry: &QuoteRecord) -> Result<Merge, String> {
    let previous = if let Some(saved) = find(conn, &entry.id)? {
        if saved.updated_at_ms > entry.updated_at_ms || saved == *entry {
            return Ok(Merge::Existing);
        }
        if saved.updated_at_ms == entry.updated_at_ms {
            return Ok(Merge::Tie);
        }
        Some(saved.updated_at_ms)
    } else {
        if count_in(conn)? >= MAX_QUOTES as u32 {
            return Ok(Merge::Full);
        }
        None
    };
    write(conn, entry, previous)?;
    Ok(Merge::Stored)
}

/// The restore caller owns the transaction. A duplicate never consumes a slot.
pub(crate) fn upsert_if_newer(conn: &Connection, entry: &QuoteRecord) -> Result<bool, String> {
    entry.validate()?;
    match merge(conn, entry)? {
        Merge::Stored => Ok(true),
        Merge::Existing | Merge::Tie => Ok(false),
        Merge::Full => Err(FULL.into()),
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LegacyQuote {
    id: String,
    text: String,
    book_title: String,
    author: Option<String>,
    chapter_title: Option<String>,
    style: Option<QuoteStyle>,
    created_at_ms: Option<i64>,
}

impl From<LegacyQuote> for QuoteRecord {
    fn from(old: LegacyQuote) -> Self {
        // The original Flutter collection tracked only a creation timestamp.
        let created = old.created_at_ms.unwrap_or_default();
        Self {
            id: old.id,
            text: old.text,
            book_title: old.book_title,
            author: old.author.unwrap_or_default(),
            chapter_title: old.chapter_title.unwrap_or_default(),
            style: old.style.unwrap_or(QuoteStyle::Paper),
            created_at_ms: created,
            updated_at_ms: created,
        }
    }
}

/// Invalid siblings and overflow stay in feature recovery. SQL failures
/// propagate to roll back the entire migration and its completion marker.
pub(super) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    if raw.len() > super::kv::MAX_LEGACY_BYTES {
        return Ok(false);
    }
    let mut json = serde_json::Deserializer::from_str(raw);
    let Ok(rows) = json.deserialize_seq(feature_preferences::LegacyRows) else {
        return Ok(false);
    };
    if json.end().is_err() {
        return Ok(false);
    }
    let mut complete = true;
    for raw in rows {
        // Even full JSON escaping of 1,728 UTF-16 units stays below 12 KiB.
        if raw.get().len() > 12 * 1024 {
            complete = false;
            continue;
        }
        let Ok(old) = serde_json::from_str::<LegacyQuote>(raw.get()) else {
            complete = false;
            continue;
        };
        let entry = QuoteRecord::from(old);
        if entry.validate().is_err() || matches!(merge(conn, &entry)?, Merge::Tie | Merge::Full) {
            complete = false;
        }
    }
    Ok(complete)
}
