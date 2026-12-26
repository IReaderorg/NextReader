use super::{INVALID, LIMIT, STALE, WasmSourceSelection, jobs::Job, valid_key};
use crate::{
    data::wasm_sources::{
        self, catalog,
        parts::{self, ChapterParts},
    },
    domain::{
        linked::{chapter_key, parse_url, validate_book, validate_text},
        migration::{provider_links::fingerprint, recovery::Heading},
    },
};
use nextreader_source_host::repository::{CatalogSession, SourceInstaller};
use std::time::{Duration, Instant};

const BAD_REPLY: &str = "source.invalid_response";
const TIMEOUT: Duration = Duration::from_secs(180);

pub(super) fn validate(dir: &str, selection: &WasmSourceSelection) -> Result<(), String> {
    if dir.is_empty()
        || dir.len() > 32768
        || !valid_key(&selection.expected_sha256)
        || selection.expected_origins.is_empty()
        || selection.expected_origins.len() > 128
        || selection.expected_cover_origins.len() > 128
        || selection
            .expected_origins
            .iter()
            .chain(&selection.expected_cover_origins)
            .any(|origin| origin.len() > 4096)
    {
        return Err(INVALID.into());
    }
    crate::domain::linked::validate_source_id(&selection.source_id).map_err(|_| INVALID.into())
}

fn failure(error: String) -> String {
    match error.as_str() {
        "catalog.stale" | "downloads.stale" | "source.stale" => STALE,
        "catalog.limit" | "source.limit" => LIMIT,
        "catalog.invalid" | "source.invalid_response" => BAD_REPLY,
        "catalog.verification" | "source.verification" => "source.verification",
        "catalog.cancelled" | "source.cancelled" => "source.cancelled",
        "catalog.timeout" | "source.timeout" => "source.timeout",
        "source.permission" => "source.permission",
        "source.network" => "source.network",
        _ => "source.unavailable",
    }
    .into()
}

pub(super) struct Source<'a> {
    dir: &'a str,
    started: Instant,
    installer: SourceInstaller,
    session: CatalogSession,
    pub(super) selection: &'a WasmSourceSelection,
    pub(super) job: Job,
    pub(super) title: String,
    pub(super) binding: String,
    pub(super) headings: Vec<Heading>,
}

impl<'a> Source<'a> {
    pub(super) fn open(
        dir: &'a str,
        selection: &'a WasmSourceSelection,
        operation_id: &str,
        book_url: &str,
    ) -> Result<Self, String> {
        let started = Instant::now();
        let job = Job::start(dir, selection, operation_id)?;
        let result = catalog::recovery_catalog(dir, selection, book_url, &job);
        job.current()?;
        let (catalog, session) = result.map_err(failure)?;
        let info = &catalog.info;
        let book = validate_book(
            &selection.source_id,
            book_url,
            &info.title,
            info.author.as_deref().unwrap_or_default(),
            info.description.as_deref().unwrap_or_default(),
            catalog.chapters.len(),
        )
        .map_err(|_| BAD_REPLY)?;
        if parse_url(&info.key).map_err(|_| BAD_REPLY)? != book {
            return Err(STALE.into());
        }

        // Keep hashing overhead bounded independently of a large chapter list.
        // Neither the review token nor the UI exposes cookies or catalog URLs.
        let pages = catalog
            .chapters
            .chunks(64)
            .map(|page| {
                job.current()?;
                fingerprint(b"nextreader/provider-online/chapters/v1\0", &page)
            })
            .collect::<Result<Vec<_>, String>>()?;
        let binding = fingerprint(
            b"nextreader/provider-online/installation/v1\0",
            &(
                dir,
                selection,
                session.update_binding(false).map_err(failure)?,
                info,
                catalog.publication_status,
                pages,
            ),
        )?;
        let mut headings = Vec::with_capacity(catalog.chapters.len());
        for chapter in catalog.chapters {
            // Catalog collection already deduplicates literal keys. Requiring
            // canonical keys here prevents two spellings naming the same URL.
            if chapter_key(&book, &chapter.title, &chapter.url).map_err(|_| BAD_REPLY)?
                != chapter.url
            {
                return Err(BAD_REPLY.into());
            }
            headings.push(Heading {
                title: chapter.title,
                key: Some(chapter.url),
                available: true,
            });
        }
        Ok(Self {
            dir,
            started,
            selection,
            job,
            session,
            headings,
            binding,
            title: catalog.info.title,
            installer: SourceInstaller::new(dir),
        })
    }

    pub(super) fn check(&self, publishing: bool) -> Result<(), String> {
        self.job.current()?;
        if self.started.elapsed() >= TIMEOUT {
            return Err("source.timeout".into());
        }
        self.session
            .verify(&self.installer, publishing)
            .map_err(failure)
    }

    fn chapter(&self, key: &str) -> Result<ChapterParts, String> {
        let runtime = wasm_sources::host();
        let current = || self.check(false).is_ok();
        let source_id = &self.selection.source_id;
        let pages = wasm_sources::source_chapter_content_checked(
            runtime,
            self.dir,
            source_id,
            key,
            Some(self.job.0.clone()),
            current,
        );
        self.check(false)?;
        let pages = pages.map_err(|error| {
            if wasm_sources::verified_marker(&error, [key]).is_some() {
                "source.verification".into()
            } else {
                failure(error)
            }
        })?;
        let result = parts::assemble(
            pages,
            parts::Access {
                dir: self.dir,
                source_id,
                expected_sha256: &self.selection.expected_sha256,
                chapter_key: key,
                transport: runtime.transport(),
                current: &current,
            },
        );
        self.check(false)?;
        result.map_err(|err| {
            match err {
                parts::Failure::Changed | parts::Failure::Cancelled => STALE,
                parts::Failure::Limit => LIMIT,
                parts::Failure::Invalid => BAD_REPLY,
                parts::Failure::Network => "source.network",
            }
            .into()
        })
    }

    pub(super) fn fetch(
        &self,
        targets: Vec<(u32, u32)>,
        linked: impl Fn() -> Result<(), String>,
    ) -> Result<Vec<(u32, ChapterParts)>, String> {
        let mut copies = Vec::with_capacity(targets.len());
        let mut remaining = parts::MAX_STORED;
        for (index, target) in targets {
            self.check(false)?;
            linked()?;
            let key = self
                .headings
                .get(target as usize)
                .and_then(|heading| heading.key.as_deref())
                .ok_or(STALE)?;
            let chapter = self.chapter(key)?;
            if !chapter.text.is_empty() || chapter.images.is_empty() {
                validate_text(&chapter.text).map_err(|_| BAD_REPLY)?;
            }
            remaining = remaining.checked_sub(chapter.text.len()).ok_or(LIMIT)?;
            for image in &chapter.images {
                remaining = remaining
                    .checked_sub(image.png.len() + image.alt.as_ref().map_or(0, String::len))
                    .ok_or(LIMIT)?;
            }
            copies.push((index, chapter));
        }
        Ok(copies)
    }
}
