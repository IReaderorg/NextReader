//! Scratch files are unnamed, never contain provider paths and disappear
//! when the last retained chapter drops. Keep small previews in memory.
use super::{INVALID, LIMIT, MAX_EXPANDED, MAX_FILE_BYTES, MIB};
use crate::data::restore::job;
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
};
use tempfile::SpooledTempFile;
use zip::ZipArchive;

pub(super) const EXPANDED_LIMIT: u64 = 4 * 1024 * MIB as u64;
const DIRECTORY_LIMIT: u64 = 32 * MIB as u64;
const STORAGE: &str = "transfer.storage";

#[derive(Debug, Clone)]
pub(crate) struct StagedText {
    file: Arc<Mutex<SpooledTempFile>>,
    offset: u64,
    pub(super) len: usize,
    pub(crate) uncertain: bool,
}

impl StagedText {
    pub(crate) fn read(&self) -> Result<String, String> {
        let mut file = self.file.lock().map_err(|_| STORAGE)?;
        file.seek(SeekFrom::Start(self.offset))
            .map_err(|_| STORAGE)?;
        let mut text = String::with_capacity(self.len);
        (&mut *file)
            .take(self.len as u64)
            .read_to_string(&mut text)
            .map_err(|_| STORAGE)?;
        if text.len() != self.len {
            return Err(STORAGE.into());
        }
        Ok(text)
    }
}

pub(super) struct Stage {
    scratch: Option<PathBuf>,
    file: Arc<Mutex<SpooledTempFile>>,
    written: u64,
    metadata: usize,
    max: u64,
}

fn temporary(scratch: Option<&Path>) -> SpooledTempFile {
    match scratch {
        Some(dir) => tempfile::spooled_tempfile_in(2 * MIB, dir),
        None => tempfile::spooled_tempfile(2 * MIB),
    }
}

impl Stage {
    pub(super) fn new(scratch: Option<&Path>, materialize: bool) -> Self {
        Self {
            scratch: scratch.map(Path::to_owned),
            file: Arc::new(Mutex::new(temporary(scratch))),
            written: 0,
            metadata: MAX_EXPANDED,
            max: if materialize {
                MAX_EXPANDED as u64
            } else {
                EXPANDED_LIMIT
            },
        }
    }

    pub(super) fn charge(&mut self, bytes: usize) -> Result<(), String> {
        self.metadata = self.metadata.checked_sub(bytes).ok_or(LIMIT)?;
        Ok(())
    }

    pub(super) fn limit(&self) -> u64 {
        self.max
    }

    pub(super) fn store(&mut self, text: String) -> Result<StagedText, String> {
        job::check()?;
        let len = text.len();
        let offset = self.written;
        self.written = offset
            .checked_add(len as u64)
            .filter(|end| *end <= self.max)
            .ok_or(LIMIT)?;
        let mut file = self.file.lock().map_err(|_| STORAGE)?;
        file.seek(SeekFrom::Start(offset)).map_err(|_| STORAGE)?;
        file.write_all(text.as_bytes()).map_err(|_| STORAGE)?;
        Ok(StagedText {
            file: Arc::clone(&self.file),
            offset,
            len,
            uncertain: text.contains("##$$@@")
                || text.contains("##$$%%@@")
                || text.chars().any(|c| c.is_control() && !c.is_whitespace()),
        })
    }

    pub(super) fn copy(
        &self,
        reader: impl Read,
        max: u64,
    ) -> Result<(SpooledTempFile, u64), String> {
        let mut file = temporary(self.scratch.as_deref());
        let size = copy_bounded(reader, &mut file, max, INVALID, |_, _| job::check())?;
        file.rewind().map_err(|_| STORAGE)?;
        Ok((file, size))
    }
}

fn copy_bounded(
    mut reader: impl Read,
    mut output: impl Write,
    limit: u64,
    read_error: &'static str,
    mut visit: impl FnMut(&[u8], u64) -> Result<(), String>,
) -> Result<u64, String> {
    let mut buffer = vec![0; 64 * 1024];
    let mut done = 0;
    loop {
        let n = reader.read(&mut buffer).map_err(|_| read_error)?;
        if n == 0 {
            return Ok(done);
        }
        done += n as u64;
        if done > limit {
            return Err(LIMIT.into());
        }
        visit(&buffer[..n], done)?;
        output.write_all(&buffer[..n]).map_err(|_| STORAGE)?;
    }
}

/// Hash exactly the bytes being decoded. A changed input cannot be swapped
/// between review and apply or between parsing a directory and an entry.
pub(super) fn snapshot(
    mut input: File,
    digest: &mut Sha256,
    scratch: Option<&Path>,
) -> Result<SpooledTempFile, String> {
    let info = input.metadata().map_err(|_| STORAGE)?;
    if !info.is_file() || info.len() == 0 {
        return Err(INVALID.into());
    }
    if info.len() > MAX_FILE_BYTES as u64 {
        return Err(LIMIT.into());
    }
    input.rewind().map_err(|_| STORAGE)?;
    let mut snapshot = temporary(scratch);
    // This is the original file. Only the later decoder can reject its contents.
    let copied = copy_bounded(input, &mut snapshot, info.len(), STORAGE, |chunk, done| {
        job::progress(1, 25, done, info.len())?;
        digest.update(chunk);
        Ok(())
    })?;
    if copied != info.len() {
        return Err(STORAGE.into());
    }
    snapshot.rewind().map_err(|_| STORAGE)?;
    Ok(snapshot)
}

// The ZIP reader allocates an index. Cap its declared byte and record counts
// before construction, including ZIP64 directories with over 65,535 entries.
pub(super) fn open_zip<R: Read + Seek>(
    mut file: R,
    max_entries: usize,
) -> Result<ZipArchive<R>, String> {
    let len = file.seek(SeekFrom::End(0)).map_err(|_| INVALID)?;
    let start = len.saturating_sub(22 + u16::MAX as u64 + 20);
    file.seek(SeekFrom::Start(start)).map_err(|_| INVALID)?;
    let mut tail = vec![0; (len - start) as usize];
    file.read_exact(&mut tail).map_err(|_| INVALID)?;
    let offset = tail
        .windows(22)
        .rposition(|w| w.starts_with(b"PK\x05\x06"))
        .ok_or(INVALID)?;
    let end = &tail[offset..];
    if end.len() != 22 + u16::from_le_bytes([end[20], end[21]]) as usize || end[4..8] != [0; 4] {
        return Err(INVALID.into());
    }
    let (count, size) = if offset >= 20 && tail[offset - 20..offset - 16] == *b"PK\x06\x07" {
        let mut record = [0; 56];
        let at = u64::from_le_bytes(
            tail[offset - 12..offset - 4]
                .try_into()
                .map_err(|_| INVALID)?,
        );
        file.seek(SeekFrom::Start(at)).map_err(|_| INVALID)?;
        file.read_exact(&mut record).map_err(|_| INVALID)?;
        if !record.starts_with(b"PK\x06\x06") || record[16..24] != [0; 8] {
            return Err(INVALID.into());
        }
        (
            u64::from_le_bytes(record[32..40].try_into().map_err(|_| INVALID)?),
            u64::from_le_bytes(record[40..48].try_into().map_err(|_| INVALID)?),
        )
    } else {
        (
            u16::from_le_bytes([end[10], end[11]]) as u64,
            u32::from_le_bytes(end[12..16].try_into().map_err(|_| INVALID)?) as u64,
        )
    };
    if count > max_entries as u64 || size > DIRECTORY_LIMIT {
        return Err(LIMIT.into());
    }
    file.rewind().map_err(|_| INVALID)?;
    let mut zip = ZipArchive::new(file).map_err(|_| INVALID)?;
    if zip.len() as u64 != count
        || zip.has_duplicate_names()
        || zip.has_overlapping_entries().map_err(|_| INVALID)?
    {
        return Err(INVALID.into());
    }
    Ok(zip)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unavailable_input_is_storage_but_malformed_compression_is_invalid() {
        let dir = tempfile::tempdir().expect("private scratch");
        let path = dir.path().join("incoming");
        let mut input = File::create(&path).expect("write-only input");
        input.write_all(b"bad").expect("nonempty input");
        assert_eq!(
            snapshot(input, &mut Sha256::new(), Some(dir.path())).expect_err("unreadable input"),
            STORAGE
        );
        let input = File::open(path).expect("restore read access");
        let copy = snapshot(input, &mut Sha256::new(), Some(dir.path())).expect("retry snapshot");
        let decoder = flate2::bufread::GzDecoder::new(std::io::BufReader::new(copy));
        let stage = Stage::new(Some(dir.path()), false);
        assert_eq!(
            stage
                .copy(decoder, stage.limit())
                .expect_err("invalid gzip"),
            INVALID
        );
    }

    #[test]
    fn a_short_or_full_scratch_disk_never_returns_a_partial_snapshot() {
        let occupied = tempfile::NamedTempFile::new().expect("occupied scratch");
        let mut stage = Stage::new(Some(occupied.path()), false);
        let body = "x".repeat(2 * MIB + 1);
        assert_eq!(
            stage.store(body).expect_err("partial transfer"),
            "transfer.storage"
        );
        assert_eq!(
            occupied
                .as_file()
                .metadata()
                .expect("scratch metadata")
                .len(),
            0
        );

        let mut small = [0; 5];
        let error = copy_bounded(
            &b"longer than five"[..],
            &mut small[..],
            64,
            INVALID,
            |_, _| Ok(()),
        )
        .expect_err("partial transfer");
        assert_eq!(error, "transfer.storage");
        let mut bytes = Vec::new();
        let error = copy_bounded(
            &[0; 128 * 1024][..],
            &mut bytes,
            256 * 1024,
            INVALID,
            |_, n| {
                if n > 64 * 1024 {
                    Err("restore.cancelled".into())
                } else {
                    Ok(())
                }
            },
        )
        .expect_err("partial transfer");
        assert_eq!(bytes.len(), 64 * 1024);
        assert_eq!(error, "restore.cancelled");
    }
}
