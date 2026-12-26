//! Persistent annotations are stored independently of the chapter download.
use super::{
    collection_page,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::annotations::{
    AnchorCursor, AnnotationDraft, AnnotationFilter, AnnotationRepository, CHANGED_PASSAGE,
    CONTEXT_CHARS, ChapterVisitor, MAX_ANNOTATIONS, ReaderAnnotation, ReaderHighlight, relocate,
    validate_annotation_page, validate_note, validate_quote,
};
use crate::domain::collection_page::{AnnotationEntry, INVALID, validate_page};
use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use sha2::{Digest, Sha256};
use std::borrow::Cow;

mod flags;
mod notebook;
pub(super) use flags::catalog_read_revision;
pub use flags::{
    change_chapter_flags, change_reader_bookmark, chapter_catalog, chapter_catalog_batch,
    chapter_catalog_matches, chapter_catalog_page, open_chapter_catalog, review_chapter_flags,
    review_reader_bookmark,
};
pub use notebook::export_notebook;

pub fn open(db: &str) -> Result<impl AnnotationRepository + use<>, String> {
    SqliteLibrary::open(db)
}

const CONFLICT: &str = "This annotation changed or was deleted. Refresh and try again.";
const UNAVAILABLE: &str = "This chapter is unavailable offline.";

fn select_marks(with_notes: bool) -> String {
    let note = if with_notes { "note" } else { "''" };
    format!(
        "SELECT id,book_id,ordinal,start_utf16,end_utf16,quote,{note},color,revision,
         updated_at,body_hash,prefix,suffix FROM annotations"
    )
}

struct StoredAnnotation {
    item: ReaderAnnotation,
    hash: Vec<u8>,
    prefix: String,
    suffix: String,
}

fn annotation_row(row: &Row<'_>) -> rusqlite::Result<ReaderAnnotation> {
    Ok(ReaderAnnotation {
        id: row.get(0)?,
        book_id: row.get(1)?,
        index: row.get(2)?,
        start_utf16: row.get(3)?,
        end_utf16: row.get(4)?,
        quote: String::new(),
        note: String::new(),
        color: row.get(7)?,
        revision: row.get(8)?,
        updated_at: row.get(9)?,
        status: None,
    })
}

fn stored(row: &Row<'_>) -> rusqlite::Result<StoredAnnotation> {
    with_anchor(row, annotation_row(row)?)
}

fn with_anchor(row: &Row<'_>, mut item: ReaderAnnotation) -> rusqlite::Result<StoredAnnotation> {
    item.quote = row.get(5)?;
    item.note = row.get(6)?;
    Ok(StoredAnnotation {
        item,
        hash: row.get(10)?,
        prefix: row.get(11)?,
        suffix: row.get(12)?,
    })
}

struct OriginalText<'a> {
    body: Cow<'a, str>,
    digest: [u8; 32],
}

impl<'a> OriginalText<'a> {
    fn new(body: Cow<'a, str>) -> Self {
        Self {
            digest: Sha256::digest(body.as_bytes()).into(),
            body,
        }
    }
}

fn chapter(
    conn: &Connection,
    book_id: u32,
    index: u32,
) -> Result<Option<OriginalText<'static>>, String> {
    conn.query_row(
        "SELECT body FROM chapters WHERE book_id=? AND ordinal=? AND available=1",
        params![book_id, index],
        |row| Ok(OriginalText::new(Cow::Owned(row.get(0)?))),
    )
    .optional()
    .map_err(db_error)
}

impl StoredAnnotation {
    fn resolve(
        mut self,
        text: Option<&OriginalText<'_>>,
        cursor: &mut AnchorCursor,
    ) -> ReaderAnnotation {
        match text {
            None => self.item.status = Some(UNAVAILABLE.into()),
            Some(t) if self.hash != t.digest => {
                relocate(&t.body, &mut self.item, &self.prefix, &self.suffix)
            }
            // Unavailable chapters in an imported backup could not be verified at restore time.
            Some(t) => {
                if cursor
                    .locate(&t.body, self.item.start_utf16, &self.item.quote)
                    .is_err()
                {
                    self.item.status = Some(CHANGED_PASSAGE.into());
                }
            }
        }
        self.item
    }
}

fn by_id(conn: &Connection, id: u32) -> Result<StoredAnnotation, String> {
    conn.query_row(&format!("{} WHERE id=?", select_marks(true)), [id], stored)
        .optional()
        .map_err(db_error)?
        .ok_or_else(|| CONFLICT.into())
}

fn field<'a>(row: &'a Row<'_>, column: usize) -> Result<&'a str, String> {
    row.get_ref(column)
        .map_err(db_error)?
        .as_str()
        .map_err(|_| collection_page::STORAGE.into())
}

fn mark_scope(index: Option<u32>) -> String {
    let chapter = if index.is_some() {
        "ordinal=?2"
    } else {
        "?2 IS NULL"
    };
    format!(
        "WHERE book_id=?1 AND {chapter} AND (?3 IS NULL OR color=?3)
         AND (?4=0 OR octet_length(note)>0)"
    )
}

/// Keep color, note and chapter restrictions in SQLite. For Unicode queries borrow
/// the two text columns while stepping the cursor. Only hydrate the matching
/// page, without collecting the entire notebook or looking up skipped bodies.
fn matching_page<T>(
    conn: &Connection,
    book_id: u32,
    index: Option<u32>,
    notebook: Option<&AnnotationFilter>,
    mut offset: u32,
    limit: u32,
    mut project: impl FnMut(&Row<'_>) -> Result<T, String>,
) -> Result<Vec<T>, String> {
    let scope = mark_scope(index);
    let select = select_marks(notebook.is_some());
    let unfiltered = AnnotationFilter::default();
    let filter = notebook.unwrap_or(&unfiltered);
    let mut statement = conn
        .prepare(&format!(
            "{select} {scope} ORDER BY ordinal,start_utf16,id LIMIT ?5 OFFSET ?6"
        ))
        .map_err(db_error)?;
    let (take, skip) = if filter.needs_text() {
        (-1_i64, 0)
    } else {
        (i64::from(limit), offset)
    };
    let mut rows = statement
        .query(params![
            book_id,
            index,
            filter.color,
            filter.notes_only,
            take,
            skip
        ])
        .map_err(db_error)?;
    let mut page = Vec::new();
    while page.len() < limit as usize {
        let Some(row) = rows.next().map_err(db_error)? else {
            break;
        };
        if filter.needs_text() {
            if !filter.matches_text(field(row, 5)?, field(row, 6)?) {
                continue;
            }
            if offset > 0 {
                offset -= 1;
                continue;
            }
        }
        page.push(project(row)?);
    }
    Ok(page)
}

/// Reject malformed anchors before copying or relocating them. Keep their row
/// in the page so an unsafe passage cannot shift subsequent offsets.
fn paintable(row: &Row<'_>, item: &ReaderAnnotation) -> bool {
    item.updated_at.is_finite()
        && validate_note("", item.color).is_ok()
        && field(row, 5)
            .is_ok_and(|quote| validate_quote(item.start_utf16, item.end_utf16, quote).is_ok())
        && row
            .get_ref(10)
            .is_ok_and(|hash| hash.as_blob().is_ok_and(|bytes| bytes.len() == 32))
        && [11, 12].into_iter().all(|column| {
            field(row, column).is_ok_and(|s| {
                s.len() <= 4 * CONTEXT_CHARS
                    && s.chars().nth(CONTEXT_CHARS).is_none()
                    && !s.contains('\0')
            })
        })
}

fn resolved_page(
    conn: &Connection,
    book_id: u32,
    index: Option<u32>,
    notebook: Option<&AnnotationFilter>,
    offset: u32,
    limit: u32,
) -> Result<Vec<ReaderAnnotation>, String> {
    let mut current = None;
    let mut text = None;
    let mut cursor = AnchorCursor::default();
    matching_page(conn, book_id, index, notebook, offset, limit, |row| {
        let item = annotation_row(row).map_err(db_error)?;
        if notebook.is_none() && !paintable(row, &item) {
            return Ok(item);
        }
        let mark = with_anchor(row, item).map_err(db_error)?;
        if current != Some(mark.item.index) {
            current = Some(mark.item.index);
            cursor = AnchorCursor::default();
            text = chapter(conn, book_id, mark.item.index)?;
        }
        Ok(mark.resolve(text.as_ref(), &mut cursor))
    })
}

/// The caller already holds the chapter snapshot. Keep notes, quotes and
/// historical context out of display-rule processing and preload identity.
pub(super) fn highlight_ranges(
    conn: &Connection,
    book_id: u32,
    index: u32,
    body: &str,
) -> Result<Vec<(u32, u32)>, String> {
    let mut text = None;
    let mut cursor = AnchorCursor::default();
    let page = matching_page(
        conn,
        book_id,
        Some(index),
        None,
        0,
        MAX_ANNOTATIONS,
        |row| {
            let Ok(item) = annotation_row(row) else {
                return Ok(None);
            };
            if !paintable(row, &item) {
                return Ok(None);
            }
            // Resolve against the very same body that the rules will transform.
            // Only hash it once, and only if the chapter actually has marks.
            let original = text.get_or_insert_with(|| OriginalText::new(Cow::Borrowed(body)));
            let mark = with_anchor(row, item).map_err(db_error)?;
            let resolved = mark.resolve(Some(original), &mut cursor);
            Ok(resolved
                .status
                .is_none()
                .then_some((resolved.start_utf16, resolved.end_utf16)))
        },
    )?;
    let mut ranges: Vec<_> = page.into_iter().flatten().collect();
    // Relocation can change the relative order of historical selections.
    ranges.sort_unstable();
    Ok(ranges)
}

/// Read only paint geometry and the bounded literal the reader must match.
/// A missing notebook filter selects an empty SQL literal for the note column.
pub fn chapter_highlights(
    db: &str,
    book_id: u32,
    index: u32,
    offset: u32,
    limit: u32,
) -> Result<Vec<ReaderHighlight>, String> {
    validate_annotation_page(limit)?;
    collection_page::read(db, |conn| {
        let marks = resolved_page(conn, book_id, Some(index), None, offset, limit)?;
        Ok(marks
            .into_iter()
            .map(|mark| {
                let resolved = mark.status.is_none()
                    && validate_quote(mark.start_utf16, mark.end_utf16, &mark.quote).is_ok();
                ReaderHighlight {
                    id: mark.id,
                    start_utf16: mark.start_utf16,
                    end_utf16: mark.end_utf16,
                    color: mark.color,
                    updated_at: if mark.updated_at.is_finite() {
                        mark.updated_at
                    } else {
                        0.0
                    },
                    quote: resolved.then_some(mark.quote),
                }
            })
            .collect())
    })
}

/// Same read-only projection as the collection listing. Never resolve a
/// chapter or copy a private string into the result without explicit opt-in.
#[allow(clippy::too_many_arguments)]
pub fn annotation_search_page(
    db: &str,
    book_id: u32,
    index: Option<u32>,
    query: String,
    color: Option<u32>,
    notes_only: bool,
    include_text: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<AnnotationEntry>, String> {
    validate_page(offset, limit)?;
    if book_id == 0 {
        return Err(INVALID.into());
    }
    let filter = AnnotationFilter::new(&query, color, notes_only).map_err(|_| INVALID)?;
    collection_page::read(db, |conn| {
        let count = collection_page::check_book(conn, book_id)?;
        if index.is_some_and(|ordinal| ordinal >= count) {
            return Err(collection_page::MISSING.into());
        }
        matching_page(conn, book_id, index, Some(&filter), offset, limit, |row| {
            let note = field(row, 6)?;
            Ok(AnnotationEntry {
                id: row.get(0).map_err(collection_page::storage)?,
                book_id,
                index: row.get(2).map_err(collection_page::storage)?,
                revision: row.get(8).map_err(collection_page::storage)?,
                color: row.get(7).map_err(collection_page::storage)?,
                updated_at: row.get(9).map_err(collection_page::storage)?,
                has_note: !note.is_empty(),
                quote: if include_text {
                    Some(field(row, 5)?.to_owned())
                } else {
                    None
                },
                note: include_text.then(|| note.to_owned()),
            })
        })
    })
}

impl AnnotationRepository for SqliteLibrary {
    fn set_flags(
        &mut self,
        book_id: u32,
        indices: &[u32],
        read: Option<bool>,
        bookmarked: Option<bool>,
    ) -> Result<(), String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        for &index in indices {
            super::sqlite::set_flags(&tx, book_id, index, read, bookmarked)?;
        }
        tx.commit().map_err(db_error)
    }

    fn evict(&mut self, book_id: u32, urls: &[String]) -> Result<(), String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        super::linked::evict(&tx, book_id, 0, urls)?;
        tx.commit().map_err(db_error)
    }

    fn visit_text(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        from_index: u32,
        visit: &mut ChapterVisitor<'_>,
    ) -> Result<(), String> {
        let mut query=self.connection().prepare("SELECT ordinal,title,body FROM chapters
            WHERE book_id=?1 AND ordinal>=?2 AND (?3 IS NULL OR ordinal=?3) AND available=1 ORDER BY ordinal").map_err(db_error)?;
        let mut rows = query
            .query(params![book_id, from_index, index])
            .map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let i = row.get(0).map_err(db_error)?;
            let title: String = row.get(1).map_err(db_error)?;
            let body: String = row.get(2).map_err(db_error)?;
            if !visit(i, &title, &body)? {
                break;
            }
        }
        Ok(())
    }

    fn create(&mut self, draft: AnnotationDraft) -> Result<ReaderAnnotation, String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        let text = chapter(&tx, draft.book_id, draft.index)?.ok_or(UNAVAILABLE)?;
        let (prefix, suffix) =
            AnchorCursor::default().locate(&text.body, draft.start_utf16, &draft.quote)?;
        let changed=tx.execute("INSERT INTO annotations(book_id,ordinal,start_utf16,end_utf16,quote,note,color,body_hash,prefix,suffix)
            VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(book_id,ordinal,body_hash,start_utf16,end_utf16) DO NOTHING",
            params![draft.book_id,draft.index,draft.start_utf16,draft.end_utf16,draft.quote,draft.note,draft.color,&text.digest[..],prefix,suffix]).map_err(db_error)?;
        if changed == 1 {
            let count: u32 = tx
                .query_row(
                    "SELECT COUNT(*) FROM annotations WHERE book_id=? AND ordinal=?",
                    params![draft.book_id, draft.index],
                    |row| row.get(0),
                )
                .map_err(db_error)?;
            if count > MAX_ANNOTATIONS {
                return Err("A chapter can hold up to 1,000 annotations.".into());
            }
        }
        let saved=tx.query_row(&format!("{} WHERE book_id=? AND ordinal=? AND body_hash=? AND start_utf16=? AND end_utf16=?", select_marks(true)),
            params![draft.book_id,draft.index,&text.digest[..],draft.start_utf16,draft.end_utf16],stored).map_err(db_error)?;
        if saved.item.color != draft.color || saved.item.note != draft.note {
            return Err("Edit the existing highlight on this passage.".into());
        }
        tx.commit().map_err(db_error)?;
        Ok(saved.item)
    }

    fn edit(
        &mut self,
        id: u32,
        revision: u32,
        note: &str,
        color: u32,
    ) -> Result<ReaderAnnotation, String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        let changed=tx.execute("UPDATE annotations SET note=?,color=?,revision=revision+1,updated_at=unixepoch('subsec')
            WHERE id=? AND revision=?",params![note,color,id,revision]).map_err(db_error)?;
        if changed != 1 {
            return Err(CONFLICT.into());
        }
        let saved = by_id(&tx, id)?;
        let text = chapter(&tx, saved.item.book_id, saved.item.index)?;
        tx.commit().map_err(db_error)?;
        Ok(saved.resolve(text.as_ref(), &mut AnchorCursor::default()))
    }

    fn delete(&mut self, id: u32, revision: u32) -> Result<(), String> {
        let changed = self
            .connection()
            .execute(
                "DELETE FROM annotations WHERE id=? AND revision=?",
                params![id, revision],
            )
            .map_err(db_error)?;
        if changed != 1 {
            return Err(CONFLICT.into());
        }
        Ok(())
    }

    fn list(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<ReaderAnnotation>, String> {
        self.find(book_id, index, &AnnotationFilter::default(), offset, limit)
    }

    fn find(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        filter: &AnnotationFilter,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<ReaderAnnotation>, String> {
        resolved_page(
            self.connection(),
            book_id,
            index,
            Some(filter),
            offset,
            limit,
        )
    }
}
