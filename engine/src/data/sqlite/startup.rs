//! Publish a complete new profile without ever opening the destination with
//! CREATE. On POSIX, only SQLite holds a live descriptor while initializing.
use super::{SqliteLibrary, db_error};
use crate::data::ownership;
use rusqlite::{Connection, OpenFlags};
use std::{io::ErrorKind, path::Path};

const STORAGE: &str = "profile.storage";
const DAMAGED: &str = "profile.damaged";

fn existing(path: &Path) -> Result<Connection, String> {
    // Resolve the containing directory on systems with a symlinked temp root
    // without following an alias at the final database component.
    #[cfg(unix)]
    let path = folder(path)
        .canonicalize()
        .map_err(|_| STORAGE)?
        .join(path.file_name().ok_or(STORAGE)?);
    Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX
            | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )
    .map_err(|_| STORAGE.into())
}

fn folder(path: &Path) -> &Path {
    path.parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."))
}

pub(super) fn profile(db: &str, allow_create: bool) -> Result<Connection, String> {
    let path = Path::new(db);
    let mut info = ownership::database_files(path)?;
    if info.is_none() && allow_create {
        // Another first opener may win. Validate its published file in exactly
        // the same way as any existing library before allowing a write.
        create(db)?;
        info = ownership::database_files(path)?;
    }
    if info.is_none_or(|file| file.len() == 0) {
        return Err(DAMAGED.into());
    }
    existing(path)
}

pub(in crate::data) fn create(db: &str) -> Result<bool, String> {
    publish(Path::new(db), |conn| {
        SqliteLibrary::configure(conn, db, true)
    })
}

// A reservation starts empty in a private directory. Require the same file
// without sidecars both before initialization and after the last close.
fn staged_len(path: &Path, initial: &std::fs::Metadata) -> Result<u64, String> {
    if folder(path)
        .read_dir()
        .map_err(|_| STORAGE)?
        .take(2)
        .count()
        != 1
        || initial.len() != 0
    {
        return Err(STORAGE.into());
    }
    let current = ownership::database_metadata(path).map_err(|_| STORAGE)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if (initial.dev(), initial.ino()) != (current.dev(), current.ino()) {
            return Err("profile.unsafe".into());
        }
    }
    Ok(current.len())
}

pub(in crate::data) fn publish(
    path: &Path,
    initialize: impl FnOnce(&mut Connection) -> Result<(), String>,
) -> Result<bool, String> {
    let root = folder(path);
    let mut builder = tempfile::Builder::new();
    builder.prefix(".nextreader-init-");
    #[cfg(unix)]
    {
        use std::{fs::Permissions, os::unix::fs::PermissionsExt};
        builder.permissions(Permissions::from_mode(0o700));
    }
    // A private sibling directory also owns any journals left by an interrupted
    // initialization.
    let stage = builder.tempdir_in(root).map_err(|_| STORAGE)?;
    let (reserved, file) = tempfile::Builder::new()
        .make_in(stage.path(), |name| {
            let mut options = std::fs::OpenOptions::new();
            options.read(true).write(true).create_new(true);
            #[cfg(windows)]
            {
                use std::os::windows::fs::OpenOptionsExt;
                use windows_sys::Win32::Storage::FileSystem::{FILE_SHARE_READ, FILE_SHARE_WRITE};
                // Deny deletion or redirection through initialization.
                options.share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE);
            }
            ownership::open_single(name, &mut options)
        })
        .map_err(|_| STORAGE)?
        .into_parts();
    let initial = reserved.metadata().map_err(|_| STORAGE)?;
    #[cfg(not(windows))]
    drop(reserved);
    let mut conn = existing(&file)?;
    if staged_len(&file, &initial)? != 0 {
        return Err(DAMAGED.into());
    }
    initialize(&mut conn)?;
    let (busy, log, copied) = conn
        .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, i64>(2)?,
            ))
        })
        .map_err(db_error)?;
    if busy != 0 || log != copied {
        return Err(STORAGE.into());
    }
    conn.close().map_err(|_| STORAGE)?;
    // No WAL, rollback journal or shared-memory file may be needed after the
    // rename. SQLite closes and removes its journal on last normal close.
    if staged_len(&file, &initial)? == 0 {
        return Err(STORAGE.into());
    }
    if ownership::database_files(path)?.is_some() {
        return Ok(false);
    }
    #[cfg(windows)]
    drop(reserved);
    match file.persist_noclobber(path) {
        Ok(()) => {
            #[cfg(unix)]
            std::fs::File::open(root)
                .and_then(|f| f.sync_all())
                .map_err(|_| STORAGE)?;
            Ok(true)
        }
        Err(error) if error.error.kind() == ErrorKind::AlreadyExists => Ok(false),
        Err(_) => Err(STORAGE.into()),
    }
}

#[cfg(test)]
mod tests;
