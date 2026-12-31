//! Durable queue operations shared by native and server clients.
mod queue;
mod registry;
mod source;
pub mod storage;
pub mod terminal;
mod worker;

pub use queue::{add_reviewed_updates, evict_reviewed, review_eviction};

use super::{
    feature_preferences,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::{
    downloads::{DownloadAction, DownloadChallenge, DownloadQueue, DownloadSelection, MAX_JOBS},
    shelf,
    shelf_query::MAX_PAGE,
};
use rusqlite::{Connection, TransactionBehavior};
use std::sync::OnceLock;

pub(super) const FEATURE_KEY: &str = "downloads.v1";
const STORAGE: &str = "downloads.storage";
const INVALID: &str = "downloads.invalid";
const CHANGED: &str = "downloads.changed";
const LIMIT: &str = "downloads.limit";
const UNAVAILABLE: &str = "downloads.unavailable";

// An old process's jobs remain paused until an explicit resume. A read-only
// status call cannot steal a job that is active in another process.
fn session() -> Result<&'static str, String> {
    static SESSION: OnceLock<Result<String, String>> = OnceLock::new();
    SESSION
        .get_or_init(|| {
            let mut bytes = [0; 16];
            getrandom::fill(&mut bytes).map_err(|_| STORAGE)?;
            Ok(format!("{:032x}", u128::from_le_bytes(bytes)))
        })
        .as_deref()
        .map_err(Clone::clone)
}

// Keep terminal approval attached to each generation, including when a server
// is already processing UI jobs. A restarted process still sees either kind
// of earlier ownership as paused.
fn terminal_session() -> Result<&'static str, String> {
    static OWNER: OnceLock<String> = OnceLock::new();
    let process = session()?;
    Ok(OWNER.get_or_init(|| format!("terminal:{process}")))
}

fn public_error(error: String) -> String {
    if error.starts_with("downloads.") {
        error
    } else {
        STORAGE.into()
    }
}

fn write<T>(db: &str, change: impl FnOnce(&Connection) -> Result<T, String>) -> Result<T, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let result = change(&tx)?;
    tx.commit().map_err(db_error)?;
    Ok(result)
}

fn edit(
    db: &str,
    change: impl FnOnce(&Connection) -> Result<(), String>,
) -> Result<DownloadQueue, String> {
    edit_with_result(db, change).map(|(queue, ())| queue)
}

fn queue_revision(conn: &Connection) -> Result<i64, String> {
    conn.query_row("SELECT revision FROM download_clock", [], |r| r.get(0))
        .map_err(|_| STORAGE.into())
}

fn edit_with_result<T>(
    db: &str,
    change: impl FnOnce(&Connection) -> Result<T, String>,
) -> Result<(DownloadQueue, T), String> {
    coordinated_edit(db, || {
        write(db, |tx| {
            let value = change(tx)?;
            feature_preferences::mark_active(tx, FEATURE_KEY)?;
            // A failed snapshot rolls back the edit. The response and its revision
            // cannot include a worker checkpoint committed after this transaction.
            Ok((queue::snapshot(tx, db, queue_revision(tx)?)?, value))
        })
    })
    .map_err(public_error)
}

/// Share the worker's nonblocking ownership claim with all queue edits.
/// Wake the worker and cancel stale host requests only after SQLite commits.
pub(super) fn coordinated_edit<T>(
    db: &str,
    edit: impl FnOnce() -> Result<T, String>,
) -> Result<T, String> {
    let _claim = registry::database(db)?;
    let result = edit()?;
    registry::notify(db);
    Ok(result)
}

fn valid_review_id(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
}

// Ordinary file imports cannot be linked. Restored IReader books can be
// relinked while keeping their original bodies, so a URL alone is insufficient.
pub(super) fn replaceable_links(
    tx: &Connection,
    book: Option<u32>,
) -> Result<&'static str, String> {
    use crate::data::restore::table_exists;
    match (
        table_exists(tx, "legacy_books").map_err(db_error)?,
        table_exists(tx, "legacy_chapters").map_err(db_error)?,
    ) {
        (false, false) => Ok("linked_chapters"),
        (true, true) => {
            let incomplete: bool = tx
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM legacy_books l
                WHERE l.book_id BETWEEN coalesce(?1,1) AND coalesce(?1,4294967295) AND NOT EXISTS(
                  SELECT 1 FROM legacy_chapters c WHERE c.book_id=l.book_id AND c.ordinal=0))",
                    [book],
                    |row| row.get(0),
                )
                .map_err(db_error)?;
            if incomplete {
                return Err(STORAGE.into());
            }
            Ok(include_str!("downloads/storage/mapped.sql"))
        }
        _ => Err(STORAGE.into()),
    }
}

pub fn delay(db: &str) -> Result<u32, String> {
    SqliteLibrary::open(db)?
        .connection()
        .query_row(
            "SELECT delay_ms FROM download_pacing WHERE singleton=1",
            [],
            |row| row.get(0),
        )
        .map_err(|_| STORAGE.into())
}

pub fn set_delay(db: &str, expected: u32, milliseconds: u32) -> Result<(), String> {
    #[cfg(test)]
    const MIN_DELAY_MS: u32 = 500;
    #[cfg(not(test))]
    const MIN_DELAY_MS: u32 = 0;
    if !(MIN_DELAY_MS..=10_000).contains(&milliseconds) {
        return Err("downloads.invalid".into());
    }
    coordinated_edit(db, || {
        write(db, |tx| {
            let changed = tx
                .execute(
                    "UPDATE download_pacing SET delay_ms=?1 WHERE singleton=1 AND delay_ms=?2",
                    [milliseconds, expected],
                )
                .map_err(db_error)?;
            if changed == 0 {
                return Err("downloads.stale".into());
            }
            Ok(())
        })
    })
    .map_err(public_error)
}

pub fn load(db: &str) -> Result<DownloadQueue, String> {
    poll(db, -1)?.ok_or_else(|| STORAGE.into())
}

pub fn poll(db: &str, revision: i64) -> Result<Option<DownloadQueue>, String> {
    poll_with(db, revision, |_, queue| Ok(queue))
}

fn poll_with(
    db: &str,
    revision: i64,
    project: impl FnOnce(&Connection, DownloadQueue) -> Result<DownloadQueue, String>,
) -> Result<Option<DownloadQueue>, String> {
    let mut library = SqliteLibrary::open(db).map_err(public_error)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    let current = queue_revision(&tx)?;
    let result = if current == revision {
        None
    } else {
        Some(project(
            &tx,
            queue::snapshot(&tx, db, current).map_err(public_error)?,
        )?)
    };
    tx.commit().map_err(|_| STORAGE)?;
    Ok(result)
}

pub fn resume_after_challenge(
    db: &str,
    expected: &DownloadChallenge,
) -> Result<DownloadQueue, String> {
    let _source = super::wasm_sources::source_guard();
    edit(db, |tx| {
        if expected.token.len() != 32
            || registry::challenge(db, &[(expected.book_id, expected.token.clone())]).as_ref()
                != Some(expected)
        {
            return Err("downloads.stale".into());
        }
        let changed=tx.execute("UPDATE download_jobs SET state='queued',failure=NULL,owner=?1,
            generation=lower(hex(randomblob(16))) WHERE book_id=?2 AND generation=?3 AND failure='verification'",
            rusqlite::params![session()?,expected.book_id,&expected.token]).map_err(db_error)?;
        if changed == 0 {
            return Err("downloads.stale".into());
        }
        Ok(())
    })
}

pub fn add(db: &str, book_id: u32, chapters: Vec<u32>) -> Result<DownloadQueue, String> {
    edit(db, |tx| queue::add(tx, book_id, chapters))
}

/// Pending zero-based ordinals for one linked book, regardless of job owner or state.
pub fn pending_chapters(db: &str, book_id: u32) -> Result<Vec<u32>, String> {
    if db.is_empty() || book_id == 0 {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(public_error)?;
    queue::pending_chapters(library.connection(), book_id).map_err(public_error)
}

/// Refresh and enqueue the appended ordinal range in one write. Never
/// reconstruct the range from a later shelf read or a provider's ordering.
pub fn refresh_and_download(
    db: &str,
    book_id: u32,
    revision: u32,
    details: crate::domain::linked::LinkedDetails,
) -> Result<crate::domain::migration::RefreshResult, String> {
    if db.is_empty() || book_id == 0 {
        return Err("refresh.invalid".into());
    }
    let target = crate::domain::linked::canonical_book(details).map_err(|_| "refresh.invalid")?;
    coordinated_edit(db, || {
        write(db, |tx| {
            super::migration::require_revision(tx, book_id, revision)
                .map_err(|_| "refresh.stale")?;
            let saved = super::linked::save_link(tx, &target, Some(book_id)).map_err(|cause| {
                if cause == super::linked::CHANGED_SOURCE {
                    "refresh.stale"
                } else {
                    "refresh.storage"
                }
            })?;
            if saved.added != 0 {
                let end = saved.book.chapter_count;
                let start = end.checked_sub(saved.added).ok_or(STORAGE)?;
                queue::add(tx, book_id, (start..end).collect()).map_err(public_error)?;
                feature_preferences::mark_active(tx, FEATURE_KEY).map_err(public_error)?;
            }
            Ok(saved)
        })
    })
}

/// Re-download only still-flagged copies confirmed by the health report.
/// Admission, capacity, revision and queue snapshot are one transaction.
pub fn repair(
    db: &str,
    book_id: u32,
    chapters: Vec<u32>,
    tokens: Vec<String>,
) -> Result<DownloadQueue, String> {
    edit(db, |tx| {
        queue::repair(tx, book_id, &chapters, &tokens, session()?)
    })
}

pub fn add_books(
    db: &str,
    book_ids: Vec<u32>,
    unread_only: bool,
) -> Result<DownloadSelection, String> {
    if book_ids.len() > MAX_PAGE || shelf::validate(&book_ids).is_err() {
        return Err(INVALID.into());
    }
    let (queue, (selected, failed)) = edit_with_result(db, |tx| {
        queue::add_books(tx, &book_ids, unread_only, session()?)
    })?;
    Ok(DownloadSelection {
        queue,
        selected,
        failed,
    })
}

pub fn exclude(db: &str, book_id: u32, chapters: Vec<u32>) -> Result<DownloadQueue, String> {
    edit(db, |tx| queue::exclude(tx, book_id, &chapters))
}

pub fn control(
    db: &str,
    operation: DownloadAction,
    book_id: Option<u32>,
) -> Result<DownloadQueue, String> {
    edit(db, |tx| queue::control(tx, operation, book_id, session()?))
}

fn require_revision(conn: &Connection, revision: i64) -> Result<(), String> {
    if queue_revision(conn)? != revision {
        return Err(CHANGED.into());
    }
    Ok(())
}

/// Capture the chosen jobs at the exact displayed revision. Subsequent
/// checkpoints or edits to other books need not invalidate these reviews.
pub fn review_controls(db: &str, revision: i64, book_ids: Vec<u32>) -> Result<Vec<String>, String> {
    if db.is_empty()
        || revision < 0
        || book_ids.len() > MAX_JOBS
        || shelf::validate(&book_ids).is_err()
    {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(public_error)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    require_revision(&tx, revision)?;
    let reviews = queue::control_digests(&tx, &book_ids, None).map_err(public_error)?;
    tx.commit().map_err(|_| STORAGE)?;
    Ok(reviews)
}

pub fn control_reviewed(
    db: &str,
    operation: DownloadAction,
    book_id: u32,
    review: &str,
) -> Result<DownloadQueue, String> {
    if db.is_empty()
        || book_id == 0
        || operation == DownloadAction::RetryFailed
        || !valid_review_id(review)
    {
        return Err(INVALID.into());
    }
    edit(db, |tx| {
        let current = queue::control_digests(tx, &[book_id], Some(operation))?;
        if current.first().map(String::as_str) != Some(review) {
            return Err(CHANGED.into());
        }
        queue::control(tx, operation, Some(book_id), session()?)?;
        if tx.changes() != 1 {
            return Err(CHANGED.into());
        }
        Ok(())
    })
}

/// Whole-queue confirmation must also cover every intervening addition.
pub fn clear_reviewed(db: &str, revision: i64) -> Result<DownloadQueue, String> {
    if db.is_empty() || revision < 0 {
        return Err(INVALID.into());
    }
    edit(db, |tx| {
        require_revision(tx, revision)?;
        queue::control(tx, DownloadAction::Cancel, None, session()?)
    })
}

/// Schedule once after enqueue or resume. The Rust worker owns retrieval,
/// backoff and checkpointing even if the route that started it disappears.
pub fn work(db: &str, dir: &str) -> Result<DownloadQueue, String> {
    let queue = load(db)?;
    if queue.wake_after_ms.is_some() {
        worker::start(db, dir)?;
    }
    Ok(queue)
}

pub fn release(db: &str) {
    registry::release(db);
}

pub(super) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    queue::import_legacy(conn, raw)
}

pub(super) use queue::{check_capacity, restore_pending};
pub(super) use registry::source_changed;
