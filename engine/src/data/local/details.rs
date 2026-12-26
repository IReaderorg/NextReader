//! Supplementary display metadata. Never open a URI or choose a source from
//! these fields. Shelf reads do not need to touch the potentially long text.
use crate::{
    data::{
        collection_page::{STORAGE, read, storage},
        restore::table_exists,
    },
    domain::ImportedBookDetails,
};
use rusqlite::{Connection, OptionalExtension, params};

pub(in crate::data) const SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS imported_book_details (
        book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
        data TEXT NOT NULL CHECK(typeof(data)='text' AND octet_length(data) BETWEEN 1 AND 49152)
    );";

const MAX_ENCODED: usize = 48 * 1024;
const SYNOPSIS: usize = 16 * 1024;
const INVALID: &str = "import.details";

fn clean(value: String, limit: usize, paragraph: bool) -> String {
    if value.len() > limit {
        return String::new();
    }
    let text = value.trim();
    if text.chars().any(|c| {
        (c.is_control() && !(paragraph && matches!(c, '\n' | '\r' | '\t')))
            || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
    }) {
        return String::new();
    }
    if text.len() == value.len() { value } else { text.to_owned() }
}

/// Invalid optional fields are ignored at file import. Restoring a saved
/// record is stricter, as a prior export already normalized every field.
pub(super) fn normalize(mut value: ImportedBookDetails) -> Option<ImportedBookDetails> {
    value.synopsis = clean(value.synopsis, SYNOPSIS, true);
    value.publisher = clean(value.publisher, 512, false);
    value.series = clean(value.series, 512, false);
    value.language = clean(value.language, 64, false);
    if !value.language.bytes().all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_')) {
        value.language.clear();
    }
    let mut genres = Vec::new();
    for genre in value.genres.into_iter().take(32) {
        let subject = clean(genre, 128, false);
        if !subject.is_empty() && !genres.contains(&subject) {
            genres.push(subject);
        }
    }
    value.genres = genres;
    (value != ImportedBookDetails::default()).then_some(value)
}

pub(in crate::data) fn decode(value: &str) -> Result<ImportedBookDetails, String> {
    if !(1..=MAX_ENCODED).contains(&value.len()) {
        return Err(INVALID.into());
    }
    let details: ImportedBookDetails = serde_json::from_str(value).map_err(|_| INVALID)?;
    let checked = normalize(details).ok_or(INVALID)?;
    // Reject extra/duplicate fields, missing values, truncation and any
    // normalization that would silently drop a saved field.
    if serde_json::to_string(&checked).map_err(|_| INVALID)? != value {
        return Err(INVALID.into());
    }
    Ok(checked)
}

pub(in crate::data) fn insert(
    conn: &Connection,
    id: u32,
    details: &ImportedBookDetails,
) -> Result<(), String> {
    let value = serde_json::to_string(details).map_err(|_| INVALID)?;
    if value.len() > MAX_ENCODED {
        return Err(INVALID.into());
    }
    conn.execute(
        "INSERT INTO imported_book_details(book_id,data) VALUES(?1,?2)",
        params![id, value],
    )
    .map_err(storage)?;
    Ok(())
}

fn record(conn: &Connection, id: u32) -> Result<Option<String>, String> {
    conn.query_row(
        "SELECT CASE WHEN octet_length(data) BETWEEN 1 AND ?2 THEN data END
         FROM imported_book_details WHERE book_id=?1",
        params![id, MAX_ENCODED as u32],
        |r| r.get(0),
    )
    .optional()
    .map_err(storage)
}

pub(in crate::data) fn encoded(conn: &Connection, id: u32) -> Result<Option<String>, String> {
    let stored = record(conn, id)?;
    if let Some(value) = stored.as_deref() {
        decode(value)?;
    }
    Ok(stored)
}

pub fn imported_book_details(db: &str, id: u32) -> Result<Option<ImportedBookDetails>, String> {
    if id == 0 {
        return Err("collection.invalid".into());
    }
    read(db, |conn| {
        let local: bool = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM books b
                 WHERE b.id=? AND NOT EXISTS(SELECT 1 FROM linked_books l WHERE l.book_id=b.id))",
                [id],
                |r| r.get(0),
            )
            .map_err(storage)?;
        if !local {
            return Ok(None);
        }
        if let Some(value) = record(conn, id)? {
            return decode(&value).map(Some).map_err(|_| STORAGE.into());
        }
        // IReader descriptions already travel in legacy_books. Keep one
        // source of truth and expose no preserved addresses or site keys.
        if !table_exists(conn, "legacy_books").map_err(storage)? {
            return Ok(None);
        }
        let synopsis = conn
            .query_row(
                "SELECT description FROM legacy_books
                 WHERE book_id=?1 AND octet_length(description) BETWEEN 1 AND ?2",
                params![id, SYNOPSIS as u32],
                |r| r.get::<_, String>(0),
            )
            .optional()
            .map_err(storage)?;
        Ok(synopsis.and_then(|synopsis| normalize(ImportedBookDetails {
            synopsis,
            ..Default::default()
        })))
    })
}
