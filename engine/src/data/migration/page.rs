//! Apply one reviewed manual page under the caller's installation guard.
//! Permission, exact parsed content and receipt ownership stay with the
//! source operation. This token binds only the relevant local library state.
use super::{
    LinkedDetails, RefreshResult, RefreshTarget, SqliteLibrary, by_digest, linked_digest,
    preview_library, refresh_targets, table_exists, validate_book,
};
use crate::domain::{
    collection_page::MAX_HEADING_BYTES,
    linked::{LinkedChapter, canonical_book, chapter_key},
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use sha2::{Digest, Sha256};

const STALE: &str = "refresh.stale";
const INVALID: &str = "refresh.invalid";
const STORAGE: &str = "refresh.storage";

fn field(digest: &mut Sha256, value: &str) {
    digest.update((value.len() as u64).to_be_bytes());
    digest.update(value.as_bytes());
}

fn review(conn: &Connection, id: u32) -> Result<(RefreshTarget, [u8; 32], u32), String> {
    let target = refresh_targets(conn, &[id])
        .map_err(|_| STORAGE)?
        .pop()
        .ok_or(STALE)?;
    let key = linked_digest(&target.source_id, &target.book_url);
    let fields = if super::super::sqlite::schema_version(conn, false).map_err(|_| STORAGE)? >= 27 {
        "b.publication_status,b.last_updated"
    } else {
        "0,0"
    };
    let (count, synopsis, status, updated) = conn
        .query_row(
            &format!("SELECT b.chapter_count,l.synopsis,{fields} FROM books b JOIN linked_books l ON b.id=l.book_id
         WHERE b.id=? AND b.digest=? AND octet_length(l.synopsis)<=65536"),
            params![id, &key[..]],
            |r| Ok((r.get::<_, u32>(0)?, r.get::<_, String>(1)?,r.get::<_,u32>(2)?,r.get::<_,f64>(3)?)),
        )
        .optional()
        .map_err(|_| STORAGE)?
        .ok_or(STALE)?;
    let book = validate_book(
        &target.source_id,
        &target.book_url,
        &target.title,
        &target.author,
        &synopsis,
        count as usize,
    )
    .map_err(|_| STALE)?;
    if book.as_str() != target.book_url {
        return Err(STALE.into());
    }
    let mut digest = Sha256::new()
        .chain_update(b"nextreader/reviewed-page/v1\0")
        .chain_update(id.to_be_bytes())
        .chain_update(target.revision.to_be_bytes())
        .chain_update(status.to_be_bytes())
        .chain_update(updated.to_be_bytes())
        .chain_update(key)
        .chain_update(count.to_be_bytes());
    for value in [&target.title, &target.author, &synopsis] {
        field(&mut digest, value);
    }
    if super::super::sqlite::schema_version(conn, false).map_err(|_| STORAGE)? >= 30 {
        let genres: Option<String> = conn
            .query_row(
                "SELECT genres_json FROM linked_books WHERE book_id=?",
                [id],
                |r| r.get(0),
            )
            .map_err(|_| STORAGE)?;
        field(&mut digest, genres.as_deref().unwrap_or_default());
    }
    // Stream only identity and headings. Read progress, marks, annotations
    // and chapter bodies can change without invalidating the user's review.
    let mut query = conn
        .prepare(
            "SELECT c.ordinal,CASE WHEN octet_length(c.title)<=?2 THEN c.title END,
            CASE WHEN octet_length(l.chapter_url)>4096 THEN '' ELSE l.chapter_url END
         FROM chapters c LEFT JOIN linked_chapters l USING(book_id,ordinal)
         WHERE c.book_id=?1 ORDER BY c.ordinal LIMIT ?3",
        )
        .map_err(|_| STORAGE)?;
    let mut rows = query
        .query(params![id, MAX_HEADING_BYTES as i64, count + 1])
        .map_err(|_| STORAGE)?;
    let mut next = 0u32;
    while let Some(row) = rows.next().map_err(|_| STORAGE)? {
        let ordinal: u32 = row.get(0).map_err(|_| STORAGE)?;
        let heading = row
            .get_ref(1)
            .map_err(|_| STORAGE)?
            .as_str()
            .map_err(|_| STALE)?;
        let url = row
            .get_ref(2)
            .map_err(|_| STORAGE)?
            .as_str_or_null()
            .map_err(|_| STALE)?;
        if ordinal != next
            || url.is_some_and(|url| !chapter_key(&book, heading, url).is_ok_and(|key| key == url))
        {
            return Err(STALE.into());
        }
        digest.update(ordinal.to_be_bytes());
        field(&mut digest, heading);
        field(&mut digest, url.unwrap_or_default());
        next += 1;
    }
    if next != count {
        return Err(STALE.into());
    }
    Ok((target, digest.finalize().into(), count))
}

pub(crate) fn snapshot(db: &str, book_id: u32) -> Result<(RefreshTarget, [u8; 32]), String> {
    if db.is_empty() || book_id == 0 {
        return Err(INVALID.into());
    }
    let mut conn = preview_library(db).map_err(|_| STORAGE)?;
    let tx = conn.transaction().map_err(|_| STORAGE)?;
    if !table_exists(&tx, "linked_books").map_err(|_| STORAGE)? {
        return Err(STALE.into());
    }
    let (target, token, _) = review(&tx, book_id)?;
    Ok((target, token))
}

fn commit(
    db: &str,
    target: &RefreshTarget,
    expected: &[u8; 32],
    apply: impl FnOnce(&Connection, u32) -> Result<u32, String>,
) -> Result<RefreshResult, String> {
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let (current, token, count) = review(&tx, target.book_id)?;
    if &current != target || &token != expected {
        return Err(STALE.into());
    }
    let added = apply(&tx, count)?;
    let book =
        by_digest(&tx, &linked_digest(&target.source_id, &target.book_url)).map_err(|_| STORAGE)?;
    if book.id != target.book_id || book.chapter_count != count + added {
        return Err(STALE.into());
    }
    tx.commit().map_err(|_| STORAGE)?;
    Ok(RefreshResult { book, added })
}

pub(crate) struct ReviewedMetadata<'a> {
    pub title: &'a str,
    pub author: Option<&'a str>,
    pub synopsis: Option<&'a str>,
    pub publication_status: Option<u32>,
    pub genres: &'a [String],
}

#[cfg(test)]
fn details(
    db: &str,
    target: &RefreshTarget,
    expected: &[u8; 32],
    title: &str,
    author: Option<&str>,
    synopsis: Option<&str>,
    publication_status: Option<u32>,
) -> Result<RefreshResult, String> {
    apply_details(
        db,
        target,
        expected,
        ReviewedMetadata {
            title,
            author,
            synopsis,
            publication_status,
            genres: &[],
        },
    )
}

pub(crate) fn apply_details(
    db: &str,
    target: &RefreshTarget,
    expected: &[u8; 32],
    metadata: ReviewedMetadata<'_>,
) -> Result<RefreshResult, String> {
    let ReviewedMetadata {
        title,
        author,
        synopsis,
        publication_status,
        genres,
    } = metadata;
    commit(db, target, expected, |conn, count| {
        if !genres.is_empty() {
            super::super::similar_titles::save_genres(conn, target.book_id, Some(genres))
                .map_err(|_| INVALID)?;
        }
        validate_book(
            &target.source_id,
            &target.book_url,
            title,
            author.unwrap_or(&target.author),
            synopsis.unwrap_or_default(),
            count as usize,
        )
        .map_err(|_| INVALID)?;
        if let Some(value) = publication_status {
            if !(1..=6).contains(&value) {
                return Err(INVALID.into());
            }
            conn.execute(
                "UPDATE books SET publication_status=?1 WHERE id=?2 AND publication_status<>?1",
                params![value, target.book_id],
            )
            .map_err(|_| STORAGE)?;
        }
        if title != target.title {
            conn.execute(
                "UPDATE books SET title=? WHERE id=?",
                params![title, target.book_id],
            )
            .map_err(|_| STORAGE)?;
        }
        if let Some(value) = author
            && !value.trim().is_empty()
            && value != target.author
        {
            conn.execute(
                "UPDATE books SET author=? WHERE id=?",
                params![value, target.book_id],
            )
            .map_err(|_| STORAGE)?;
        }
        if let Some(value) = synopsis.filter(|s| !s.trim().is_empty()) {
            conn.execute(
                "UPDATE linked_books SET synopsis=?1 WHERE book_id=?2 AND synopsis<>?1",
                params![value, target.book_id],
            )
            .map_err(|_| STORAGE)?;
        }
        Ok(0)
    })
}

pub(crate) fn chapters(
    db: &str,
    target: &RefreshTarget,
    expected: &[u8; 32],
    chapters: Vec<LinkedChapter>,
) -> Result<RefreshResult, String> {
    // Normalize the complete page before taking the write lock. Canonical
    // duplicates keep the first heading, as on ordinary catalog refresh.
    let incoming = canonical_book(LinkedDetails {
        genres: None,
        publication_status: None,
        source_id: target.source_id.clone(),
        book_url: target.book_url.clone(),
        title: target.title.clone(),
        author: target.author.clone(),
        synopsis: String::new(),
        chapters,
    })
    .map_err(|_| INVALID)?;
    commit(db, target, expected, |conn, _| {
        // A manually supplied list never retitles known chapters.
        conn.execute(
            "UPDATE books SET last_updated=unixepoch('subsec') WHERE id=?",
            [target.book_id],
        )
        .map_err(|_| STORAGE)?;
        let added =
            super::super::linked::append_chapters(conn, target.book_id, &incoming.chapters, false)
                .map_err(|cause| {
                    if cause.starts_with("Could not access the library:") {
                        STORAGE
                    } else {
                        INVALID
                    }
                })?;
        if added > 0 {
            super::super::statistics::pending::attach(conn, target.book_id).map_err(|_| STORAGE)?;
        }
        Ok(added)
    })
}

#[cfg(test)]
mod tests;
