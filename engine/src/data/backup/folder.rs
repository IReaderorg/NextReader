//! Save to an existing folder grant. Never send the archive back to the caller.
use super::{LIMIT, MAX_FILE, export_to};
use std::fs::File;
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};

const FOLDER: &str = "backup.folder";
const EXISTS: &str = "backup.exists";
const WRITE: &str = "backup.write";
const SIZE: &str = "backup.size";

/// On Android the caller passes the app cache and owns the returned basename
/// until the system document provider has consumed it. Other saves publish
/// the requested archive in place and return no path.
pub fn export_to_folder(
    db: &str,
    directory: &str,
    name: &str,
    stage_for_android: bool,
) -> Result<Option<String>, String> {
    save(directory, name, stage_for_android, |file| {
        export_to(db, file).map(|_| ()).map_err(|error| {
            if error == LIMIT {
                SIZE
            } else {
                "backup.export"
            }
            .into()
        })
    })
}

/// Compatibility path for web clients that still upload archive bytes.
pub fn write_to_folder(directory: &str, name: &str, data: &[u8]) -> Result<(), String> {
    if data.is_empty() || data.len() > MAX_FILE {
        return Err(SIZE.into());
    }
    save(directory, name, false, |file| {
        file.write_all(data).map_err(|_| WRITE.into())
    })
    .map(drop)
}

fn validate_name(name: &str) -> Result<(), String> {
    let stamp = name
        .strip_prefix("NextReader-")
        .and_then(|n| n.strip_suffix(".nrb"));
    if stamp.is_some_and(|s| {
        (15..=32).contains(&s.len())
            && s.bytes()
                .all(|b| b.is_ascii_digit() || matches!(b, b'T' | b'-'))
    }) {
        Ok(())
    } else {
        Err("backup.name".into())
    }
}

// Dart's directory picker may omit the verbatim prefix added by canonicalize.
// Only drive and UNC paths represent grants. Never accept device namespaces.
#[cfg(windows)]
fn windows_path(path: &str) -> Result<&str, String> {
    use std::path::{Component, Prefix};
    let Some(Component::Prefix(prefix)) = Path::new(path).components().next() else {
        return Err(FOLDER.into());
    };
    match prefix.kind() {
        Prefix::Disk(_) | Prefix::VerbatimDisk(_) => Ok(path.strip_prefix(r"\\?\").unwrap_or(path)),
        Prefix::UNC(..) | Prefix::VerbatimUNC(..) => path
            .strip_prefix(r"\\?\UNC\")
            .or_else(|| path.strip_prefix(r"\\"))
            .ok_or_else(|| FOLDER.into()),
        _ => Err(FOLDER.into()),
    }
}

fn grant(directory: &str) -> Result<PathBuf, String> {
    let supplied = Path::new(directory);
    if directory.len() > 32 * 1024
        || !supplied.is_absolute()
        || directory
            .split(std::path::is_separator)
            .any(|s| matches!(s, "." | ".."))
    {
        return Err(FOLDER.into());
    }
    #[cfg(windows)]
    let expected = windows_path(directory)?;
    let folder = supplied.canonicalize().map_err(|_| FOLDER)?;
    #[cfg(windows)]
    let same = windows_path(folder.to_str().ok_or(FOLDER)?)?.eq_ignore_ascii_case(expected);
    #[cfg(not(windows))]
    let same = folder.as_os_str() == supplied.as_os_str();
    if !same || !supplied.symlink_metadata().is_ok_and(|m| m.is_dir()) {
        return Err(FOLDER.into());
    }
    Ok(folder)
}

fn save(
    directory: &str,
    name: &str,
    stage_for_android: bool,
    write: impl FnOnce(&mut File) -> Result<(), String>,
) -> Result<Option<String>, String> {
    validate_name(name)?;
    let folder = grant(directory)?;
    let target = folder.join(name);
    if !stage_for_android {
        match target.symlink_metadata() {
            Ok(_) => return Err(EXISTS.into()),
            Err(error) if error.kind() == ErrorKind::NotFound => {}
            Err(_) => return Err(WRITE.into()),
        }
    }
    #[cfg(unix)]
    let handle = File::open(&folder).map_err(|_| FOLDER)?;
    let mut bytes = [0; 16];
    getrandom::fill(&mut bytes).map_err(|_| WRITE)?;
    let stage = format!(".nextreader-{:032x}.tmp", u128::from_le_bytes(bytes));
    let mut temp = tempfile::Builder::new()
        .prefix(&stage)
        .rand_bytes(0)
        .tempfile_in(&folder)
        .map_err(|_| WRITE)?;
    // A redirected folder must not receive any library bytes, even if it
    // changed between checking the grant and creating the empty file.
    if temp.path().canonicalize().ok().as_deref() != Some(temp.path()) {
        return Err(FOLDER.into());
    }
    write(temp.as_file_mut())?;
    temp.as_file().sync_all().map_err(|_| WRITE)?;
    // A long-running export can outlive a folder change.
    if grant(directory)? != folder {
        return Err(FOLDER.into());
    }
    if stage_for_android {
        #[cfg(unix)]
        handle.sync_all().map_err(|_| WRITE)?;
        temp.keep().map_err(|_| WRITE)?;
        return Ok(Some(stage));
    }
    temp.persist_noclobber(target).map_err(|error| {
        if error.error.kind() == ErrorKind::AlreadyExists {
            EXISTS
        } else {
            WRITE
        }
    })?;
    #[cfg(unix)]
    handle.sync_all().map_err(|_| WRITE)?;
    Ok(None)
}
