//! Merge two bounded, indexed history windows. Keep the two ID spaces
//! separate even when their clocks, IDs, sources and display labels coincide.
use super::{INVALID, STALE, STORAGE, display_title, public_chapter, valid_entry};
use crate::data::{
    sqlite::SqliteLibrary,
    wasm_sources::{
        WasmMediaVisit, WasmMediaVisitTarget, WasmMediaVisits, WasmSourceSelection, illustrated,
        resolution::Grant, sha256_hex,
    },
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

const SAVED: &str = "SELECT a.book_id,a.updated_ms,m.source_id,m.book_url,m.title,m.kind,
    a.position_title,a.episode,NULL,coalesce(v.revision,p.revision,0),
    CASE WHEN v.duration_ms>0 THEN CAST(v.position_ms AS REAL)/v.duration_ms
         WHEN a.pages>p.page THEN (p.page+p.[offset]/1000000.0)/a.pages END,
    (SELECT thumbnail FROM saved_media_artwork WHERE book_id=m.id AND length(thumbnail)<=131072),a.part_digest
    FROM saved_media_activity a JOIN saved_media m ON m.id=a.book_id
    LEFT JOIN media_positions v ON v.episode=a.episode
    LEFT JOIN media_illustrated_positions p ON p.book_id=m.id AND p.slot='' AND p.work_key=(
        SELECT work_key FROM media_illustrated_positions
        WHERE book_id=m.id AND slot='' ORDER BY revision DESC LIMIT 1)
    WHERE a.updated_ms>0";

const UNSAVED: &str = "SELECT a.id,a.updated_ms,a.source_id,a.book_url,a.title,a.kind,
    a.position_title,a.episode,a.chapter_url,a.revision,
    CASE WHEN v.duration_ms>0 THEN CAST(v.position_ms AS REAL)/v.duration_ms
         WHEN a.pages>a.page THEN (a.page+a.[offset]/1000000.0)/a.pages END,NULL,a.part_digest
    FROM media_visits a LEFT JOIN media_positions v ON v.episode=a.episode
    WHERE a.updated_ms>0";

struct Entry {
    item: WasmMediaVisit,
    target: WasmMediaVisitTarget,
    part_digest: Option<String>,
    order: (i64, bool, u32),
}

fn read(saved: bool, row: &rusqlite::Row<'_>) -> Result<Entry, String> {
    let id: u32 = row.get(0).map_err(|_| STORAGE)?;
    let updated: i64 = row.get(1).map_err(|_| STORAGE)?;
    let source_id: String = row.get(2).map_err(|_| STORAGE)?;
    let book_url: String = row.get(3).map_err(|_| STORAGE)?;
    let title: String = row.get(4).map_err(|_| STORAGE)?;
    let kind: String = row.get(5).map_err(|_| STORAGE)?;
    let position_title: Option<String> = row.get(6).map_err(|_| STORAGE)?;
    let episode: Option<String> = row.get(7).map_err(|_| STORAGE)?;
    let chapter_url: Option<String> = row.get(8).map_err(|_| STORAGE)?;
    let revision: u32 = row.get(9).map_err(|_| STORAGE)?;
    let progress: Option<f64> = row.get(10).map_err(|_| STORAGE)?;
    if !valid_entry(&source_id, &book_url, &title, &kind)
        || position_title.as_deref().is_some_and(|s| !display_title(s))
        || chapter_url
            .as_deref()
            .is_some_and(|c| !public_chapter(&book_url, c))
        || progress.is_some_and(|p| !(0.0..=1.0).contains(&p))
    {
        return Err(STORAGE.into());
    }
    let family = if saved { "s" } else { "v" };
    let stamp = sha256_hex(
        &serde_json::to_vec(&(
            "media.visit/v1",
            family,
            id,
            updated,
            revision,
            &episode,
            &source_id,
            &book_url,
            &chapter_url,
            &title,
            &kind,
        ))
        .map_err(|_| INVALID)?,
    );
    Ok(Entry {
        item: WasmMediaVisit {
            token: format!("{family}{id}.{stamp}"),
            source_id,
            title,
            kind,
            position_title,
            progress,
            artwork: row.get(11).map_err(|_| STORAGE)?,
        },
        target: WasmMediaVisitTarget {
            book_url,
            chapter_url,
            saved_id: saved.then_some(id),
            video: episode.is_some(),
            episode_index: None,
        },
        part_digest: row.get(12).map_err(|_| STORAGE)?,
        order: (updated, saved, id),
    })
}

fn lookup(conn: &Connection, token: &str) -> Result<Option<Entry>, String> {
    if token.len() > 76 {
        return Err(INVALID.into());
    }
    let (key, stamp) = token.split_once('.').ok_or(INVALID)?;
    if stamp.len() != 64 || !stamp.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let (saved, sql) = match key.as_bytes().first() {
        Some(b's') => (true, format!("{SAVED} AND a.book_id=?1")),
        Some(b'v') => (false, format!("{UNSAVED} AND a.id=?1")),
        _ => return Err(INVALID.into()),
    };
    let id: u32 = key[1..].parse().map_err(|_| INVALID)?;
    let mut stmt = conn.prepare_cached(&sql).map_err(|_| STORAGE)?;
    let mut rows = stmt.query([id]).map_err(|_| STORAGE)?;
    let Some(row) = rows.next().map_err(|_| STORAGE)? else {
        return Ok(None);
    };
    let entry = read(saved, row)?;
    Ok((entry.item.token == token).then_some(entry))
}

pub fn page(
    db: &str,
    search: &str,
    before: Option<&str>,
    limit: u32,
    latest: bool,
) -> Result<WasmMediaVisits, String> {
    if search.len() > 512
        || search.chars().any(char::is_control)
        || !(1..=24).contains(&limit)
        || (latest && (limit != 1 || !search.is_empty() || before.is_some()))
    {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    let cursor = if let Some(token) = before {
        let Some(entry) = lookup(&tx, token)? else {
            // A removed or moved cursor cannot silently repeat page one.
            return Ok(WasmMediaVisits {
                items: Vec::new(),
                has_more: false,
            });
        };
        Some(entry.order)
    } else {
        None
    };
    let since: i64 = if latest {
        tx.query_row(
            "SELECT CAST(visited_at*1000 AS INTEGER) FROM chapters
             WHERE visited_at>0 ORDER BY visited_at DESC LIMIT 1",
            [],
            |row| row.get(0),
        )
        .optional()
        .map_err(|_| STORAGE)?
        .unwrap_or(0)
    } else {
        0
    };
    let needle = search.trim().to_lowercase();
    let mut entries = Vec::new();
    for (saved, base, id, title) in [
        (true, SAVED, "a.book_id", "m.search_title"),
        (false, UNSAVED, "a.id", "a.search_title"),
    ] {
        let (time, upper) = match cursor {
            None => (i64::MAX, 0),
            Some((time, kind, n)) if saved == kind => (time, i64::from(n)),
            Some((time, kind, _)) => (time, if kind { i64::MAX } else { 0 }),
        };
        let sql = format!(
            "{base} AND a.updated_ms>?1 AND (a.updated_ms,{id})<(?2,?3)
             AND (?4='' OR instr({title},?4)>0)
             ORDER BY a.updated_ms DESC,{id} DESC LIMIT ?5"
        );
        let mut stmt = tx.prepare_cached(&sql).map_err(|_| STORAGE)?;
        let mut rows = stmt
            .query(params![since, time, upper, needle, limit + 1])
            .map_err(|_| STORAGE)?;
        while let Some(row) = rows.next().map_err(|_| STORAGE)? {
            entries.push(read(saved, row)?);
        }
    }
    entries.sort_unstable_by_key(|entry| std::cmp::Reverse(entry.order));
    Ok(WasmMediaVisits {
        has_more: !latest && entries.len() > limit as usize,
        items: entries
            .into_iter()
            .take(limit as usize)
            .map(|e| e.item)
            .collect(),
    })
}

pub fn target(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    token: &str,
    episode_keys: &[String],
) -> Result<WasmMediaVisitTarget, String> {
    if episode_keys.len() > 4096
        || episode_keys
            .iter()
            .any(|key| key.is_empty() || key.len() > 256)
    {
        return Err(INVALID.into());
    }
    let grant = Grant::authority(dir, selection)?;
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let mut entry = lookup(library.connection(), token)?.ok_or(STALE)?;
    if entry.item.source_id != grant.source_id {
        return Err(STALE.into());
    }
    illustrated::work_key(
        &entry.target.book_url,
        grant.policy.approved_origins.get(..1).ok_or(STALE)?,
    )?;
    // The UI supplies only the currently approved catalog's part keys.
    // An ambiguous or absent part never selects a different episode.
    if entry.target.video
        && let Some(digest) = entry.part_digest
    {
        let mut matches = episode_keys
            .iter()
            .enumerate()
            .filter(|(_, key)| sha256_hex(key.as_bytes()) == digest);
        if let Some((index, _)) = matches.next()
            && matches.next().is_none()
        {
            entry.target.episode_index = Some(index as u32);
        }
    }
    grant.current()?;
    Ok(entry.target)
}

pub fn remove(db: &str, token: &str, consent: bool) -> Result<(), String> {
    if !consent {
        return Err(super::super::DENIED.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let (_, saved, id) = lookup(&tx, token)?.ok_or(STALE)?.order;
    if saved {
        if tx
            .execute(
                "UPDATE saved_media_activity SET updated_ms=0 WHERE book_id=?1 AND updated_ms>0",
                [id],
            )
            .map_err(|_| STORAGE)?
            != 1
        {
            return Err(STALE.into());
        }
    } else {
        super::clear(&tx, Some(id))?;
    }
    tx.commit().map_err(|_| STORAGE.into())
}
