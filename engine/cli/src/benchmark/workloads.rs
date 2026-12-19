//! Synchronous headless operations on a private, versioned fixture.
mod http;
mod transfers;

use super::{
    measure::{Measurement, Sampler, micros},
    report::{Case, Identity, Report},
};
use crate::{
    CliError, CliResult, Context,
    fixture::{Fixture, FixtureSpec},
};
use nextreader_engine::{
    api,
    domain::{
        diagnostics::LibraryHealth,
        reading_rules::{self, RuleKind, TermType, TextRule},
        shelf_query::{ShelfOrder, ShelfQuery},
        translations::TranslationRecord,
    },
};
use serde_json::json;
use std::{
    env, fs,
    path::Path,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

const PAGE: u32 = 64;
const LOCAL_BOOK: u32 = 2;

fn verified(valid: bool) -> CliResult<()> {
    valid.then_some(()).ok_or_else(|| CliError::new("contract"))
}

fn shelf_query(search: bool) -> ShelfQuery {
    ShelfQuery {
        order: ShelfOrder::Title,
        ascending: true,
        filters: vec![],
        category: 0,
        search: search.then(|| "lantern".to_owned()),
        show_all: true,
        show_smart: true,
        hide_categorized: false,
        limit: PAGE,
    }
}

fn make_fixture(ctx: &Context, spec: FixtureSpec) -> CliResult<Fixture> {
    ctx.check()?;
    let result = Fixture::create(spec, || ctx.cancelled());
    ctx.check()?;
    result
}

pub(super) fn run(ctx: &Context, identity: Identity, version: u32) -> CliResult<Report> {
    let exe = env::current_exe()?;
    let executable_bytes = fs::metadata(&exe)?.len();
    let plan = identity.workload.cases(version);
    let start = Instant::now();
    let fixture = make_fixture(
        ctx,
        FixtureSpec {
            books: identity.books,
            chapters: identity.chapters,
        },
    )?;
    // Book 1 is linked. A one-book fixture can have no available text.
    let support = if identity.books == 1
        && plan.iter().any(|kind| {
            matches!(
                kind,
                Case::ChapterOpen
                    | Case::ImportEpub
                    | Case::TranslationLookup
                    | Case::HttpChapterText
            )
        }) {
        Some(make_fixture(
            ctx,
            FixtureSpec {
                books: 2,
                chapters: 2,
            },
        )?)
    } else {
        None
    };
    let local = support.as_ref().unwrap_or(&fixture);
    let fixture_setup_us = micros(start);
    let database_bytes = fs::metadata(fixture.db())?.len();
    let sampler = Sampler {
        ctx,
        iterations: identity.iterations,
        version,
    };
    let mut server = None;
    let mut cases = Vec::with_capacity(plan.len());
    let total = plan.len() as u64;
    for kind in plan {
        ctx.check()?;
        ctx.progress("benchmark", cases.len() as u64, total);
        let case = sampler.execute(kind, &fixture, local, &exe, &mut server)?;
        cases.push(case);
    }
    ctx.progress("benchmark", total, total);
    Ok(Report {
        report_version: version,
        cli_version: env!("CARGO_PKG_VERSION").into(),
        identity,
        executable_bytes,
        fixture_setup_us,
        database_bytes,
        cases,
    })
}

fn launch(ctx: &Context, exe: &Path, root: &Path) -> CliResult<()> {
    let mut child = Command::new(exe)
        .arg("--version")
        .current_dir(root)
        .env("NEXTREADER_DATA_DIR", root.join("child"))
        .env("NEXTREADER_DEV_HOME", root.join("dev"))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()?;
    loop {
        if let Err(error) = ctx.check() {
            let _ = child.kill();
            let _ = child.wait();
            return Err(error);
        }
        match child.try_wait() {
            Ok(Some(status)) => return verified(status.success()),
            Ok(None) => std::thread::sleep(Duration::from_micros(250)),
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(error.into());
            }
        }
    }
}

impl Sampler<'_> {
    fn execute(
        &self,
        name: Case,
        fixture: &Fixture,
        local: &Fixture,
        exe: &Path,
        server: &mut Option<http::Session>,
    ) -> CliResult<Measurement> {
        use Case::*;
        let db = fixture.db();
        let spec = fixture.spec();
        let count = spec.books.min(PAGE);
        match name {
            ProcessStartup => self.measure(
                name,
                None,
                1,
                json!(null),
                || launch(self.ctx, exe, fixture.root()),
                |()| Ok(()),
            ),
            EngineStartup => self.measure(
                name,
                Some(&db),
                1,
                json!({}),
                || api::kv_get_all(db.clone()).map_err(CliError::engine),
                |_| Ok(()),
            ),
            Shelf | Search => self.shelf(name, &db, spec.books),
            ShelfPage => {
                let ids = (1..=count).collect::<Vec<_>>();
                self.measure(
                    name,
                    Some(&db),
                    count,
                    json!({"ids":ids}),
                    || api::shelf_page(db.clone(), ids.clone()).map_err(CliError::engine),
                    |books| verified(books.len() == ids.len()),
                )
            }
            ChapterOpen => {
                let db = local.db();
                self.measure(
                    name,
                    Some(&db),
                    1,
                    json!({"id":LOCAL_BOOK,"index":0}),
                    || api::read_chapter(db.clone(), LOCAL_BOOK, 0).map_err(CliError::engine),
                    |chapter| verified(!chapter.text.is_empty()),
                )
            }
            DatabaseCounts | DatabaseIntegrity => {
                let integrity = name == DatabaseIntegrity;
                self.measure(
                    name,
                    Some(&db),
                    spec.chapters,
                    json!({"checkIntegrity":integrity}),
                    || api::library_diagnostics(db.clone(), integrity).map_err(CliError::engine),
                    |data| {
                        let expected = if integrity {
                            LibraryHealth::Healthy
                        } else {
                            LibraryHealth::Counted
                        };
                        match data.status {
                            LibraryHealth::TimedOut => return Err(CliError::new("timeout")),
                            LibraryHealth::Busy => return Err(CliError::new("busy")),
                            LibraryHealth::Unavailable => return Err(CliError::new("unavailable")),
                            _ => {}
                        }
                        verified(
                            data.status == expected
                                && data.counts.is_some_and(|c| {
                                    c.books == i64::from(spec.books)
                                        && c.chapters == i64::from(spec.chapters)
                                }),
                        )
                    },
                )
            }
            ImportEpub => self.import_book(local),
            BackupCreate => self.backup(fixture),
            DownloadQueue => self.downloads(&db),
            TranslationLookup => self.translation(&local.db()),
            ReadingRules => self.rules(),
            HttpShelf | HttpSearch | HttpShelfPage => self.http(name, fixture, server),
            HttpChapterText => self.http(name, local, server),
        }
    }

    fn shelf(&self, name: Case, db: &str, books: u32) -> CliResult<Measurement> {
        let search = name == Case::Search;
        let expected = if search {
            api::linked_ids(db.to_owned())
                .map_err(CliError::engine)?
                .len()
        } else {
            books as usize
        };
        let query = shelf_query(search);
        self.measure(
            name,
            Some(db),
            books,
            json!({"query":query}),
            || api::shelf_query(db.to_owned(), query.clone()).map_err(CliError::engine),
            |page| {
                verified(
                    page.library_count == books
                        && page.ids.len() == expected
                        && page.items.len() == expected.min(PAGE as usize),
                )
            },
        )
    }

    fn translation(&self, db: &str) -> CliResult<Measurement> {
        let chapter = api::read_chapter(db.to_owned(), LOCAL_BOOK, 0).map_err(CliError::engine)?;
        let entry = TranslationRecord {
            book_id: LOCAL_BOOK,
            chapter_index: 0,
            title: chapter.title,
            source_lang: "en".into(),
            target_lang: "fa".into(),
            source_hash: String::new(),
            text: "قایقی کوچک پیش از سپیده‌دم از بندر گذشت.".into(),
            updated_at_ms: 1_700_000_000_000,
        };
        api::translation_save(db.to_owned(), entry, Some(chapter.text))
            .map_err(CliError::engine)?;
        self.measure(
            Case::TranslationLookup,
            Some(db),
            1,
            json!({"bookId":LOCAL_BOOK,"chapterIndex":0,"matching":true}),
            || api::translation_get(db.to_owned(), LOCAL_BOOK, 0, true).map_err(CliError::engine),
            |found| verified(found.is_some()),
        )
    }

    fn rules(&self) -> CliResult<Measurement> {
        let rules = (0..32)
            .map(|id| TextRule {
                id: format!("r-{id}"),
                kind: RuleKind::Replacement,
                source: format!("word-{id:02}"),
                target: format!("term-{id:02}"),
                enabled: true,
                match_case: true,
                is_regex: false,
                book_id: None,
                term_type: TermType::Custom,
                note: String::new(),
            })
            .collect::<Vec<_>>();
        let input = (0..32)
            .map(|id| format!("word-{id:02} "))
            .collect::<String>()
            .repeat(128);
        self.measure(
            Case::ReadingRules,
            None,
            input.len() as u32,
            json!({"rules":rules,"bookId":LOCAL_BOOK,"text":input,"glossary":false}),
            || reading_rules::apply(&rules, LOCAL_BOOK, &input, false).map_err(CliError::engine),
            |result| verified(result.len() == input.len() && !result.contains("word-")),
        )
    }
}
