//! The reader and Windows server share a single saved chapter store.
use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::translations::{
    MAX_TEXT_BYTES, TranslationRecord, TranslationSummary, source_hash,
};
use rusqlite::{Connection, TransactionBehavior, params};

mod legacy;
pub(super) use legacy::{migrate as migrate_in, protect_new_library};

const MAX_ORIGINAL_BYTES: usize = 32 * 1024 * 1024;
const MAX_SUMMARIES: usize = 100_000;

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
    crate::domain::collection_page::validate_page(offset, limit)?;
    if book_id == Some(0) {
        return Err("collection.invalid".into());
    }
    if !inspect_stored {
        migrate(db).map_err(|_| "translation.storage")?;
    }
    super::collection_page::read(db, |conn| list_in(conn, book_id, offset, limit))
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
        summaries.push(TranslationSummary {
            book_id: row.get(0).map_err(db_error)?,
            chapter_index: row.get(1).map_err(db_error)?,
            title: row.get(2).map_err(db_error)?,
            source_lang: row.get(3).map_err(db_error)?,
            target_lang: row.get(4).map_err(db_error)?,
            updated_at_ms: row.get(5).map_err(db_error)?,
            char_count: row.get(6).map_err(db_error)?,
        });
    }
    Ok(summaries)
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
