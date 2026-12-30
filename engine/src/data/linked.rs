//! Linked source keys live beside the existing shelf and chapter data.
pub(crate) mod updates;

use super::restore::INSERT_CHAPTER;
use super::sqlite::{SqliteLibrary, by_digest, db_error};
use crate::domain::{
    BookSummary,
    linked::{LinkedChapter, LinkedDetails, LinkedRepository, check_count},
    migration::{LinkedChapterWindow, RefreshResult},
    shelf_query::MAX_PAGE,
};
use rusqlite::{Connection, OptionalExtension, ToSql, TransactionBehavior, params};
use sha2::{Digest, Sha256};

pub fn open(db: &str) -> Result<impl LinkedRepository + use<>, String> {
    SqliteLibrary::open(db)
}

pub(super) fn linked_digest(source_id: &str, book_url: &str) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"omnira/linked/v1\0")
        .chain_update((source_id.len() as u64).to_be_bytes())
        .chain_update(source_id.as_bytes())
        .chain_update(book_url.as_bytes())
        .finalize()
        .into()
}

pub(super) const INSERT_LINK: &str =
    "INSERT INTO linked_books(book_id,source_id,book_url,synopsis) VALUES(?,?,?,?)";
pub(super) const INSERT_CHAPTER_LINK: &str =
    "INSERT INTO linked_chapters(book_id,ordinal,chapter_url,uploaded_at_ms) VALUES(?,?,?,?)";

pub(super) const CHANGED_SOURCE: &str =
    "This book has changed sources. Reopen it before refreshing.";

#[derive(Clone, Copy)]
struct ExistingChapter {
    ordinal: u32,
    title_changed: bool,
    date_changed: bool,
}

/// Inputs are canonical, first-occurrence-only chapter links. Join a small
/// batch against the existing (book_id,chapter_url) index. Keep only ordinal
/// and change flags, never a second full copy of every stored URL or title.
fn changes(
    conn: &Connection,
    id: u32,
    chapters: &[LinkedChapter],
) -> Result<Vec<Option<ExistingChapter>>, String> {
    let mut matches = vec![None; chapters.len()];
    for (page, group) in chapters.chunks(MAX_PAGE).enumerate() {
        let mut args: Vec<&dyn ToSql> = Vec::with_capacity(1 + group.len() * 3);
        args.push(&id);
        let mut values = String::new();
        for (index, chapter) in group.iter().enumerate() {
            if index != 0 {
                values.push(',');
            }
            let first = args.len() + 1;
            values.push_str(&format!("({index},?{first},?{},?{})", first + 1, first + 2));
            args.push(&chapter.url);
            args.push(&chapter.title);
            args.push(&chapter.uploaded_at_ms);
        }
        let mut query = conn
            .prepare_cached(&format!(
                "WITH incoming(position,url,title,stamp) AS (VALUES {values})
             SELECT i.position,l.ordinal,c.title<>i.title,l.uploaded_at_ms IS NOT i.stamp
             FROM incoming i JOIN linked_chapters l ON l.book_id=?1 AND l.chapter_url=i.url
             JOIN chapters c ON c.book_id=l.book_id AND c.ordinal=l.ordinal"
            ))
            .map_err(db_error)?;
        let mut rows = query.query(args.as_slice()).map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let position: i64 = row.get(0).map_err(db_error)?;
            let position = usize::try_from(position)
                .map_err(|_| db_error(rusqlite::Error::IntegralValueOutOfRange(0, position)))?;
            matches[page * MAX_PAGE + position] = Some(ExistingChapter {
                ordinal: row.get(1).map_err(db_error)?,
                title_changed: row.get(2).map_err(db_error)?,
                date_changed: row.get(3).map_err(db_error)?,
            });
        }
    }
    Ok(matches)
}

struct ChapterMerge {
    id: u32,
    occupied: u32,
    existing: Vec<Option<ExistingChapter>>,
    count: usize,
}

fn plan_chapters(
    conn: &Connection,
    id: u32,
    chapters: &[LinkedChapter],
) -> Result<ChapterMerge, String> {
    // Sparse mappings retain local-only chapters, so linked row count is
    // not the next available ordinal.
    let occupied: u32 = conn
        .query_row("SELECT count(*) FROM chapters WHERE book_id=?", [id], |r| {
            r.get(0)
        })
        .map_err(db_error)?;
    let existing = if occupied == 0 {
        vec![None; chapters.len()]
    } else {
        changes(conn, id, chapters)?
    };
    let count = occupied as usize + existing.iter().filter(|row| row.is_none()).count();
    Ok(ChapterMerge {
        id,
        occupied,
        existing,
        count,
    })
}

pub(super) fn append_chapters(
    conn: &Connection,
    id: u32,
    chapters: &[LinkedChapter],
    refresh_titles: bool,
) -> Result<u32, String> {
    let merge = plan_chapters(conn, id, chapters)?;
    apply_chapters(conn, chapters, refresh_titles, merge)
}

fn apply_chapters(
    conn: &Connection,
    chapters: &[LinkedChapter],
    refresh_titles: bool,
    merge: ChapterMerge,
) -> Result<u32, String> {
    let ChapterMerge {
        id,
        occupied,
        existing,
        count,
    } = merge;
    check_count(count)?;
    let mut update = conn
        .prepare("UPDATE chapters SET title=?1 WHERE book_id=?2 AND ordinal=?3 AND title<>?1")
        .map_err(db_error)?;
    let mut insert = conn.prepare(INSERT_CHAPTER).map_err(db_error)?;
    let mut link = conn.prepare(INSERT_CHAPTER_LINK).map_err(db_error)?;
    let mut date = conn
        .prepare(
            "UPDATE linked_chapters SET uploaded_at_ms=?1
         WHERE book_id=?2 AND ordinal=?3 AND uploaded_at_ms IS NOT ?1",
        )
        .map_err(db_error)?;
    let mut next = occupied;
    for (chapter, known) in chapters.iter().zip(existing) {
        let uploaded = chapter.uploaded_at_ms.filter(|date| *date > 0);
        if let Some(known) = known {
            if let Some(ms) = uploaded.filter(|_| known.date_changed) {
                date.execute(params![ms, id, known.ordinal])
                    .map_err(db_error)?;
            }
            if refresh_titles && known.title_changed {
                update
                    .execute(params![chapter.title, id, known.ordinal])
                    .map_err(db_error)?;
            }
        } else {
            insert
                .execute(params![
                    id,
                    next,
                    chapter.title,
                    "",
                    0,
                    0,
                    0,
                    0,
                    0,
                    None::<i64>
                ])
                .map_err(db_error)?;
            link.execute(params![id, next, chapter.url, uploaded])
                .map_err(db_error)?;
            next += 1;
        }
    }
    if refresh_titles || occupied != next {
        conn.execute(
            "UPDATE books SET chapter_count=?1 WHERE id=?2 AND chapter_count<>?1",
            params![next, id],
        )
        .map_err(db_error)?;
    }
    Ok(next - occupied)
}

fn linked_id(tx: &Connection, details: &LinkedDetails) -> Result<Option<u32>, String> {
    tx.query_row(
        "SELECT book_id FROM linked_books WHERE source_id=? AND book_url=?",
        params![details.source_id, details.book_url],
        |r| r.get(0),
    )
    .optional()
    .map_err(db_error)
}

pub(super) fn save_link(
    tx: &Connection,
    details: &LinkedDetails,
    expected: Option<u32>,
) -> Result<RefreshResult, String> {
    let existing = plan_link(tx, details, expected)?;
    write_link(tx, details, existing)
}

fn plan_link(
    tx: &Connection,
    details: &LinkedDetails,
    expected: Option<u32>,
) -> Result<Option<ChapterMerge>, String> {
    let existing = linked_id(tx, details)?;
    if expected.is_some() && expected != existing {
        return Err(CHANGED_SOURCE.into());
    }
    existing
        .map(|id| plan_chapters(tx, id, &details.chapters))
        .transpose()
}

fn write_link(
    tx: &Connection,
    details: &LinkedDetails,
    existing: Option<ChapterMerge>,
) -> Result<RefreshResult, String> {
    let digest = linked_digest(&details.source_id, &details.book_url);
    let id = if let Some(merge) = &existing {
        let id = merge.id;
        // A successful no-change refresh advances the existing clock without
        // firing personal sync's UPDATE OF title,author trigger.
        let changed = tx.execute(
            "UPDATE books SET title=?1,author=?2,publication_status=coalesce(?3,publication_status),
                last_updated=unixepoch('subsec')
             WHERE id=?4 AND (title<>?1 OR author<>?2)",
            params![details.title, details.author, details.publication_status, id],
        ).map_err(db_error)?;
        if changed == 0 {
            tx.execute(
                "UPDATE books SET publication_status=coalesce(?,publication_status),
                    last_updated=unixepoch('subsec') WHERE id=?",
                params![details.publication_status, id],
            )
            .map_err(db_error)?;
        }
        tx.execute(
            "UPDATE linked_books SET synopsis=?1 WHERE book_id=?2 AND synopsis<>?1",
            params![details.synopsis, id],
        )
        .map_err(db_error)?;
        id
    } else {
        let id:u32=tx.query_row(
                "INSERT INTO books(digest,title,author,chapter_count,publication_status,last_updated)
                 VALUES(?,?,?,?,?,unixepoch('subsec')) RETURNING id",
                params![&digest[..],details.title,details.author,details.chapters.len() as u32,details.publication_status.unwrap_or_default()],
                |r|r.get(0)).map_err(db_error)?;
        super::category_rules::file_on_add(tx, i64::from(id))?;
        tx.execute(
            INSERT_LINK,
            params![id, details.source_id, details.book_url, details.synopsis],
        )
        .map_err(db_error)?;
        id
    };
    super::similar_titles::save_genres(tx, id, details.genres.as_deref())?;
    // Ordinary catalog refresh continues to update existing headings.
    let refreshing = existing.is_some();
    let added = match existing {
        Some(merge) => apply_chapters(tx, &details.chapters, true, merge)?,
        None => append_chapters(tx, id, &details.chapters, true)?,
    };
    if refreshing && added > 0 {
        super::statistics::pending::attach(tx, id).map_err(db_error)?;
    }
    if !refreshing {
        super::wasm_sources::saved::visits::adopt_link(tx, id, details)?;
    }
    let book = by_digest(tx, &digest).map_err(db_error)?;
    Ok(RefreshResult { book, added })
}

impl LinkedRepository for SqliteLibrary {
    fn add_if_absent(&mut self, details: &LinkedDetails) -> Result<Option<BookSummary>, String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        if linked_id(&tx, details)?.is_some() {
            return Ok(None);
        }
        let book = write_link(&tx, details, None)?.book;
        tx.commit().map_err(db_error)?;
        Ok(Some(book))
    }

    fn upsert(&mut self, details: &LinkedDetails) -> Result<BookSummary, String> {
        // Recheck identity and chapter count under the same lock as every insertion.
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        let summary = save_link(&tx, details, None)?.book;
        tx.commit().map_err(db_error)?;
        Ok(summary)
    }

    fn linked_details(&mut self, id: u32) -> Result<Option<LinkedDetails>, String> {
        let txn = self.connection().transaction().map_err(db_error)?;
        let result = read_link(&txn, id)?;
        if let Some(book) = &result {
            let total: u32 = txn
                .query_row("SELECT chapter_count FROM books WHERE id=?", [id], |r| {
                    r.get(0)
                })
                .map_err(db_error)?;
            if book.chapters.len() != total as usize {
                return Err("Read the source links with their library chapter positions.".into());
            }
        }
        txn.commit().map_err(db_error)?;
        Ok(result)
    }
    fn linked_ids(&mut self) -> Result<Vec<u32>, String> {
        self.connection()
            .prepare("SELECT book_id FROM linked_books ORDER BY book_id")
            .map_err(db_error)?
            .query_map([], |r| r.get(0))
            .map_err(db_error)?
            .collect::<rusqlite::Result<_>>()
            .map_err(db_error)
    }

    fn set_download(&mut self, id: u32, url: &str, text: Option<&str>) -> Result<(), String> {
        let Some(body) = text else {
            return set_download(self.connection(), id, 0, None, url, None);
        };
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        // Even SET available=1 on an unchanged copy consumes a pending repair.
        // Keep legacy replacements, but don't checkpoint a repeated delivery.
        let unchanged: bool = tx
            .query_row(
                "SELECT EXISTS(
                    SELECT 1 FROM linked_chapters l JOIN chapters c USING(book_id,ordinal)
                    JOIN books b ON b.id=l.book_id
                    WHERE l.book_id=?1 AND l.chapter_url=?2 AND b.link_revision=0
                      AND c.available=1 AND c.body=?3
                      AND NOT EXISTS(SELECT 1 FROM chapter_image_sets i
                                     WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal))",
                params![id, url, body],
                |row| row.get(0),
            )
            .map_err(db_error)?;
        if !unchanged {
            set_download(&tx, id, 0, None, url, Some(body))?;
        }
        tx.commit().map_err(db_error)
    }
}

fn chapter_columns(version: u32) -> &'static str {
    if version >= 28 {
        "c.title,l.chapter_url,l.uploaded_at_ms"
    } else {
        "c.title,l.chapter_url,NULL"
    }
}

fn linked_chapter(row: &rusqlite::Row<'_>) -> rusqlite::Result<LinkedChapter> {
    Ok(LinkedChapter {
        title: row.get(0)?,
        url: row.get(1)?,
        uploaded_at_ms: row.get(2)?,
    })
}

/// Read inside the caller's migration snapshot. Drive both primary-key
/// lookups from the requested ordinals so sparse links keep their positions.
pub(super) fn linked_chapter_window(
    conn: &Connection,
    book_id: u32,
    ordinals: &[u32],
) -> Result<Option<LinkedChapterWindow>, String> {
    let Some(source_id) = conn
        .query_row(
            "SELECT source_id FROM linked_books JOIN books ON id=book_id WHERE book_id=?",
            [book_id],
            |row| row.get(0),
        )
        .optional()
        .map_err(db_error)?
    else {
        return Ok(None);
    };
    let mut window = LinkedChapterWindow {
        source_id,
        revision: super::migration::revision(conn, book_id)?,
        ordinals: Vec::with_capacity(ordinals.len()),
        chapters: Vec::with_capacity(ordinals.len()),
    };
    let columns = chapter_columns(super::sqlite::schema_version(conn, false)?);
    let mut statement = conn
        .prepare_cached(&format!(
            "SELECT {columns},l.ordinal FROM json_each(?2) wanted
             CROSS JOIN linked_chapters l ON l.book_id=?1 AND l.ordinal=wanted.value
             CROSS JOIN chapters c ON c.book_id=l.book_id AND c.ordinal=l.ordinal
             ORDER BY wanted.key"
        ))
        .map_err(db_error)?;
    let requested = serde_json::to_string(ordinals).map_err(|_| "collection.invalid")?;
    let mut rows = statement
        .query(params![book_id, requested])
        .map_err(db_error)?;
    while let Some(row) = rows.next().map_err(db_error)? {
        window.ordinals.push(row.get(3).map_err(db_error)?);
        window.chapters.push(linked_chapter(row).map_err(db_error)?);
    }
    Ok(Some(window))
}

pub(super) fn read_link_metadata(
    txn: &Connection,
    id: u32,
    version: u32,
) -> Result<Option<LinkedDetails>, String> {
    let genres = if version >= 30 { "genres_json" } else { "NULL" };
    let publication = if version >= 27 {
        "NULLIF(publication_status,0)"
    } else {
        "NULL"
    };
    txn.query_row(
        &format!(
            "SELECT source_id,book_url,title,author,synopsis,{publication},{genres}
             FROM linked_books JOIN books ON id=book_id WHERE book_id=?"
        ),
        [id],
        |r| {
            Ok(LinkedDetails {
                genres: super::similar_titles::decode(r.get(6)?)?,
                source_id: r.get(0)?,
                book_url: r.get(1)?,
                title: r.get(2)?,
                author: r.get(3)?,
                synopsis: r.get(4)?,
                publication_status: r.get(5)?,
                chapters: Vec::new(),
            })
        },
    )
    .optional()
    .map_err(db_error)
}

pub(super) fn read_link(txn: &Connection, id: u32) -> Result<Option<LinkedDetails>, String> {
    let version = super::sqlite::schema_version(txn, false)?;
    let mut result = read_link_metadata(txn, id, version)?;
    if let Some(book) = result.as_mut() {
        let columns = chapter_columns(version);
        book.chapters = txn
            .prepare(&format!(
                "SELECT {columns} FROM chapters c JOIN linked_chapters l USING(book_id,ordinal)
                 WHERE book_id=? ORDER BY ordinal"
            ))
            .map_err(db_error)?
            .query_map([id], linked_chapter)
            .map_err(db_error)?
            .collect::<rusqlite::Result<_>>()
            .map_err(db_error)?;
    }
    Ok(result)
}

pub(super) fn evict(
    conn: &Connection,
    id: u32,
    revision: u32,
    urls: &[String],
) -> Result<(), String> {
    for url in urls {
        set_download(conn, id, revision, None, url, None)?;
    }
    Ok(())
}

pub(super) fn set_download(
    conn: &Connection,
    id: u32,
    revision: u32,
    index: Option<u32>,
    url: &str,
    text: Option<&str>,
) -> Result<(), String> {
    // A callback is valid only for this link revision, even when a later
    // migration restores the exact same URL. Unversioned callers use zero.
    let count = conn
        .prepare_cached(
            "UPDATE chapters SET body=?1,available=?2 WHERE book_id=?3 AND ordinal=(
             SELECT ordinal FROM linked_chapters JOIN books ON id=book_id
             WHERE book_id=?3 AND chapter_url=?4 AND link_revision=?5 AND (?6 IS NULL OR ordinal=?6))",
        )
        .map_err(db_error)?
        .execute(params![text.unwrap_or_default(), text.is_some(), id, url,revision,index])
        .map_err(db_error)?;
    if count != 1 {
        return Err("This chapter is no longer linked to this book.".into());
    }
    Ok(())
}
