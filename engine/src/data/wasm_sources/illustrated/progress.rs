//! Positions for the illustrated adaptation only. A transient page ID proves
//! membership in an open plan. Only its stable semantic key enters SQLite.
use super::{DENIED, Grant, INVALID, LIMIT, MAX_CHAPTERS, MAX_PAGES, STALE, WasmSourceSelection,
    binding, cache, check_selection, work_key};
use crate::data::{linked::linked_digest, sqlite::SqliteLibrary};
use crate::domain::illustrated::{IllustratedEdit, IllustratedPosition, IllustratedProgress};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::sync::atomic::Ordering;

const STORAGE: &str = "source.unavailable";
const SCALE: u32 = 1_000_000;

pub(in crate::data) const SCHEMA: &str = "
CREATE TABLE illustrated_positions(
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    work_key BLOB NOT NULL CHECK(length(work_key)=32),
    slot TEXT NOT NULL,
    chapter_key TEXT NOT NULL CHECK(length(chapter_key)=64),
    page_key TEXT NOT NULL CHECK(length(page_key)=64),
    page INTEGER NOT NULL CHECK(page BETWEEN 0 AND 1023),
    [offset] INTEGER NOT NULL CHECK([offset] BETWEEN 0 AND 1000000),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 1 AND 4294967295),
    PRIMARY KEY(book_id,work_key,slot),
    CHECK(slot='' OR slot=chapter_key)
) WITHOUT ROWID;";

fn linked(
    conn: &Connection, source_id: &str, book_url: &str, expected: Option<u32>,
) -> Result<Option<u32>, String> {
    let book_id: Option<u32> = conn.query_row(
        "SELECT book_id FROM linked_books WHERE source_id=?1 AND book_url=?2",
        params![source_id, book_url], |row| row.get(0),
    ).optional().map_err(|_| STORAGE)?;
    Ok(book_id.filter(|id| expected.is_none_or(|value| *id == value)))
}

fn valid_key(key: &str) -> bool {
    key.len() == 64 && key.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

pub fn load(
    db: &str, dir: &str, selection: &WasmSourceSelection, book_url: &str, book_id: Option<u32>,
) -> Result<Option<IllustratedProgress>, String> {
    check_selection(selection, book_url)?;
    let grant = Grant::authority(dir, selection)?;
    work_key(book_url, &grant.policy.approved_origins).map_err(|_| DENIED)?;
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    let Some(book_id) = linked(&tx, &selection.source_id, book_url, book_id)? else {
        return Ok(None);
    };
    let work = linked_digest(&grant.source_id, book_url);
    let mut state = IllustratedProgress {
        book_id, revision: 0, resume: None, bookmarks: Vec::new(),
    };
    let mut stmt = tx.prepare_cached(
        "SELECT slot,chapter_key,page_key,page,[offset],revision
         FROM illustrated_positions WHERE book_id=?1 AND work_key=?2 ORDER BY slot LIMIT ?3",
    ).map_err(|_| STORAGE)?;
    let rows = stmt.query_map(params![book_id, &work[..], MAX_CHAPTERS + 2], |row| {
        let position = IllustratedPosition {
            chapter_key: row.get(1)?, page_key: row.get(2)?, page: row.get(3)?, offset: row.get(4)?,
        };
        Ok((row.get::<_, String>(0)?, position, row.get::<_, u32>(5)?))
    }).map_err(|_| STORAGE)?;
    for row in rows {
        let (slot, position, revision) = row.map_err(|_| STORAGE)?;
        if revision == 0 || !valid_key(&position.chapter_key) || !valid_key(&position.page_key)
            || position.page as usize >= MAX_PAGES || position.offset > SCALE
        {
            return Err(STORAGE.into());
        }
        if slot.is_empty() {
            state.revision = revision;
            state.resume = Some(position);
        } else if slot == position.chapter_key && revision <= state.revision
            && state.bookmarks.len() < MAX_CHAPTERS
        {
            state.bookmarks.push(position);
        } else {
            return Err(STORAGE.into());
        }
    }
    drop(stmt);
    drop(tx);
    grant.current()?;
    Ok(Some(state))
}

pub fn save(
    db: &str, dir: &str, selection: &WasmSourceSelection, book_url: &str, edit: &IllustratedEdit,
) -> Result<u32, String> {
    if edit.offset > SCALE || !matches!(edit.action.as_str(), "resume" | "bookmark" | "remove") {
        return Err(INVALID.into());
    }
    let binding = binding(dir, selection, book_url, &edit.chapter_key)?;
    let session = cache::find(&binding, &edit.page_id)?;
    let page = session.pages.get(&edit.page_id).ok_or(STALE)?;
    if session.cancelled.load(Ordering::Acquire) {
        return Err(STALE.into());
    }
    session.grant.current()?;
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = library.connection().transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let book_id = linked(&tx, &session.grant.source_id, book_url, Some(edit.book_id))?
        .ok_or(STALE)?;
    let work = linked_digest(&session.grant.source_id, book_url);
    let previous: u32 = tx.query_row(
        "SELECT revision FROM illustrated_positions WHERE book_id=?1 AND work_key=?2 AND slot=''",
        params![book_id, &work[..]], |row| row.get(0),
    ).optional().map_err(|_| STORAGE)?.unwrap_or(0);
    if previous != edit.revision {
        return Err(STALE.into());
    }
    let revision = previous.checked_add(1).ok_or(LIMIT)?;
    let store = |slot: &str| {
        tx.execute(
            "INSERT INTO illustrated_positions
             (book_id,work_key,slot,chapter_key,page_key,page,[offset],revision)
             VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
             ON CONFLICT(book_id,work_key,slot) DO UPDATE SET
               chapter_key=excluded.chapter_key,page_key=excluded.page_key,page=excluded.page,
               [offset]=excluded.[offset],revision=excluded.revision",
            params![book_id, &work[..], slot, &edit.chapter_key, &page.key, page.ordinal,
                edit.offset, revision],
        ).map_err(|_| STORAGE)
    };
    store("")?;
    match edit.action.as_str() {
        "bookmark" => {
            store(&edit.chapter_key)?;
            let count: usize = tx.query_row(
                "SELECT COUNT(*) FROM illustrated_positions WHERE book_id=?1 AND work_key=?2",
                params![book_id, &work[..]], |row| row.get(0),
            ).map_err(|_| STORAGE)?;
            if count > MAX_CHAPTERS + 1 {
                return Err(LIMIT.into());
            }
        }
        "remove" => {
            let removed = tx.execute(
                "DELETE FROM illustrated_positions WHERE book_id=?1 AND work_key=?2 AND slot=?3",
                params![book_id, &work[..], &edit.chapter_key],
            ).map_err(|_| STORAGE)?;
            if removed != 1 {
                return Err(STALE.into());
            }
        }
        _ => {}
    }
    if session.cancelled.load(Ordering::Acquire) {
        return Err(STALE.into());
    }
    tx.commit().map_err(|_| STORAGE)?;
    Ok(revision)
}
