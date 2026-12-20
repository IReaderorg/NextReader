//! Cross-process ownership of a desktop profile. SQLite still serializes
//! application transactions. A CLI writer or a profile reset must first
//! exclude every live app, server, worker and cached connection.
use std::{
    collections::HashMap,
    fs::{self, File, Metadata, OpenOptions},
    io,
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, Mutex, Weak},
};

const BUSY: &str = "profile.busy";
const STORAGE: &str = "profile.storage";
const UNSAFE: &str = "profile.unsafe";
type Active = HashMap<PathBuf, Weak<File>>;
static ACTIVE: LazyLock<Mutex<Active>> = LazyLock::new(Mutex::default);

pub fn link(meta: &Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const REPARSE_POINT: u32 = 0x400;
        if meta.file_attributes() & REPARSE_POINT != 0 {
            return true;
        }
    }
    meta.is_symlink()
}

/// SQLite NOFOLLOW checks the entire Unix path. Resolve ancestors without
/// following the entry the caller still needs to validate.
#[cfg(unix)]
pub(super) fn anchored_entry(path: &Path) -> io::Result<PathBuf> {
    let name = path.file_name().ok_or(io::ErrorKind::InvalidInput)?;
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    Ok(parent.canonicalize()?.join(name))
}

/// Open regular files without following a final symlink or blocking on a FIFO.
/// The caller controls the parent directory and validates its ownership.
pub fn open_guarded(path: &Path, options: &mut OpenOptions) -> io::Result<File> {
    let validate = |meta: &Metadata| {
        if link(meta) || !meta.is_file() {
            return Err(io::Error::from(io::ErrorKind::PermissionDenied));
        }
        Ok(())
    };
    match path.symlink_metadata() {
        Ok(meta) => validate(&meta)?,
        Err(error) if error.kind() == io::ErrorKind::NotFound => (),
        Err(error) => return Err(error),
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options
            .mode(0o600)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        const OPEN_REPARSE_POINT: u32 = 0x00200000;
        options.custom_flags(OPEN_REPARSE_POINT);
    }
    let file = options.open(path)?;
    validate(&file.metadata()?)?;
    Ok(file)
}

/// Lock, transfer and control records must not alias an unrelated file.
/// Use non-truncating options and validate the opened handle before writing.
pub fn open_single(path: &Path, options: &mut OpenOptions) -> io::Result<File> {
    let file = open_guarded(path, options)?;
    #[cfg(unix)]
    let single = {
        use std::os::unix::fs::MetadataExt;
        file.metadata()?.nlink() == 1
    };
    #[cfg(windows)]
    let single = {
        use std::os::windows::io::AsRawHandle;
        use windows_sys::Win32::Storage::FileSystem::{
            BY_HANDLE_FILE_INFORMATION, GetFileInformationByHandle,
        };
        let mut info = BY_HANDLE_FILE_INFORMATION::default();
        // SAFETY: file owns the handle for the duration of this synchronous
        // call and info is an initialized, writable Win32 file information block.
        if unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) } == 0 {
            return Err(io::Error::last_os_error());
        }
        info.nNumberOfLinks == 1
    };
    #[cfg(not(any(windows, unix)))]
    let single = false;
    if !single {
        return Err(io::Error::from(io::ErrorKind::PermissionDenied));
    }
    Ok(file)
}

#[cfg(windows)]
fn metadata_handle(path: &Path) -> io::Result<File> {
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Storage::FileSystem::FILE_READ_ATTRIBUTES;
    // Admission needs file identity and attributes only. Requesting content
    // access here can repeatedly stall on a recently written SQLite WAL.
    open_single(path, OpenOptions::new().access_mode(FILE_READ_ATTRIBUTES))
}

/// Check a database or journal entry without disturbing a running SQLite
/// transaction. On POSIX closing even an unrelated descriptor for the same
/// inode releases this process's advisory locks.
pub fn database_metadata(path: &Path) -> io::Result<Metadata> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let meta = path.symlink_metadata()?;
        if !meta.is_file() || link(&meta) || meta.nlink() != 1 {
            return Err(io::Error::from(io::ErrorKind::PermissionDenied));
        }
        Ok(meta)
    }
    #[cfg(not(any(windows, unix)))]
    {
        open_single(path, OpenOptions::new().read(true))?.metadata()
    }
    #[cfg(windows)]
    {
        use windows_sys::Win32::Foundation::{ERROR_LOCK_VIOLATION, ERROR_SHARING_VIOLATION};
        // SQLite can retire and recreate a Windows sidecar between opening
        // its handle and checking the link count. Retry the full guarded
        // lookup, never treating a failed handle check alone as absence.
        for delay in [0, 1, 2, 4] {
            match metadata_handle(path) {
                Ok(file) => return file.metadata(),
                Err(error)
                    if error.kind() == io::ErrorKind::PermissionDenied
                        || matches!(
                            error.raw_os_error().map(|value| value as u32),
                            Some(ERROR_SHARING_VIOLATION | ERROR_LOCK_VIOLATION)
                        ) =>
                {
                    match path.symlink_metadata() {
                        Err(missing) if missing.kind() == io::ErrorKind::NotFound => {
                            return Err(missing);
                        }
                        Ok(meta) if !meta.is_file() || link(&meta) => return Err(error),
                        _ => {}
                    }
                    if delay == 0 {
                        std::thread::yield_now();
                    } else {
                        std::thread::sleep(std::time::Duration::from_millis(delay));
                    }
                }
                Err(error) => return Err(error),
            }
        }
        open_single(path, OpenOptions::new().read(true))?.metadata()
    }
}

/// Check all members before trusting an existing library or interpreting
/// absence as permission to initialize one. Never discard an orphaned journal.
pub fn database_files(path: &Path) -> Result<Option<Metadata>, String> {
    let entry = |path: &Path| match database_metadata(path) {
        Ok(meta) => Ok(Some(meta)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) if error.kind() == io::ErrorKind::PermissionDenied => Err(UNSAFE),
        Err(_) => Err(STORAGE),
    };
    let mut database = entry(path)?;
    for suffix in ["-journal", "-wal", "-shm"] {
        let mut sidecar = path.as_os_str().to_owned();
        sidecar.push(suffix);
        if entry(Path::new(&sidecar))?.is_some() && database.is_none() {
            // A concurrent first open may have published a complete database
            // and begun a transaction since the initial metadata lookup.
            database = Some(entry(path)?.ok_or("profile.damaged")?);
        }
    }
    Ok(database)
}

fn lock_file(root: &Path) -> Result<File, String> {
    let meta = root.symlink_metadata().map_err(|_| STORAGE)?;
    if !meta.is_dir() || link(&meta) {
        return Err(UNSAFE.into());
    }
    open_single(
        &root.join(".nextreader.lock"),
        OpenOptions::new().read(true).write(true).create(true),
    )
    .map_err(|e| {
        if e.kind() == io::ErrorKind::PermissionDenied {
            UNSAFE.into()
        } else {
            STORAGE.into()
        }
    })
}

pub fn exclusive(root: &Path) -> Result<File, String> {
    let file = lock_file(root)?;
    file.try_lock().map_err(|_| BUSY)?;
    Ok(file)
}

/// Let all worker threads in the same process borrow the owner's descriptor.
/// Weak entries cannot pin a directory after its last connection closes.
fn acquire(root: &Path, writer: bool) -> Result<Arc<File>, String> {
    let root = fs::canonicalize(root).map_err(|_| STORAGE)?;
    let mut active = ACTIVE.lock().map_err(|_| STORAGE)?;
    if let Some(owner) = active.get(&root).and_then(Weak::upgrade) {
        return if writer { Err(BUSY.into()) } else { Ok(owner) };
    }
    active.retain(|_, file| file.strong_count() > 0);
    let file = if writer {
        exclusive(&root)?
    } else {
        let file = lock_file(&root)?;
        file.try_lock_shared().map_err(|_| BUSY)?;
        file
    };
    let owner = Arc::new(file);
    active.insert(root, Arc::downgrade(&owner));
    Ok(owner)
}

pub fn claim(root: &Path) -> Result<Arc<File>, String> {
    acquire(root, true)
}

pub fn shared(root: &Path) -> Result<Arc<File>, String> {
    acquire(root, false)
}

pub(super) fn is_profile(db: &Path) -> bool {
    db.file_name()
        .is_some_and(|name| name.eq_ignore_ascii_case("library.sqlite3"))
}

pub(super) fn database(path: &str) -> Result<Option<Arc<File>>, String> {
    let db = Path::new(path);
    if !is_profile(db) {
        return Ok(None);
    }
    let root = db
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    shared(root).map(Some)
}

#[cfg(all(test, windows))]
#[test]
fn metadata_admission_does_not_open_database_contents_for_reading() {
    use std::io::Read;
    let dir = tempfile::tempdir().expect("private directory");
    let file = dir.path().join("library.sqlite3-wal");
    fs::write(&file, b"synthetic").expect("synthetic log");
    let mut handle = metadata_handle(&file).expect("metadata handle");
    assert_eq!(handle.metadata().expect("attributes").len(), 9);
    assert_eq!(
        handle.read(&mut [0]).expect_err("no content access").kind(),
        io::ErrorKind::PermissionDenied
    );
}
