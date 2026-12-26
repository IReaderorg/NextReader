//! Indexed storage for local book and chapter reviews.
use super::{
    feature_preferences::{self, LegacyRows},
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::reviews::{MAX_CHAPTER_REVIEWS, MAX_LIST_BYTES, ReviewRecord};
use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::value::RawValue;
use std::collections::{HashMap, hash_map::Entry};
use time::{OffsetDateTime, format_description::well_known::Rfc3339};

pub(super) const FEATURE_KEY: &str = "reviews.v1";

fn record(row: &Row<'_>) -> rusqlite::Result<ReviewRecord> {
    Ok(ReviewRecord {
        book_id: row.get(0)?,
        chapter_index: row.get(1)?,
        rating: row.get(2)?,
        title: row.get(3)?,
        body: row.get(4)?,
        spoiler: row.get(5)?,
        updated_at_us: row.get(6)?,
    })
}

fn load(
    conn: &Connection,
    book_id: u32,
    chapter_index: Option<u32>,
) -> Result<Option<ReviewRecord>, String> {
    match chapter_index {
        Some(index) => conn
            .prepare_cached(
                "SELECT book_id,ordinal,rating,title,body,0,updated_at_us
             FROM chapter_reviews WHERE book_id=?1 AND ordinal=?2",
            )
            .map_err(db_error)?
            .query_row([book_id, index], record),
        None => conn
            .prepare_cached(
                "SELECT book_id,NULL,rating,title,body,spoiler,updated_at_us
             FROM book_reviews WHERE book_id=?1",
            )
            .map_err(db_error)?
            .query_row([book_id], record),
    }
    .optional()
    .map_err(db_error)
}

pub fn get(
    db: &str,
    book_id: u32,
    chapter_index: Option<u32>,
) -> Result<Option<ReviewRecord>, String> {
    load(
        SqliteLibrary::open(db)?.connection(),
        book_id,
        chapter_index,
    )
}

pub fn chapter_count(db: &str, book_id: u32) -> Result<u32, String> {
    SqliteLibrary::open(db)?
        .connection()
        .query_row(
            "SELECT count(*) FROM chapter_reviews WHERE book_id=?1",
            [book_id],
            |row| row.get(0),
        )
        .map_err(db_error)
}

#[derive(Clone, Copy)]
struct ChapterUsage {
    count: i64,
    bytes: i64,
}

impl ChapterUsage {
    // SQLite can obtain octet_length directly from column sizes without
    // loading the review bodies.
    fn load(conn: &Connection, id: u32) -> Result<Self, String> {
        conn.prepare_cached(
            "SELECT count(*),COALESCE(sum(octet_length(title)+octet_length(body)),0)
             FROM chapter_reviews WHERE book_id=?1",
        )
        .map_err(db_error)?
        .query_row([id], |row| {
            Ok(Self {
                count: row.get(0)?,
                bytes: row.get(1)?,
            })
        })
        .map_err(db_error)
    }

    fn exceeds_limit(&self) -> bool {
        self.count > MAX_CHAPTER_REVIEWS as i64 || self.bytes > MAX_LIST_BYTES as i64
    }
}

/// Check once at the end of a write or restore transaction.
pub(crate) fn check_chapter_limits(conn: &Connection, id: u32) -> Result<(), String> {
    if ChapterUsage::load(conn, id)?.exceeds_limit() {
        return Err("Chapter reviews for this book exceed the storage limit.".into());
    }
    Ok(())
}

pub fn chapters(db: &str, book_id: u32) -> Result<Vec<ReviewRecord>, String> {
    let mut library = SqliteLibrary::open(db)?;
    let mut stmt = library
        .connection()
        .prepare(
            "SELECT book_id,ordinal,rating,title,body,0,updated_at_us
         FROM chapter_reviews WHERE book_id=?1 ORDER BY ordinal LIMIT ?2",
        )
        .map_err(db_error)?;
    let mut rows = stmt
        .query([book_id, (MAX_CHAPTER_REVIEWS + 1) as u32])
        .map_err(db_error)?;
    let mut result = Vec::new();
    let mut remaining = MAX_LIST_BYTES;
    while let Some(row) = rows.next().map_err(db_error)? {
        if result.len() == MAX_CHAPTER_REVIEWS {
            return Err("Too many chapter reviews to display at once.".into());
        }
        let entry = record(row).map_err(db_error)?;
        remaining = remaining
            .checked_sub(entry.title.len() + entry.body.len())
            .ok_or("Chapter reviews are too large to display at once.")?;
        result.push(entry);
    }
    Ok(result)
}

// Direct edits may share a clock tick. Restore and import only replace
// strictly older reviews, preserving local edits on equal timestamps.
fn write(conn: &Connection, entry: &ReviewRecord, replace_equal: bool) -> Result<bool, String> {
    let written = match entry.chapter_index {
        Some(index) => conn
            .prepare_cached(
                "INSERT INTO chapter_reviews(book_id,ordinal,rating,title,body,updated_at_us)
             VALUES(?1,?2,?3,?4,?5,?6)
             ON CONFLICT(book_id,ordinal) DO UPDATE SET
                rating=excluded.rating,title=excluded.title,
                body=excluded.body,updated_at_us=excluded.updated_at_us
             WHERE excluded.updated_at_us>chapter_reviews.updated_at_us
                OR (?7 AND excluded.updated_at_us=chapter_reviews.updated_at_us)",
            )
            .map_err(db_error)?
            .execute(params![
                entry.book_id,
                index,
                entry.rating,
                entry.title,
                entry.body,
                entry.updated_at_us,
                replace_equal
            ]),
        None => conn
            .prepare_cached(
                "INSERT INTO book_reviews(book_id,rating,title,body,spoiler,updated_at_us)
             VALUES(?1,?2,?3,?4,?5,?6)
             ON CONFLICT(book_id) DO UPDATE SET
                rating=excluded.rating,title=excluded.title,body=excluded.body,
                spoiler=excluded.spoiler,updated_at_us=excluded.updated_at_us
             WHERE excluded.updated_at_us>book_reviews.updated_at_us
                OR (?7 AND excluded.updated_at_us=book_reviews.updated_at_us)",
            )
            .map_err(db_error)?
            .execute(params![
                entry.book_id,
                entry.rating,
                entry.title,
                entry.body,
                entry.spoiler,
                entry.updated_at_us,
                replace_equal
            ]),
    }
    .map_err(db_error)?;
    Ok(written == 1)
}

pub fn upsert_if_newer(conn: &Connection, entry: &ReviewRecord) -> Result<bool, String> {
    entry.validate()?;
    write(conn, entry, false)
}

enum ReviewGuard<'a> {
    Legacy,
    Exact(Option<&'a ReviewRecord>),
}

/// A single write transaction protects creation against another window,
/// deletion against an intervening edit, and edits sharing the same clock tick.
pub fn change(
    db: &str,
    expected: Option<ReviewRecord>,
    replacement: Option<ReviewRecord>,
) -> Result<(), String> {
    let identity = expected
        .as_ref()
        .or(replacement.as_ref())
        .ok_or("review.invalid")?;
    if let Some(before) = expected.as_ref() {
        before.validate()?;
    }
    if replacement.as_ref().is_some_and(|after| {
        after.book_id != identity.book_id || after.chapter_index != identity.chapter_index
    }) {
        return Err("review.invalid".into());
    }
    edit(
        db,
        identity.book_id,
        identity.chapter_index,
        replacement.as_ref(),
        ReviewGuard::Exact(expected.as_ref()),
    )
}

pub fn save(db: &str, entry: ReviewRecord) -> Result<(), String> {
    edit(
        db,
        entry.book_id,
        entry.chapter_index,
        Some(&entry),
        ReviewGuard::Legacy,
    )
}

pub fn delete(db: &str, book_id: u32, chapter_index: Option<u32>) -> Result<(), String> {
    edit(db, book_id, chapter_index, None, ReviewGuard::Legacy)
}

fn edit(
    db: &str,
    book_id: u32,
    chapter_index: Option<u32>,
    replacement: Option<&ReviewRecord>,
    guard: ReviewGuard<'_>,
) -> Result<(), String> {
    if let Some(entry) = replacement {
        entry.validate()?;
    }
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    if let ReviewGuard::Exact(expected) = &guard
        && load(&tx, book_id, chapter_index)?.as_ref() != *expected
    {
        return Err("review.changed".into());
    }
    if let Some(entry) = replacement {
        if !write(&tx, entry, true)? {
            return Err(match guard {
                ReviewGuard::Legacy => "A newer review is already saved.",
                ReviewGuard::Exact(_) => "review.changed",
            }
            .into());
        }
        if chapter_index.is_some() {
            check_chapter_limits(&tx, book_id)?;
        }
    } else {
        match chapter_index {
            Some(index) => tx.execute(
                "DELETE FROM chapter_reviews WHERE book_id=?1 AND ordinal=?2",
                [book_id, index],
            ),
            None => tx.execute("DELETE FROM book_reviews WHERE book_id=?1", [book_id]),
        }
        .map_err(db_error)?;
    }
    feature_preferences::mark_active(&tx, FEATURE_KEY)?;
    tx.commit().map_err(db_error)
}

// Legacy Flutter stored one JSON string in preferences. Borrow each array and
// row so an oversized or malformed entry cannot force a full JSON tree into RAM.
#[derive(Default)]
struct LegacyPayload<'a> {
    books: Option<&'a RawValue>,
    chapters: Option<&'a RawValue>,
    unsupported: bool,
}

impl<'de> serde::de::Visitor<'de> for LegacyPayload<'de> {
    type Value = Self;
    fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("a reviews.v1 object")
    }
    fn visit_map<A: serde::de::MapAccess<'de>>(mut self, mut fields: A) -> Result<Self, A::Error> {
        while let Some((key, rows)) = fields.next_entry::<String, &RawValue>()? {
            match key.as_str() {
                "books" if self.books.is_none() => self.books = Some(rows),
                "chapters" if self.chapters.is_none() => self.chapters = Some(rows),
                _ => self.unsupported = true,
            }
        }
        Ok(self)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LegacyBookReview {
    book_id: u32,
    rating: u32,
    #[serde(default)]
    headline: String,
    #[serde(default)]
    body: String,
    #[serde(default)]
    spoiler: bool,
    updated_at: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LegacyChapterReview {
    book_id: u32,
    chapter_index: u32,
    rating: u32,
    chapter_title: Option<String>,
    #[serde(default)]
    note: String,
    updated_at: String,
}

fn timestamp(value: &str) -> Option<i64> {
    let nanos = OffsetDateTime::parse(value, &Rfc3339)
        .ok()?
        .unix_timestamp_nanos();
    if nanos % 1_000 != 0 {
        return None;
    }
    i64::try_from(nanos / 1_000).ok()
}

fn parse_legacy(raw: &str, chapter: bool) -> Option<ReviewRecord> {
    let entry = if chapter {
        let old: LegacyChapterReview = serde_json::from_str(raw).ok()?;
        ReviewRecord {
            book_id: old.book_id,
            chapter_index: Some(old.chapter_index),
            rating: old.rating,
            title: old
                .chapter_title
                .unwrap_or_else(|| format!("Chapter {}", u64::from(old.chapter_index) + 1)),
            body: old.note,
            spoiler: false,
            updated_at_us: timestamp(&old.updated_at)?,
        }
    } else {
        let old: LegacyBookReview = serde_json::from_str(raw).ok()?;
        ReviewRecord {
            book_id: old.book_id,
            chapter_index: None,
            rating: old.rating,
            title: old.headline,
            body: old.body,
            spoiler: old.spoiler,
            updated_at_us: timestamp(&old.updated_at)?,
        }
    };
    entry.validate().ok()?;
    Some(entry)
}

fn import_entry(
    conn: &Connection,
    entry: &ReviewRecord,
    usage: &mut HashMap<u32, ChapterUsage>,
) -> Result<bool, String> {
    // A missing parent is recoverable. Check the current timestamp and size
    // without loading the text, which can be large for repeated legacy IDs.
    let previous = |row: &Row<'_>| -> rusqlite::Result<(Option<i64>, Option<i64>)> {
        Ok((row.get(0)?, row.get(1)?))
    };
    let parent = match entry.chapter_index {
        Some(index) => conn
            .prepare_cached(
                "SELECT r.updated_at_us,octet_length(r.title)+octet_length(r.body)
                 FROM chapters c LEFT JOIN chapter_reviews r
                    ON r.book_id=c.book_id AND r.ordinal=c.ordinal
                 WHERE c.book_id=?1 AND c.ordinal=?2",
            )
            .map_err(db_error)?
            .query_row([entry.book_id, index], previous),
        None => conn
            .prepare_cached(
                "SELECT r.updated_at_us,octet_length(r.title)+octet_length(r.body)
                 FROM books b LEFT JOIN book_reviews r ON r.book_id=b.id WHERE b.id=?1",
            )
            .map_err(db_error)?
            .query_row([entry.book_id], previous),
    }
    .optional()
    .map_err(db_error)?;
    let Some((timestamp, old_bytes)) = parent else {
        return Ok(false);
    };
    let bytes = (entry.title.len() + entry.body.len()) as i64;
    if let Some(updated) = timestamp {
        if updated > entry.updated_at_us {
            return Ok(true);
        }
        if updated == entry.updated_at_us {
            // Ties with different text need recovery. Identical copies can retire.
            return Ok(old_bytes == Some(bytes)
                && load(conn, entry.book_id, entry.chapter_index)?.as_ref() == Some(entry));
        }
    }
    if entry.chapter_index.is_none() {
        return write(conn, entry, false);
    }
    // The prefixed and unprefixed snapshots may each fit individually but
    // exceed the limit together. Read the prior aggregate once per book.
    let current = match usage.entry(entry.book_id) {
        Entry::Occupied(slot) => slot.into_mut(),
        Entry::Vacant(slot) => slot.insert(ChapterUsage::load(conn, entry.book_id)?),
    };
    let mut next = *current;
    next.count += i64::from(old_bytes.is_none());
    next.bytes += bytes - old_bytes.unwrap_or_default();
    if next.exceeds_limit() || !write(conn, entry, false)? {
        return Ok(false);
    }
    *current = next;
    Ok(true)
}

/// Run in the caller's preference migration transaction. False requests that
/// the original JSON be kept for recovery even if siblings were imported.
pub fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    use serde::Deserializer;
    if raw.len() > super::kv::MAX_LEGACY_BYTES {
        return Ok(false);
    }
    let mut json = serde_json::Deserializer::from_str(raw);
    let Ok(payload) = json.deserialize_map(LegacyPayload::default()) else {
        return Ok(false);
    };
    if json.end().is_err() || (payload.books.is_none() && payload.chapters.is_none()) {
        return Ok(false);
    }
    let mut complete = !payload.unsupported;
    let mut usage = HashMap::new();
    for (chapter, group) in [(false, payload.books), (true, payload.chapters)] {
        if let Some(rows) = group {
            let mut json = serde_json::Deserializer::from_str(rows.get());
            let Ok(rows) = json.deserialize_seq(LegacyRows) else {
                complete = false;
                continue;
            };
            for raw in rows {
                if let Some(entry) = parse_legacy(raw.get(), chapter) {
                    complete &= import_entry(conn, &entry, &mut usage)?;
                } else {
                    complete = false;
                }
            }
        }
    }
    Ok(complete)
}
