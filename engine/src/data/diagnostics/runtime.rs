//! Aggregate persisted work and managed storage. No queue owner, source
//! session, settings file, chapter, translation or provider response is read.
#[cfg(test)]
mod tests;

use super::{
    LIMIT, UNAVAILABLE,
    library::{BUSY, TIMEOUT, bounded_probe, protect},
};
use crate::{
    data::{ownership, sqlite::SCHEMA_VERSION},
    domain::{
        diagnostics::RuntimeDiagnostics,
        downloads::{MAX_JOBS, MAX_PENDING},
    },
};
use nextreader_source_host::repository::is_valid_source_id;
use rusqlite::{Connection, ErrorCode, InterruptHandle, OpenFlags};
use std::{
    fs, io,
    path::Path,
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};

const BUDGET: Duration = Duration::from_secs(2);
const MAX_STATE_ENTRIES: usize = 2048;
const MISSING: &str = "diagnostics.missing";
const DAMAGED: &str = "diagnostics.damaged";
const SCHEMA: &str = "diagnostics.schema";
static ACTIVE: Mutex<u8> = Mutex::new(0);

pub fn runtime_diagnostics(db: &str) -> Result<RuntimeDiagnostics, String> {
    run(db, BUDGET, &ACTIVE)
}

fn run(
    db: &str,
    budget: Duration,
    slots: &'static Mutex<u8>,
) -> Result<RuntimeDiagnostics, String> {
    bounded_probe(slots, db, budget, |db, deadline, interrupt| {
        inspect(db, deadline, interrupt).map_err(String::from)
    })
}

fn sqlite_error(error: rusqlite::Error) -> &'static str {
    match error.sqlite_error_code() {
        Some(ErrorCode::DatabaseBusy | ErrorCode::DatabaseLocked) => BUSY,
        Some(ErrorCode::OperationInterrupted) => TIMEOUT,
        Some(ErrorCode::DatabaseCorrupt | ErrorCode::NotADatabase) => DAMAGED,
        Some(ErrorCode::SchemaChanged) => SCHEMA,
        _ => UNAVAILABLE,
    }
}

fn check(deadline: Instant) -> Result<(), &'static str> {
    if Instant::now() >= deadline {
        Err(TIMEOUT)
    } else {
        Ok(())
    }
}

fn directory(path: &Path) -> io::Result<bool> {
    let meta = path.symlink_metadata()?;
    Ok(meta.is_dir() && !ownership::link(&meta))
}

fn size(path: &Path) -> Result<Option<i64>, &'static str> {
    let meta = match ownership::database_metadata(path) {
        Ok(meta) => meta,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        _ => return Err(UNAVAILABLE),
    };
    i64::try_from(meta.len()).map(Some).map_err(|_| LIMIT)
}

fn inspect(
    db: &str,
    deadline: Instant,
    interrupt: &OnceLock<InterruptHandle>,
) -> Result<RuntimeDiagnostics, &'static str> {
    check(deadline)?;
    // Anchor above the profile so neither its directory nor the database
    // itself can become a permitted alias. All sizes and cache reads use
    // the same path that SQLite validates.
    #[cfg(unix)]
    let anchored = {
        let file = Path::new(db);
        let name = file.file_name().ok_or(UNAVAILABLE)?;
        match file.parent().filter(|root| root.file_name().is_some()) {
            Some(root) => ownership::anchored_entry(root).map(|p| p.join(name)),
            None => ownership::anchored_entry(file),
        }
        .map_err(|e| {
            if e.kind() == io::ErrorKind::NotFound {
                MISSING
            } else {
                UNAVAILABLE
            }
        })?
    };
    #[cfg(unix)]
    let db = anchored.to_str().ok_or(UNAVAILABLE)?;
    let path = Path::new(db);
    let root = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    match directory(root) {
        Ok(true) => (),
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Err(MISSING),
        _ => return Err(UNAVAILABLE),
    }
    let database_bytes = size(path)?.ok_or(MISSING)?;
    if database_bytes == 0 {
        return Err(DAMAGED);
    }
    let wal_bytes = size(Path::new(&format!("{db}-wal")))?.unwrap_or_default();
    for suffix in ["-shm", "-journal"] {
        let _ = size(Path::new(&format!("{db}{suffix}")))?;
    }
    check(deadline)?;
    let mut conn = Connection::open_with_flags(
        db,
        OpenFlags::SQLITE_OPEN_READ_ONLY
            | OpenFlags::SQLITE_OPEN_NO_MUTEX
            | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )
    .map_err(sqlite_error)?;
    let _ = interrupt.set(conn.get_interrupt_handle());
    check(deadline)?;
    protect(&conn).map_err(sqlite_error)?;
    let tx = conn.transaction().map_err(sqlite_error)?;
    let version: u32 = tx
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .map_err(sqlite_error)?;
    if version != SCHEMA_VERSION {
        return Err(if version == 0 { DAMAGED } else { SCHEMA });
    }
    let tables: bool = tx
        .query_row(
            "SELECT count(*)=4 FROM sqlite_schema WHERE type='table' AND rootpage>0
         AND name IN ('download_jobs','download_pending','translation_queue','translation_jobs')",
            [],
            |row| row.get(0),
        )
        .map_err(sqlite_error)?;
    if !tables {
        return Err(DAMAGED);
    }
    check(deadline)?;
    let mut result = RuntimeDiagnostics {
        database_bytes,
        wal_bytes,
        ..RuntimeDiagnostics::default()
    };
    (
        result.queued_downloads,
        result.paused_downloads,
        result.failed_downloads,
    ) = downloads(&tx, false)?;
    check(deadline)?;
    (
        result.queued_chapters,
        result.paused_chapters,
        result.failed_chapters,
    ) = downloads(&tx, true)?;
    check(deadline)?;
    translations(&tx, &mut result)?;
    tx.rollback().map_err(sqlite_error)?;
    drop(conn);
    cache(root, &mut result, MAX_STATE_ENTRIES, deadline)?;
    check(deadline)?;
    Ok(result)
}

fn downloads(conn: &Connection, pending: bool) -> Result<(i64, i64, i64), &'static str> {
    // Bound the input to each aggregate. A LEFT JOIN preserves unknown
    // or orphaned pending rows so they cannot disappear from the total.
    let (source, limit) = if pending {
        (
            "download_pending p LEFT JOIN download_jobs j ON j.book_id=p.book_id",
            MAX_PENDING,
        )
    } else {
        ("download_jobs j", MAX_JOBS)
    };
    let sql = format!(
        "SELECT count(*), count(*) FILTER(WHERE state='queued'),
                count(*) FILTER(WHERE state='paused'), count(*) FILTER(WHERE state='failed')
         FROM (SELECT j.state FROM {source} LIMIT ?1)"
    );
    let (all, queued, paused, failed): (i64, i64, i64, i64) = conn
        .query_row(&sql, [limit as i64 + 1], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })
        .map_err(sqlite_error)?;
    if all > limit as i64 {
        return Err(LIMIT);
    }
    if all != queued + paused + failed {
        return Err(DAMAGED);
    }
    Ok((queued, paused, failed))
}

fn translations(conn: &Connection, output: &mut RuntimeDiagnostics) -> Result<(), &'static str> {
    // Use the diagnostic job budget as an upper bound for both job tables.
    // The translation owner enforces its own smaller submission limit.
    let all: i64 = conn
        .query_row(
            "SELECT count(*), count(*) FILTER(WHERE status='queued'),
                count(*) FILTER(WHERE status='running'), count(*) FILTER(WHERE status='completed'),
                count(*) FILTER(WHERE status='failed'), count(*) FILTER(WHERE status='cancelled')
         FROM (SELECT status FROM translation_jobs LIMIT ?1)",
            [MAX_JOBS as i64 + 1],
            |row| {
                output.queued_translations = row.get(1)?;
                output.running_translations = row.get(2)?;
                output.completed_translations = row.get(3)?;
                output.failed_translations = row.get(4)?;
                output.cancelled_translations = row.get(5)?;
                row.get(0)
            },
        )
        .map_err(sqlite_error)?;
    if all > MAX_JOBS as i64 {
        return Err(LIMIT);
    }
    if all
        != output.queued_translations
            + output.running_translations
            + output.completed_translations
            + output.failed_translations
            + output.cancelled_translations
    {
        return Err(DAMAGED);
    }
    output.translations_paused = match conn
        .query_row(
            "SELECT paused FROM translation_queue WHERE singleton=1",
            [],
            |row| row.get::<_, i64>(0),
        )
        .map_err(sqlite_error)?
    {
        0 => false,
        1 => true,
        _ => return Err(DAMAGED),
    };
    Ok(())
}

fn cache(
    root: &Path,
    output: &mut RuntimeDiagnostics,
    limit: usize,
    deadline: Instant,
) -> Result<(), &'static str> {
    let mut folder = root.to_owned();
    for part in ["wasm_sources", "state"] {
        check(deadline)?;
        folder.push(part);
        match directory(&folder) {
            Ok(true) => (),
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
            _ => {
                output.source_cache_truncated = true;
                return Ok(());
            }
        }
    }
    let Ok(entries) = fs::read_dir(folder) else {
        output.source_cache_truncated = true;
        return Ok(());
    };
    for (index, entry) in entries.enumerate() {
        check(deadline)?;
        if index >= limit {
            output.source_cache_truncated = true;
            break;
        }
        let Ok(entry) = entry else {
            output.source_cache_truncated = true;
            continue;
        };
        if !entry
            .file_name()
            .to_str()
            .and_then(|name| name.strip_suffix(".http_cache.json"))
            .is_some_and(is_valid_source_id)
        {
            continue;
        }
        let Ok(Some(bytes)) = size(&entry.path()) else {
            output.source_cache_truncated = true;
            continue;
        };
        output.source_cache_bytes = output.source_cache_bytes.checked_add(bytes).ok_or(LIMIT)?;
        output.source_cache_files += 1;
    }
    Ok(())
}
