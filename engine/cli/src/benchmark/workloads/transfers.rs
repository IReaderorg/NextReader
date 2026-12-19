use super::{Case, CliError, CliResult, Fixture, LOCAL_BOOK, Measurement, Sampler, verified};
use nextreader_engine::{
    api,
    domain::{downloads::DownloadAction, shelf_query::MAX_PAGE},
};
use serde_json::json;
use std::fs;

impl Sampler<'_> {
    pub(super) fn import_book(&self, fixture: &Fixture) -> CliResult<Measurement> {
        let bytes = api::export_book(fixture.db(), LOCAL_BOOK).map_err(CliError::engine)?;
        let epub = fixture.root().join("import.epub");
        fs::write(&epub, &bytes)?;
        let size = bytes.len() as u64;
        drop(bytes);
        let chapters = api::contents(fixture.db(), LOCAL_BOOK)
            .map_err(CliError::engine)?
            .len() as u32;
        // A separate database keeps import IDs and deletes off the measured shelf.
        let db = fixture
            .root()
            .join("destination.sqlite3")
            .to_string_lossy()
            .into_owned();
        let result = self.measure(
            Case::ImportEpub,
            Some(&db),
            chapters,
            json!(null),
            || {
                api::import_file(db.clone(), epub.to_string_lossy().into_owned())
                    .map_err(CliError::engine)
            },
            |book| {
                verified(book.chapter_count == chapters)?;
                api::remove_book(db.clone(), book.id).map_err(CliError::engine)
            },
        );
        api::release_idle_library(db);
        let mut row = result?;
        row.artifact_bytes = Some(size);
        Ok(row)
    }

    pub(super) fn backup(&self, fixture: &Fixture) -> CliResult<Measurement> {
        let name = "NextReader-2026-12-19T150000123.nrb";
        let directory = fixture.root().canonicalize()?;
        let grant = directory.to_str().ok_or_else(|| CliError::new("storage"))?;
        let path = directory.join(name);
        let mut size = None;
        let mut row = self.measure(
            Case::BackupCreate,
            Some(&fixture.db()),
            fixture.spec().chapters,
            json!({"name":name}),
            || {
                api::backup_library_to_folder(
                    fixture.db(),
                    grant.to_owned(),
                    name.to_owned(),
                    false,
                )
                .map_err(CliError::engine)
            },
            |staged| {
                verified(staged.is_none())?;
                let bytes = fs::metadata(&path)?.len();
                verified(bytes > 0)?;
                size = Some(bytes);
                fs::remove_file(&path)?;
                Ok(())
            },
        )?;
        row.artifact_bytes = size;
        Ok(row)
    }

    pub(super) fn downloads(&self, db: &str) -> CliResult<Measurement> {
        let mut ids = api::linked_ids(db.to_owned()).map_err(CliError::engine)?;
        ids.truncate(MAX_PAGE);
        verified(!ids.is_empty())?;
        // Never start a worker. Cancel only this isolated queue between samples.
        self.measure(
            Case::DownloadQueue,
            Some(db),
            ids.len() as u32,
            json!({"bookIds":ids,"unreadOnly":true}),
            || api::downloads_add_books(db.to_owned(), ids.clone(), true).map_err(CliError::engine),
            |selection| {
                verified(selection.selected as usize == ids.len() && selection.failed == 0)?;
                let cleared = api::downloads_control(db.to_owned(), DownloadAction::Cancel, None)
                    .map_err(CliError::engine)?;
                verified(cleared.jobs.is_empty())
            },
        )
    }
}
