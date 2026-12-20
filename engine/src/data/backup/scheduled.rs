//! Android scheduling must never run the regular library opener, migrations
//! or device preference imports. Return a rewound anonymous file only after
//! releasing the SQLite snapshot. No provider owns a live database cursor.
use super::{db_error, write_archive};
use crate::data::{ownership, sqlite::SCHEMA_VERSION};
use rusqlite::{Connection, OpenFlags};
use std::fs::File;
use std::io::{self, ErrorKind, Seek, Write};
use std::path::Path;
use std::time::{Duration, Instant};

#[cfg(target_os = "android")]
mod android;
#[cfg(test)]
mod tests;

const STOPPED: &str = "backup.stopped";

struct Output<F> {
    file: File,
    check: F,
    next: Instant,
}

impl<F: FnMut() -> bool> Write for Output<F> {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        let now = Instant::now();
        if now >= self.next {
            if !(self.check)() {
                return Err(io::Error::other(STOPPED));
            }
            self.next = now + Duration::from_millis(250);
        }
        self.file.write(data)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.file.flush()
    }
}

pub(super) fn snapshot(
    root: &Path,
    include_covers: bool,
    mut proceed: impl FnMut() -> bool,
) -> Result<File, String> {
    let dir = root.symlink_metadata().map_err(|_| STOPPED)?;
    if !root.is_absolute() || !dir.is_dir() || ownership::link(&dir) || !proceed() {
        return Err(STOPPED.into());
    }
    let db = root.join("library.sqlite3");
    if ownership::database_metadata(&db)
        .map_err(|_| STOPPED)?
        .len()
        == 0
    {
        return Err(STOPPED.into());
    }
    // Missing libraries must not acquire a new lock file. Recheck the
    // database and journals under the lease before opening the snapshot.
    let _profile = ownership::shared(root).map_err(|_| STOPPED)?;
    if ownership::database_files(&db)
        .map_err(|_| STOPPED)?
        .is_none_or(|file| file.len() == 0)
    {
        return Err(STOPPED.into());
    }
    let mut conn = Connection::open_with_flags(
        db,
        OpenFlags::SQLITE_OPEN_READ_ONLY
            | OpenFlags::SQLITE_OPEN_NO_MUTEX
            | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )
    .map_err(db_error)?;
    conn.busy_timeout(Duration::from_millis(300))
        .map_err(db_error)?;
    conn.execute_batch("PRAGMA query_only=ON; PRAGMA trusted_schema=OFF;")
        .map_err(db_error)?;
    let tx = conn.transaction().map_err(db_error)?;
    let version: u32 = tx
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .map_err(db_error)?;
    if version != SCHEMA_VERSION {
        return Err(STOPPED.into());
    }
    // A user must first finish any outstanding legacy translation import
    // in the foreground. Never emit an incomplete unattended archive.
    if !matches!(
        root.join("translations").symlink_metadata(),
        Err(error) if error.kind() == ErrorKind::NotFound
    ) && !tx
        .query_row("SELECT EXISTS(SELECT 1 FROM translation_import)", [], |r| {
            r.get::<_, bool>(0)
        })
        .map_err(db_error)?
    {
        return Err(STOPPED.into());
    }
    let writer = Output {
        file: tempfile::tempfile_in(root).map_err(|_| STOPPED)?,
        check: &mut proceed,
        next: Instant::now(),
    };
    let mut archive = write_archive(tx, writer, include_covers)?.file;
    if !proceed() {
        return Err(STOPPED.into());
    }
    archive.rewind().map_err(|_| STOPPED)?;
    Ok(archive)
}
