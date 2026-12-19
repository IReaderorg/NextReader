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
    #[cfg(not(unix))]
    {
        // A Windows WAL checkpoint can unlink a journal between opening
        // its handle and checking the link count. Only a fresh lookup which
        // proves the entry absent may turn a failed check into NotFound.
        match open_single(path, OpenOptions::new().read(true)) {
            Ok(file) => file.metadata(),
            Err(error) if error.kind() == io::ErrorKind::PermissionDenied => {
                match path.symlink_metadata() {
                    Err(missing) if missing.kind() == io::ErrorKind::NotFound => Err(missing),
                    _ => Err(error),
                }
            }
            Err(error) => Err(error),
        }
    }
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

pub(super) fn database(path: &str) -> Result<Option<Arc<File>>, String> {
    let db = Path::new(path);
    if db.file_name().and_then(|s| s.to_str()) != Some("library.sqlite3") {
        return Ok(None);
    }
    let root = db
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    shared(root).map(Some)
}
