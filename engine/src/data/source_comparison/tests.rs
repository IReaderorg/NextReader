use super::*;
use nextreader_source_host::{
    http::UreqTransport,
    policy::NetworkPolicy,
    repository::SourceInstaller,
    runtime::{SourceContext, WasmSourceHost},
    webview::WebViewChallengeCache,
};
use std::io::{BufRead, BufReader, Write};
use std::net::TcpListener;

fn job(count: usize) -> Job {
    let sources = (0..count)
        .map(|n| ComparisonSource {
            id: format!("example.{n}"),
            sha256: "0".repeat(64),
        })
        .collect();
    Job::new("memory", "Private query", sources, None).expect("comparison")
}

pub(super) fn until(mut ready: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while !ready() {
        assert!(
            Instant::now() < deadline,
            "worker did not reach expected state"
        );
        thread::sleep(Duration::from_millis(5));
    }
}

#[test]
fn each_source_is_claimed_once_and_partial_results_stay_in_the_engine() {
    let job = job(12);
    let claimed = Mutex::new(HashSet::new());
    thread::scope(|scope| {
        for _ in 0..WORKERS {
            scope.spawn(|| {
                job.run(|source| {
                    assert!(claimed.lock().expect("claimed").insert(source.id.clone()));
                    let state = job.snapshot(None).expect("progress");
                    assert!(state.entries.is_empty() && state.unavailable.is_empty());
                    assert!(state.done < state.total);
                    Err(())
                })
            });
        }
    });
    let state = job.snapshot(None).expect("finished");
    assert!(state.finished);
    assert_eq!(state.done, 12);
    assert_eq!(state.unavailable.len(), 12);
    assert_eq!(claimed.lock().expect("claimed").len(), 12);
    assert!(!format!("{state:?}").contains("Private query"));
}

#[test]
fn verification_requires_the_current_challenge_and_cancel_unblocks_pending_workers() {
    let job = job(2);
    thread::scope(|scope| {
        let first = scope.spawn(|| job.verify("example.0", "private marker".into()));
        until(|| job.progress().pending.len() == 1);
        let second = scope.spawn(|| job.verify("example.1", "later marker".into()));
        until(|| job.progress().pending.len() == 2);
        let initial = job.snapshot(None).expect("poll");
        assert!(!format!("{initial:?}").contains("private marker"));
        let id = initial.challenge.expect("first").id;
        assert!(job.snapshot(Some(("old".into(), true))).is_err());
        let next = job.snapshot(Some((id.clone(), true))).expect("approve");
        assert_eq!(next.challenge.expect("next").source_id, "example.1");
        assert!(first.join().expect("accepted"));
        assert!(job.snapshot(Some((id, true))).is_err());
        job.stop();
        assert!(!second.join().expect("cancelled"));
        assert!(job.snapshot(None).is_err());
    });
}

#[test]
fn cancellation_stops_claiming_new_sources_and_abandoned_sessions_expire() {
    let task = job(4);
    task.run(|_| {
        task.stop();
        Ok(None)
    });
    assert_eq!(task.progress().next, 1);
    let expired = job(1);
    expired.progress().touched = Instant::now() - IDLE_TIMEOUT;
    expired.run(|_| panic!("expired session claimed a source"));
    assert!(expired.snapshot(None).is_err());
}

pub(super) fn fixture() -> Vec<u8> {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    );
    std::fs::read(path).expect("build the release fixture for wasm32-unknown-unknown")
}

fn serve(socket: TcpListener, responses: &'static [(&'static str, &'static str)]) {
    socket.set_nonblocking(true).expect("loopback socket");
    for (path, body) in responses {
        let deadline = Instant::now() + Duration::from_secs(10);
        let mut stream = loop {
            match socket.accept() {
                Ok((stream, _)) => break stream,
                Err(e)
                    if e.kind() == std::io::ErrorKind::WouldBlock && Instant::now() < deadline =>
                {
                    thread::sleep(Duration::from_millis(5));
                }
                Err(e) => panic!("missing local fixture request: {e}"),
            }
        };
        stream.set_nonblocking(false).expect("blocking");
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .expect("timeout");
        let mut lines = BufReader::new(&stream).lines();
        let line = lines.next().expect("request").expect("GET");
        assert!(
            line.starts_with(&format!("GET {path} ")),
            "unexpected path: {line}"
        );
        for header in lines.take(64) {
            if header.expect("header").is_empty() {
                break;
            }
        }
        write!(stream, "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).expect("response");
    }
}

fn compare_http(responses: &'static [(&'static str, &'static str)]) -> (String, ComparisonEntry) {
    let tmp = tempfile::tempdir().expect("sources");
    let dir = tmp.path().to_string_lossy().into_owned();
    let socket = TcpListener::bind("127.0.0.1:0").expect("local fixture");
    let origin = format!("http://{}", socket.local_addr().expect("loopback address"));
    let host = WasmSourceHost::new(
        Arc::new(UreqTransport::new()),
        Arc::new(WebViewChallengeCache::default()),
    );
    let wasm = fixture();
    let installer = SourceInstaller::for_local_test(tmp.path());
    let installed = installer
        .install_wasm(&host, &wasm, None, vec![origin.clone()], vec![], None)
        .expect("fixture installation");
    let source = ComparisonSource {
        id: installed.id,
        sha256: installed.sha256,
    };
    let mut job = Job::new(
        &dir,
        "  A Tale ",
        vec![source.clone()],
        Some(source.id.clone()),
    )
    .expect("comparison");
    job.bind(wasm_sources::list_sources(&dir).expect("source selection"));
    // Only the test host accepts loopback HTTP. Real installations always
    // enter through the catalog session with the strict origin policy.
    let mut context = SourceContext::new(NetworkPolicy::for_local_test(vec![origin.clone()]));
    context.settings.insert("base_url".into(), origin.clone());
    installer
        .save_settings(&source.id, &context.settings)
        .expect("fixture settings");
    let (session, _, _) = installer
        .catalog_session(&source.id, Some(&source.sha256), true)
        .expect("approved selection");
    let server = thread::spawn(move || serve(socket, responses));
    let result = runtime::run(&job, &source, &host, session, wasm, context);
    server.join().expect("local server");
    assert_eq!(host.cached_module_count(), 1);
    (origin, result.expect("search").expect("best book"))
}

const SEARCH: (&str, &str) = (
    "/search?q=A%20Tale&page=1",
    r#"<article class="book"><h2>A Tale Extended</h2><a class="link" href="/other"></a></article>
       <article class="book"><h2>A—TALE</h2><a class="link" href="/winner"></a><span class="author">Writer</span></article>
       <article class="book"><h2>A Tale</h2><a class="link" href="/tie"></a></article>"#,
);

#[test]
fn compiled_source_keeps_first_best_match_and_summarizes_distinct_chapters_over_http() {
    let (origin, entry) = compare_http(&[
        SEARCH,
        (
            "/winner",
            r#"<h1 class="title">Details</h1><img class="cover" src="/cover.jpg"><p class="summary">Private synopsis</p>"#,
        ),
        (
            "/winner/chapters?page=1",
            r#"<ul class="chapters"><li><a href="/c1">First</a></li><li><a href="/c2">Second</a></li></ul><a class="next-chapters"></a>"#,
        ),
        (
            "/winner/chapters?page=2",
            r#"<ul class="chapters"><li><a href="/c2">Repeated</a></li><li><a href="/c3">Latest</a></li><li><a href="/c1">Old</a></li></ul>"#,
        ),
    ]);
    assert_eq!(entry.book_key, format!("{origin}/winner"));
    assert!(entry.is_current_source);
    assert_eq!(entry.title_score, 1.0);
    assert_eq!(entry.title, "A—TALE");
    assert_eq!(entry.author.as_deref(), Some("Writer"));
    assert_eq!(entry.chapter_count, Some(3));
    assert_eq!(entry.latest_chapter.as_deref(), Some("Latest"));
    assert_eq!(entry.cover_url, Some(format!("{origin}/cover.jpg")));
    let wire = serde_json::to_string(&entry).expect("wire");
    assert!(wire.contains("chapterCount") && wire.len() < 512);
    assert!(!wire.contains("/c1") && !wire.contains("Private synopsis"));
}

#[test]
fn missing_details_keeps_a_matched_book_with_unknown_count() {
    let (_, entry) = compare_http(&[SEARCH, ("/winner", "<p>Private error</p>")]);
    assert!(entry.chapter_count.is_none());
    assert!(entry.latest_chapter.is_none());
    assert!(
        !serde_json::to_string(&entry)
            .expect("wire")
            .contains("Private error")
    );
}
