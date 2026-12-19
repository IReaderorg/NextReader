//! Output is published only after a complete, checked transfer. A cancelled
//! copy drops its guarded staging file and the unpublished destination file.
use super::extension;
use crate::{CliError, CliResult, Context, files, fixture::profile};
use nextreader_engine::data::ownership;
use nextreader_server::rpc::transfer::{Handoff, check_directory, valid_name};
use serde_json::Value;
use std::{
    fs::{File, OpenOptions},
    io::{ErrorKind, Read, Write},
    path::Path,
};

const BLOCK: usize = 128 * 1024;

pub(super) fn name(path: &Path) -> CliResult<&str> {
    path.file_name()
        .and_then(|part| part.to_str())
        .filter(|value| valid_name(value))
        .ok_or_else(|| CliError::new("invalid_input"))
}

fn check_parent(path: &Path) -> CliResult<()> {
    name(path)?;
    check_directory(
        path.parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or(Path::new(".")),
    )?;
    Ok(())
}

pub(super) fn output_path(path: &Path, format: &str) -> CliResult<()> {
    if extension(path) != format {
        return Err(CliError::new("invalid_input"));
    }
    check_parent(path)?;
    match path.symlink_metadata() {
        Ok(_) => Err(CliError::new("conflict")),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error.into()),
    }
}

pub(super) struct Input {
    pub file: File,
    pub bytes: u64,
}

impl Input {
    pub fn open(path: &Path, limit: u64) -> CliResult<Self> {
        check_parent(path)?;
        let file = ownership::open_single(path, OpenOptions::new().read(true))?;
        let bytes = file.metadata()?.len();
        if bytes == 0 {
            return Err(CliError::new("invalid_input"));
        }
        if bytes > limit {
            return Err(CliError::new("limit"));
        }
        Ok(Self { file, bytes })
    }

    pub fn upload(self, ctx: &Context, method: &str, mut params: Value) -> CliResult<Value> {
        ctx.check()?;
        let slot = Handoff::reserve(ctx.root(), profile::create_private)?;
        copy(self.file, slot.write()?, self.bytes, |done| {
            ctx.progress("upload", done, self.bytes);
            ctx.check()
        })?;
        params["token"] = slot.token().into();
        ctx.rpc(method, params)
    }
}

pub(super) fn download(
    ctx: &Context,
    path: &Path,
    method: &str,
    mut params: Value,
    limit: u64,
) -> CliResult<u64> {
    ctx.check()?;
    let slot = Handoff::reserve(ctx.root(), profile::create_private)?;
    params["token"] = slot.token().into();
    let bytes = ctx
        .rpc(method, params)?
        .as_u64()
        .ok_or_else(|| CliError::new("contract"))?;
    if bytes == 0 || bytes > limit {
        return Err(CliError::new("limit"));
    }
    let input = slot.read()?;
    ctx.check()?;
    files::publish(path, |output| {
        copy(input, output, bytes, |done| {
            ctx.progress("download", done, bytes);
            ctx.check()
        })
    })?;
    Ok(bytes)
}

fn copy(
    mut input: impl Read,
    mut output: impl Write,
    expected: u64,
    mut check: impl FnMut(u64) -> CliResult<()>,
) -> CliResult<()> {
    let mut buffer = vec![0; BLOCK];
    let mut done = 0;
    loop {
        check(done)?;
        let count = input.read(&mut buffer)?;
        if count == 0 {
            if done != expected {
                return Err(CliError::new("conflict"));
            }
            output.flush()?;
            return Ok(());
        }
        done += count as u64;
        if done > expected {
            return Err(CliError::new("conflict"));
        }
        output.write_all(&buffer[..count])?;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn cancellation_and_changed_length_leave_no_destination_or_transfer() {
        let dir = tempfile::tempdir().expect("private destination");
        let destination = dir.path().join("archive.nrb");
        let bytes = vec![42; BLOCK + 1];
        for expected in [BLOCK as u64, bytes.len() as u64, bytes.len() as u64 + 1] {
            let cancelled = expected == bytes.len() as u64;
            let result = files::publish(&destination, |output| {
                let slot = Handoff::reserve(dir.path(), profile::create_private)?;
                slot.write()?.write_all(&bytes)?;
                copy(slot.read()?, output, expected, |done| {
                    if cancelled && done > 0 {
                        Err(CliError::new("interrupted"))
                    } else {
                        Ok(())
                    }
                })
            });
            assert_eq!(
                result.expect_err("copy must fail").code,
                if cancelled { "interrupted" } else { "conflict" }
            );
            assert_eq!(dir.path().read_dir().expect("clean").count(), 0);
        }
        files::save(&destination, &bytes).expect("retry");
        assert_eq!(std::fs::read(destination).expect("complete"), bytes);
    }
}
