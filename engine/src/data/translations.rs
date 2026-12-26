//! The reader and Windows server share a single saved chapter store.
use super::{
    collection_page,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::annotations::{PassageSearch, SearchPage};
use crate::domain::collection_page::{INVALID, LIMIT, validate_page};
use crate::domain::hex_digest;
use crate::domain::translations::{
    MAX_TEXT_BYTES, TranslationRecord, TranslationSummary, TranslationView, source_hash,
};
use rusqlite::{Connection, Row, TransactionBehavior, params};
use sha2::{Digest, Sha256};

mod legacy;
pub(super) use legacy::{migrate as migrate_in, protect_new_library};

const MAX_ORIGINAL_BYTES: usize = 32 * 1024 * 1024;
const MAX_SUMMARIES: usize = 100_000;
const CHANGED: &str = "translation.changed";
const STORAGE: &str = "translation.storage";

fn library(db: &str) -> Result<SqliteLibrary, String> {
    let mut library = SqliteLibrary::open(db)?;
    legacy::migrate(library.connection(), db)?;
    Ok(library)
}

pub fn migrate(db: &str) -> Result<(), String> {
    library(db).map(|_| ())
}

pub(crate) fn store(
    conn: &Connection,
    entry: &TranslationRecord,
    replace_equal: bool,
) -> Result<bool, String> {
    conn.execute(
        "INSERT INTO saved_translations(book_id,ordinal,title,source_lang,target_lang,source_hash,text,updated_at_ms,char_count)
         VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)
         ON CONFLICT(book_id,ordinal) DO UPDATE SET
            title=excluded.title, source_lang=excluded.source_lang, target_lang=excluded.target_lang,
            source_hash=excluded.source_hash, text=excluded.text,
            updated_at_ms=excluded.updated_at_ms, char_count=excluded.char_count
         WHERE excluded.updated_at_ms>saved_translations.updated_at_ms
            OR (?10 AND excluded.updated_at_ms=saved_translations.updated_at_ms)",
        params![entry.book_id, entry.chapter_index, entry.title, entry.source_lang, entry.target_lang,
            entry.source_hash, entry.text, entry.updated_at_ms, entry.char_count(), replace_equal]
    ).map(|n| n>0).map_err(db_error)
}

/// Used by restore while its transaction owns the remapped chapter identity.
pub fn upsert_if_newer(conn: &Connection, entry: &TranslationRecord) -> Result<bool, String> {
    entry.validate()?;
    store(conn, entry, false)
}

pub fn save(
    db: &str,
    mut entry: TranslationRecord,
    original: Option<String>,
) -> Result<(), String> {
    if let Some(source) = original.as_deref() {
        if source.len() > MAX_ORIGINAL_BYTES {
            return Err("Original chapter exceeds the text limit.".into());
        }
        entry.source_hash = source_hash(source);
    }
    entry.validate()?;
    let mut library = library(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    if let Some(source) = original {
        // A download or source migration may have completed while the remote
        // translator was running. Check the same row we are about to update.
        let matches: bool = tx
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM chapters
                 WHERE book_id=?1 AND ordinal=?2 AND available=1 AND body=?3)",
                params![entry.book_id, entry.chapter_index, source],
                |row| row.get(0),
            )
            .map_err(db_error)?;
        if !matches {
            return Err("The original chapter changed. Translate it again.".into());
        }
    }
    if !store(&tx, &entry, true)? {
        return Err("A newer translation is already saved.".into());
    }
    tx.commit().map_err(db_error)
}

// Mirror the column limits before copying potentially damaged cells into Rust.
const GET: &str = "SELECT
        CASE WHEN octet_length(title)<=2048 THEN title END,
        CASE WHEN octet_length(source_lang)<=32 THEN source_lang END,
        CASE WHEN octet_length(target_lang)<=32 THEN target_lang END,
        CASE WHEN octet_length(source_hash)<=128 THEN source_hash END,
        CASE WHEN octet_length(text) BETWEEN 1 AND ?5 THEN text END,
        CASE WHEN typeof(updated_at_ms)='integer' THEN updated_at_ms END,
        CASE WHEN ?3 THEN (
            SELECT body FROM chapters WHERE book_id=?1 AND ordinal=?2
            AND available=1 AND octet_length(body)<=?4
        ) END
     FROM saved_translations WHERE book_id=?1 AND ordinal=?2";

pub fn get(
    db: &str,
    book_id: u32,
    chapter_index: u32,
    matching: bool,
) -> Result<Option<TranslationRecord>, String> {
    get_in(library(db)?.connection(), book_id, chapter_index, matching)
}

fn record_digest(mut digest: Sha256, fields: [&str; 5]) -> String {
    for field in fields {
        digest.update((field.len() as u64).to_be_bytes());
        digest.update(field.as_bytes());
    }
    hex_digest(&digest.finalize())
}

/// Read the displayed copy and its identity together. A search must never
/// create a library, migrate legacy files or request a new translation.
pub fn read_view(
    db: &str,
    book_id: u32,
    chapter_index: u32,
) -> Result<Option<TranslationView>, String> {
    let Some(entry) = collection_page::read(db, |conn| get_in(conn, book_id, chapter_index, true))
        .map_err(|_| STORAGE)?
    else {
        return Ok(None);
    };
    let digest = Sha256::new()
        .chain_update(b"translation.view.v1\0")
        .chain_update(entry.book_id.to_be_bytes())
        .chain_update(entry.chapter_index.to_be_bytes())
        .chain_update(entry.updated_at_ms.to_be_bytes());
    let revision = record_digest(
        digest,
        [
            &entry.title,
            &entry.source_lang,
            &entry.target_lang,
            &entry.source_hash,
            &entry.text,
        ],
    );
    Ok(Some(TranslationView { entry, revision }))
}

pub fn find_text(
    db: &str,
    book_id: u32,
    chapter_index: u32,
    revision: &str,
    query: &str,
    from_utf16: u32,
    limit: u32,
) -> Result<SearchPage, String> {
    if !crate::domain::valid_position_revision(revision) {
        return Err(CHANGED.into());
    }
    let search = PassageSearch::new(query, limit)?;
    let view = read_view(db, book_id, chapter_index)?.ok_or(CHANGED)?;
    if view.revision != revision {
        return Err(CHANGED.into());
    }
    let mut page = SearchPage::default();
    search.scan(
        &mut page,
        chapter_index,
        &view.entry.title,
        &view.entry.text,
        from_utf16,
    )?;
    Ok(page)
}

pub(super) fn get_in(
    conn: &Connection,
    book_id: u32,
    chapter_index: u32,
    matching: bool,
) -> Result<Option<TranslationRecord>, String> {
    // Only inspect the original text after finding a translation for this
    // chapter. Most reader opens have no translation to verify.
    let mut query = conn.prepare_cached(GET).map_err(db_error)?;
    let mut rows = query
        .query(params![
            book_id,
            chapter_index,
            matching,
            MAX_ORIGINAL_BYTES as u32,
            MAX_TEXT_BYTES as u32
        ])
        .map_err(db_error)?;
    let Some(row) = rows.next().map_err(db_error)? else {
        return Ok(None);
    };
    let entry = TranslationRecord {
        book_id,
        chapter_index,
        title: row.get(0).map_err(db_error)?,
        source_lang: row.get(1).map_err(db_error)?,
        target_lang: row.get(2).map_err(db_error)?,
        source_hash: row.get(3).map_err(db_error)?,
        text: row.get(4).map_err(db_error)?,
        updated_at_ms: row.get(5).map_err(db_error)?,
    };
    entry.validate()?;
    if matching
        && !row
            .get_ref(6)
            .map_err(db_error)?
            .as_str()
            .is_ok_and(|source| entry.matches(source))
    {
        return Ok(None);
    }
    Ok(Some(entry))
}

const ALL: &str = "SELECT book_id,ordinal,title,source_lang,target_lang,updated_at_ms,char_count
    FROM saved_translations ORDER BY updated_at_ms DESC,book_id,ordinal";
const BY_BOOK: &str =
    "SELECT book_id,ordinal,title,source_lang,target_lang,updated_at_ms,char_count
    FROM saved_translations WHERE book_id=? ORDER BY updated_at_ms DESC,ordinal";

pub fn list(db: &str, book_id: Option<u32>) -> Result<Vec<TranslationSummary>, String> {
    list_in(
        library(db)?.connection(),
        book_id,
        0,
        (MAX_SUMMARIES + 1) as u32,
    )
}
pub fn page(
    db: &str,
    book_id: Option<u32>,
    offset: u32,
    limit: u32,
    inspect_stored: bool,
) -> Result<Vec<TranslationSummary>, String> {
    prepare_page(db, book_id, offset, limit, inspect_stored)?;
    collection_page::read(db, |conn| list_in(conn, book_id, offset, limit))
}

fn prepare_page(
    db: &str,
    book_id: Option<u32>,
    offset: u32,
    limit: u32,
    inspect_stored: bool,
) -> Result<(), String> {
    validate_page(offset, limit)?;
    if book_id == Some(0) {
        return Err(INVALID.into());
    }
    if !inspect_stored {
        migrate(db).map_err(|_| STORAGE)?;
    }
    Ok(())
}

fn summary(row: &Row<'_>) -> rusqlite::Result<TranslationSummary> {
    Ok(TranslationSummary {
        book_id: row.get(0)?,
        chapter_index: row.get(1)?,
        title: row.get(2)?,
        source_lang: row.get(3)?,
        target_lang: row.get(4)?,
        updated_at_ms: row.get(5)?,
        char_count: row.get(6)?,
    })
}
fn list_in(
    conn: &Connection,
    book_id: Option<u32>,
    offset: u32,
    limit: u32,
) -> Result<Vec<TranslationSummary>, String> {
    let query = if book_id.is_some() { BY_BOOK } else { ALL };
    let mut stmt = conn
        .prepare(&format!("{query} LIMIT ? OFFSET ?"))
        .map_err(db_error)?;
    let mut rows = stmt
        .query(rusqlite::params_from_iter(
            book_id.into_iter().chain([limit, offset]),
        ))
        .map_err(db_error)?;
    let mut summaries = Vec::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        if summaries.len() == MAX_SUMMARIES {
            return Err("Too many saved translations. Open one book at a time.".into());
        }
        summaries.push(summary(row).map_err(db_error)?);
    }
    Ok(summaries)
}

fn bounded_text<'a>(row: &'a Row<'_>, column: usize, limit: usize) -> Option<&'a str> {
    let value = row.get_ref(column).ok()?.as_str().ok()?;
    (value.len() <= limit).then_some(value)
}

fn matches_metadata(row: &Row<'_>, literal: &regex::Regex) -> Result<bool, String> {
    let title = bounded_text(row, 2, 2048).ok_or(collection_page::STORAGE)?;
    if literal.is_match(title) {
        return Ok(true);
    }
    for column in [3, 4] {
        let language = bounded_text(row, column, 32).ok_or(collection_page::STORAGE)?;
        if literal
            .find(language)
            .is_some_and(|hit| hit.start() == 0 && hit.end() == language.len())
        {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Match the title, an entire language code, or a separately normalized
/// one-based chapter number. Both queries use covering metadata indexes.
pub fn search_page(
    db: &str,
    book_id: Option<u32>,
    query: String,
    chapter_number: Option<u32>,
    offset: u32,
    limit: u32,
    inspect_stored: bool,
) -> Result<Vec<TranslationSummary>, String> {
    if query.chars().nth(256).is_some() || query.contains('\0') || chapter_number == Some(0) {
        return Err(INVALID.into());
    }
    let query = query.trim();
    if query.is_empty() && chapter_number.is_none() {
        return page(db, book_id, offset, limit, inspect_stored);
    }
    let ordinal = chapter_number.map(|number| number - 1);
    let literal = if query.is_empty() {
        None
    } else {
        Some(
            regex::RegexBuilder::new(&regex::escape(query))
                .case_insensitive(true)
                .size_limit(1 << 20)
                .build()
                .map_err(|_| INVALID)?,
        )
    };
    prepare_page(db, book_id, offset, limit, inspect_stored)?;
    collection_page::read(db, |conn| {
        let sql = if book_id.is_some() { BY_BOOK } else { ALL };
        let mut stmt = conn.prepare(sql).map_err(collection_page::storage)?;
        let mut rows = stmt
            .query(rusqlite::params_from_iter(book_id))
            .map_err(collection_page::storage)?;
        let mut skip = offset;
        let mut result = Vec::with_capacity(limit as usize);
        for scanned in 0..=MAX_SUMMARIES {
            let Some(row) = rows.next().map_err(collection_page::storage)? else {
                break;
            };
            if scanned == MAX_SUMMARIES {
                return Err(LIMIT.into());
            }
            let index: u32 = row.get(1).map_err(collection_page::storage)?;
            if ordinal != Some(index) {
                let Some(pattern) = literal.as_ref() else {
                    continue;
                };
                if !matches_metadata(row, pattern)? {
                    continue;
                }
            }
            if skip > 0 {
                skip -= 1;
            } else {
                result.push(summary(row).map_err(collection_page::storage)?);
            }
            if result.len() == limit as usize || (book_id.is_some() && literal.is_none()) {
                break;
            }
        }
        Ok(result)
    })
}

/// Check the displayed summary and borrow only this record's private fields.
/// A queue replacement can keep the same timestamp and UTF-16 length.
fn deletion_id(conn: &Connection, expected: &TranslationSummary) -> Result<String, String> {
    if expected.book_id == 0
        || expected.title.len() > 2048
        || expected.source_lang.len() > 32
        || expected.target_lang.len() > 32
        || !(1..=MAX_TEXT_BYTES as u32).contains(&expected.char_count)
    {
        return Err(CHANGED.into());
    }
    let mut statement = conn
        .prepare_cached(
            "SELECT source_hash,text FROM saved_translations
             WHERE book_id=?1 AND ordinal=?2 AND updated_at_ms=?3 AND char_count=?4
             AND title=?5 AND source_lang=?6 AND target_lang=?7
             AND octet_length(source_hash)<=128 AND octet_length(text) BETWEEN 1 AND ?8",
        )
        .map_err(|_| STORAGE)?;
    let mut rows = statement
        .query(params![
            expected.book_id,
            expected.chapter_index,
            expected.updated_at_ms,
            expected.char_count,
            expected.title,
            expected.source_lang,
            expected.target_lang,
            MAX_TEXT_BYTES as u32,
        ])
        .map_err(|_| STORAGE)?;
    let row = rows.next().map_err(|_| STORAGE)?.ok_or(CHANGED)?;
    let original = bounded_text(row, 0, 128).ok_or(CHANGED)?;
    let text = bounded_text(row, 1, MAX_TEXT_BYTES).ok_or(CHANGED)?;
    let mut digest = Sha256::new();
    digest.update(b"translation.delete.v1\0");
    digest.update(expected.book_id.to_be_bytes());
    digest.update(expected.chapter_index.to_be_bytes());
    digest.update(expected.updated_at_ms.to_be_bytes());
    digest.update(expected.char_count.to_be_bytes());
    Ok(record_digest(
        digest,
        [
            &expected.title,
            &expected.source_lang,
            &expected.target_lang,
            original,
            text,
        ],
    ))
}

pub fn review_delete(db: &str, expected: TranslationSummary) -> Result<String, String> {
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    deletion_id(library.connection(), &expected)
}

pub fn delete_reviewed(
    db: &str,
    expected: TranslationSummary,
    preview_id: String,
) -> Result<(), String> {
    if preview_id.len() != 64 {
        return Err(CHANGED.into());
    }
    // Neither review nor confirmation may create a library or migrate files.
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    if deletion_id(&tx, &expected)? != preview_id {
        return Err(CHANGED.into());
    }
    let removed = tx
        .execute(
            "DELETE FROM saved_translations WHERE book_id=?1 AND ordinal=?2",
            params![expected.book_id, expected.chapter_index],
        )
        .map_err(|_| STORAGE)?;
    if removed != 1 {
        return Err(CHANGED.into());
    }
    tx.commit().map_err(|_| STORAGE.into())
}

pub fn delete(db: &str, book_id: u32, chapter_index: Option<u32>) -> Result<(), String> {
    library(db)?
        .connection()
        .execute(
            "DELETE FROM saved_translations WHERE book_id=?1 AND (?2 IS NULL OR ordinal=?2)",
            params![book_id, chapter_index],
        )
        .map_err(db_error)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn translation_query_plans_avoid_loading_bodies_for_lists_and_cache_misses() {
        let mut library = SqliteLibrary::open(":memory:").expect("database");
        let mut explain = |sql: &str| {
            let mut statement = library
                .connection()
                .prepare(&format!("EXPLAIN QUERY PLAN {sql}"))
                .expect("query");
            let mut rows = statement.raw_query();
            let mut steps = Vec::new();
            while let Some(row) = rows.next().expect("step") {
                steps.push(row.get::<_, String>(3).expect("detail"));
            }
            steps
        };
        for sql in [ALL, BY_BOOK] {
            let steps = explain(sql);
            assert_eq!(steps.len(), 1, "unexpected sort or scan: {steps:?}");
            assert!(
                steps[0].contains("COVERING INDEX"),
                "metadata index required: {steps:?}"
            );
        }
        let steps = explain(GET);
        assert!(
            steps[0].contains("SEARCH saved_translations USING PRIMARY KEY"),
            "{steps:?}"
        );
    }
}
