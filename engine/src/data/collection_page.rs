//! Paged collection reads. Each response comes from one read-only snapshot,
//! including totals and any category or shelf membership checks.
use super::{category_rules, quotes, shelf_query, sqlite::SCHEMA_VERSION};
use crate::domain::{
    category_rules::{CategoryEntry, CategoryRuleRecord, RuleApplication},
    collection_page::{
        AnnotationEntry, ChapterEntry, ChapterOrder, ChapterPage, ChapterQuery, ChapterText,
        INVALID, LIMIT, MAX_BOOK_METADATA_BYTES, MAX_HEADING_BYTES, MAX_TEXT_BYTES, QuoteSummary,
        ShelfWindow, normalized, validate_page,
    },
    linked::MAX_CHAPTERS,
    quotes::MAX_TEXT_UNITS,
    shelf_query::ShelfQuery,
};
use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use std::time::Duration;

pub(super) const MISSING: &str = "collection.missing";
pub(super) const STORAGE: &str = "collection.storage";
pub(super) const MAX_HEADING_TOTAL: usize = 16 * 1024 * 1024;

pub(super) fn storage(error: rusqlite::Error) -> String {
    use rusqlite::ErrorCode::{DatabaseBusy, DatabaseLocked};
    match error.sqlite_error_code() {
        Some(DatabaseBusy | DatabaseLocked) => "collection.busy",
        _ => STORAGE,
    }
    .into()
}

pub(super) fn read<T>(
    db: &str,
    operation: impl FnOnce(&Connection) -> Result<T, String>,
) -> Result<T, String> {
    super::trace_scope::measure(db, super::telemetry::Layer::Database, "library", || {
        snapshot(db, operation)
    })
}

fn snapshot<T>(
    db: &str,
    operation: impl FnOnce(&Connection) -> Result<T, String>,
) -> Result<T, String> {
    // No implicit creation, URI flags or schema migration during dry-run.
    let mut conn = Connection::open_with_flags(
        db,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(storage)?;
    conn.busy_timeout(Duration::from_millis(500))
        .map_err(storage)?;
    conn.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;")
        .map_err(storage)?;
    let tx = conn.transaction().map_err(storage)?;
    let version: u32 = tx
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .map_err(storage)?;
    if version != SCHEMA_VERSION {
        return Err("collection.schema".into());
    }
    // Older shared readers may include SQLite details in errors. Do not send
    // raw engine or database messages over these new boundaries.
    operation(&tx).map_err(|error| {
        if error.starts_with("collection.")
            || error.starts_with("categoryRule.")
            || error == "shelf.stale"
        {
            error
        } else {
            STORAGE.into()
        }
    })
}

pub(super) fn check_book(conn: &Connection, id: u32) -> Result<u32, String> {
    conn.query_row("SELECT chapter_count FROM books WHERE id=?", [id], |row| {
        row.get(0)
    })
    .optional()
    .map_err(storage)?
    .ok_or_else(|| MISSING.into())
}

pub fn shelf_window(db: &str, query: ShelfQuery, offset: u32) -> Result<ShelfWindow, String> {
    validate_page(offset, query.limit)?;
    query.validate().map_err(|_| INVALID)?;
    if query.search.is_some() && query.category != 0 {
        return Err(INVALID.into());
    }
    let category = query.category;
    let limit = query.limit as usize;
    read(db, |conn| {
        let (snapshot, _) = shelf_query::scan(conn, query)?;
        if snapshot.category != category {
            return Err(MISSING.into());
        }
        let total = u32::try_from(snapshot.ids.len()).map_err(|_| LIMIT)?;
        let ids = snapshot.ids.get(offset as usize..).unwrap_or_default();
        let items = shelf_query::hydrate(conn, &ids[..limit.min(ids.len())], Some(db))?;
        if items
            .iter()
            .any(|b| b.title.len() + b.author.len() > MAX_BOOK_METADATA_BYTES)
        {
            return Err(LIMIT.into());
        }
        Ok(ShelfWindow { total, items })
    })
}

/// An older, device-local position had a title and text digest but no
/// ordinal. Its owner checks the exact digest and UTF-16 cursor. We check the
/// live heading in one read-only snapshot. An unavailable sibling still makes
/// the heading ambiguous. Android capped headings at 256 UTF-16 units.
pub fn speech_legacy_matches(
    db: &str,
    book_id: u32,
    index: u32,
    title: &str,
) -> Result<u32, String> {
    if title.is_empty() || title.len() > 3 * 255 || title.encode_utf16().count() >= 256 {
        return Ok(0);
    }
    read(db, |conn| {
        conn.query_row(
            "SELECT 1 + EXISTS (
                 SELECT 1 FROM chapters other
                 WHERE other.book_id=c.book_id AND other.ordinal<>c.ordinal
                   AND other.ordinal BETWEEN 0 AND ?4-1
                   AND other.title=c.title COLLATE BINARY
             )
             FROM books b JOIN chapters c ON c.book_id=b.id
             WHERE b.id=?1 AND c.ordinal=?2 AND c.ordinal<b.chapter_count
               AND b.chapter_count BETWEEN 1 AND ?4
               AND c.available=1 AND b.link_revision=0
               AND octet_length(b.title)+octet_length(c.title)+4=octet_length(?3)
               AND b.title || ' · ' || c.title = ?3 COLLATE BINARY",
            params![book_id, index, title, MAX_CHAPTERS as i64],
            |row| row.get::<_, u32>(0),
        )
        .optional()
        .map(|value| value.unwrap_or(0))
        .map_err(storage)
    })
    .map_err(|error| match error.as_str() {
        "collection.busy" => "speech.busy".into(),
        _ => "speech.storage".into(),
    })
}

/// The full-book selector charges every heading before it filters. Keep that
/// budget for sparse bookmark searches using SQLite record headers, without
/// copying unbookmarked titles or reading chapter bodies. Bound damaged tables
/// to the same one extra row as the full selector.
pub(super) fn check_heading_budget(conn: &Connection, book_id: u32) -> Result<(), String> {
    let (fits, valid) = conn
        .query_row(
            "SELECT count(*)<=?2 AND coalesce(max(bytes),0)<=?3
                    AND coalesce(sum(bytes),0)<=?4, coalesce(min(valid),1)
             FROM (
                 SELECT coalesce(octet_length(title),?3+1) AS bytes,
                        typeof(title)='text' AND typeof(ordinal)='integer'
                        AND ordinal BETWEEN 0 AND ?5
                        AND typeof(bookmarked)='integer' AND typeof(was_read)='integer'
                        AND typeof(available)='integer' AS valid
                 FROM chapters WHERE book_id=?1 LIMIT (?2+1)
             )",
            params![
                book_id,
                MAX_CHAPTERS as u32,
                MAX_HEADING_BYTES as u32,
                MAX_HEADING_TOTAL as u32,
                u32::MAX
            ],
            |row| Ok((row.get::<_, bool>(0)?, row.get::<_, bool>(1)?)),
        )
        .map_err(storage)?;
    if !fits {
        return Err(LIMIT.into());
    }
    if !valid {
        return Err(STORAGE.into());
    }
    Ok(())
}

const CHAPTER_FIELDS: &str = "book_id,ordinal,CASE WHEN octet_length(title)<=?4 THEN title END,
                              bookmarked,was_read,available";

fn charged_title<'a>(
    row: &'a rusqlite::Row<'_>,
    scanned: &mut usize,
    bytes: &mut usize,
) -> Result<&'a str, String> {
    let title = match row.get_ref(2).map_err(storage)? {
        rusqlite::types::ValueRef::Null => return Err(LIMIT.into()),
        value => value.as_str().map_err(|_| STORAGE)?,
    };
    *scanned += 1;
    *bytes += title.len();
    if *scanned > MAX_CHAPTERS || *bytes > MAX_HEADING_TOTAL {
        return Err(LIMIT.into());
    }
    Ok(title)
}

fn chapter_entry(row: &rusqlite::Row<'_>, title: &str) -> Result<ChapterEntry, String> {
    Ok(ChapterEntry {
        book_id: row.get(0).map_err(storage)?,
        index: row.get(1).map_err(storage)?,
        title: title.to_owned(),
        bookmarked: row.get(3).map_err(storage)?,
        was_read: row.get(4).map_err(storage)?,
        available: row.get(5).map_err(storage)?,
    })
}

/// Seek to the anchor in the source-order index. Include it unconditionally
/// so a missing chapter cannot silently turn its neighbor into the anchor.
pub fn adjacent_chapter(
    db: &str,
    book_id: u32,
    anchor: u32,
    forward: bool,
    unread_only: bool,
    offline_only: bool,
    skip_repeat: bool,
) -> Result<Option<ChapterEntry>, String> {
    if book_id == 0 {
        return Err(INVALID.into());
    }
    read(db, |conn| {
        let count = check_book(conn, book_id)?;
        if anchor >= count {
            return Err(MISSING.into());
        }
        let (low, high, order) = if forward {
            (anchor, count - 1, "ASC")
        } else {
            (0, anchor, "DESC")
        };
        let mut stmt = conn
            .prepare(&format!(
                "SELECT {CHAPTER_FIELDS} FROM chapters
                 WHERE book_id=?1 AND ordinal BETWEEN ?2 AND ?3
                   AND (ordinal=?5 OR ((NOT ?6 OR was_read=0) AND (NOT ?7 OR available<>0)))
                 ORDER BY ordinal {order} LIMIT ?8"
            ))
            .map_err(storage)?;
        let mut rows = stmt
            .query(params![
                book_id,
                low,
                high,
                MAX_HEADING_BYTES as u32,
                anchor,
                unread_only,
                offline_only,
                MAX_CHAPTERS as u32 + 1,
            ])
            .map_err(storage)?;
        let current = rows.next().map_err(storage)?.ok_or(MISSING)?;
        if current.get::<_, u32>(1).map_err(storage)? != anchor {
            return Err(MISSING.into());
        }
        let (mut scanned, mut bytes) = (0, 0);
        let title = charged_title(current, &mut scanned, &mut bytes)?;
        let skip = skip_repeat
            .then(|| normalized(title))
            .filter(|key| !key.is_empty());
        while let Some(row) = rows.next().map_err(storage)? {
            let title = charged_title(row, &mut scanned, &mut bytes)?;
            if skip.as_ref().is_some_and(|key| key == &normalized(title)) {
                continue;
            }
            return chapter_entry(row, title).map(Some);
        }
        Ok(None)
    })
}

pub fn chapter_page(db: &str, query: ChapterQuery) -> Result<ChapterPage, String> {
    query.validate()?;
    read(db, |conn| {
        // Source order (including the global bookmark view) pages directly
        // through the primary key. Other orderings only inspect one book.
        let bookmarks = query.bookmarks_only();
        let simple = query.order == ChapterOrder::Source
            && query.search.is_none()
            && (query.filters.is_empty() || bookmarks);
        let stream = if simple { None } else { query.source_filter() };
        let bookmark_search = stream.is_some() && bookmarks;
        let scope = match (query.book_id, simple && bookmarks) {
            // Match the full selector's integer-to-bool conversion.
            (Some(_), _) if bookmark_search => "WHERE book_id=?1 AND bookmarked<>0",
            (Some(_), true) => "WHERE book_id=?1 AND bookmarked=1",
            (Some(_), false) => "WHERE book_id=?1",
            (None, true) => "WHERE ?1 IS NULL AND bookmarked=1",
            (None, false) => return Err(INVALID.into()),
        };
        let count = query
            .book_id
            .map(|book| check_book(conn, book))
            .transpose()?;
        if bookmark_search {
            check_heading_budget(conn, query.book_id.ok_or(INVALID)?)?;
        }
        let (offset, limit) = if simple {
            (query.offset, query.limit)
        } else {
            (0, MAX_CHAPTERS as u32 + 1)
        };
        let order = if (simple || stream.is_some()) && query.descending {
            "book_id DESC,ordinal DESC"
        } else {
            "book_id,ordinal"
        };
        let sql = format!(
            "SELECT {CHAPTER_FIELDS} FROM chapters {scope} ORDER BY {order} LIMIT ?2 OFFSET ?3"
        );
        let mut stmt = conn.prepare(&sql).map_err(storage)?;
        let mut rows = stmt
            .query(params![
                query.book_id,
                limit,
                offset,
                MAX_HEADING_BYTES as u32
            ])
            .map_err(storage)?;
        let mut items = Vec::new();
        let mut bytes = 0;
        let mut scanned = 0;
        let mut matched = 0;
        while let Some(row) = rows.next().map_err(storage)? {
            let title = charged_title(row, &mut scanned, &mut bytes)?;
            if let Some(matches) = &stream {
                // Validate every row's metadata, but borrow the title from
                // SQLite until the row is both a match and inside the page.
                let mut item = chapter_entry(row, "")?;
                if !matches(&item, title) {
                    continue;
                }
                // Continue counting after the slice fills for an exact total.
                matched += 1;
                if matched <= query.offset || items.len() >= query.limit as usize {
                    continue;
                }
                item.title = title.to_owned();
                items.push(item);
            } else {
                items.push(chapter_entry(row, title)?);
            }
        }
        if stream.is_some() {
            return Ok(ChapterPage {
                total: matched,
                items,
            });
        }
        if !simple {
            return Ok(query.select(items));
        }
        let total = if bookmarks {
            conn.query_row(
                &format!("SELECT count(*) FROM chapters {scope}"),
                [query.book_id],
                |r| r.get(0),
            )
            .map_err(storage)?
        } else {
            count.ok_or(INVALID)?
        };
        Ok(ChapterPage { total, items })
    })
}

/// Request a UTF-8 byte budget and continue at the returned byte offset.
/// SQLite's text substr() stops at embedded NUL, so use the blob projection.
pub fn chapter_text(
    db: &str,
    book_id: u32,
    index: u32,
    offset: u32,
    limit: u32,
) -> Result<ChapterText, String> {
    if book_id == 0 || limit < 4 || offset.checked_add(limit).is_none() {
        return Err(INVALID.into());
    }
    if limit > MAX_TEXT_BYTES {
        return Err(LIMIT.into());
    }
    read(db, |conn| {
        let (total_bytes,bytes)=conn.query_row(
            "SELECT octet_length(body),CASE WHEN available THEN substr(CAST(body AS BLOB),?3+1,?4) END
             FROM chapters WHERE book_id=?1 AND ordinal=?2",
            params![book_id,index,offset,limit], |row| Ok((row.get::<_,u32>(0)?,row.get::<_,Option<Vec<u8>>>(1)?)),
        ).optional().map_err(storage)?.ok_or(MISSING)?;
        let bytes = bytes.ok_or("collection.unavailable")?;
        if offset > total_bytes {
            return Err(INVALID.into());
        }
        // Validate once on a complete chunk. Only a split final code point
        // requires retrying with the shorter prefix of the same allocation.
        let text = match String::from_utf8(bytes) {
            Ok(text) => text,
            Err(error) => {
                let utf8 = error.utf8_error();
                if utf8.error_len().is_some() || offset + limit >= total_bytes {
                    return Err(INVALID.into());
                }
                let mut bytes = error.into_bytes();
                bytes.truncate(utf8.valid_up_to());
                String::from_utf8(bytes).map_err(|_| INVALID)?
            }
        };
        let end = offset + text.len() as u32;
        Ok(ChapterText {
            book_id,
            index,
            offset,
            next_offset: (end < total_bytes).then_some(end),
            total_bytes,
            text,
        })
    })
}

pub fn category_page(
    db: &str,
    book_id: Option<u32>,
    offset: u32,
    limit: u32,
) -> Result<Vec<CategoryEntry>, String> {
    validate_page(offset, limit)?;
    if book_id == Some(0) {
        return Err(INVALID.into());
    }
    read(db, |conn| {
        if let Some(id) = book_id {
            check_book(conn, id)?;
        }
        category_rules::categories_in(conn, book_id, offset, limit)
    })
}

pub fn category_rule_page(
    db: &str,
    offset: u32,
    limit: u32,
) -> Result<Vec<CategoryRuleRecord>, String> {
    validate_page(offset, limit)?;
    read(db, |conn| category_rules::rules_in(conn, offset, limit))
}

pub fn preview_category_rules(db: &str) -> Result<RuleApplication, String> {
    read(db, |conn| category_rules::evaluate_in(conn, true))
}

pub fn quote_page(
    db: &str,
    query: Option<String>,
    include_text: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<QuoteSummary>, String> {
    validate_page(offset, limit)?;
    if query.as_ref().is_some_and(|q| q.len() > 3 * MAX_TEXT_UNITS) {
        return Err(LIMIT.into());
    }
    read(db, |conn| {
        // Saved quotes are capped at 500. Match literal Unicode substrings
        // with the same rule as the in-app collection before slicing.
        quotes::search_in(conn, query.as_deref())?
            .into_iter()
            .skip(offset as usize)
            .take(limit as usize)
            .map(|row| {
                row.validate()?;
                Ok(QuoteSummary::project(row, include_text))
            })
            .collect()
    })
}

pub fn annotation_page(
    db: &str,
    book_id: Option<u32>,
    index: Option<u32>,
    include_text: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<AnnotationEntry>, String> {
    validate_page(offset, limit)?;
    if book_id == Some(0) || (book_id.is_none() && index.is_some()) {
        return Err(INVALID.into());
    }
    read(db, |conn| {
        if let Some(id) = book_id {
            let count = check_book(conn, id)?;
            if index.is_some_and(|i| i >= count) {
                return Err(MISSING.into());
            }
        }
        let scope = match (book_id, index) {
            (Some(_), Some(_)) => "WHERE book_id=?1 AND ordinal=?2",
            (Some(_), None) => "WHERE book_id=?1 AND ?2 IS NULL",
            (None, _) => "WHERE ?1 IS NULL AND ?2 IS NULL",
        };
        let sql = format!(
            "SELECT id,book_id,ordinal,revision,color,updated_at,octet_length(note)>0,
                    CASE WHEN ?3 THEN quote END,CASE WHEN ?3 THEN note END
             FROM annotations {scope} ORDER BY book_id,ordinal,start_utf16,id LIMIT ?4 OFFSET ?5"
        );
        let mut stmt = conn.prepare(&sql).map_err(storage)?;
        stmt.query_map(params![book_id, index, include_text, limit, offset], |r| {
            Ok(AnnotationEntry {
                id: r.get(0)?,
                book_id: r.get(1)?,
                index: r.get(2)?,
                revision: r.get(3)?,
                color: r.get(4)?,
                updated_at: r.get(5)?,
                has_note: r.get(6)?,
                quote: r.get(7)?,
                note: r.get(8)?,
            })
        })
        .map_err(storage)?
        .collect::<rusqlite::Result<_>>()
        .map_err(storage)
    })
}
