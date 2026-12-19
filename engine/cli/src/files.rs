//! CLI file handoff. The engine is responsible for decoding the contents.
use crate::{CliError, CliResult};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use nextreader_engine::data::ownership;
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
    if replace {
        file.persist(path)
    } else {
        file.persist_noclobber(path)
    }
    .map_err(|error| CliError::io(error.error))?;
    #[cfg(unix)]
    File::open(parent)?.sync_all()?;
    Ok(())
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
}
