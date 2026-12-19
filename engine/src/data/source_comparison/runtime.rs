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
    repository::SourceInstaller,
    runtime::{SourceContext, WasmSourceHost},
};
use nextreader_source_sdk::protocol::{BookItem, SourceRequest, SourceResponse};
use std::collections::BTreeMap;

const MAX_RESULTS: usize = 4096;
const MAX_PAGES: u32 = 100;
const MAX_VERIFICATIONS: u8 = 3;

pub(super) fn compare(job: &Job, source: &ComparisonSource) -> Result<Option<ComparisonEntry>, ()> {
    let (installer, wasm, context) = {
        let _guard = wasm_sources::source_guard();
        wasm_sources::load_source_runtime(&job.dir, &source.id).map_err(|_| ())?
    };
    run(job, source, wasm_sources::host(), installer, wasm, context)
}

pub(super) fn run(
    job: &Job,
    source: &ComparisonSource,
    host: &WasmSourceHost,
    installer: SourceInstaller,
    wasm: Vec<u8>,
    mut context: SourceContext,
) -> Result<Option<ComparisonEntry>, ()> {
    let (digest, module) = host.compile_cached(&wasm).map_err(|_| ())?;
    if source.sha256 != digest {
        return Err(());
    }
    drop(wasm);
    context.cancelled = job.cancelled.clone();
    let mut runtime = Runtime {
        job,
        source,
        installer,
        saved_settings: context.settings.clone(),
        context,
        attempts: 0,
        execute: &|request, ctx| host.execute_module(&module, request, ctx),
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
    saved_settings: BTreeMap<String, String>,
    context: SourceContext,
    attempts: u8,
    execute: &'a Execute<'a>,
}

impl Runtime<'_> {
    // Called with source_guard. A replacement must never receive the old
    // job's query, cookies, settings or response cache.
    fn authorize(&self) -> Result<(), ()> {
        if self.job.active()
            && self.installer.load_settings(&self.source.id) == self.saved_settings
            && self
                .installer
                .list_sources()
                .map_err(|_| ())?
                .iter()
                .any(|row| {
                    row.enabled
                        && row.id == self.source.id
                        && row.sha256 == self.source.sha256
                        && row.approved_origins == self.context.policy.approved_origins
                        && row.cover_origins == self.context.policy.cover_origins
                })
        {
            Ok(())
        } else {
            Err(())
        }
    }

    fn persist(&mut self) -> Result<(), ()> {
        // Check the settings snapshot and publish together. Foreground
        // configuration changes made during a request always take precedence.
        let _guard = wasm_sources::source_write_guard();
        self.authorize()?;
        wasm_sources::persist_context(&self.installer, &self.source.id, &self.context);
        self.saved_settings.clone_from(&self.context.settings);
        Ok(())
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
            self.authorize()?;
            self.context.cookies = self.installer.load_cookies(&self.source.id);
            self.context.http_cache = self.installer.load_http_cache(&self.source.id);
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
