//! Exercise historical import and an interrupted streaming write in a fresh library.
use super::{Check, Fixture, Trial};
use crate::{CliError, files};
use nextreader_engine::{api, data::backup};
use std::{
    fs::{self, File},
    io::{self, Write},
};

// Historical Kotlin protobuf: one book, one chapter key and no cached chapter.
// Keep this independent of today's encoder so compatibility failures are visible.
const LEGACY: &[u8] = b"\x0a\x18\x08\x01\x12\x02/b\x1a\x04Tide\x7a\x0a\x0a\x02/c\x12\x04Deck";

struct Disconnect<'a> {
    output: &'a mut File,
    disconnected: &'a mut bool,
}

impl Write for Disconnect<'_> {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if self.output.metadata()?.len() > 0 {
            *self.disconnected = true;
            return Err(io::ErrorKind::BrokenPipe.into());
        }
        self.output.write(data)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.output.flush()
    }
}

pub(super) fn run(fixture: &Fixture, require: &mut Check<'_>) -> Trial {
    let source = fixture.root().join("previous.gz");
    fs::write(&source, LEGACY)?;
    let source = source.to_string_lossy().into_owned();
    let preview = api::restore_backup(fixture.db(), source.clone(), false)?;
    require(
        preview.added == 1 && preview.unavailable == 1 && api::list_books(fixture.db())?.is_empty(),
        "legacyPreview",
    )?;
    let restored = api::restore_backup(fixture.db(), source.clone(), true)?;
    api::release_idle_library(fixture.db());
    let books = api::list_books(fixture.db())?;
    require(
        restored.added == preview.added
            && restored.unavailable == preview.unavailable
            && matches!(books.as_slice(), [book] if book.title == "Tide" && book.downloaded == 0)
            && api::restore_backup(fixture.db(), source, true)?.duplicates == 1,
        "legacyReopen",
    )?;

    let output = fixture.root().join("publication");
    fs::create_dir(&output)?;
    let target = output.join("retry.nrb");
    let mut disconnected = false;
    let interrupted = files::publish(&target, |output| {
        let writer = Disconnect {
            output,
            disconnected: &mut disconnected,
        };
        backup::export_to(&fixture.db(), writer)
            .map(|_| ())
            .map_err(CliError::engine)
    });
    require(
        disconnected && interrupted.is_err() && fs::read_dir(&output)?.next().is_none(),
        "partialArchive",
    )?;
    files::publish(&target, |file| {
        backup::export_to(&fixture.db(), file)
            .map(|_| ())
            .map_err(CliError::engine)
    })?;
    let verified = backup::inspect_file(File::open(&target)?)?;
    require(
        verified.added == 1
            && verified.unavailable == 1
            && api::list_books(fixture.db())?.len() == 1,
        "retryArchive",
    )
}
