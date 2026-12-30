//! Positions for the illustrated adaptation only. A transient page ID proves
//! membership in an open plan. Only its stable semantic key enters SQLite.
use super::{
    DENIED, Grant, INVALID, LIMIT, MAX_CHAPTERS, MAX_PAGES, STALE, WasmSourceSelection, binding,
    cache, check_selection, work_key,
};
use crate::data::{linked::linked_digest, sqlite::SqliteLibrary};
use crate::domain::illustrated::{IllustratedEdit, IllustratedPosition, IllustratedProgress};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::sync::atomic::Ordering;

const STORAGE: &str = "source.unavailable";
const SCALE: u32 = 1_000_000;

// The two kinds of owner can have identical integer IDs. Pick a full set of
// statements at the API boundary, never by inspecting an ID or a supplied URL.
pub(in crate::data) struct Ledger {
    schema: &'static str,
    owner: &'static str,
    positions: &'static str,
    revision: &'static str,
    store: &'static str,
    count: &'static str,
    remove: &'static str,
}

macro_rules! ledger {
    ($table:literal, $parent:literal, $owner:literal) => {
        Ledger {
            schema: concat!(
                "
CREATE TABLE ",
                $table,
                "(
    book_id INTEGER NOT NULL REFERENCES ",
                $parent,
                "(id) ON DELETE CASCADE,
    work_key BLOB NOT NULL CHECK(length(work_key)=32),
    slot TEXT NOT NULL,
    chapter_key TEXT NOT NULL CHECK(length(chapter_key)=64),
    page_key TEXT NOT NULL CHECK(length(page_key)=64),
    page INTEGER NOT NULL CHECK(page BETWEEN 0 AND 1023),
    [offset] INTEGER NOT NULL CHECK([offset] BETWEEN 0 AND 1000000),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 1 AND 4294967295),
    PRIMARY KEY(book_id,work_key,slot),
    CHECK(slot='' OR slot=chapter_key)
) WITHOUT ROWID;"
            ),
            owner: concat!($owner, " WHERE source_id=?1 AND book_url=?2"),
            positions: concat!(
                "SELECT slot,chapter_key,page_key,page,[offset],revision FROM ",
                $table,
                " WHERE book_id=?1 AND work_key=?2 ORDER BY slot LIMIT ?3"
            ),
            revision: concat!(
                "SELECT revision FROM ",
                $table,
                " WHERE book_id=?1 AND work_key=?2 AND slot=''"
            ),
            store: concat!(
                "INSERT INTO ",
                $table,
                "
             (book_id,work_key,slot,chapter_key,page_key,page,[offset],revision)
             VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
             ON CONFLICT(book_id,work_key,slot) DO UPDATE SET
               chapter_key=excluded.chapter_key,page_key=excluded.page_key,page=excluded.page,
               [offset]=excluded.[offset],revision=excluded.revision"
            ),
            count: concat!(
                "SELECT COUNT(*) FROM ",
                $table,
                " WHERE book_id=?1 AND work_key=?2"
            ),
            remove: concat!(
                "DELETE FROM ",
                $table,
                " WHERE book_id=?1 AND work_key=?2 AND slot=?3"
            ),
        }
    };
}

pub(in crate::data) const LINKED: Ledger = ledger!(
    "illustrated_positions",
    "books",
    "SELECT book_id FROM linked_books"
);
pub(in crate::data) const MEDIA: Ledger = ledger!(
    "media_illustrated_positions",
    "saved_media",
    "SELECT id FROM saved_media"
);

pub(in crate::data) const SCHEMA: &str = LINKED.schema;
pub(in crate::data) const MEDIA_SCHEMA: &str = MEDIA.schema;

pub(super) fn owner(
    ledger: &Ledger,
    conn: &Connection,
    source_id: &str,
    book_url: &str,
    expected: Option<u32>,
) -> Result<Option<u32>, String> {
    let book_id: Option<u32> = conn
        .query_row(ledger.owner, params![source_id, book_url], |row| row.get(0))
        .optional()
        .map_err(|_| STORAGE)?;
    Ok(book_id.filter(|id| expected.is_none_or(|value| *id == value)))
}

fn valid_key(key: &str) -> bool {
    key.len() == 64
        && key
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

pub fn load(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    book_id: Option<u32>,
) -> Result<Option<IllustratedProgress>, String> {
    load_positions(&LINKED, db, dir, selection, book_url, book_id)
}

/// Here book_id is the saved_media row ID, even when a linked book also exists.
pub fn load_media(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
) -> Result<Option<IllustratedProgress>, String> {
    load_positions(&MEDIA, db, dir, selection, book_url, None)
}

fn load_positions(
    ledger: &Ledger,
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    book_id: Option<u32>,
) -> Result<Option<IllustratedProgress>, String> {
    check_selection(selection, book_url)?;
    let grant = Grant::authority(dir, selection)?;
    work_key(book_url, &grant.policy.approved_origins).map_err(|_| DENIED)?;
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    let Some(owner_id) = owner(ledger, &tx, &selection.source_id, book_url, book_id)? else {
        return Ok(None);
    };
    // A source-only open falls back to the existing visit adapter. Never
    // hand its ID to the linked or saved-media writer.
    if book_id.is_none()
        && super::super::saved::visits::preview_key(&tx, &grant.source_id, book_url)?.is_some()
    {
        return Ok(None);
    }
    let work = linked_digest(&grant.source_id, book_url);
    let state = positions_in(ledger, &tx, owner_id, &work)?;
    drop(tx);
    grant.current()?;
    Ok(Some(state))
}

pub(in crate::data) fn valid_position(position: &IllustratedPosition) -> bool {
    valid_key(&position.chapter_key)
        && valid_key(&position.page_key)
        && (position.page as usize) < MAX_PAGES
        && position.offset <= SCALE
}

pub(in crate::data) fn positions_in(
    ledger: &Ledger,
    conn: &Connection,
    book_id: u32,
    work: &[u8; 32],
) -> Result<IllustratedProgress, String> {
    let mut state = IllustratedProgress {
        book_id,
        revision: 0,
        resume: None,
        bookmarks: Vec::new(),
    };
    let mut stmt = conn.prepare_cached(ledger.positions).map_err(|_| STORAGE)?;
    let limit = i64::try_from(MAX_CHAPTERS + 2).map_err(|_| LIMIT)?;
    let rows = stmt
        .query_map(params![book_id, &work[..], limit], |row| {
            let position = IllustratedPosition {
                chapter_key: row.get(1)?,
                page_key: row.get(2)?,
                page: row.get(3)?,
                offset: row.get(4)?,
            };
            Ok((row.get::<_, String>(0)?, position, row.get::<_, u32>(5)?))
        })
        .map_err(|_| STORAGE)?;
    for row in rows {
        let (slot, position, revision) = row.map_err(|_| STORAGE)?;
        if revision == 0 || !valid_position(&position) {
            return Err(STORAGE.into());
        }
        if slot.is_empty() {
            state.revision = revision;
            state.resume = Some(position);
        } else if slot == position.chapter_key
            && revision <= state.revision
            && state.bookmarks.len() < MAX_CHAPTERS
        {
            state.bookmarks.push(position);
        } else {
            return Err(STORAGE.into());
        }
    }
    Ok(state)
}

pub(in crate::data) const MAX_BOOKMARKS: usize = MAX_CHAPTERS;

/// Positions are ordered as resume followed by one mark per chapter. The
/// destination owns its revision and any existing local choices. Inserting a
/// missing bookmark advances the resume row's revision, just like a local edit.
pub(in crate::data) fn restore_positions(
    ledger: &Ledger,
    conn: &Connection,
    id: Option<u32>,
    work: &[u8; 32],
    positions: &[IllustratedPosition],
    apply: bool,
) -> Result<(bool, usize), String> {
    let Some((resume, marks)) = positions.split_first() else {
        return Ok((false, 0));
    };
    let Some(id) = id else {
        // A preview of a new owner has no destination row yet.
        if apply {
            return Err(STORAGE.into());
        }
        return Ok((true, marks.len()));
    };
    let state = positions_in(ledger, conn, id, work)?;
    let local: std::collections::HashSet<_> = state
        .bookmarks
        .iter()
        .map(|p| p.chapter_key.as_str())
        .collect();
    let missing: Vec<_> = marks
        .iter()
        .filter(|p| !local.contains(p.chapter_key.as_str()))
        .collect();
    if missing.len() + local.len() > MAX_BOOKMARKS {
        return Err(LIMIT.into());
    }
    let add_resume = state.resume.is_none();
    if !add_resume && missing.is_empty() {
        return Ok((false, 0));
    }
    let revision = state.revision.checked_add(1).ok_or(LIMIT)?;
    if apply {
        let mut statement = conn.prepare_cached(ledger.store).map_err(|_| STORAGE)?;
        let mut put = |slot: &str, position: &IllustratedPosition| -> Result<(), String> {
            statement
                .execute(params![
                    id,
                    &work[..],
                    slot,
                    &position.chapter_key,
                    &position.page_key,
                    position.page,
                    position.offset,
                    revision,
                ])
                .map_err(|_| STORAGE)?;
            Ok(())
        };
        put("", state.resume.as_ref().unwrap_or(resume))?;
        for mark in &missing {
            put(&mark.chapter_key, mark)?;
        }
    }
    Ok((add_resume, missing.len()))
}

pub fn save(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    edit: &IllustratedEdit,
) -> Result<u32, String> {
    save_position(&LINKED, db, dir, selection, book_url, edit, false)
}

/// The edit must refer to the same saved_media row returned by load_media.
pub fn save_media(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    edit: &IllustratedEdit,
) -> Result<u32, String> {
    save_position(&MEDIA, db, dir, selection, book_url, edit, true)
}

/// Unsaved pages have no library ID. The first successful write assigns a
/// visit ID and every later edit must match that ID and its current revision.
pub fn visit(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    request: &super::super::WasmIllustratedVisit,
) -> Result<Option<IllustratedProgress>, String> {
    use super::super::saved::{valid_entry, visits};
    use super::selected::Writer;

    let book = &request.book_url;
    let source = &selection.source_id;
    let chapter = request.chapter_url.as_deref();
    if !request.recording
        || !valid_entry(source, book, &request.book_title, "comic")
        || chapter.is_some_and(|c| !visits::public_chapter(book, c))
    {
        return if request.edit.is_some() {
            Err(DENIED.into())
        } else {
            Ok(None)
        };
    }
    check_selection(selection, book)?;
    let grant = Grant::authority(dir, selection)?;
    work_key(book, grant.policy.approved_origins.get(..1).ok_or(DENIED)?)?;
    let Some(edit) = request.edit.as_ref() else {
        let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
        let tx = library.connection().transaction().map_err(|_| STORAGE)?;
        let state = visits::illustrated(&tx, source, book)?;
        drop(tx);
        grant.current()?;
        return Ok(state);
    };
    if edit.action != "resume" || edit.offset > SCALE {
        return Err(INVALID.into());
    }
    let binding = binding(dir, selection, book, &edit.chapter_key)?;
    let session = cache::find(&binding, &edit.page_id)?;
    match (session.writer, chapter) {
        (Writer::Catalog, None) => {}
        (Writer::Visit(digest), Some(url)) if linked_digest(source, url) == digest => {}
        _ => return Err(DENIED.into()),
    }
    let page = session.pages.get(&edit.page_id).ok_or(STALE)?;
    let position = IllustratedPosition {
        chapter_key: edit.chapter_key.clone(),
        page_key: page.key.clone(),
        page: page.ordinal,
        offset: edit.offset,
    };
    let guard = super::super::source_guard();
    session.grant.current_guarded(&guard)?;
    if session.cancelled.load(Ordering::Acquire) {
        return Err(STALE.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let state = visits::reading(
        &tx,
        visits::IllustratedVisitWrite {
            source,
            book,
            title: &request.book_title,
            chapter,
            label: &session.chapter_title,
            pages: session.pages.len(),
            position: &position,
            id: edit.book_id,
            revision: edit.revision,
        },
    )?;
    if session.cancelled.load(Ordering::Acquire) {
        return Err(STALE.into());
    }
    tx.commit().map_err(|_| STORAGE)?;
    Ok(Some(state))
}

fn save_position(
    ledger: &Ledger,
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    book_url: &str,
    edit: &IllustratedEdit,
    saved_media: bool,
) -> Result<u32, String> {
    let confirm = edit.action == "confirm" && !saved_media && edit.offset == 0;
    if edit.offset > SCALE
        || !(confirm || matches!(edit.action.as_str(), "resume" | "bookmark" | "remove"))
    {
        return Err(INVALID.into());
    }
    let binding = binding(dir, selection, book_url, &edit.chapter_key)?;
    let session = cache::find(&binding, &edit.page_id)?;
    session.writer.check(saved_media, edit.book_id)?;
    let page = session.pages.get(&edit.page_id).ok_or(STALE)?;
    if session.cancelled.load(Ordering::Acquire) {
        return Err(STALE.into());
    }
    session.grant.current()?;
    // Always serialize this plan before taking any SQLite lock. A read-only
    // confirmation must not hold a read transaction while waiting on a writer.
    let locked = session
        .linked
        .as_ref()
        .map(|link| link.position.lock())
        .transpose()
        .map_err(|_| STALE)?;
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(if confirm {
            TransactionBehavior::Deferred
        } else {
            TransactionBehavior::Immediate
        })
        .map_err(|_| STORAGE)?;
    let book_id = owner(
        ledger,
        &tx,
        &session.grant.source_id,
        book_url,
        Some(edit.book_id),
    )?
    .ok_or(STALE)?;
    let work = linked_digest(&session.grant.source_id, book_url);
    let previous: u32 = tx
        .query_row(ledger.revision, params![book_id, &work[..]], |row| {
            row.get(0)
        })
        .optional()
        .map_err(|_| STORAGE)?
        .unwrap_or(0);
    if previous != edit.revision {
        return Err(STALE.into());
    }
    let current = || {
        crate::data::reading::position::current(&tx, book_id)
            .map(|position| position.revision)
            .map_err(|_| STALE)
    };
    let mut checked = None;
    if let Some((link, stamp)) = session.linked.as_ref().zip(locked) {
        if saved_media || link.book_id != book_id {
            return Err(STALE.into());
        }
        link.current(&tx)?;
        if stamp.revision != current()? {
            return Err(STALE.into());
        }
        // The UI just read the ordinary position to resume checked local
        // saves. Confirm both revisions still belong to this open plan
        // without manufacturing another visit, bookmark or sync event.
        if confirm {
            return Ok(previous);
        }
        checked = Some((link, stamp));
    } else if confirm {
        return Err(INVALID.into());
    }
    let revision = previous.checked_add(1).ok_or(LIMIT)?;
    let store = |slot: &str| {
        tx.execute(
            ledger.store,
            params![
                book_id,
                &work[..],
                slot,
                &edit.chapter_key,
                &page.key,
                page.ordinal,
                edit.offset,
                revision
            ],
        )
        .map_err(|_| STORAGE)
    };
    store("")?;
    if saved_media {
        crate::data::wasm_sources::saved::shelf::reading(
            &tx,
            book_id,
            session.pages.len(),
            &session.chapter_title,
            session.next_title.as_deref(),
        )?;
    }
    match edit.action.as_str() {
        "bookmark" => {
            store(&edit.chapter_key)?;
            let count: i64 = tx
                .query_row(ledger.count, params![book_id, &work[..]], |row| row.get(0))
                .map_err(|_| STORAGE)?;
            if count > i64::try_from(MAX_CHAPTERS + 1).map_err(|_| LIMIT)? {
                return Err(LIMIT.into());
            }
        }
        "remove" => {
            let removed = tx
                .execute(
                    ledger.remove,
                    params![book_id, &work[..], &edit.chapter_key],
                )
                .map_err(|_| STORAGE)?;
            if removed != 1 {
                return Err(STALE.into());
            }
        }
        _ => {}
    }
    // A direct chapter open and the separate illustrated shelf have different
    // owners. Only a still-mapped library chapter may update Continue Reading.
    let mut next_position = None;
    if let Some((link, stamp)) = checked {
        let count = session.pages.len() as f64;
        let fraction = if !session.vertical && edit.offset == 0 && count > 1.0 {
            f64::from(page.ordinal) / (count - 1.0)
        } else {
            (f64::from(page.ordinal) + f64::from(edit.offset) / f64::from(SCALE)) / count
        };
        if crate::data::sqlite::write_illustrated_position(&tx, book_id, link.ordinal, fraction)
            .map_err(|_| STORAGE)?
            != 1
        {
            return Err(STALE.into());
        }
        if let Some(visit) = &stamp.visit {
            visit.retire(&tx, &work, &edit.chapter_key)?;
        }
        next_position = Some((stamp, current()?));
    }
    if session.cancelled.load(Ordering::Acquire) {
        return Err(STALE.into());
    }
    tx.commit().map_err(|_| STORAGE)?;
    if let Some((mut stamp, now)) = next_position {
        stamp.revision = now;
        stamp.visit = None;
    }
    Ok(revision)
}
