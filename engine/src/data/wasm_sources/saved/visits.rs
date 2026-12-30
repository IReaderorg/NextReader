//! Profile-local checkpoints for public works read without adding them to a
//! shelf. A lookup alone creates nothing. Only live playback and page owners
//! can publish a visit. Never keep a stream, page URL or source credential.
use super::{
    super::{
        illustrated::{progress, selected::chapter_part_key, work_key},
        validate_public_https_url,
    },
    INVALID, STALE, STORAGE, display_title, public_work, sha256_hex, valid_entry,
};
use crate::data::{linked::linked_digest, sqlite::remember_online_page};
use crate::domain::illustrated::{IllustratedPlan, IllustratedPosition, IllustratedProgress};
use crate::domain::linked::LinkedDetails;
use rusqlite::{Connection, OptionalExtension, params};

pub mod history;
#[cfg(test)]
mod tests;

pub(in crate::data) const SCHEMA: &str = "
CREATE TABLE media_visits(
    id INTEGER PRIMARY KEY AUTOINCREMENT CHECK(id BETWEEN 1 AND 4294967295),
    source_id TEXT NOT NULL,
    book_url TEXT NOT NULL,
    title TEXT NOT NULL,
    kind TEXT NOT NULL,
    search_title TEXT NOT NULL,
    updated_ms INTEGER NOT NULL CHECK(updated_ms>=0),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 1 AND 4294967295),
    position_title TEXT,
    next_title TEXT,
    episode TEXT REFERENCES media_positions(episode) ON DELETE CASCADE,
    part_digest TEXT,
    work_key BLOB,
    chapter_url TEXT,
    chapter_key TEXT,
    page_key TEXT,
    page INTEGER,
    [offset] INTEGER,
    pages INTEGER,
    CHECK((episode IS NOT NULL AND part_digest IS NOT NULL AND length(part_digest)=64
            AND work_key IS NULL AND chapter_key IS NULL AND chapter_url IS NULL
            AND page_key IS NULL AND page IS NULL AND [offset] IS NULL AND pages IS NULL)
       OR (episode IS NULL AND (part_digest IS NULL OR length(part_digest)=64)
            AND work_key IS NOT NULL AND length(work_key)=32
            AND chapter_key IS NOT NULL AND length(chapter_key)=64
            AND page_key IS NOT NULL AND length(page_key)=64
            AND pages IS NOT NULL AND pages BETWEEN 1 AND 1024
            AND page IS NOT NULL AND page>=0 AND page<pages
            AND [offset] IS NOT NULL AND [offset] BETWEEN 0 AND 1000000))
);
CREATE UNIQUE INDEX media_visit_work ON media_visits(source_id,book_url) WHERE episode IS NOT NULL;
CREATE UNIQUE INDEX media_visit_read ON media_visits(work_key) WHERE work_key IS NOT NULL;
CREATE INDEX media_visit_recent ON media_visits(updated_ms DESC,id DESC);
CREATE INDEX media_visit_episode ON media_visits(episode) WHERE episode IS NOT NULL;";

pub(in crate::data::wasm_sources) fn public_chapter(book: &str, chapter: &str) -> bool {
    let Ok(url) = validate_public_https_url(book) else {
        return false;
    };
    let origins = [url.origin().ascii_serialization()];
    let path = chapter.split_once('?').map_or(chapter, |(path, _)| path);
    // Some guests append just the parent work. Preserve the original exact
    // locator for lookup, but never accept any other parameter or fragment.
    public_work(book)
        && public_work(path)
        && chapter.len() <= 4096
        && work_key(book, &origins)
            .is_ok_and(|key| chapter_part_key(chapter, &key, &origins).is_some())
}

// Restoring a linked book can add text without taking ownership of a local
// preview. Keep only that existing preview writable. A linked title with no
// visit cannot create a second owner, even from a delayed first frame.
pub(in crate::data::wasm_sources) fn preview_key(
    conn: &Connection,
    source: &str,
    book: &str,
) -> Result<Option<[u8; 32]>, String> {
    if !public_work(book) {
        return Ok(None);
    }
    let work = linked_digest(source, book);
    let eligible: bool = conn
        .query_row(
            "SELECT NOT EXISTS(SELECT 1 FROM saved_media WHERE source_id=?1 AND book_url=?2)
            AND (NOT EXISTS(SELECT 1 FROM linked_books WHERE source_id=?1 AND book_url=?2)
                 OR EXISTS(SELECT 1 FROM media_visits WHERE work_key=?3))",
            params![source, book, &work[..]],
            |row| row.get(0),
        )
        .map_err(|_| STORAGE)?;
    Ok(eligible.then_some(work))
}

fn position(row: &rusqlite::Row<'_>) -> rusqlite::Result<IllustratedPosition> {
    Ok(IllustratedPosition {
        chapter_key: row.get("chapter_key")?,
        page_key: row.get("page_key")?,
        page: row.get("page")?,
        offset: row.get("offset")?,
    })
}

pub(in crate::data::wasm_sources) fn illustrated(
    conn: &Connection,
    source: &str,
    book: &str,
) -> Result<Option<IllustratedProgress>, String> {
    let Some(work) = preview_key(conn, source, book)? else {
        return Ok(None);
    };
    let state = conn
        .query_row(
            "SELECT id,revision,chapter_key,page_key,page,[offset] FROM media_visits
         WHERE work_key=?1 AND episode IS NULL",
            params![&work[..]],
            |row| {
                Ok(IllustratedProgress {
                    book_id: row.get(0)?,
                    revision: row.get(1)?,
                    resume: Some(position(row)?),
                    bookmarks: Vec::new(),
                })
            },
        )
        .optional()
        .map_err(|_| STORAGE)?;
    if state
        .as_ref()
        .and_then(|s| s.resume.as_ref())
        .is_some_and(|p| !progress::valid_position(p))
    {
        return Err(STORAGE.into());
    }
    // No row is allocated until a visible page has actually decoded.
    Ok(Some(state.unwrap_or(IllustratedProgress {
        book_id: 0,
        revision: 0,
        resume: None,
        bookmarks: Vec::new(),
    })))
}

pub(in crate::data::wasm_sources) struct ReviewedVisit {
    id: u32,
    revision: u32,
}

// Attach the local anchor to the reviewed plan only. Keep the linked ID,
// revision and bookmarks, and never publish or transfer history on a read.
pub(in crate::data::wasm_sources) fn review_link(
    conn: &Connection,
    source: &str,
    book: &str,
    chapter: &str,
    plan: &IllustratedPlan,
    state: &mut IllustratedProgress,
) -> Result<Option<ReviewedVisit>, String> {
    if !public_chapter(book, chapter) {
        return Ok(None);
    }
    let work = linked_digest(source, book);
    let Some((review, anchor)) = conn
        .query_row(
            "SELECT id,revision,chapter_key,page_key,page,[offset] FROM media_visits
         WHERE work_key=?1 AND chapter_key=?2 AND (part_digest IS NULL OR part_digest=?3)
           AND EXISTS(SELECT 1 FROM linked_books WHERE book_id=?4 AND source_id=?5 AND book_url=?6)
           AND NOT EXISTS(SELECT 1 FROM saved_media WHERE source_id=?5 AND book_url=?6)",
            params![
                &work[..],
                plan.chapter.key,
                sha256_hex(chapter.as_bytes()),
                state.book_id,
                source,
                book
            ],
            |row| {
                Ok((
                    ReviewedVisit {
                        id: row.get(0)?,
                        revision: row.get(1)?,
                    },
                    position(row)?,
                ))
            },
        )
        .optional()
        .map_err(|_| STORAGE)?
    else {
        return Ok(None);
    };
    if !progress::valid_position(&anchor)
        || !plan.pages.iter().any(|page| page.key == anchor.page_key)
    {
        return Ok(None);
    }
    state.resume = Some(anchor);
    Ok(Some(review))
}

impl ReviewedVisit {
    // Called inside the same transaction as the actual linked page save.
    // A second reader, History removal or a new owner invalidates this plan.
    pub(in crate::data::wasm_sources) fn retire(
        &self,
        tx: &rusqlite::Transaction<'_>,
        work: &[u8; 32],
        chapter_key: &str,
    ) -> Result<(), String> {
        let changed = tx.execute(
            "DELETE FROM media_visits WHERE id=?1 AND revision=?2 AND work_key=?3 AND chapter_key=?4",
            params![self.id, self.revision, &work[..], chapter_key],
        ).map_err(|_| STORAGE)?;
        if changed != 1 {
            return Err(STALE.into());
        }
        Ok(())
    }
}

pub(in crate::data::wasm_sources) struct IllustratedVisitWrite<'a> {
    pub source: &'a str,
    pub book: &'a str,
    pub title: &'a str,
    pub chapter: Option<&'a str>,
    pub label: &'a str,
    pub pages: usize,
    pub position: &'a IllustratedPosition,
    pub id: u32,
    pub revision: u32,
}

pub(in crate::data::wasm_sources) fn reading(
    conn: &Connection,
    record: IllustratedVisitWrite<'_>,
) -> Result<IllustratedProgress, String> {
    let IllustratedVisitWrite {
        source,
        book,
        title,
        chapter,
        label,
        pages,
        position,
        id,
        revision,
    } = record;
    let pages = u32::try_from(pages).map_err(|_| INVALID)?;
    if !valid_entry(source, book, title, "comic")
        || !progress::valid_position(position)
        || chapter.is_some_and(|c| !public_chapter(book, c))
        || position.page >= pages
        || pages > 1024
    {
        return Err(INVALID.into());
    }
    let work = preview_key(conn, source, book)?.ok_or(STALE)?;
    // An old checkpoint cannot restore a cleared visit.
    let (book_id, revision) = conn.query_row(
        "INSERT INTO media_visits(source_id,book_url,title,kind,search_title,updated_ms,revision,
                position_title,chapter_url,chapter_key,page_key,page,[offset],pages,work_key,part_digest)
         SELECT ?1,?2,?3,'comic',?4,CAST(unixepoch('subsec')*1000 AS INTEGER),1,
                ?5,?6,?7,?8,?9,?10,?11,?14,?15
         WHERE (?12=0 AND ?13=0) OR EXISTS (
            SELECT 1 FROM media_visits WHERE id=?12 AND revision=?13 AND episode IS NULL
            AND work_key=?14)
         ON CONFLICT DO UPDATE SET updated_ms=excluded.updated_ms,revision=revision+1,
            source_id=excluded.source_id,book_url=excluded.book_url,
            title=excluded.title,search_title=excluded.search_title,position_title=excluded.position_title,
            chapter_url=excluded.chapter_url,chapter_key=excluded.chapter_key,page_key=excluded.page_key,
            page=excluded.page,[offset]=excluded.[offset],pages=excluded.pages,part_digest=excluded.part_digest
         WHERE id=?12 AND revision=?13
         RETURNING id,revision",
        params![source, book, title, title.to_lowercase(), display_title(label).then_some(label),
            chapter, position.chapter_key, position.page_key, position.page, position.offset, pages,
            id, revision, &work[..], chapter.map(|url| sha256_hex(url.as_bytes()))],
        |row| Ok((row.get(0)?,row.get(1)?)),
    ).optional().map_err(|_| STORAGE)?.ok_or(STALE)?;
    Ok(IllustratedProgress {
        book_id,
        revision,
        resume: Some(position.clone()),
        bookmarks: Vec::new(),
    })
}

/// As for a saved book, removing a visit keeps the position. Forget all
/// display and routing information. The retained key is a one-way digest.
pub(in crate::data) fn clear(conn: &Connection, id: Option<u32>) -> Result<(), String> {
    conn.execute(
        "DELETE FROM media_visits WHERE episode IS NOT NULL AND (?1 IS NULL OR id=?1)",
        [id],
    )
    .map_err(|_| STORAGE)?;
    conn.execute(
        "UPDATE media_visits SET updated_ms=0,revision=revision+1,source_id='',book_url='',
            title='',search_title='',chapter_url=NULL,position_title=NULL,next_title=NULL
         WHERE episode IS NULL AND updated_ms>0 AND (?1 IS NULL OR id=?1)",
        [id],
    )
    .map_err(|_| STORAGE)?;
    Ok(())
}

pub(in crate::data::wasm_sources) fn playback(
    conn: &Connection,
    source: &str,
    book: &str,
    title: &str,
    kind: &str,
    episode: (&str, &str),
    labels: (&str, Option<&str>),
) -> Result<(), String> {
    if !valid_entry(source, book, title, kind) {
        return Ok(());
    }
    conn.execute(
        "INSERT INTO media_visits(source_id,book_url,title,kind,search_title,updated_ms,revision,
             position_title,next_title,episode,part_digest)
         SELECT ?1,?2,?3,?4,?5,CAST(unixepoch('subsec')*1000 AS INTEGER),1,?6,?7,?8,?9
         WHERE NOT EXISTS(SELECT 1 FROM saved_media WHERE source_id=?1 AND book_url=?2)
         ON CONFLICT DO UPDATE SET updated_ms=excluded.updated_ms,revision=revision+1,
             title=excluded.title,kind=excluded.kind,search_title=excluded.search_title,
             position_title=excluded.position_title,next_title=excluded.next_title,
             episode=excluded.episode,part_digest=excluded.part_digest",
        params![
            source,
            book,
            title,
            kind,
            title.to_lowercase(),
            display_title(labels.0).then_some(labels.0),
            labels.1.filter(|t| display_title(t)),
            episode.0,
            episode.1
        ],
    )
    .map_err(|_| STORAGE)?;
    Ok(())
}

fn adopt_page(
    conn: &Connection,
    ledger: &progress::Ledger,
    id: u32,
    source: &str,
    book: &str,
    page: IllustratedPosition,
) -> Result<(), String> {
    if !progress::valid_position(&page) {
        return Err(STORAGE.into());
    }
    let work = linked_digest(source, book);
    if !progress::restore_positions(ledger, conn, Some(id), &work, &[page], true)?.0 {
        return Err(STALE.into());
    }
    Ok(())
}

/// The explicit save is the only point that promotes a preview to the shelf.
pub(super) fn adopt_media(
    conn: &Connection,
    id: u32,
    source: &str,
    book: &str,
) -> Result<Option<u32>, String> {
    let work = linked_digest(source, book);
    let page = conn
        .query_row(
            "SELECT chapter_key,page_key,page,[offset] FROM media_visits
         WHERE work_key=?1",
            params![&work[..]],
            position,
        )
        .optional()
        .map_err(|_| STORAGE)?;
    let revision = if let Some(page) = page {
        adopt_page(conn, &progress::MEDIA, id, source, book, page)?;
        progress::positions_in(&progress::MEDIA, conn, id, &work)?.revision
    } else {
        0
    };
    // A mixed work can keep both positions. Only the most recent activity
    // belongs on the saved shelf, and saving is never itself a new visit.
    let added = conn.execute(
        "INSERT INTO saved_media_activity(book_id,updated_ms,episode,pages,position_title,next_title,part_digest)
         SELECT ?1,updated_ms,episode,pages,position_title,next_title,
                CASE WHEN episode IS NOT NULL THEN part_digest END FROM media_visits
         WHERE (source_id=?2 AND book_url=?3 AND episode IS NOT NULL) OR work_key=?4
         ORDER BY updated_ms DESC,id DESC LIMIT 1",
        params![id,source,book,&work[..]],
    ).map_err(|_| STORAGE)?;
    if added != 0 {
        conn.execute("DELETE FROM media_visits WHERE (source_id=?1 AND book_url=?2 AND episode IS NOT NULL) OR work_key=?3",
            params![source,book,&work[..]]).map_err(|_| STORAGE)?;
    }
    Ok((added != 0).then_some(revision))
}

pub(in crate::data) fn adopt_link(
    conn: &Connection,
    id: u32,
    details: &LinkedDetails,
) -> Result<(), String> {
    let (source, book) = (&details.source_id, &details.book_url);
    let Some((visit, page, pages, time, chapter, digest)) = conn
        .query_row(
            "SELECT id,chapter_key,page_key,page,[offset],pages,updated_ms,chapter_url,part_digest
             FROM media_visits WHERE work_key=?1 AND part_digest IS NOT NULL",
            params![&linked_digest(source, book)[..]],
            |row| {
                Ok((
                    row.get::<_, u32>(0)?,
                    position(row)?,
                    row.get::<_, u32>(5)?,
                    row.get::<_, i64>(6)?,
                    row.get::<_, Option<String>>(7)?,
                    row.get::<_, String>(8)?,
                ))
            },
        )
        .optional()
        .map_err(|_| STORAGE)?
    else {
        return Ok(());
    };
    // History removal erases the locator. On an explicit save only, compare
    // its digest with this work's already reviewed, unique chapter URLs.
    let Some(url) = chapter.as_deref().or_else(|| {
        details
            .chapters
            .iter()
            .find(|c| sha256_hex(c.url.as_bytes()) == digest)
            .map(|c| c.url.as_str())
    }) else {
        return Ok(());
    };
    let ordinal: Option<u32> = conn
        .query_row(
            "SELECT ordinal FROM linked_chapters WHERE book_id=?1 AND chapter_url=?2",
            params![id, url],
            |row| row.get(0),
        )
        .optional()
        .map_err(|_| STORAGE)?;
    let Some(index) = ordinal else {
        return Ok(());
    };
    adopt_page(conn, &progress::LINKED, id, source, book, page.clone())?;
    let fraction = (f64::from(page.page) + f64::from(page.offset) / 1_000_000.0) / f64::from(pages);
    conn.execute(
        "UPDATE books SET chapter=?2,progress=?3,last_read=?4/1000.0 WHERE id=?1",
        params![id, index, fraction, time],
    )
    .map_err(|_| STORAGE)?;
    remember_online_page(conn, id, index).map_err(|_| STORAGE)?;
    conn.execute("DELETE FROM media_visits WHERE id=?1", [visit])
        .map_err(|_| STORAGE)?;
    Ok(())
}
