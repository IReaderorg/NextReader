//! One installed module, context and compiled handle per source. Only the
//! winning search hit reaches details; chapter pages are consumed in order.
#[cfg(test)]
mod tests;

use super::{ComparisonEntry, ComparisonSource, Job, wasm_sources};
use crate::domain::{
    linked::{valid_author, valid_title},
    source_comparison::ChapterSummary,
};
use nextreader_source_host::{
    repository::{CatalogSession, SourceInstaller},
    runtime::{SourceContext, WasmSourceHost},
};
use nextreader_source_sdk::protocol::{BookItem, SourceRequest, SourceResponse};

const MAX_RESULTS: usize = 4096;
const MAX_PAGES: u32 = 100;
const MAX_VERIFICATIONS: u8 = 3;

pub(super) fn compare(job: &Job, source: &ComparisonSource) -> Result<Option<ComparisonEntry>, ()> {
    let (session, wasm, context) = {
        let _guard = wasm_sources::source_guard();
        SourceInstaller::new(&job.dir)
            .catalog_session(&source.id, Some(&source.sha256), job.adult(&source.id))
            .map_err(|_| ())?
    };
    run(job, source, wasm_sources::host(), session, wasm, context)
}

pub(super) fn run(
    job: &Job,
    source: &ComparisonSource,
    host: &WasmSourceHost,
    session: CatalogSession,
    wasm: Vec<u8>,
    mut context: SourceContext,
) -> Result<Option<ComparisonEntry>, ()> {
    let host = host.for_source(&source.id).map_err(|_| ())?;
    let module = host.prepare(&wasm).map_err(|_| ())?;
    let digest = module.sha256();
    if source.sha256 != digest {
        return Err(());
    }
    drop(wasm);
    context.cancelled = job.cancelled.clone();
    let mut runtime = Runtime {
        job,
        source,
        installer: SourceInstaller::new(&job.dir),
        session,
        context,
        attempts: 0,
        execute: &|request, ctx| host.execute_prepared(&module, request, ctx),
    };
    let result = runtime.find();
    runtime.persist()?;
    result
}

type Execute<'a> =
    dyn Fn(&SourceRequest, &mut SourceContext) -> Result<SourceResponse, String> + 'a;

struct Runtime<'a> {
    job: &'a Job,
    source: &'a ComparisonSource,
    installer: SourceInstaller,
    session: CatalogSession,
    context: SourceContext,
    attempts: u8,
    execute: &'a Execute<'a>,
}

impl Runtime<'_> {
    // Called with source_guard. A replacement must never receive the old
    // job's query, cookies, settings or response cache.
    fn current(&self) -> bool {
        self.job.active()
            && self.job.approved(
                &self.source.id,
                self.session.origins(),
                &self.context.policy.cover_origins,
            )
    }

    fn authorize(&self) -> Result<(), ()> {
        if !self.current() {
            return Err(());
        }
        self.session.verify(&self.installer, false).map_err(|_| ())
    }

    fn persist(&mut self) -> Result<(), ()> {
        let _guard = wasm_sources::source_write_guard();
        if !self.current() {
            return Err(());
        }
        self.session
            .finish(&self.installer, &self.context)
            .map_err(|_| ())
    }

    fn request(&mut self, request: SourceRequest) -> Result<SourceResponse, ()> {
        loop {
            {
                let _guard = wasm_sources::source_guard();
                self.authorize()?;
            }
            let message = match (self.execute)(&request, &mut self.context) {
                Ok(response) => return Ok(response),
                Err(message) => message,
            };
            if self.attempts >= MAX_VERIFICATIONS {
                return Err(());
            }
            let marker = wasm_sources::verified_marker(
                &message,
                self.context
                    .policy
                    .approved_origins
                    .iter()
                    .map(String::as_str),
            )
            .ok_or(())?;
            self.attempts += 1;
            self.persist()?;
            if !self.job.verify(&self.source.id, marker) {
                return Err(());
            }
            // Retry just the interrupted operation with the verified page.
            let _guard = wasm_sources::source_guard();
            if !self.job.active() {
                return Err(());
            }
            self.session
                .after_verification(&self.installer, &mut self.context)
                .map_err(|_| ())?;
        }
    }

    fn find(&mut self) -> Result<Option<ComparisonEntry>, ()> {
        let SourceResponse::BookPage { page } = self.request(SourceRequest::Search {
            query: self.job.query.clone(),
            page: 1,
            filters: Vec::new(),
        })?
        else {
            return Err(());
        };
        let Some((book, score)) = best(self.job, page.books)? else {
            return Ok(None);
        };
        let mut entry = ComparisonEntry {
            source_id: self.source.id.clone(),
            book_key: book.key,
            title: book.title,
            author: book.author.filter(|a| valid_author(a)),
            cover_url: book.cover_url.filter(|url| valid_key(url)),
            title_score: score,
            is_current_source: self.job.current.as_ref() == Some(&self.source.id),
            chapter_count: None,
            latest_chapter: None,
        };
        self.attempts = 0;
        if let Ok(summary) = self.chapters(&mut entry) {
            summary.finish(&mut entry);
        }
        Ok(Some(entry))
    }

    fn chapters(&mut self, entry: &mut ComparisonEntry) -> Result<ChapterSummary, ()> {
        let SourceResponse::BookDetails { details } = self.request(SourceRequest::BookDetails {
            book_key: entry.book_key.clone(),
        })?
        else {
            return Err(());
        };
        if !valid_key(&details.key) {
            return Err(());
        }
        if let Some(cover) = details.cover_url.filter(|url| valid_key(url)) {
            entry.cover_url = Some(cover);
        }
        let mut summary = ChapterSummary::default();
        for number in 1..=MAX_PAGES {
            let SourceResponse::ChapterPage { page } = self.request(SourceRequest::Chapters {
                book_key: details.key.clone(),
                page: Some(number),
            })?
            else {
                return Err(());
            };
            if page.chapters.is_empty() {
                return Ok(summary);
            }
            for chapter in page.chapters {
                summary.record(chapter.key, chapter.title)?;
            }
            if !page.has_next_page {
                return Ok(summary);
            }
        }
        // Never display a partial list as a trustworthy comparison.
        Err(())
    }
}

fn valid_key(key: &str) -> bool {
    !key.is_empty() && key.len() <= 4096 && !key.chars().any(char::is_control)
}

fn best(job: &Job, books: Vec<BookItem>) -> Result<Option<(BookItem, f64)>, ()> {
    if books.len() > MAX_RESULTS {
        return Err(());
    }
    let mut best = None;
    for book in books {
        if !valid_key(&book.key) || !valid_title(&book.title) {
            continue;
        }
        let score = job.title.score(&book.title);
        if best.as_ref().is_none_or(|(_, prior)| score > *prior) {
            best = Some((book, score));
            if score == 1.0 {
                break;
            }
        }
    }
    Ok(best)
}
