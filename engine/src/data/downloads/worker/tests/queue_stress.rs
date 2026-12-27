//! Exercise the real scheduled lease, guest, checkpoint and SQLite reopen.
//! The compiled guest receives its chapter from an in-memory HTTP transport.
use super::super::scheduled::{self, Plan, Step, Stop};
use super::*;
use crate::{api, domain::shelf_query::MAX_PAGE};
use nextreader_source_host::{
    http::{HttpTransport, RawHttpResponse},
    policy::NetworkPolicy,
    runtime::{SourceContext, WasmSourceHost},
    webview::WebViewChallengeCache,
};
use std::time::Instant;

const ORIGIN: &str = "https://fixture.example.test";
const EPOCH: i64 = 79;
const LOCAL: &str = "Saved by the reader";
const DOWNLOADED: &str = "First paragraph.\n\nSecond paragraph.";

fn seed(lib: &Library, source: &str, books: usize, width: u32, deadline: Instant) -> Vec<u32> {
    let mut repo = linked::open(&lib.db).expect("open fixture");
    let mut ids = Vec::with_capacity(books);
    for book in 0..books {
        assert!(Instant::now() < deadline, "fixture setup timeout");
        let book_url = format!("{ORIGIN}/books/{book}");
        let details = LinkedDetails {
            genres: None,
            publication_status: None,
            source_id: source.into(),
            chapters: (0..width)
                .map(|n| LinkedChapter {
                    uploaded_at_ms: None,
                    title: format!("Chapter {n}"),
                    url: format!("{book_url}/{n}"),
                })
                .collect(),
            book_url,
            title: format!("Book {book}"),
            author: String::new(),
            synopsis: String::new(),
        };
        ids.push(link_book(&mut repo, details).expect("link fixture").id);
    }
    drop(repo);
    for page in ids.chunks(MAX_PAGE) {
        assert!(Instant::now() < deadline, "batch selection timeout");
        let result = downloads::add_books(&lib.db, page.to_vec(), true).expect("select page");
        assert_eq!(result.failed, 0);
        assert_eq!(result.selected as usize, page.len() * width as usize);
    }
    ids
}

// Interleave the edit at the GET boundary, without a real socket or a sleep.
struct ChapterReply<F> {
    expected_url: String,
    edit: Mutex<Option<F>>,
}

impl<F: FnOnce() + Send + 'static> HttpTransport for ChapterReply<F> {
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        _headers: &[(String, String)],
        _body: Option<&[u8]>,
        _timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        assert_eq!(method, "GET");
        assert_eq!(url.as_str(), self.expected_url);
        let edit = self.edit.lock().expect("fixture").take().expect("one GET");
        thread::spawn(edit).join().expect("concurrent edit");
        let body = br#"<html><body><div id="chapter-body"><p>First paragraph.</p><p>Second paragraph.</p></div></body></html>"#;
        assert!(body.len() <= max_bytes);
        Ok(RawHttpResponse {
            status: 200,
            headers: vec![("content-type".into(), "text/html; charset=utf-8".into())],
            body: body.to_vec(),
        })
    }
}

fn transfer(
    lib: &Library,
    plan: &Plan,
    stop: &Stop,
    wasm: &[u8],
    expected: (u32, u32),
    edit: impl FnOnce() + Send + 'static,
) -> Step {
    let edit = RefCell::new(Some(edit));
    let step = plan
        .step(&lib.db, &lib.dir, stop, &|task, active| {
            assert!(active());
            assert_eq!((task.book_id, task.ordinal), expected);
            let sources = wasm_sources::list_sources(&lib.dir).expect("installed");
            assert!(scheduled::approved(task, &sources[0]));
            let reply = Arc::new(ChapterReply {
                expected_url: task.url.clone(),
                edit: Mutex::new(Some(edit.take().expect("one request per step"))),
            });
            let host =
                WasmSourceHost::new(reply.clone(), Arc::new(WebViewChallengeCache::default()));
            let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(
                sources[0].approved_origins.clone(),
            ));
            ctx.settings.insert("base_url".into(), ORIGIN.into());
            ctx.cancelled = task.cancelled.clone();
            let key = url::Url::parse(&task.url).expect("fixture URL");
            let result = host.chapter_content(wasm, key.path(), &mut ctx);
            assert!(reply.edit.lock().expect("fixture").is_none(), "missing GET");
            let pages = match result {
                Err(_) if task.cancelled() => return Err(Failure::Changed.into()),
                other => other.expect("compiled fixture"),
            };
            wasm_sources::parts::assemble(
                wasm_sources::chapter_pages(pages),
                wasm_sources::parts::Access {
                    dir: &lib.dir,
                    source_id: &task.source_id,
                    expected_sha256: &sources[0].sha256,
                    chapter_key: &task.url,
                    transport: host.transport(),
                    current: active,
                },
            )
            .map_err(Issue::from)
        })
        .expect("scheduled download");
    assert!(edit.take().is_none(), "must reach the guest");
    assert!(!registry::is_live(&lib.db));
    step
}

fn recovery(books: usize, width: u32) {
    let lib = Library::new();
    let start = Instant::now();
    let deadline = start + Duration::from_secs(120);
    let wasm = compiled_fixture();
    let source = wasm_sources::install_from_bytes(&lib.dir, &wasm, vec![ORIGIN.into()], vec![])
        .expect("install synthetic fixture");
    assert_eq!(source.id, "test.fixture.novel");
    let ids = seed(&lib, &source.id, books, width, deadline);
    let (book, paused) = (ids[0], ids[1]);
    let plan = Plan::new(EPOCH).expect("plan");
    assert!(
        plan.arm(&lib.db, std::slice::from_ref(&source))
            .expect("arm")
    );
    let setup = start.elapsed();

    // Save on the reader thread while the scheduled lease owns the chapter.
    let db = lib.db.clone();
    let dir = lib.dir.clone();
    let first = transfer(&lib, &plan, &Stop::default(), &wasm, (book, 0), move || {
        let other = Plan::new(EPOCH).expect("competing dispatch");
        assert_eq!(
            other.step(&db, &dir, &Stop::default(), &|_, _| panic!("double fetch")),
            Ok(Step::Busy)
        );
        api::store_linked_download(
            db.clone(),
            book,
            0,
            0,
            format!("{ORIGIN}/books/0/0"),
            LOCAL.into(),
        )
        .expect("reader saves this chapter first");
        api::bookmark(db.clone(), book, 0, true).expect("bookmark");
        downloads::control(&db, Action::Pause, Some(paused)).expect("pause another book");
    });
    assert_eq!(first, Step::More);
    assert_eq!(lib.body(book, 0), LOCAL);
    let saved = downloads::load(&lib.db).expect("reader checkpoint");
    assert_eq!(saved.jobs[0].completed, 1);
    assert_eq!(saved.jobs[1].state, State::Paused);

    let stop = Arc::new(Stop::default());
    let interrupt = Arc::clone(&stop);
    assert_eq!(
        transfer(&lib, &plan, &stop, &wasm, (book, 1), move || interrupt
            .defer()),
        Step::Deferred
    );
    api::release_idle_library(lib.db.clone());
    let resumed = Plan::new(EPOCH).expect("reopen the authorized plan");
    assert_eq!(downloads::load(&lib.db).expect("reopened queue"), saved);
    assert_eq!(lib.body(book, 1), "");
    assert_eq!(
        transfer(&lib, &resumed, &Stop::default(), &wasm, (book, 1), || {}),
        Step::More
    );

    // Restoring identical approval while an old reply is in flight must
    // never revive its cancelled token. Only an explicit retry can proceed.
    let dir = lib.dir.clone();
    let id = source.id.clone();
    let revoked = transfer(
        &lib,
        &resumed,
        &Stop::default(),
        &wasm,
        (book, 2),
        move || {
            wasm_sources::set_source_enabled(&dir, &id, false).expect("disable");
            wasm_sources::set_source_enabled(&dir, &id, true).expect("enable again");
        },
    );
    assert_eq!(revoked, Step::More);
    assert_eq!(lib.body(book, 2), "");
    let failed = downloads::load(&lib.db).expect("revoked");
    assert_eq!(failed.jobs[0].failure, Some(Failure::Changed));
    assert_eq!(failed.jobs[0].completed, 2);
    downloads::control(&lib.db, Action::RetryFailed, None).expect("explicit retry");
    let installed = wasm_sources::list_sources(&lib.dir).expect("current grant");
    assert!(resumed.arm(&lib.db, &installed).expect("authorize retry"));
    assert_eq!(
        transfer(&lib, &resumed, &Stop::default(), &wasm, (book, 2), || {}),
        Step::More
    );

    api::release_idle_library(lib.db.clone());
    let queue = downloads::load(&lib.db).expect("durable queue");
    assert_eq!(queue.jobs.len(), books);
    for (job, id) in queue.jobs.iter().zip(ids) {
        assert_eq!(job.book_id, id);
        assert_eq!(job.total, width);
        assert_eq!(job.completed, if id == book { 3 } else { 0 });
        assert_eq!(
            job.state,
            if id == paused {
                State::Paused
            } else {
                State::Queued
            }
        );
    }
    assert!(api::contents(lib.db.clone(), book).expect("chapters")[0].bookmarked);
    assert_eq!(lib.body(book, 0), LOCAL);
    assert_eq!(lib.body(book, 1), DOWNLOADED);
    assert_eq!(lib.body(book, 2), DOWNLOADED);
    let snapshot = serde_json::to_vec(&queue).expect("queue JSON").len();
    let pending = books * width as usize;
    api::release_idle_library(lib.db.clone());
    let counts = api::library_diagnostics(lib.db.clone(), false)
        .expect("counts")
        .counts
        .expect("healthy shelf");
    assert_eq!(counts.chapters, pending as i64);
    assert_eq!(counts.downloaded_chapters, 3);
    assert_eq!(counts.queued_downloads, books as i64);
    eprintln!(
        "jobs={books} initial_pending={pending} requests=5 completed=3 snapshot_bytes={snapshot} setup_ms={} elapsed_ms={}",
        setup.as_millis(),
        start.elapsed().as_millis()
    );
    assert!(Instant::now() < deadline, "recovery timeout");
}

#[test]
fn compiled_transfers_survive_concurrent_reader_edits_and_reopen() {
    recovery(3, 4);
}

#[test]
fn full_queue_recovers_during_compiled_transfers() {
    recovery(500, 200);
}
