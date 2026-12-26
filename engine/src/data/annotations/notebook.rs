//! Explicit exports project only saved excerpts, notes and visible headings.
//! All pages, including their titles, are read in the same read-only snapshot.
use super::{AnnotationFilter, collection_page, mark_scope};
use crate::domain::{
    annotations::{
        MAX_ANNOTATIONS, MAX_NOTE_BYTES, MAX_QUOTE_BYTES, NotebookExport, validate_note,
        validate_notebook_query, validate_quote,
    },
    collection_page::{
        ChapterConstraint, ChapterFilter, ChapterOrder, ChapterQuery, LIMIT,
        MAX_BOOK_METADATA_BYTES, MAX_HEADING_BYTES,
    },
    linked::MAX_CHAPTERS,
    shelf_query::MAX_PAGE,
};
use collection_page::{MISSING, STORAGE, storage};
use rusqlite::{Connection, Row, params, types::ValueRef};

#[allow(clippy::too_many_arguments)]
pub fn export_notebook(
    db: &str,
    book_id: u32,
    query: &str,
    index: Option<u32>,
    color: Option<u32>,
    notes_only: bool,
    bookmarks: bool,
    markdown: bool,
) -> Result<Vec<u8>, String> {
    if book_id == 0 || (bookmarks && (index.is_some() || color.is_some() || notes_only)) {
        return Err("notebook.invalid".into());
    }
    let filter = if bookmarks {
        validate_notebook_query(query).map_err(|_| "notebook.invalid")?;
        None
    } else {
        Some(AnnotationFilter::new(query, color, notes_only).map_err(|_| "notebook.invalid")?)
    };
    let bytes = collection_page::read(db, |conn| {
        let mut book = conn
            .prepare(
                "SELECT chapter_count, CASE WHEN octet_length(title)<=?2 THEN title END
                 FROM books WHERE id=?1",
            )
            .map_err(storage)?;
        let mut rows = book
            .query(params![book_id, MAX_BOOK_METADATA_BYTES as u32])
            .map_err(storage)?;
        let row = rows.next().map_err(storage)?.ok_or(MISSING)?;
        let chapters: u32 = row.get(0).map_err(storage)?;
        if chapters == 0 || index.is_some_and(|i| i >= chapters) {
            return Err(MISSING.into());
        }
        if chapters as usize > MAX_CHAPTERS {
            return Err(LIMIT.into());
        }
        let mut file = NotebookExport::new(text(row, 1)?, markdown);
        if let Some(filter) = filter {
            write_marks(conn, book_id, chapters, index, &filter, &mut file)?;
        } else {
            write_bookmarks(conn, book_id, chapters, query, &mut file)?;
        }
        Ok(file.finish())
    })
    .map_err(|error| match error.as_str() {
        MISSING => "notebook.changed",
        LIMIT => "notebook.limit",
        _ => "notebook.unavailable",
    })?;
    if bytes.is_empty() {
        return Err("notebook.empty".into());
    }
    Ok(bytes)
}

// The CASE projections reject oversized fields without materializing them.
// Never use substr() on text, as that would lose data after an embedded NUL.
fn text<'a>(row: &'a Row<'_>, column: usize) -> Result<&'a str, String> {
    let value = match row.get_ref(column).map_err(storage)? {
        ValueRef::Null => return Err(LIMIT.into()),
        value => value.as_str().map_err(|_| STORAGE)?,
    };
    if value.contains('\0') {
        return Err(STORAGE.into());
    }
    Ok(value)
}

fn write_bookmarks(
    conn: &Connection,
    book_id: u32,
    chapters: u32,
    term: &str,
    file: &mut NotebookExport,
) -> Result<(), String> {
    let query = ChapterQuery {
        book_id: Some(book_id),
        order: ChapterOrder::Source,
        descending: false,
        search: (!term.trim().is_empty()).then(|| term.to_owned()),
        filters: vec![ChapterConstraint {
            filter: ChapterFilter::Bookmarked,
            include: true,
        }],
        offset: 0,
        limit: MAX_PAGE as u32,
    };
    let matches = query.search.is_some().then(|| query.title_filter());
    let predicate = if matches.is_some() {
        collection_page::check_heading_budget(conn, book_id)?;
        "bookmarked<>0"
    } else {
        "bookmarked=1"
    };
    let mut statement = conn
        .prepare(&format!(
            "SELECT ordinal, CASE WHEN octet_length(title)<=?2 THEN title END
             FROM chapters WHERE book_id=?1 AND {predicate} ORDER BY ordinal LIMIT ?3"
        ))
        .map_err(storage)?;
    let mut rows = statement
        .query(params![book_id, MAX_HEADING_BYTES as u32, chapters + 1])
        .map_err(storage)?;
    while let Some(row) = rows.next().map_err(storage)? {
        let index: u32 = row.get(0).map_err(storage)?;
        if index >= chapters {
            return Err(MISSING.into());
        }
        let title = text(row, 1)?;
        if matches.as_ref().is_none_or(|matches| matches(title)) {
            file.entry(Some((index, title)), None)?;
        }
    }
    Ok(())
}

fn write_marks(
    conn: &Connection,
    book_id: u32,
    chapters: u32,
    index: Option<u32>,
    filter: &AnnotationFilter,
    file: &mut NotebookExport,
) -> Result<(), String> {
    // Resume at the last scanned key, not the last match. A sparse Unicode
    // search never revisits skipped rows or loads a chapter to resolve anchors.
    let scope = mark_scope(index);
    let mut statement = conn
        .prepare(&format!(
            "SELECT ordinal,start_utf16,id,end_utf16,color,
                    CASE WHEN octet_length(quote)<=?8 THEN quote END,
                    CASE WHEN octet_length(note)<=?9 THEN note END
             FROM annotations {scope} AND (ordinal,start_utf16,id)>(?5,?6,?7)
             ORDER BY ordinal,start_utf16,id LIMIT ?10"
        ))
        .map_err(storage)?;
    let mut heading = conn
        .prepare(
            "SELECT CASE WHEN octet_length(title)<=?3 THEN title END
             FROM chapters WHERE book_id=?1 AND ordinal=?2",
        )
        .map_err(storage)?;
    let mut cursor = (-1_i64, 0_u32, 0_i64);
    let mut scanned = 0;
    let mut printed = None;
    loop {
        let mut rows = statement
            .query(params![
                book_id,
                index,
                filter.color,
                filter.notes_only,
                cursor.0,
                cursor.1,
                cursor.2,
                MAX_QUOTE_BYTES as u32,
                MAX_NOTE_BYTES as u32,
                MAX_PAGE as u32,
            ])
            .map_err(storage)?;
        let mut page = 0;
        while let Some(row) = rows.next().map_err(storage)? {
            let ordinal: u32 = row.get(0).map_err(storage)?;
            if ordinal >= chapters {
                return Err(MISSING.into());
            }
            scanned = if cursor.0 == i64::from(ordinal) {
                scanned + 1
            } else {
                1
            };
            if scanned > MAX_ANNOTATIONS {
                return Err(LIMIT.into());
            }
            let start: u32 = row.get(1).map_err(storage)?;
            cursor = (i64::from(ordinal), start, row.get(2).map_err(storage)?);
            page += 1;
            let quote = text(row, 5)?;
            let note = text(row, 6)?;
            if !filter.matches_text(quote, note) {
                continue;
            }
            validate_quote(start, row.get(3).map_err(storage)?, quote).map_err(|_| STORAGE)?;
            validate_note(note, row.get(4).map_err(storage)?).map_err(|_| STORAGE)?;
            let passage = Some((quote, note));
            if printed == Some(ordinal) {
                file.entry(None, passage)?;
            } else {
                let mut title = heading
                    .query(params![book_id, ordinal, MAX_HEADING_BYTES as u32])
                    .map_err(storage)?;
                let chapter = title.next().map_err(storage)?.ok_or(MISSING)?;
                file.entry(Some((ordinal, text(chapter, 0)?)), passage)?;
                printed = Some(ordinal);
            }
        }
        if page < MAX_PAGE {
            return Ok(());
        }
    }
}
