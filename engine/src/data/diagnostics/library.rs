use super::{LIMIT, UNAVAILABLE};
use crate::{
    data::sqlite::SCHEMA_VERSION,
    domain::diagnostics::{LibraryDiagnosticCounts, LibraryDiagnostics, LibraryHealth},
};
use rusqlite::{Connection, ErrorCode, InterruptHandle, OpenFlags};
use std::{
    fs, io,
    sync::{Arc, Mutex, OnceLock, mpsc},
    time::{Duration, Instant},
};

const BUDGET: Duration = Duration::from_secs(3);
// SQLite quick_check uses a page bitmap. Bound it to approximately 16 MiB.
const MAX_CHECK_PAGES: u32 = 128 * 1024 * 1024;
static ACTIVE: Mutex<u8> = Mutex::new(0);

/// A stuck filesystem must not consume an unbounded number of workers.
struct Slot(&'static Mutex<u8>);
impl Slot {
    fn claim(pool: &'static Mutex<u8>) -> Option<Self> {
        let mut active = pool.lock().ok()?;
        if *active >= 2 {
            return None;
        }
        *active += 1;
        Some(Self(pool))
    }
}
impl Drop for Slot {
    fn drop(&mut self) {
        if let Ok(mut active) = self.0.lock() {
            *active -= 1;
        }
    }
}

fn incomplete(status: LibraryHealth, schema_version: u32) -> LibraryDiagnostics {
    LibraryDiagnostics {
        status,
        schema_version,
        counts: None,
    }
}

fn unavailable(error: rusqlite::Error) -> LibraryDiagnostics {
    // Never return SQLite text: it can include a private path or a failed
    // constraint containing schema data.
    let status = match error.sqlite_error_code() {
        Some(ErrorCode::DatabaseBusy | ErrorCode::DatabaseLocked) => LibraryHealth::Busy,
        Some(ErrorCode::OperationInterrupted) => LibraryHealth::TimedOut,
        Some(ErrorCode::DatabaseCorrupt | ErrorCode::NotADatabase) => LibraryHealth::Damaged,
        Some(ErrorCode::SchemaChanged) => LibraryHealth::Inconsistent,
        _ => LibraryHealth::Unavailable,
    };
    incomplete(status, 0)
}

fn counts(conn: &Connection) -> rusqlite::Result<LibraryDiagnosticCounts> {
    // Use covering indexes for chapter flags so counts never load book text.
    conn.query_row(
        "SELECT (SELECT count(*) FROM books),
                (SELECT count(*) FROM linked_books),
                (SELECT count(*) FROM chapters),
                (SELECT count(*) FROM chapters INDEXED BY offline_chapters WHERE available=1),
                (SELECT count(*) FROM chapters INDEXED BY chapter_read_flags WHERE was_read=0),
                (SELECT count(*) FROM categories),
                (SELECT count(*) FROM download_jobs)",
        [],
        |row| {
            Ok(LibraryDiagnosticCounts {
                books: row.get(0)?,
                linked_books: row.get(1)?,
                chapters: row.get(2)?,
                downloaded_chapters: row.get(3)?,
                unread_chapters: row.get(4)?,
                categories: row.get(5)?,
                queued_downloads: row.get(6)?,
            })
        },
    )
}

fn integrity(conn: &Connection, deadline: Instant) -> rusqlite::Result<LibraryHealth> {
    let pages: u32 = conn.query_row("PRAGMA page_count", [], |row| row.get(0))?;
    if pages > MAX_CHECK_PAGES {
        return Ok(LibraryHealth::Unavailable);
    }
    if Instant::now() >= deadline {
        return Ok(LibraryHealth::TimedOut);
    }
    let ok = conn.query_row("PRAGMA quick_check(1)", [], |row| {
        Ok(row.get_ref(0)?.as_str() == Ok("ok"))
    })?;
    if !ok {
        return Ok(LibraryHealth::Damaged);
    }
    if Instant::now() >= deadline {
        return Ok(LibraryHealth::TimedOut);
    }
    if conn.prepare("PRAGMA foreign_key_check")?.exists([])? {
        return Ok(LibraryHealth::Inconsistent);
    }
    if Instant::now() >= deadline {
        return Ok(LibraryHealth::TimedOut);
    }
    // Read-only SQLite may omit CHECK expressions. Confirm the position and
    // chapter counts explicitly. Unavailable linked chapters still count.
    let invalid = conn
        .prepare(
            "SELECT 1 FROM books b
             WHERE b.chapter_count < 1 OR b.chapter NOT BETWEEN 0 AND b.chapter_count-1
                OR b.progress NOT BETWEEN 0 AND 1
                OR b.chapter_count <> (SELECT count(*) FROM chapters c WHERE c.book_id=b.id)
                OR EXISTS (SELECT 1 FROM chapters c
                    WHERE c.book_id=b.id AND c.ordinal NOT BETWEEN 0 AND b.chapter_count-1)
             LIMIT 1",
        )?
        .exists([])?;
    Ok(if invalid {
        LibraryHealth::Inconsistent
    } else {
        LibraryHealth::Healthy
    })
}

pub(super) fn protect(conn: &Connection) -> rusqlite::Result<()> {
    conn.busy_timeout(Duration::from_millis(100))?;
    conn.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA cache_size=-512;")?;
    Ok(())
}

fn inspect(
    db: &str,
    check: bool,
    deadline: Instant,
    interrupt: &OnceLock<InterruptHandle>,
) -> rusqlite::Result<LibraryDiagnostics> {
    let metadata = match fs::metadata(db) {
        Ok(value) if value.is_file() => value,
        Err(error) if error.kind() == io::ErrorKind::NotFound => {
            return Ok(incomplete(LibraryHealth::Missing, 0));
        }
        _ => return Ok(incomplete(LibraryHealth::Unavailable, 0)),
    };
    if metadata.len() == 0 {
        return Ok(incomplete(LibraryHealth::Damaged, 0));
    }
    // No CREATE, URI interpretation, recovery write or app migration.
    let mut conn = Connection::open_with_flags(
        db,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    let _ = interrupt.set(conn.get_interrupt_handle());
    if Instant::now() >= deadline {
        return Ok(incomplete(LibraryHealth::TimedOut, 0));
    }
    protect(&conn)?;
    let tx = conn.transaction()?;
    let version: u32 = tx.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if version != SCHEMA_VERSION {
        return Ok(incomplete(
            match version {
                0 => LibraryHealth::Inconsistent,
                n if n < SCHEMA_VERSION => LibraryHealth::NeedsUpgrade,
                _ => LibraryHealth::NewerSchema,
            },
            version,
        ));
    }
    let complete: bool = tx.query_row(
        "SELECT count(*)=5 FROM sqlite_schema WHERE type='table'
            AND name IN ('books','linked_books','chapters','categories','download_jobs')",
        [],
        |row| row.get(0),
    )?;
    if !complete {
        return Ok(incomplete(LibraryHealth::Inconsistent, version));
    }
    let status = if check {
        integrity(&tx, deadline)?
    } else {
        LibraryHealth::Counted
    };
    if !matches!(status, LibraryHealth::Healthy | LibraryHealth::Counted) {
        return Ok(incomplete(status, version));
    }
    if Instant::now() >= deadline {
        return Ok(incomplete(LibraryHealth::TimedOut, version));
    }
    let counts = counts(&tx)?;
    tx.rollback()?;
    Ok(LibraryDiagnostics {
        status,
        schema_version: version,
        counts: Some(counts),
    })
}

pub fn library_diagnostics(db: &str, check_integrity: bool) -> Result<LibraryDiagnostics, String> {
    run(db, check_integrity, BUDGET)
}

fn run(db: &str, check: bool, budget: Duration) -> Result<LibraryDiagnostics, String> {
    match bounded_probe(&ACTIVE, db, budget, move |path, deadline, control| {
        Ok(inspect(path, check, deadline, control).unwrap_or_else(unavailable))
    }) {
        Err(code) if code == BUSY => Ok(incomplete(LibraryHealth::Busy, 0)),
        Err(code) if code == TIMEOUT => Ok(incomplete(LibraryHealth::TimedOut, 0)),
        result => result,
    }
}

pub(super) const BUSY: &str = "diagnostics.busy";
pub(super) const TIMEOUT: &str = "diagnostics.timeout";

pub(super) fn bounded_probe<T: Send + 'static>(
    pool: &'static Mutex<u8>,
    db: &str,
    budget: Duration,
    probe: impl FnOnce(&str, Instant, &OnceLock<InterruptHandle>) -> Result<T, String> + Send + 'static,
) -> Result<T, String> {
    if db.len() > 32 * 1024 {
        return Err(LIMIT.into());
    }
    let slot = Slot::claim(pool).ok_or(BUSY)?;
    let deadline = Instant::now() + budget;
    let interrupt = Arc::new(OnceLock::new());
    let control = interrupt.clone();
    let (send, recv) = mpsc::sync_channel(1);
    let path = db.to_owned();
    std::thread::Builder::new()
        .name("library-diagnostics".into())
        .spawn(move || {
            let report = probe(&path, deadline, &control);
            drop(slot);
            let _ = send.send(report);
        })
        .map_err(|_| UNAVAILABLE)?;
    // A filesystem read may itself block. Return at the deadline, interrupt
    // SQLite if opened, and keep the worker slot until the read unwinds.
    match recv.recv_timeout(deadline.saturating_duration_since(Instant::now())) {
        Ok(report) => report,
        Err(mpsc::RecvTimeoutError::Disconnected) => Err(UNAVAILABLE.into()),
        Err(mpsc::RecvTimeoutError::Timeout) => {
            if let Some(handle) = interrupt.get() {
                handle.interrupt();
            }
            Err(TIMEOUT.into())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounded_workers_report_busy_or_timeout_without_changing_user_version() {
        let dir = tempfile::tempdir().expect("library");
        let db = dir.path().join("offline.sqlite").display().to_string();
        let db_handle = Connection::open(&db).expect("fixture");
        db_handle
            .execute_batch("PRAGMA user_version=1; BEGIN EXCLUSIVE;")
            .expect("lock");
        let guards = [
            Slot::claim(&ACTIVE).expect("slot"),
            Slot::claim(&ACTIVE).expect("slot"),
        ];
        assert_eq!(
            library_diagnostics(&db, true).expect("saturated").status,
            LibraryHealth::Busy
        );
        drop(guards);
        assert_eq!(
            library_diagnostics(&db, true).expect("lock").status,
            LibraryHealth::Busy
        );
        assert_eq!(
            run(&db, true, Duration::ZERO).expect("deadline").status,
            LibraryHealth::TimedOut
        );
        db_handle.execute_batch("ROLLBACK;").expect("release");
        assert_eq!(
            library_diagnostics(&db, true).expect("retry").status,
            LibraryHealth::NeedsUpgrade
        );
    }
}
