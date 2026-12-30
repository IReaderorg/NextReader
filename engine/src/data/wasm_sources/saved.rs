//! Source works without a prose chapter list live outside the text-book ledger.
//! Only the public catalog locator and a reviewed display label are durable.
//! Session keys, grant material, playable URLs and fetched pages never enter it.
use super::{
    WasmSavedMedia, WasmSavedMediaPage, WasmSavedMediaReview, WasmSourceSelection,
    attachments::public_label, identity, is_valid_source_id, resolution::Grant, sha256_hex,
    source_guard, validate_public_https_url,
};
use crate::data::sqlite::SqliteLibrary;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

pub mod shelf;
pub mod visits;

const DENIED: &str = "source.permission";
const INVALID: &str = "source.invalid_response";
const STALE: &str = "source.conflict";
const STORAGE: &str = "source.unavailable";
const LIMIT: &str = "source.limit";
const PAGE: usize = 40;
pub(in crate::data) const MAX_SAVED: usize = 4096;

pub(in crate::data) const SCHEMA: &str = "
CREATE TABLE saved_media(
    id INTEGER PRIMARY KEY AUTOINCREMENT CHECK(id BETWEEN 1 AND 4294967295),
    source_id TEXT NOT NULL,
    book_url TEXT NOT NULL,
    title TEXT NOT NULL,
    kind TEXT NOT NULL,
    search_title TEXT NOT NULL,
    UNIQUE(source_id, book_url)
);";

pub(super) fn public_work(url: &str) -> bool {
    url.len() <= 4096
        && !url.contains(['?', '#'])
        && url.strip_prefix("https://").is_some_and(public_label)
        && validate_public_https_url(url)
            .is_ok_and(|parsed| parsed.as_str() == url && !parsed.path().contains([';', '=']))
}

fn display_title(raw: &str) -> bool {
    !raw.trim().is_empty() && raw.len() <= 512 && public_label(raw)
}

pub(in crate::data) fn valid_entry(source: &str, url: &str, title: &str, kind: &str) -> bool {
    is_valid_source_id(source)
        && public_work(url)
        && display_title(title)
        && !kind.is_empty()
        && kind.len() <= 32
        && kind.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
}

/// Restore and direct saves insert only an approved catalog locator. This
/// creates neither a source installation nor permission to fetch anything.
pub(in crate::data) fn insert_in(
    conn: &Connection,
    source: &str,
    url: &str,
    title: &str,
    kind: &str,
) -> Result<u32, String> {
    if !valid_entry(source, url, title, kind) {
        return Err(INVALID.into());
    }
    conn.query_row(
        "INSERT INTO saved_media(source_id,book_url,title,kind,search_title)
         VALUES (?1,?2,?3,?4,?5) RETURNING id",
        params![source, url, title, kind, title.to_lowercase()],
        |row| row.get::<_, u32>(0),
    )
    .map_err(|_| STORAGE.into())
}

struct Description {
    grant: Grant,
    title: String,
    kind: String,
    episode: Option<String>,
}

fn describe(
    dir: &str,
    selection: &WasmSourceSelection,
    url: &str,
) -> Result<Option<Description>, String> {
    if !public_work(url) {
        return Ok(None);
    }
    let Some((grant, page)) = identity::declaration(dir, selection, url)? else {
        return Ok(None);
    };
    let work = &page.work;
    if !display_title(&work.title) {
        return Err(INVALID.into());
    }
    // Ordinary novels still go through the full linked-book workflow.
    if work.kind == "novel"
        && !work
            .parts
            .iter()
            .flat_map(|p| &p.segments)
            .any(|s| matches!(s.kind.as_str(), "image" | "audio" | "video" | "document"))
    {
        return Ok(None);
    }
    let episode = super::video::declared_position(&grant, url, &page);
    Ok(Some(Description {
        grant,
        title: page.work.title,
        kind: page.work.kind,
        episode,
    }))
}

fn receipt(
    conn: &Connection,
    db: &str,
    desc: &Description,
    url: &str,
) -> Result<WasmSavedMediaReview, String> {
    let saved_id: Option<u32> = conn
        .query_row(
            "SELECT id FROM saved_media WHERE source_id=?1 AND book_url=?2",
            params![desc.grant.source_id, url],
            |row| row.get(0),
        )
        .optional()
        .map_err(|_| STORAGE)?;
    let token = sha256_hex(
        &serde_json::to_vec(&(
            "saved-media/v1",
            db,
            &desc.grant.profile,
            &desc.grant.source_id,
            &desc.grant.revision,
            url,
            &desc.title,
            &desc.kind,
            &desc.episode,
            saved_id,
        ))
        .map_err(|_| INVALID)?,
    );
    Ok(WasmSavedMediaReview {
        token,
        title: desc.title.clone(),
        kind: desc.kind.clone(),
        saved_id,
    })
}

pub fn review(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    url: &str,
) -> Result<Option<WasmSavedMediaReview>, String> {
    let Some(description) = describe(dir, selection, url)? else {
        return Ok(None);
    };
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let review = receipt(store.connection(), db, &description, url)?;
    description.grant.current()?;
    Ok(Some(review))
}

pub fn save(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    url: &str,
    approved: &WasmSavedMediaReview,
    consent: bool,
) -> Result<WasmSavedMedia, String> {
    if !consent || approved.saved_id.is_some() {
        return Err(DENIED.into());
    }
    let description = describe(dir, selection, url)?.ok_or(STALE)?;
    let guard = source_guard();
    description.grant.current_guarded(&guard)?;
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = store
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    if receipt(&tx, db, &description, url)? != *approved {
        return Err(STALE.into());
    }
    let total: u32 = tx
        .query_row("SELECT count(*) FROM saved_media", [], |row| row.get(0))
        .map_err(|_| STORAGE)?;
    if total as usize >= MAX_SAVED {
        return Err(LIMIT.into());
    }
    let id = insert_in(
        &tx,
        &selection.source_id,
        url,
        &description.title,
        &description.kind,
    )?;
    let adopted = visits::adopt_media(&tx, id, &selection.source_id, url)?;
    if adopted.is_none()
        && let Some(key) = &description.episode
    {
        // Saving a title is not a playback visit. A zero timestamp exposes
        // its exact existing position without restoring cleared recents.
        tx.execute(
            "INSERT INTO saved_media_activity(book_id,updated_ms,episode)
             SELECT ?1,0,episode FROM media_positions WHERE episode=?2 AND position_ms>0",
            params![id, key],
        )
        .map_err(|_| STORAGE)?;
    }
    tx.commit().map_err(|_| STORAGE)?;
    Ok(WasmSavedMedia {
        id,
        source_id: selection.source_id.clone(),
        book_url: url.to_owned(),
        title: description.title,
        kind: description.kind,
        position_revision: adopted.unwrap_or(0),
    })
}

pub fn list(db: &str, query: &str, before: Option<u32>) -> Result<WasmSavedMediaPage, String> {
    if query.len() > 512 || query.chars().any(char::is_control) || before == Some(0) {
        return Err(LIMIT.into());
    }
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let mut stmt = store
        .connection()
        .prepare_cached(
            "SELECT id,source_id,book_url,title,kind,
          coalesce((SELECT revision FROM media_illustrated_positions p
                    WHERE p.book_id=m.id AND p.slot=''),0)
         FROM saved_media m WHERE m.id<?1 AND (?2='' OR instr(search_title, ?2)>0)
         ORDER BY m.id DESC LIMIT ?3",
        )
        .map_err(|_| STORAGE)?;
    let before = before.map(i64::from).unwrap_or(i64::MAX);
    let mut items = Vec::new();
    let limit = i64::try_from(PAGE + 1).map_err(|_| LIMIT)?;
    let rows = stmt
        .query_map(params![before, query.trim().to_lowercase(), limit], |row| {
            Ok(WasmSavedMedia {
                id: row.get(0)?,
                source_id: row.get(1)?,
                book_url: row.get(2)?,
                title: row.get(3)?,
                kind: row.get(4)?,
                position_revision: row.get(5)?,
            })
        })
        .map_err(|_| STORAGE)?;
    for item in rows {
        let item = item.map_err(|_| STORAGE)?;
        if !valid_entry(&item.source_id, &item.book_url, &item.title, &item.kind) {
            return Err(STORAGE.into());
        }
        items.push(item);
    }
    let has_more = items.len() > PAGE;
    items.truncate(PAGE);
    Ok(WasmSavedMediaPage { items, has_more })
}

pub fn remove(db: &str, item: &WasmSavedMedia, consent: bool) -> Result<(), String> {
    if !consent {
        return Err(DENIED.into());
    }
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    // No installation is required to forget a title. A bookmark or page
    // change since review invalidates the deletion, even on a different device window.
    let removed = store
        .connection()
        .execute(
            "DELETE FROM saved_media WHERE id=?1 AND source_id=?2 AND book_url=?3
          AND title=?4 AND kind=?5 AND ?6=coalesce((
            SELECT revision FROM media_illustrated_positions p WHERE p.book_id=?1 AND p.slot=''
          ),0)",
            params![
                item.id,
                item.source_id,
                item.book_url,
                item.title,
                item.kind,
                item.position_revision
            ],
        )
        .map_err(|_| STORAGE)?;
    if removed != 1 {
        return Err(STALE.into());
    }
    Ok(())
}
