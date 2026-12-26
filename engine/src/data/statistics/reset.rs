//! A reset covers the entire reading log, including deleted books, sessions
//! outside the activity chart and pending links removed by the cascade.
use super::delete_sessions;
use crate::{
    data::{
        collection_page::{STORAGE, read, storage},
        restore::Guard,
        sqlite::SqliteLibrary,
    },
    domain::{
        collection_page::{INVALID, LIMIT},
        statistics::ReadingResetPlan,
        valid_position_revision,
    },
};
use rusqlite::{Connection, TransactionBehavior};
use sha2::{Digest, Sha256};

fn guard_error(error: String) -> String {
    match error.as_str() {
        "restore.limit" => LIMIT,
        "restore.invalid" => INVALID,
        _ => STORAGE,
    }
    .into()
}

fn plan(conn: &Connection, db: &str) -> Result<ReadingResetPlan, String> {
    // Guard binds the database location, frames every typed field and caps
    // total rows and bytes. A pending link has the session ID as its primary
    // key, so each session contributes exactly one row to this scan.
    let domain = Sha256::digest(b"nextreader/reading-reset/v1\0");
    let mut guard = Guard::new(db, &domain.into()).map_err(guard_error)?;
    guard
        .scan(
            conn,
            "reading_sessions",
            "SELECT s.*,p.book_id,p.identity FROM reading_sessions s
         LEFT JOIN reading_pending_chapters p USING(session_id)
         ORDER BY s.session_id",
        )
        .map_err(guard_error)?;

    // No date filter. Sum milliseconds before rounding, as in Reading Hub.
    let (sessions, active_days, seconds) = conn
        .query_row(
            "SELECT count(*),count(DISTINCT day),coalesce(sum(elapsed_ms),0)/1000
             FROM reading_sessions",
            [],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .map_err(storage)?;
    Ok(ReadingResetPlan {
        sessions,
        active_days,
        seconds,
        revision: guard.finish(),
    })
}

pub fn review_reset(db: &str) -> Result<ReadingResetPlan, String> {
    read(db, |conn| plan(conn, db))
}

pub fn apply_reset(db: &str, revision: &str) -> Result<bool, String> {
    if !valid_position_revision(revision) {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(storage)?;
    let reviewed = plan(&tx, db)?;
    if reviewed.revision != revision {
        return Ok(false);
    }
    if delete_sessions(&tx).map_err(storage)? != reviewed.sessions as usize {
        return Err(STORAGE.into());
    }
    tx.commit().map_err(storage)?;
    Ok(true)
}
