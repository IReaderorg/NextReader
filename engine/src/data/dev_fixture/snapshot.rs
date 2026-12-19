//! CLI-only envelope for a closed, freshly seeded database. Hash the exact
//! metadata and bytes while copying, without reading a whole database into RAM.
use super::{DAMAGED_BYTES, Error, Preset, Recipe, VERSION, checkpoint};
use crate::data::sqlite::SCHEMA_VERSION;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    fs::File,
    io::{ErrorKind, Read, Write},
};

#[cfg(test)]
mod tests;

const MAGIC: &[u8; 8] = b"NRSNAP\x01\n";
const MAX_HEADER: usize = 1024;
const MAX_BYTES: u64 = 128 * 1024 * 1024;
const BLOCK: usize = 64 * 1024;
const DIGEST_BYTES: usize = 32;

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Info {
    pub snapshot: String,
    pub fixture_version: u32,
    pub engine_schema: u32,
    pub fixture: Recipe,
    pub database_bytes: u64,
}

impl Info {
    fn check(&self, name: &str) -> Result<(), Error> {
        if self.snapshot != name || name.is_empty() || name.len() > 48 || self.database_bytes == 0 {
            return Err(Error::Damaged);
        }
        if self.database_bytes > MAX_BYTES {
            return Err(Error::Limit);
        }
        if self.fixture_version != VERSION || self.engine_schema != SCHEMA_VERSION {
            return Err(Error::Incompatible);
        }
        if self.fixture.preset == Preset::Corrupted
            && self.database_bytes != DAMAGED_BYTES.len() as u64
        {
            return Err(Error::Damaged);
        }
        self.fixture.validate().map_err(|_| Error::Damaged)
    }
}

fn read(file: &mut File, data: &mut [u8]) -> Result<(), Error> {
    file.read_exact(data).map_err(|e| match e.kind() {
        ErrorKind::UnexpectedEof => Error::Damaged,
        _ => Error::Storage,
    })
}

fn transfer(
    info: &Info,
    header: &[u8],
    input: &mut File,
    output: &mut impl Write,
    mut cancelled: impl FnMut() -> bool,
) -> Result<[u8; DIGEST_BYTES], Error> {
    let mut digest = Sha256::new();
    digest.update(MAGIC);
    digest.update((header.len() as u32).to_le_bytes());
    digest.update(header);
    let mut block = vec![0; BLOCK];
    let mut remaining = info.database_bytes;
    while remaining > 0 {
        checkpoint(&mut cancelled)?;
        let chunk = &mut block[..remaining.min(BLOCK as u64) as usize];
        read(input, chunk)?;
        if info.fixture.preset == Preset::Corrupted && chunk != DAMAGED_BYTES {
            return Err(Error::Damaged);
        }
        digest.update(&*chunk);
        output.write_all(chunk).map_err(|_| Error::Storage)?;
        remaining -= chunk.len() as u64;
    }
    checkpoint(&mut cancelled)?;
    Ok(digest.finalize().into())
}

pub fn seal(
    name: &str,
    fixture: Recipe,
    database: &mut File,
    output: &mut File,
    cancelled: impl FnMut() -> bool,
) -> Result<Info, Error> {
    let info = Info {
        snapshot: name.to_owned(),
        fixture_version: VERSION,
        engine_schema: SCHEMA_VERSION,
        fixture,
        database_bytes: database.metadata().map_err(|_| Error::Storage)?.len(),
    };
    info.check(name)?;
    let header = serde_json::to_vec(&info).map_err(|_| Error::Contract)?;
    if header.len() > MAX_HEADER {
        return Err(Error::Limit);
    }
    output
        .write_all(MAGIC)
        .and_then(|_| output.write_all(&(header.len() as u32).to_le_bytes()))
        .and_then(|_| output.write_all(&header))
        .map_err(|_| Error::Storage)?;
    let digest = transfer(&info, &header, database, output, cancelled)?;
    output.write_all(&digest).map_err(|_| Error::Storage)?;
    Ok(info)
}

pub struct Snapshot<'a> {
    file: &'a mut File,
    header: Vec<u8>,
    info: Info,
}

/// Read only the bounded metadata for a catalog entry. Before restoring or
/// removing a snapshot the caller must also verify the entire payload.
pub fn open<'a>(name: &str, file: &'a mut File) -> Result<Snapshot<'a>, Error> {
    let mut magic = [0; MAGIC.len()];
    read(file, &mut magic)?;
    if &magic != MAGIC {
        return Err(Error::Damaged);
    }
    let mut size = [0; 4];
    read(file, &mut size)?;
    let len = u32::from_le_bytes(size) as usize;
    if len > MAX_HEADER {
        return Err(Error::Limit);
    }
    let mut header = vec![0; len];
    read(file, &mut header)?;
    let info: Info = serde_json::from_slice(&header).map_err(|_| Error::Damaged)?;
    info.check(name)?;
    let framing = (MAGIC.len() + size.len() + len + DIGEST_BYTES) as u64;
    if file.metadata().map_err(|_| Error::Storage)?.len() != framing + info.database_bytes {
        return Err(Error::Damaged);
    }
    Ok(Snapshot { file, header, info })
}

impl Snapshot<'_> {
    pub fn info(&self) -> &Info {
        &self.info
    }

    /// The output must be a private staging file or a sink. Do not publish
    /// any bytes unless the complete operation succeeds.
    pub fn copy_to(
        self,
        output: &mut impl Write,
        cancelled: impl FnMut() -> bool,
    ) -> Result<(), Error> {
        let digest = transfer(&self.info, &self.header, self.file, output, cancelled)?;
        let mut stored = [0; DIGEST_BYTES];
        read(self.file, &mut stored)?;
        if stored != digest || self.file.read(&mut [0]).map_err(|_| Error::Storage)? != 0 {
            return Err(Error::Damaged);
        }
        Ok(())
    }
}
