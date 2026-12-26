//! Policy follows the stable local book id across provider changes. It never
//! stores a URL, a credential, a grant or an additional scheduling clock.
use super::{
    restore::{preview_library, table_exists},
    sqlite::SqliteLibrary,
};
use crate::domain::update_policy::BookUpdatePolicy;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

pub(crate) const SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS book_update_policy (
        book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
        revision INTEGER NOT NULL CHECK(revision BETWEEN 1 AND 4294967295),
        mode TEXT NOT NULL CHECK(mode IN ('inherit','manual','paused','interval')),
        interval_hours INTEGER NOT NULL CHECK(
            (mode='interval' AND interval_hours BETWEEN 1 AND 8760)
            OR (mode<>'interval' AND interval_hours=0)
        )
    );";

const INVALID: &str = "update.invalid";
const STALE: &str = "update.stale";
const STORAGE: &str = "update.storage";

pub(super) fn available(conn: &Connection) -> Result<bool, String> {
    table_exists(conn, "book_update_policy").map_err(|_| STORAGE.into())
}

pub(super) fn current(conn: &Connection, book_id: u32) -> Result<BookUpdatePolicy, String> {
    // Older, read-only profiles have no per-book overrides. Do not upgrade
    // them simply to display a setting or preview an update.
    let sql = if available(conn)? {
        "SELECT coalesce(p.revision,0),coalesce(p.mode,'inherit'),coalesce(p.interval_hours,0)
         FROM linked_books l LEFT JOIN book_update_policy p USING(book_id)
         WHERE l.book_id=?"
    } else if table_exists(conn, "linked_books").map_err(|_| STORAGE)? {
        "SELECT 0,'inherit',0 FROM linked_books WHERE book_id=?"
    } else {
        return Err(STALE.into());
    };
    let policy = conn
        .query_row(sql, [book_id], |r| {
            Ok(BookUpdatePolicy {
                book_id,
                revision: r.get(0)?,
                mode: r.get(1)?,
                interval_hours: r.get(2)?,
            })
        })
        .optional()
        .map_err(|_| STORAGE)?
        .ok_or(STALE)?;
    if !policy.valid() {
        return Err(STORAGE.into());
    }
    Ok(policy)
}

pub fn get(db: &str, book_id: u32) -> Result<BookUpdatePolicy, String> {
    if db.is_empty() || book_id == 0 {
        return Err(INVALID.into());
    }
    let conn = preview_library(db).map_err(|_| STORAGE)?;
    current(&conn, book_id)
}

pub fn set(db: &str, mut policy: BookUpdatePolicy) -> Result<BookUpdatePolicy, String> {
    if db.is_empty() || !policy.valid() {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let previous = current(&tx, policy.book_id)?;
    if previous.revision != policy.revision {
        return Err(STALE.into());
    }
    if policy != previous {
        // Keep the new revision even on reset, so a stale editor cannot
        // overwrite a later pause after an inherit -> manual -> inherit cycle.
        policy.revision = policy.revision.checked_add(1).ok_or("update.limit")?;
        tx.execute(
            "INSERT INTO book_update_policy(book_id,revision,mode,interval_hours)
             VALUES(?1,?2,?3,?4)
             ON CONFLICT(book_id) DO UPDATE SET revision=excluded.revision,
                mode=excluded.mode,interval_hours=excluded.interval_hours",
            params![
                policy.book_id,
                policy.revision,
                policy.mode,
                policy.interval_hours
            ],
        )
        .map_err(|_| STORAGE)?;
    }
    tx.commit().map_err(|_| STORAGE)?;
    Ok(policy)
}
