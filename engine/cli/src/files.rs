//! CLI file handoff. The engine is responsible for decoding the contents.
use crate::{CliError, CliResult};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use omnira_engine::data::ownership;
use std::{
    fs::{File, OpenOptions},
    io::{Read, Write},
    path::Path,
};
use tempfile::NamedTempFile;

pub(crate) fn decode(text: &str) -> CliResult<Vec<u8>> {
    STANDARD.decode(text).map_err(|_| CliError::new("contract"))
}

pub(crate) fn encode(data: &[u8]) -> String {
    STANDARD.encode(data)
}

pub(crate) fn read(path: &Path, limit: u64) -> CliResult<Vec<u8>> {
    let file = ownership::open_guarded(path, OpenOptions::new().read(true))?;
    if file.metadata()?.len() > limit {
        return Err(CliError::new("limit"));
    }
    let mut buffer = Vec::new();
    file.take(limit.saturating_add(1))
        .read_to_end(&mut buffer)?;
    if buffer.len() as u64 > limit {
        return Err(CliError::new("limit"));
    }
    Ok(buffer)
}

pub(crate) fn publish(
    path: &Path,
    write: impl FnOnce(&mut File) -> CliResult<()>,
) -> CliResult<()> {
    write_atomic(path, false, write)
}

pub(crate) fn save(path: &Path, data: &[u8]) -> CliResult<()> {
    publish(path, |file| Ok(file.write_all(data)?))
}

/// Only controlled metadata with an exclusive owner may replace an existing file.
pub(crate) fn replace_owned(path: &Path, data: &[u8]) -> CliResult<()> {
    write_atomic(path, true, |file| Ok(file.write_all(data)?))
}

fn write_atomic(
    path: &Path,
    replace: bool,
    write: impl FnOnce(&mut File) -> CliResult<()>,
) -> CliResult<()> {
    if path.file_name().is_none() {
        return Err(CliError::new("invalid_input"));
    }
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    if let Ok(meta) = path.symlink_metadata() {
        if !replace {
            return Err(CliError::new("conflict"));
        }
        if ownership::link(&meta) || !meta.is_file() {
            return Err(CliError::new("permission"));
        }
    }
    let mut file = NamedTempFile::new_in(parent)?;
    write(file.as_file_mut())?;
    file.as_file_mut().sync_all()?;
    let publication = if replace {
        file.persist(path)
    } else {
        file.persist_noclobber(path)
    };
    #[cfg(windows)]
    let publication = match publication {
        Err(error) if replace => retry_owned(path, error),
        other => other,
    };
    publication.map_err(|error| CliError::io(error.error))?;
    #[cfg(unix)]
    File::open(parent)?.sync_all()?;
    Ok(())
}

// Windows can report access denied while another reader still has the old
// file open. Keep the owner's lease and the same synced replacement. Never
// remove the old file or turn a no-clobber publication into a replacement.
#[cfg(windows)]
fn retry_owned(
    path: &Path,
    mut failed: tempfile::PersistError,
) -> Result<File, tempfile::PersistError> {
    use windows_sys::Win32::Foundation::{
        ERROR_ACCESS_DENIED, ERROR_LOCK_VIOLATION, ERROR_SHARING_VIOLATION,
    };

    for delay in [1, 2, 4, 8, 16, 32] {
        if !matches!(
            failed.error.raw_os_error().map(|code| code as u32),
            Some(ERROR_ACCESS_DENIED | ERROR_SHARING_VIOLATION | ERROR_LOCK_VIOLATION)
        ) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(delay));
        // Close the validation handle before attempting the rename again.
        let current = ownership::open_single(path, OpenOptions::new().read(true))
            .and_then(|file| file.metadata());
        if !current.is_ok_and(|meta| !meta.permissions().readonly()) {
            break;
        }
        match failed.file.persist(path) {
            Ok(file) => return Ok(file),
            Err(error) => failed = error,
        }
    }
    Err(failed)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn failing_publication_retains_existing_files_and_no_partial_output() {
        let dir = tempfile::tempdir().expect("test");
        let target = dir.path().join("archive");
        let failure = publish(&target, |file| {
            file.write_all(b"partial")?;
            Err(CliError::new("interrupted"))
        })
        .expect_err("interrupted");
        assert_eq!(failure.exit(), 130);
        assert_eq!(dir.path().read_dir().expect("files").count(), 0);
        save(&target, b"first").expect("save");
        assert_eq!(save(&target, b"later").expect_err("collision").exit(), 5);
        assert_eq!(read(&target, 4).expect_err("limit").code, "limit");
        assert_eq!(read(&target, 5).expect("unchanged"), b"first");
    }

    #[cfg(windows)]
    fn pinned_reader(path: &Path) -> File {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_SHARE_READ: u32 = 1;
        OpenOptions::new()
            .read(true)
            .share_mode(FILE_SHARE_READ)
            .open(path)
            .expect("reader")
    }

    #[cfg(windows)]
    #[test]
    fn replacement_can_publish_the_same_staged_file_after_a_reader_closes() {
        let dir = tempfile::tempdir().expect("test");
        let target = dir.path().join("archive");
        save(&target, b"old").expect("initial publication");
        let reader = pinned_reader(&target);
        let mut staged = NamedTempFile::new_in(dir.path()).expect("stage");
        staged.write_all(b"new").expect("write");
        staged.as_file().sync_all().expect("sync");
        let blocked = staged
            .persist(&target)
            .expect_err("reader denies replacement");
        assert_eq!(read(&target, 3).expect("prior contents"), b"old");
        drop(reader);
        drop(retry_owned(&target, blocked).expect("publish after release"));
        assert_eq!(read(&target, 3).expect("replacement"), b"new");
        assert_eq!(dir.path().read_dir().expect("files").count(), 1);
    }

    #[cfg(windows)]
    #[test]
    fn replacement_rechecks_ownership_after_a_blocked_rename() {
        let dir = tempfile::tempdir().expect("test");
        let target = dir.path().join("archive");
        save(&target, b"old").expect("initial publication");
        let reader = pinned_reader(&target);
        let staged = NamedTempFile::new_in(dir.path()).expect("stage");
        let blocked = staged
            .persist(&target)
            .expect_err("reader denies replacement");
        drop(reader);
        let alias = dir.path().join("alias");
        std::fs::hard_link(&target, &alias).expect("new alias");
        retry_owned(&target, blocked).expect_err("no longer a single file");
        assert_eq!(read(&target, 3).expect("prior contents"), b"old");
        assert_eq!(read(&alias, 3).expect("alias"), b"old");
    }

    #[cfg(windows)]
    #[test]
    fn a_persistent_reader_leaves_the_previous_archive_intact() {
        let dir = tempfile::tempdir().expect("test");
        let target = dir.path().join("archive");
        save(&target, b"old").expect("initial publication");
        let reader = pinned_reader(&target);
        replace_owned(&target, b"new").expect_err("still in use");
        assert_eq!(read(&target, 3).expect("prior contents"), b"old");
        assert_eq!(dir.path().read_dir().expect("files").count(), 1);
        drop(reader);
        replace_owned(&target, b"new").expect("explicit retry");
        assert_eq!(read(&target, 3).expect("replacement"), b"new");
    }
}
