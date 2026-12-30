//! Profile-local progress, independent of prose, illustrations and download
//! ownership. Only a live player can address an episode. Neither the source,
//! a guest-provided URL nor an arbitrary client key can select a database row.
use super::{Asset, Player, current};
use crate::data::sqlite::SqliteLibrary;
use crate::domain::video::VideoPosition;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::sync::{Arc, atomic::Ordering};

const STORAGE: &str = "video.storage";
const STALE: &str = "video.stale";
const DENIED: &str = "video.permission";

pub(in crate::data) const SCHEMA: &str = "
CREATE TABLE media_positions (
    episode TEXT PRIMARY KEY CHECK(length(episode)=64),
    revision INTEGER NOT NULL CHECK(revision BETWEEN 1 AND 4294967295),
    duration_ms INTEGER NOT NULL CHECK(duration_ms BETWEEN 1 AND 4294967295),
    position_ms INTEGER NOT NULL CHECK(position_ms >= 0 AND position_ms < duration_ms)
) WITHOUT ROWID;";

fn identity(player: &Arc<Player>, dir: &str) -> Result<Option<String>, String> {
    match &player.asset {
        Asset::Remote(asset) if asset.belongs_to(dir) && asset.still_allowed() => {
            Ok(asset.progress_key())
        }
        Asset::Remote(_) => Err(DENIED.into()),
        Asset::Local(saved) => saved.progress_key(dir),
    }
}

fn read(conn: &Connection, key: &str) -> Result<VideoPosition, String> {
    let row = conn
        .query_row(
            "SELECT revision,position_ms,duration_ms FROM media_positions WHERE episode=?1",
            [key],
            |row| {
                Ok(VideoPosition {
                    revision: row.get(0)?,
                    position_ms: row.get(1)?,
                    duration_ms: row.get(2)?,
                })
            },
        )
        .optional()
        .map_err(|_| STORAGE)?;
    match row {
        None => Ok(VideoPosition::default()),
        Some(row) if row.revision > 0 && row.position_ms < row.duration_ms => Ok(row),
        _ => Err(STORAGE.into()),
    }
}

/// One lookup for a snapshot of the local download index. Only the offline
/// store supplies keys. No caller can ask for the position of an arbitrary ID.
pub(super) fn saved_positions(
    db: &str,
    keys: &[&str],
) -> Result<std::collections::HashMap<String, (u32, u32)>, String> {
    if keys.is_empty() {
        return Ok(Default::default());
    }
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let parameters = std::iter::repeat_n("?", keys.len())
        .collect::<Vec<_>>()
        .join(",");
    let mut statement = library
        .connection()
        .prepare(&format!(
            "SELECT episode,position_ms,duration_ms FROM media_positions
         WHERE revision > 0 AND position_ms < duration_ms AND episode IN ({parameters})"
        ))
        .map_err(|_| STORAGE)?;
    let rows = statement
        .query_map(rusqlite::params_from_iter(keys.iter()), |row| {
            Ok((row.get(0)?, (row.get(1)?, row.get(2)?)))
        })
        .map_err(|_| STORAGE)?;
    rows.collect::<Result<_, _>>().map_err(|_| STORAGE.into())
}

pub fn load(
    db: &str,
    dir: &str,
    ticket: &str,
    incognito: bool,
) -> Result<Option<VideoPosition>, String> {
    if incognito {
        return Ok(None);
    }
    let player = current(ticket)?;
    let Some(key) = identity(&player, dir)? else {
        return Ok(None);
    };
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let state = read(library.connection(), &key)?;
    if !player.active() {
        return Err(STALE.into());
    }
    Ok(Some(state))
}

/// Reject late samples from a second player or a previous session. Finished
/// episodes restart at zero but keep the revision guarding concurrent saves.
pub fn save(
    db: &str,
    dir: &str,
    ticket: &str,
    state: VideoPosition,
    ended: bool,
    incognito: bool,
) -> Result<u32, String> {
    if incognito {
        return Err(DENIED.into());
    }
    if state.duration_ms == 0 || state.position_ms > state.duration_ms {
        return Err("video.invalid".into());
    }
    let player = current(ticket)?;
    let key = identity(&player, dir)?.ok_or(DENIED)?;
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let previous = read(&tx, &key)?;
    if previous.revision != state.revision || !player.active() {
        return Err(STALE.into());
    }
    let finished = ended || state.position_ms == state.duration_ms;
    let position = if finished { 0 } else { state.position_ms };
    // A short film can end before the first periodic sample. A new ticket
    // can record that visit even if the previous one also ended at zero.
    // Duplicate pause/ended callbacks must not resurrect cleared history.
    if (!finished || player.completion_recorded.load(Ordering::Acquire))
        && previous.position_ms == position
        && (position == 0 || previous.duration_ms == state.duration_ms)
    {
        return Ok(previous.revision);
    }
    let next = previous.revision.checked_add(1).ok_or("video.limit")?;
    tx.execute(
        "INSERT INTO media_positions(episode,revision,duration_ms,position_ms)
         VALUES(?1,?2,?3,?4)
         ON CONFLICT(episode) DO UPDATE SET revision=excluded.revision,
            duration_ms=excluded.duration_ms,position_ms=excluded.position_ms",
        params![&key, next, state.duration_ms, position],
    )
    .map_err(|_| STORAGE)?;
    match &player.asset {
        Asset::Remote(asset) => asset.shelf_position(&tx, &key)?,
        Asset::Local(_) => {
            // The offline store can only refresh an existing association.
            tx.execute(
                "UPDATE saved_media_activity SET updated_ms=CAST(unixepoch('subsec')*1000 AS INTEGER)
                 WHERE episode=?1",
                [&key],
            ).map_err(|_| STORAGE)?;
            tx.execute(
                "UPDATE media_visits SET updated_ms=CAST(unixepoch('subsec')*1000 AS INTEGER),
                        revision=revision+1 WHERE episode=?1",
                [&key],
            )
            .map_err(|_| STORAGE)?;
        }
    }
    if !player.active() {
        return Err(STALE.into());
    }
    tx.commit().map_err(|_| STORAGE)?;
    player
        .completion_recorded
        .store(finished, Ordering::Release);
    Ok(next)
}

pub fn clear(db: &str, approved: bool) -> Result<(), String> {
    if !approved {
        return Err(DENIED.into());
    }
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    library
        .connection()
        .execute("DELETE FROM media_positions", [])
        .map_err(|_| STORAGE)?;
    Ok(())
}
