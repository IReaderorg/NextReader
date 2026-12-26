//! A destructive clear is not a cache operation. Require an independently
//! selected portable archive and prove that the normal merge can rebuild it.
use super::{BackupSelection, merge_snapshot, read_snapshot, write_snapshot_in};
use crate::{
    data::{
        credentials, downloads,
        restore::{self, Guard},
        sqlite, tracking,
    },
    domain::{hex_digest, storage::LibraryClearReview},
};
use rusqlite::{Connection, TransactionBehavior};
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{self, Write},
    sync::Mutex,
    time::{Duration, Instant},
};

const CHANGED: &str = "libraryClear.changed";
const BACKUP: &str = "libraryClear.backup";
const BUSY: &str = "libraryClear.busy";
const PROTECTED: &str = "libraryClear.protected";
const STORAGE: &str = "libraryClear.storage";
const LIMIT: &str = "libraryClear.limit";

struct Receipt {
    token: String,
    scope: String,
    created: Instant,
}

// Never persist approval. A later review supersedes the earlier one.
static REVIEW: Mutex<Option<Receipt>> = Mutex::new(None);

struct Fingerprint(Sha256);

impl Write for Fingerprint {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        self.0.update(data);
        Ok(data.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn digest(conn: &Connection) -> Result<[u8; 32], String> {
    let sink = write_snapshot_in(
        conn,
        Fingerprint(Sha256::new()),
        BackupSelection::full(true),
    )
    .map_err(|error| {
        if error == super::LIMIT {
            LIMIT
        } else {
            PROTECTED
        }
    })?;
    Ok(sink.0.finalize().into())
}

fn database(error: rusqlite::Error) -> String {
    match error.sqlite_error_code() {
        Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked) => BUSY,
        _ => STORAGE,
    }
    .into()
}

fn blocked(conn: &Connection, db: &str) -> Result<(), String> {
    credentials::require_unlocked(conn).map_err(|_| STORAGE)?;
    let busy: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM tracker_operations WHERE deadline>unixepoch())
             OR EXISTS(SELECT 1 FROM translation_jobs WHERE status='running')
             OR EXISTS(SELECT 1 FROM download_jobs WHERE owner IS NOT NULL)",
            [],
            |r| r.get(0),
        )
        .map_err(database)?;
    if busy {
        return Err(BUSY.into());
    }
    // These records either have no portable representation or refer to local
    // book IDs. They must be resolved by their owner before clearing books.
    let protected: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM migration_undo)
             OR EXISTS(SELECT 1 FROM reading_pending_chapters)
             OR EXISTS(SELECT 1 FROM category_prompts)
             OR EXISTS(SELECT 1 FROM category_recovery)
             OR EXISTS(SELECT 1 FROM shelf_delta)
             OR EXISTS(SELECT 1 FROM download_jobs)
             OR EXISTS(SELECT 1 FROM translation_jobs)
             OR EXISTS(SELECT 1 FROM cloud_changes)
             OR EXISTS(SELECT 1 FROM personal_sync WHERE watch<>0)
             OR EXISTS(SELECT 1 FROM periodic_library)
             OR EXISTS(SELECT 1 FROM pragma_foreign_key_check)",
            [],
            |r| r.get(0),
        )
        .map_err(database)?;
    if protected || tracking::has_links(conn).map_err(|_| PROTECTED)? {
        return Err(PROTECTED.into());
    }
    // Imported metadata is portable only while its owner is local. The
    // archive digest cannot detect loss of a record excluded on both passes.
    if restore::table_exists(conn, "imported_book_details").map_err(database)? {
        let excluded = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM imported_book_details d
                 JOIN books b ON b.id=d.book_id LEFT JOIN linked_books l ON l.book_id=b.id
                 WHERE b.link_revision<>0 OR l.book_id IS NOT NULL)",
                [],
                |r| r.get::<_, bool>(0),
            )
            .map_err(database)?
            || restore::table_exists(conn, "legacy_books").map_err(database)?
                && conn
                    .query_row(
                        "SELECT EXISTS(SELECT 1 FROM imported_book_details
                         JOIN legacy_books USING(book_id))",
                        [],
                        |r| r.get::<_, bool>(0),
                    )
                    .map_err(database)?;
        if excluded {
            return Err(PROTECTED.into());
        }
    }
    let imported: bool = conn
        .query_row("SELECT EXISTS(SELECT 1 FROM translation_import)", [], |r| {
            r.get(0)
        })
        .map_err(database)?;
    if !imported {
        let legacy = std::path::Path::new(db).with_file_name("translations");
        if !matches!(legacy.symlink_metadata(), Err(e) if e.kind() == io::ErrorKind::NotFound) {
            return Err(PROTECTED.into());
        }
    }
    Ok(())
}

fn counts(conn: &Connection) -> Result<LibraryClearReview, String> {
    conn.query_row(
        "SELECT (SELECT count(*) FROM books),(SELECT count(*) FROM chapters),
            (SELECT count(*) FROM book_organization WHERE archived=1)",
        [],
        |row| {
            Ok(LibraryClearReview {
                books: row.get(0)?,
                chapters: row.get(1)?,
                archived: row.get(2)?,
                preview_id: String::new(),
            })
        },
    )
    .map_err(database)
}

fn review_scope(conn: &Connection, db: &str, hash: &[u8; 32]) -> Result<String, String> {
    let mut guard = Guard::new(db, hash).map_err(|_| STORAGE)?;
    guard.catalog(conn).map_err(|_| PROTECTED)?;
    // These device-only choices cascade with their books. A portable
    // archive cannot detect changes made while the confirmation is open.
    for (table, sql) in [
        (
            "book_update_policy",
            "SELECT book_id,revision,mode,interval_hours FROM book_update_policy ORDER BY book_id",
        ),
        (
            "image_book_layout",
            "SELECT book_id,version,layout FROM image_book_layout ORDER BY book_id",
        ),
        (
            "dismissed_updates",
            "SELECT book_id,ordinal,added_at FROM dismissed_updates ORDER BY book_id,ordinal",
        ),
    ] {
        guard.scan(conn, table, sql).map_err(|_| PROTECTED)?;
    }
    Ok(guard.finish())
}

pub fn clear_books(
    db: &str,
    file: File,
    preview_id: Option<&str>,
) -> Result<LibraryClearReview, String> {
    let receipt = if let Some(id) = preview_id {
        let mut pending = REVIEW.lock().map_err(|_| STORAGE)?;
        if pending.as_ref().is_none_or(|review| review.token != id) {
            return Err(CHANGED.into());
        }
        pending.take()
    } else {
        None
    };
    let mut hash = Sha256::new();
    let snapshot = read_snapshot(file, &mut hash)
        .map_err(|error| if error == super::LIMIT { LIMIT } else { BACKUP })?;
    let backup: [u8; 32] = hash.finalize().into();
    crate::data::cloud_sync::with_library_clear(db, || {
        downloads::coordinated_edit(db, || {
            // Never create a database or migrate an older profile for this action.
            let reader = restore::preview_library(db).map_err(|_| STORAGE)?;
            if sqlite::schema_version(&reader, false).map_err(|_| STORAGE)?
                != sqlite::SCHEMA_VERSION
            {
                return Err(PROTECTED.into());
            }
            drop(reader);
            let mut library = sqlite::SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
            let tx = library
                .connection()
                .transaction_with_behavior(TransactionBehavior::Immediate)
                .map_err(database)?;
            if !tx
                .query_row("PRAGMA foreign_keys", [], |r| r.get::<_, bool>(0))
                .map_err(database)?
            {
                return Err(PROTECTED.into());
            }
            blocked(&tx, db)?;
            let mut review = counts(&tx)?;
            if digest(&tx)? != backup {
                return Err(if preview_id.is_some() {
                    CHANGED
                } else {
                    BACKUP
                }
                .into());
            }
            let scope = review_scope(&tx, db, &backup)?;
            let Some(receipt) = receipt else {
                let mut random = [0; 32];
                getrandom::fill(&mut random).map_err(|_| STORAGE)?;
                review.preview_id = hex_digest(&random);
                tx.commit().map_err(database)?;
                *REVIEW.lock().map_err(|_| STORAGE)? = Some(Receipt {
                    token: review.preview_id.clone(),
                    scope,
                    created: Instant::now(),
                });
                return Ok(review);
            };
            if receipt.created.elapsed() > Duration::from_secs(600)
                || receipt.scope != scope
                || review.books == 0
            {
                return Err(CHANGED.into());
            }
            review.preview_id = receipt.token;
            // SET NULL would orphan sessions permanently: merge intentionally
            // does not attach already-detached history back to a new book ID.
            tx.execute("DELETE FROM reading_sessions WHERE book_id IS NOT NULL", [])
                .map_err(database)?;
            let removed = tx.execute("DELETE FROM books", []).map_err(database)?;
            if removed != review.books as usize || counts(&tx)?.chapters != 0 {
                return Err(CHANGED.into());
            }
            // Recreate the approved archive inside a disposable savepoint. Never
            // commit a partial or lossy clear, even if a future schema diverges.
            tx.execute_batch("SAVEPOINT library_recovery")
                .map_err(database)?;
            let report = merge_snapshot(&tx, snapshot, true).map_err(|_| PROTECTED)?;
            if report.added != review.books || digest(&tx)? != backup {
                return Err(PROTECTED.into());
            }
            tx.execute_batch("ROLLBACK TO library_recovery; RELEASE library_recovery")
                .map_err(database)?;
            credentials::require_unlocked(&tx).map_err(|_| STORAGE)?;
            tx.commit().map_err(database)?;
            Ok(review)
        })
    })
    .map_err(|error| {
        if error.starts_with("libraryClear.") {
            error
        } else if error == "downloads.busy" {
            BUSY.into()
        } else {
            STORAGE.into()
        }
    })
}
