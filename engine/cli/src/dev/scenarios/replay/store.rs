//! One atomic, size-limited journal inside the validated developer home.
//! No caller-supplied path, filesystem walk or cleanup of other artifacts.
use super::{CliError, CliResult, Record, record::damaged};
use crate::files;
use nextreader_engine::data::ownership;
use serde::{Deserialize, Serialize};
use std::{
    fs::{File, OpenOptions},
    io::{ErrorKind, Read},
    path::Path,
};

const ARCHIVE: &str = ".nextreader-reproductions.json";
const LOCK: &str = ".nextreader-reproductions.lock";
pub(super) const KEEP: usize = 16;
const MAX_BYTES: usize = 128 * 1024;

#[derive(Serialize, Deserialize)]
enum Format {
    #[serde(rename = "nextreader.scenarios.v1")]
    V1,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Archive {
    format: Format,
    records: Vec<Record>,
}

fn read(home: &Path, write: bool) -> CliResult<(File, Option<Archive>)> {
    let lease = ownership::open_single(
        &home.join(LOCK),
        OpenOptions::new().read(true).write(write).create(write),
    )?;
    if lease.metadata()?.len() != 0 {
        return Err(CliError::new("permission"));
    }
    lease.try_lock().map_err(|_| CliError::new("busy"))?;
    let file = match ownership::open_single(&home.join(ARCHIVE), OpenOptions::new().read(true)) {
        Ok(file) => file,
        Err(error) if write && error.kind() == ErrorKind::NotFound => return Ok((lease, None)),
        Err(error) => return Err(error.into()),
    };
    let mut bytes = Vec::new();
    file.take(MAX_BYTES as u64 + 1).read_to_end(&mut bytes)?;
    if bytes.len() > MAX_BYTES {
        return Err(CliError::new("limit"));
    }
    let archive: Archive = serde_json::from_slice(&bytes).map_err(|_| damaged())?;
    if archive.records.is_empty() || archive.records.len() > KEEP {
        return Err(damaged());
    }
    for (index, record) in archive.records.iter().enumerate() {
        record.validate()?;
        if archive.records[..index]
            .iter()
            .any(|other| other.operation_id == record.operation_id)
        {
            return Err(damaged());
        }
    }
    Ok((lease, Some(archive)))
}

pub(super) fn load(home: &Path, id: &str) -> CliResult<Record> {
    let (_lease, archive) = read(home, false)?;
    archive
        .and_then(|entries| {
            entries
                .records
                .into_iter()
                .find(|row| row.operation_id == id)
        })
        .ok_or_else(|| CliError::new("not_found"))
}

pub(super) fn append(home: &Path, record: Record) -> CliResult<String> {
    record.validate()?;
    let (_lease, existing) = read(home, true)?;
    let replace = existing.is_some();
    let mut archive = existing.unwrap_or_else(|| Archive {
        format: Format::V1,
        records: vec![],
    });
    let id = record.operation_id.clone();
    if archive.records.iter().any(|other| other.operation_id == id) {
        return Err(CliError::new("conflict"));
    }
    if archive.records.len() == KEEP {
        archive.records.remove(0);
    }
    archive.records.push(record);
    let bytes = serde_json::to_vec(&archive)?;
    if bytes.len() > MAX_BYTES {
        return Err(CliError::new("limit"));
    }
    let path = home.join(ARCHIVE);
    if replace {
        files::replace_owned(&path, &bytes)?;
    } else {
        files::save(&path, &bytes)?;
    }
    Ok(id)
}
