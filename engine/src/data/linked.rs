//! Linked source keys live beside the existing shelf and chapter data.
use super::restore::INSERT_CHAPTER;
use super::sqlite::{SqliteLibrary, by_digest, db_error};
use crate::domain::{
    BookSummary,
    linked::{LinkedChapter, LinkedDetails, LinkedRepository, check_count},
    migration::RefreshResult,
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use sha2::{Digest, Sha256};
use std::collections::HashMap;

pub fn open(db: &str) -> Result<impl LinkedRepository + use<>, String> {
    SqliteLibrary::open(db)
}

pub(super) fn linked_digest(source_id: &str, book_url: &str) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"nextreader/linked/v1\0")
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

pub(super) fn append_chapters(
    conn: &Connection,
    id: u32,
    chapters: &[LinkedChapter],
    refresh_titles: bool,
) -> Result<u32, String> {
    let mut query = conn
        .prepare("SELECT chapter_url,ordinal FROM linked_chapters WHERE book_id=?")
        .map_err(db_error)?;
    let existing = query
        .query_map([id], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, u32>(1)?))
        })
        .map_err(db_error)?
        .collect::<rusqlite::Result<HashMap<_, _>>>()
        .map_err(db_error)?;
    // Sparse mappings retain local-only chapters, so linked row count is
    // not the next available ordinal.
    let occupied: u32 = conn
        .query_row("SELECT count(*) FROM chapters WHERE book_id=?", [id], |r| {
            r.get(0)
        })
        .map_err(db_error)?;
    let count = occupied as usize
        + chapters
            .iter()
            .filter(|c| !existing.contains_key(&c.url))
            .count();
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
    for chapter in chapters {
        let uploaded = chapter.uploaded_at_ms.filter(|date| *date > 0);
        if let Some(ordinal) = existing.get(&chapter.url) {
            if let Some(ms) = uploaded {
                date.execute(params![ms, id, ordinal]).map_err(db_error)?;
            }
            if refresh_titles {
                update
                    .execute(params![chapter.title, id, ordinal])
                    .map_err(db_error)?;
            }
        } else {
            insert
                .execute(params![id, next, chapter.title, "", 0, 0, 0, 0, 0])
                .map_err(db_error)?;
            link.execute(params![id, next, chapter.url, uploaded])
                .map_err(db_error)?;
            next += 1;
        }
    }
    if refresh_titles || occupied != next {
        conn.execute(
            "UPDATE books SET chapter_count=? WHERE id=?",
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
    let existing = linked_id(tx, details)?;
    if expected.is_some() && expected != existing {
        return Err(CHANGED_SOURCE.into());
    }
    write_link(tx, details, existing)
}

fn write_link(
    tx: &Connection,
    details: &LinkedDetails,
    existing: Option<u32>,
) -> Result<RefreshResult, String> {
    let digest = linked_digest(&details.source_id, &details.book_url);
    let id = if let Some(id) = existing {
        tx.execute(
                "UPDATE books SET title=?, author=?,
                 publication_status=COALESCE(?,publication_status),last_updated=unixepoch('subsec') WHERE id=?",
                params![details.title, details.author, details.publication_status, id],
            )
            .map_err(db_error)?;
        tx.execute(
            "UPDATE linked_books SET synopsis=? WHERE book_id=?",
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
    let added = append_chapters(tx, id, &details.chapters, true)?;
    if existing.is_some() && added > 0 {
        super::statistics::pending::attach(tx, id).map_err(db_error)?;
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
        set_download(self.connection(), id, 0, None, url, text)
    }
}

pub(super) fn read_link(txn: &Connection, id: u32) -> Result<Option<LinkedDetails>, String> {
    let version = super::sqlite::schema_version(txn, false)?;
    let genres = if version >= 30 { "genres_json" } else { "NULL" };
    let uploaded = if version >= 28 {
        "uploaded_at_ms"
    } else {
        "NULL"
    };
    let publication = if version >= 27 {
        "NULLIF(publication_status,0)"
    } else {
        "NULL"
    };
    let mut result = txn
        .query_row(
            &format!(
                "SELECT source_id,book_url,title,author,synopsis,{publication},{genres} FROM linked_books
             JOIN books ON id=book_id WHERE book_id=?"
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
        .map_err(db_error)?;
    if let Some(book) = result.as_mut() {
        book.chapters = txn
            .prepare(
                &format!("SELECT title,chapter_url,{uploaded} FROM chapters JOIN linked_chapters USING(book_id,ordinal)
                 WHERE book_id=? ORDER BY ordinal"),
            )
            .map_err(db_error)?
            .query_map([id], |r| {
                Ok(LinkedChapter {
                    uploaded_at_ms: r.get(2)?,
                    title: r.get(0)?,
                    url: r.get(1)?,
                })
            })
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
