use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use nextreader_server::challenge::{
    ChallengeCookie, ChallengeRequest, ChallengeSolver, SolvedChallenge,
};
use nextreader_server::{RunningServer, ServerConfig, start_with_challenge};
use serde_json::{Value, json};
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[path = "cases/accounts.rs"]
mod accounts;
#[path = "cases/catalog.rs"]
mod catalog;
#[path = "cases/community.rs"]
mod community;
#[path = "cases/diagnostics.rs"]
mod diagnostics;
#[path = "cases/engine_jobs.rs"]
mod engine_jobs;
#[path = "cases/media_wire.rs"]
mod media_wire;
#[path = "cases/speech.rs"]
mod speech;
#[path = "cases/transfer_safety.rs"]
mod transfer_safety;
#[path = "cases/web_gzip.rs"]
mod web_gzip;

/// Poll without blocking for the first connection. Windows can pass the
/// listener's nonblocking mode on to the stream, before any body is ready.
fn accept_provider(listener: &std::net::TcpListener, until: std::time::Instant) -> TcpStream {
    loop {
        assert!(
            std::time::Instant::now() < until,
            "missing provider request"
        );
        match listener.accept() {
            Ok((socket, _)) => {
                socket
                    .set_nonblocking(false)
                    .expect("blocking fixture stream");
                socket
                    .set_read_timeout(Some(Duration::from_secs(4)))
                    .expect("read timeout");
                socket
                    .set_write_timeout(Some(Duration::from_secs(4)))
                    .expect("write timeout");
                return socket;
            }
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(5));
            }
            Err(error) => panic!("fixture accept failed: {error}"),
        }
    }
}

struct RecordingSolver {
    page: Option<SolvedChallenge>,
    requests: Mutex<Vec<ChallengeRequest>>,
}

impl ChallengeSolver for RecordingSolver {
    fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
        self.requests
            .lock()
            .expect("requests lock")
            .push(request.clone());
        Ok(self.page.clone())
    }
}

struct TestServer {
    server: RunningServer,
    _data: tempfile::TempDir,
    _web: tempfile::TempDir,
}

impl TestServer {
    fn start() -> Self {
        Self::start_with_solver(None)
    }

    fn start_with_solver(solver: Option<Arc<dyn ChallengeSolver>>) -> Self {
        let data = tempfile::tempdir().expect("temp data dir");
        let web = tempfile::tempdir().expect("temp web root");
        std::fs::write(
            web.path().join("index.html"),
            "<!doctype html><title>NextReader</title>hello",
        )
        .expect("write index");
        std::fs::write(web.path().join("app.js"), "console.log('ok');").expect("write app.js");
        std::fs::create_dir_all(web.path().join("assets")).expect("assets dir");
        std::fs::write(web.path().join("assets/logo.svg"), "<svg></svg>").expect("write svg");
        let config = ServerConfig {
            bind: "127.0.0.1:0".into(),
            allowed_origin: None,
            lan: None,
            data_dir: data.path().to_path_buf(),
            web_root: Some(web.path().to_path_buf()),
            web_gzip_dir: None,
        };
        let server = start_with_challenge(config, solver).expect("start server");
        Self {
            server,
            _data: data,
            _web: web,
        }
    }

    fn addr(&self) -> SocketAddr {
        self.server.addr
    }

    fn data_dir(&self) -> PathBuf {
        self._data.path().to_path_buf()
    }
}

struct HttpResponse {
    status: u16,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl HttpResponse {
    fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.as_str())
    }

    fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }

    fn json(&self) -> Value {
        serde_json::from_slice(&self.body).expect("json body")
    }
}

fn send(addr: SocketAddr, raw: &[u8]) -> HttpResponse {
    let mut stream = TcpStream::connect(addr).expect("connect");
    stream
        .set_read_timeout(Some(Duration::from_secs(20)))
        .expect("timeout");
    stream.write_all(raw).expect("write request");
    stream.flush().expect("flush");
    let mut bytes = Vec::new();
    stream.read_to_end(&mut bytes).expect("read response");
    let header_end = bytes
        .windows(4)
        .position(|window| window == b"\r\n\r\n")
        .expect("response header terminator");
    let head = String::from_utf8_lossy(&bytes[..header_end]).into_owned();
    let mut lines = head.split("\r\n");
    let status = lines
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|code| code.parse::<u16>().ok())
        .expect("status code");
    let headers = lines
        .filter_map(|line| line.split_once(':'))
        .map(|(key, value)| (key.trim().to_ascii_lowercase(), value.trim().to_string()))
        .collect();
    HttpResponse {
        status,
        headers,
        body: bytes[header_end + 4..].to_vec(),
    }
}

fn get(addr: SocketAddr, path: &str) -> HttpResponse {
    send(
        addr,
        format!("GET {path} HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n\r\n").as_bytes(),
    )
}

fn rpc_raw(addr: SocketAddr, body: &str) -> HttpResponse {
    send(
        addr,
        format!(
            "POST /rpc HTTP/1.1\r\nHost: {addr}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        )
        .as_bytes(),
    )
}

fn rpc(addr: SocketAddr, method: &str, params: Value) -> Value {
    let body = json!({ "method": method, "params": params }).to_string();
    let response = rpc_raw(addr, &body);
    assert_eq!(response.status, 200, "RPC {method} HTTP status");
    response.json()
}

fn rpc_ok(addr: SocketAddr, method: &str, params: Value) -> Value {
    let envelope = rpc(addr, method, params);
    assert_eq!(
        envelope.get("ok"),
        Some(&Value::Bool(true)),
        "RPC {method} failed: {envelope}"
    );
    envelope.get("result").cloned().unwrap_or(Value::Null)
}

fn rpc_err(addr: SocketAddr, method: &str, params: Value) -> String {
    let envelope = rpc(addr, method, params);
    assert_eq!(
        envelope.get("ok"),
        Some(&Value::Bool(false)),
        "RPC {method} unexpectedly succeeded: {envelope}"
    );
    envelope
        .get("error")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string()
}

fn load_fixture_wasm() -> Vec<u8> {
    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let wasm_path = manifest_dir.join(
        "../source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    );
    std::fs::read(&wasm_path).unwrap_or_else(|e| {
        panic!(
            "missing compiled fixture_novel.wasm at {} ({e}). Run `cargo build --manifest-path engine/source_examples/fixture_novel/Cargo.toml --target wasm32-unknown-unknown --release` first.",
            wasm_path.display()
        )
    })
}

#[test]
fn serves_health_static_build_and_spa_fallback() {
    let server = TestServer::start();
    let addr = server.addr();

    let health = get(addr, "/health");
    assert_eq!(health.status, 200);
    let health_json = health.json();
    assert_eq!(health_json["ok"], true);
    assert_eq!(health_json["service"], "nextreader-server");

    let index = get(addr, "/");
    assert_eq!(index.status, 200);
    assert_eq!(
        index.header("content-type"),
        Some("text/html; charset=utf-8")
    );
    assert_eq!(index.header("access-control-allow-origin"), None);
    assert!(index.text().contains("hello"));

    let script = get(addr, "/app.js");
    assert_eq!(script.status, 200);
    assert_eq!(
        script.header("content-type"),
        Some("text/javascript; charset=utf-8")
    );
    assert_eq!(script.text(), "console.log('ok');");

    let svg = get(addr, "/assets/logo.svg");
    assert_eq!(svg.status, 200);
    assert_eq!(svg.header("content-type"), Some("image/svg+xml"));

    // Client-side routes fall back to index.html; missing assets do not.
    let route = get(addr, "/library/42");
    assert_eq!(route.status, 200);
    assert!(route.text().contains("NextReader"));

    let missing = get(addr, "/missing.js");
    assert_eq!(missing.status, 404);

    let traversal = get(addr, "/%2e%2e/%2e%2e/Cargo.toml");
    assert_eq!(traversal.status, 403);

    let preflight = send(
        addr,
        format!("OPTIONS /rpc HTTP/1.1\r\nHost: {addr}\r\nConnection: close\r\n\r\n").as_bytes(),
    );
    assert_eq!(preflight.status, 204);
    assert_eq!(preflight.header("access-control-allow-origin"), None);
    assert!(preflight.body.is_empty());
}

#[test]
fn chapter_health_pages_keep_chapter_bodies_on_the_server() {
    let server = TestServer::start();
    let addr = server.addr();
    let chapters: Vec<_> = (0..66)
        .map(|index| {
            let text = match index {
                1 => "Private chapter body".to_string(),
                64 => "404 not found: Private chapter body".to_string(),
                _ => "Private chapter body with several lines of a healthy book. ".repeat(4),
            };
            json!({"title": format!("Part {index}"), "text": text})
        })
        .collect();
    let saved = rpc_ok(
        addr,
        "save_book",
        json!({
            "title": "Weather", "author": "M. Vale", "chapters": chapters
        }),
    );
    let id = &saved["id"];
    let page = |start| rpc_ok(addr, "chapter_health", json!({"id":id, "start":start}));
    let first = page(0);
    assert_eq!(first["nextIndex"], 64);
    let last = page(64);
    assert_eq!(last.get("nextIndex"), Some(&Value::Null));
    for (result, scanned, index, kind) in [(first, 64, 1, "tooShort"), (last, 2, 64, "errorPage")] {
        assert_eq!(result["totalChapters"], 66);
        assert_eq!(result["missingOffline"], 0);
        assert_eq!(result["scannedChapters"], scanned);
        assert_eq!(result["issues"].as_array().map(Vec::len), Some(1));
        let issue = &result["issues"][0];
        assert_eq!(issue["index"], index);
        assert_eq!(issue["title"], format!("Part {index}"));
        assert_eq!(issue["reason"], kind);
        assert_eq!(issue["canRepair"], false);
        assert!(issue.get("detail").is_none());
        if index == 1 {
            assert_eq!(issue["wordCount"], 3);
            assert_eq!(issue["characterCount"], 18);
        }
        assert!(!result.to_string().contains("Private chapter body"));
    }
    assert!(!rpc_err(addr, "chapter_health", json!({"id":id, "start":-1})).is_empty());
}

#[test]
fn chapter_health_skips_missing_downloads_and_marks_mapped_issues_for_repair() {
    let server = TestServer::start();
    let addr = server.addr();
    let url = "https://fiction.example.org/river/summer";
    let book = rpc_ok(
        addr,
        "link_source_book",
        json!({"details":{
            "sourceId": "-8910629616352283624",
            "bookUrl": "https://fiction.example.org/river/",
            "title": "River", "author": "M. Vale", "synopsis": "Seasons",
            "chapters":[
                {"title":"Spring", "url":"https://fiction.example.org/river/spring"},
                {"title":"Summer", "url":url}
            ]
        }}),
    );
    let id = &book["id"];
    rpc_ok(
        addr,
        "store_download",
        json!({"id":id, "url":url, "text":"<html>Leak"}),
    );
    let report = rpc_ok(addr, "chapter_health", json!({"id":id, "start":0}));
    assert_eq!(report["totalChapters"], 2);
    assert_eq!(report["missingOffline"], 1);
    assert_eq!(report["scannedChapters"], 1);
    assert_eq!(report["issues"].as_array().map(Vec::len), Some(1));
    assert_eq!(report["issues"][0]["index"], 1);
    assert_eq!(report["issues"][0]["reason"], "html");
    assert_eq!(report["issues"][0]["canRepair"], true);
    assert!(!report.to_string().contains("<html>Leak"));
    let token = report["issues"][0]["repairToken"]
        .as_str()
        .expect("opaque identity");
    assert_eq!(token.len(), 64);
    let params = json!({"bookId":id, "chapters":[1], "tokens":[token]});
    let missing = json!({"bookId":id, "chapters":[1], "tokens":[]});
    assert_eq!(
        rpc_err(addr, "downloads_repair", missing),
        "downloads.invalid"
    );
    let queued = rpc_ok(addr, "downloads_repair", params.clone());
    assert_eq!(queued["jobs"][0]["total"], 1);
    assert!(!queued.to_string().contains(token));
    assert!(!queued.to_string().contains("<html>Leak"));
    let chapter = || rpc_ok(addr, "read_chapter", json!({"id":id, "index":1}));
    assert_eq!(chapter()["text"], "<html>Leak");
    assert_eq!(
        rpc_err(addr, "downloads_repair", params.clone()),
        "downloads.paused"
    );
    rpc_ok(
        addr,
        "downloads_control",
        json!({"operation":"cancel","bookId":id}),
    );
    assert_eq!(chapter()["text"], "<html>Leak");
    rpc_ok(
        addr,
        "store_download",
        json!({"id":id, "url":url, "text":"New offline text"}),
    );
    assert_eq!(rpc_err(addr, "downloads_repair", params), "downloads.stale");
    assert_eq!(chapter()["text"], "New offline text");
}

#[test]
fn library_rpc_round_trip_and_error_envelopes() {
    let server = TestServer::start();
    let addr = server.addr();

    assert_eq!(rpc_ok(addr, "list_books", json!({})), json!([]));

    let saved = rpc_ok(
        addr,
        "save_book",
        json!({
            "title": "Lanterns",
            "author": "M. Vale",
            "chapters": [
                { "title": "Chapter 1", "text": "The harbor bells rang twice." },
                { "title": "Chapter 2", "text": "Rain drifted across the pier." }
            ]
        }),
    );
    assert_eq!(saved["title"], "Lanterns");
    assert_eq!(saved["chapterCount"], 2);
    assert_eq!(saved["hasCover"], false);
    let id = saved["id"].as_u64().expect("book id");

    let books = rpc_ok(addr, "list_books", json!({}));
    assert_eq!(books.as_array().map(Vec::len), Some(1));
    assert_eq!(books[0]["author"], "M. Vale");

    let contents = rpc_ok(addr, "contents", json!({ "id": id }));
    assert_eq!(contents.as_array().map(Vec::len), Some(2));
    assert_eq!(contents[0]["title"], "Chapter 1");

    let chapter = rpc_ok(addr, "read_chapter", json!({ "id": id, "index": 1 }));
    assert_eq!(chapter["title"], "Chapter 2");
    assert_eq!(chapter["text"], "Rain drifted across the pier.");

    rpc_ok(
        addr,
        "set_position",
        json!({ "id": id, "index": 1, "progress": 0.5 }),
    );
    rpc_ok(
        addr,
        "bookmark",
        json!({ "id": id, "index": 1, "value": true }),
    );
    rpc_ok(addr, "set_favorite", json!({ "id": id, "value": true }));

    let activity = rpc_ok(
        addr,
        "library_activity",
        json!({ "history": true, "offset": 0, "limit": 10 }),
    );
    assert!(activity.as_array().is_some());

    let category = rpc_ok(
        addr,
        "create_category",
        json!({ "name": "Favorites", "bookId": id }),
    );
    assert!(category.as_u64().is_some());
    let categories = rpc_ok(addr, "categories", json!({}));
    assert_eq!(categories[0]["name"], "Favorites");

    assert_eq!(
        rpc_ok(addr, "cover", json!({ "id": id })),
        Value::Null,
        "books without a cover return null"
    );

    let backup = rpc_ok(addr, "backup_library", json!({}));
    let backup_bytes = BASE64
        .decode(backup.as_str().expect("backup is base64"))
        .expect("valid backup base64");
    assert!(!backup_bytes.is_empty());

    let export = rpc_ok(addr, "export_book", json!({ "id": id }));
    let epub = BASE64
        .decode(export.as_str().expect("export is base64"))
        .expect("valid export base64");
    assert!(epub.starts_with(b"PK"), "EPUB export is a zip archive");
    let formatted = rpc_ok(
        addr,
        "export_book_with_options",
        json!({
            "id":id,"options":{"includeCover":false,"includeToc":true,
            "numberedChapters":true,"relaxedSpacing":true}
        }),
    );
    let document = BASE64
        .decode(formatted.as_str().expect("export"))
        .expect("base64");
    let restored = nextreader_engine::data::epub::parse(&document).expect("configured EPUB");
    assert_eq!(restored.chapters.len(), 2);
    assert_eq!(restored.chapters[0].title, "1. Chapter 1");
    assert!(
        !rpc_err(
            addr,
            "export_book_with_options",
            json!({"id":id,"options":{"includeToc":"yes"}})
        )
        .is_empty()
    );

    assert!(rpc_err(addr, "save_book", json!({ "title": "No author" })).contains("author"));
    assert!(rpc_err(addr, "unknown_method", json!({})).contains("unknown RPC method"));
    assert!(!rpc_err(addr, "read_chapter", json!({ "id": id, "index": 99 })).is_empty());

    let bad_json = rpc_raw(addr, "{not json");
    assert_eq!(bad_json.status, 400);
    assert_eq!(bad_json.json()["ok"], false);
}

#[test]
fn uploaded_files_import_and_restore_without_leaving_temp_files() {
    let server = TestServer::start();
    let addr = server.addr();

    let text = b"Chapter 1\nA quiet novel about lanterns.\n";
    let imported = rpc_ok(
        addr,
        "import_upload",
        json!({
            "name": "Lanterns.txt",
            "data": BASE64.encode(text)
        }),
    );
    assert_eq!(imported["title"], "Lanterns");
    assert_eq!(imported["chapterCount"], 1);
    let id = imported["id"].as_u64().expect("book id");

    let backups = rpc_ok(addr, "backup_library", json!({}));
    let restore = rpc_ok(
        addr,
        "restore_backup_upload",
        json!({
            "name": "NextReader-backup.nrb",
            "data": backups,
            "apply": false
        }),
    );
    assert_eq!(restore["duplicates"], 1);
    assert!(restore["warnings"].is_array());

    let uploads = server.data_dir().join("uploads");
    let leftovers = std::fs::read_dir(&uploads)
        .map(|entries| entries.count())
        .unwrap_or(0);
    assert_eq!(leftovers, 0, "upload staging directory is cleaned up");
    assert!(id > 0);

    assert!(
        rpc_err(
            addr,
            "import_upload",
            json!({ "name": "notes.exe", "data": BASE64.encode(b"nope") })
        )
        .contains("EPUB")
    );
}

#[test]
fn wasm_source_rpc_round_trip_uses_camel_case_wire_shape() {
    let server = TestServer::start();
    let addr = server.addr();
    let wasm = load_fixture_wasm();

    let inspect = rpc_ok(
        addr,
        "wasm_inspect_bytes",
        json!({ "wasmBytes": BASE64.encode(&wasm) }),
    );
    assert_eq!(inspect["id"], "test.fixture.novel");
    assert!(inspect["baseUrls"].is_array());
    assert_eq!(inspect["supportsLatest"], true);

    let installed = rpc_ok(
        addr,
        "wasm_install_from_bytes",
        json!({
            "wasmBytes": BASE64.encode(&wasm),
            "approvedOrigins": ["https://fixture.example.test"],
            "coverOrigins": []
        }),
    );
    assert_eq!(installed["id"], "test.fixture.novel");
    assert_eq!(
        installed["approvedOrigins"],
        json!(["https://fixture.example.test"])
    );
    assert_eq!(installed["enabled"], true);

    let sources = rpc_ok(addr, "wasm_list_sources", json!({}));
    assert_eq!(sources.as_array().map(Vec::len), Some(1));
    assert_eq!(sources[0]["name"], "Fixture Novel");

    let listings = rpc_ok(
        addr,
        "wasm_source_listings",
        json!({ "sourceId": "test.fixture.novel" }),
    );
    let ids: Vec<&str> = listings
        .as_array()
        .expect("listings array")
        .iter()
        .filter_map(|item| item["id"].as_str())
        .collect();
    assert!(ids.contains(&"popular"), "listings: {ids:?}");

    let settings = rpc_ok(
        addr,
        "wasm_source_get_settings",
        json!({ "sourceId": "test.fixture.novel" }),
    );
    assert!(settings.is_array());

    let agent = rpc_ok(addr, "wasm_source_user_agent", json!({}));
    assert!(agent.as_str().is_some_and(|ua| ua.contains("Mozilla/5.0")));

    rpc_ok(
        addr,
        "wasm_set_source_enabled",
        json!({ "sourceId": "test.fixture.novel", "enabled": false }),
    );
    let sources = rpc_ok(addr, "wasm_list_sources", json!({}));
    assert_eq!(sources[0]["enabled"], false);

    let disabled_error = rpc_err(
        addr,
        "wasm_source_listings",
        json!({ "sourceId": "test.fixture.novel" }),
    );
    assert!(disabled_error.contains("disabled"), "{disabled_error}");

    rpc_ok(
        addr,
        "wasm_uninstall_source",
        json!({ "sourceId": "test.fixture.novel" }),
    );
    assert_eq!(rpc_ok(addr, "wasm_list_sources", json!({})), json!([]));
}

fn install_fixture_source(addr: SocketAddr) {
    let wasm = load_fixture_wasm();
    rpc_ok(
        addr,
        "wasm_install_from_bytes",
        json!({
            "wasmBytes": BASE64.encode(&wasm),
            "approvedOrigins": ["https://fixture.example.test", "https://93.184.216.34"],
            "coverOrigins": []
        }),
    );
}

#[test]
fn webview_challenge_solver_satisfies_source_call_transparently() {
    let page = SolvedChallenge {
        final_url: "https://93.184.216.34/chapter/csr-challenge".into(),
        html:
            "<html><body><div id=\"chapter-body\"><p>Verified chapter text.</p></div></body></html>"
                .into(),
        cookies: vec![ChallengeCookie {
            name: "cf_clearance".into(),
            value: "token".into(),
            domain: "93.184.216.34".into(),
            path: "/".into(),
            secure: true,
        }],
    };
    let solver = Arc::new(RecordingSolver {
        page: Some(page),
        requests: Mutex::new(Vec::new()),
    });
    let server = TestServer::start_with_solver(Some(solver.clone()));
    let addr = server.addr();
    install_fixture_source(addr);

    let pages = rpc_ok(
        addr,
        "wasm_source_chapter_content",
        json!({
            "sourceId": "test.fixture.novel",
            "chapterKey": "https://93.184.216.34/chapter/csr-challenge"
        }),
    );
    assert_eq!(pages[0]["kind"], "text");
    assert_eq!(pages[0]["text"], "Verified chapter text.");

    let requests = solver.requests.lock().expect("requests lock");
    assert_eq!(
        requests.len(),
        1,
        "solver invoked once for the challenged page"
    );
    assert_eq!(
        requests[0].url,
        "https://93.184.216.34/chapter/csr-challenge"
    );
    drop(requests);

    // The solved page is cached in the engine, so the same call no longer
    // needs the solver.
    let again = rpc_ok(
        addr,
        "wasm_source_chapter_content",
        json!({
            "sourceId": "test.fixture.novel",
            "chapterKey": "https://93.184.216.34/chapter/csr-challenge"
        }),
    );
    assert_eq!(again[0]["text"], "Verified chapter text.");
    assert_eq!(solver.requests.lock().expect("requests lock").len(), 1);
}

#[test]
fn webview_challenge_cancelled_reports_error_to_web_ui() {
    let solver = Arc::new(RecordingSolver {
        page: None,
        requests: Mutex::new(Vec::new()),
    });
    let server = TestServer::start_with_solver(Some(solver.clone()));
    let addr = server.addr();
    install_fixture_source(addr);

    let error = rpc_err(
        addr,
        "wasm_source_chapter_content",
        json!({
            "sourceId": "test.fixture.novel",
            "chapterKey": "https://93.184.216.34/book/2/csr-challenge"
        }),
    );
    assert!(error.contains("cancelled"), "{error}");
    assert_eq!(solver.requests.lock().expect("requests lock").len(), 1);
}

#[test]
fn legacy_preferences_reject_incomplete_batches_and_retry_after_repair() {
    let server = TestServer::start();
    let addr = server.addr();
    let old = server.data_dir().join("preferences.json");
    let db = server
        .data_dir()
        .join("library.sqlite3")
        .display()
        .to_string();
    let set = |value: &str| {
        rpc_ok(
            addr,
            "prefs_set",
            json!({"key":"flutter.theme","valueType":"String","value":value}),
        );
    };
    set("existing");
    let invalid_values = [
        String::new(),
        "{".to_string(),
        "{} trailing".to_string(),
        r#"{"a":{"type":"Bool","value":true},"a":{"type":"Bool","value":false}}"#.to_string(),
        json!({"flutter.storage.googleDriveTokens.v1":{"type":"Int","value":"wrong"}}).to_string(),
        json!({"community.supabaseSession.v1":{"type":"String","value":7}}).to_string(),
        json!({
            "flutter.first": {"type":"Bool","value":true},
            "flutter.last": {"type":"Int","value":"invalid"}
        })
        .to_string(),
        json!({
            "flutter.first": {"type":"Bool","value":true},
            "flutter.last": {"type":"String","value":"x".repeat(512 * 1024)}
        })
        .to_string(),
    ];
    for invalid in invalid_values {
        std::fs::write(&old, &invalid).expect("seed invalid import");
        let visible = rpc_ok(addr, "prefs_get_all", json!({}));
        assert_eq!(visible.as_object().expect("settings map").len(), 1);
        assert!(visible.get("flutter.theme").is_some());
        set("newer");
        assert_eq!(
            std::fs::read_to_string(&old).expect("bad import preserved"),
            invalid
        );
        let rows = nextreader_engine::api::kv_get_all(db.clone()).expect("stored settings");
        assert_eq!(rows.len(), 1, "no partial import");
        assert_eq!(rows[0].value_json, "\"newer\"");
        assert!(
            rpc_err(addr, "prefs_remove", json!({"key":"flutter.first"})).contains("preferences")
        );
        assert!(rpc_err(addr, "prefs_clear", json!({"prefix":"flutter."})).contains("preferences"));
    }
    std::fs::write(
        &old,
        json!({
            "flutter.theme":{"type":"String","value":"legacy"},
            "flutter.first":{"type":"Bool","value":true},
            "flutter.last":{"type":"Int","value":4}
        })
        .to_string(),
    )
    .expect("repair old file");
    let visible = rpc_ok(addr, "prefs_get_all", json!({}));
    assert_eq!(visible["flutter.theme"]["value"], "newer");
    assert_eq!(visible["flutter.first"]["value"], true);
    assert_eq!(visible["flutter.last"]["value"], 4);
    assert!(!old.exists());
}

#[test]
fn legacy_preferences_native_and_server_markers_remain_independent() {
    use nextreader_engine::data::kv::{KvEntry, LegacySource, import_legacy};
    for native_first in [true, false] {
        let server = TestServer::start();
        let addr = server.addr();
        let db = server
            .data_dir()
            .join("library.sqlite3")
            .display()
            .to_string();
        let old = server.data_dir().join("preferences.json");
        let native = || {
            import_legacy(
                &db,
                LegacySource::Native,
                vec![KvEntry {
                    key: "flutter.native".into(),
                    value_type: "Bool".into(),
                    value_json: "true".into(),
                }],
            )
            .expect("native import");
        };
        let web = || {
            std::fs::write(
                &old,
                json!({"flutter.web":{"type":"String","value":"browser"}}).to_string(),
            )
            .expect("old server settings");
            rpc_ok(addr, "prefs_get_all", json!({}));
            assert!(!old.exists());
        };
        if native_first {
            native();
            web();
        } else {
            web();
            native();
        }
        let prefs = rpc_ok(addr, "prefs_get_all", json!({}));
        assert_eq!(prefs["flutter.native"]["value"], true);
        assert_eq!(prefs["flutter.web"]["value"], "browser");
        rpc_ok(addr, "prefs_clear", json!({"prefix":"flutter."}));
        native();
        web();
        assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    }
}

#[test]
fn legacy_preferences_limits_and_completed_import_survive_repeated_startup() {
    let server = TestServer::start();
    let addr = server.addr();
    let old = server.data_dir().join("preferences.json");
    // An oversized but otherwise well-formed object must remain recoverable.
    let wrapped = format!("{{{}}}", " ".repeat(16 * 1024 * 1024));
    std::fs::write(&old, &wrapped).expect("oversized file");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    assert_eq!(
        std::fs::metadata(&old)
            .expect("oversized import preserved")
            .len(),
        wrapped.len() as u64
    );
    let too_many = (0..=16 * 1024)
        .map(|n| (n.to_string(), json!({"type":"Int","value":n})))
        .collect::<serde_json::Map<_, _>>();
    std::fs::write(&old, Value::Object(too_many).to_string()).expect("too many keys");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    assert!(old.exists());
    let batch = json!({
        "flutter.keep":{"type":"Int","value":12},
        "flutter.remove":{"type":"Bool","value":false}
    });
    std::fs::write(&old, batch.to_string()).expect("valid file");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), batch);
    let invalid = json!({"flutter.bad":{"type":"Bool","value":"wrong"}}).to_string();
    std::fs::write(&old, &invalid).expect("bad file after successful import");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), batch);
    assert_eq!(
        std::fs::read_to_string(&old).expect("bad file preserved"),
        invalid
    );
    rpc_ok(addr, "prefs_remove", json!({"key":"flutter.remove"}));
    std::fs::write(&old, batch.to_string()).expect("simulate interruption before legacy cleanup");
    assert_eq!(
        rpc_ok(addr, "prefs_get_all", json!({})),
        json!({"flutter.keep":{"type":"Int","value":12}})
    );
    assert!(!old.exists());
}

#[cfg(target_os = "windows")]
#[test]
fn legacy_preferences_pending_vault_does_not_resurrect_removed_or_cleared_settings() {
    let server = TestServer::start();
    let addr = server.addr();
    let old = server.data_dir().join("preferences.json");
    let vault = server.data_dir().join("vault.json");
    let key = "storage.googleDriveTokens.v1";
    let batch = json!({
        "flutter.storage.googleDriveTokens.v1":{"type":"String","value":"synthetic"},
        "flutter.font":{"type":"String","value":"serif"},
        "flutter.style.bold":{"type":"Bool","value":true},
        "flutter.style.scale":{"type":"Double","value":1.5},
        "flutter.theme":{"type":"String","value":"dark"}
    });
    std::fs::write(&old, batch.to_string()).expect("legacy preferences");
    std::fs::write(&vault, b"NRDPAPI1invalid").expect("temporary failure");
    let visible = rpc_ok(addr, "prefs_get_all", json!({}));
    assert_eq!(visible.as_object().expect("prefs").len(), 4);
    assert!(
        visible
            .get("flutter.storage.googleDriveTokens.v1")
            .is_none()
    );
    rpc_ok(addr, "prefs_remove", json!({"key":"flutter.font"}));
    rpc_ok(addr, "prefs_clear", json!({"prefix":"flutter.style."}));
    let remaining = json!({"flutter.theme":{"type":"String","value":"dark"}});
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), remaining);
    assert_eq!(
        std::fs::read_to_string(&old).expect("secret preserved"),
        batch.to_string()
    );
    std::fs::remove_file(vault).expect("restore vault");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), remaining);
    assert!(!old.exists());
    assert_eq!(
        nextreader_engine::data::credentials::read(
            &server
                .data_dir()
                .join("library.sqlite3")
                .display()
                .to_string(),
            key
        )
        .expect("migrated secret")
        .as_deref(),
        Some("synthetic")
    );
}

#[cfg(target_os = "windows")]
fn library_path(server: &TestServer) -> String {
    server
        .data_dir()
        .join("library.sqlite3")
        .display()
        .to_string()
}

#[cfg(target_os = "windows")]
#[test]
fn community_submission_reviews_are_local_and_bound_to_the_account_and_operation() {
    use nextreader_engine::data::credentials;
    let server = TestServer::start();
    let addr = server.addr();
    let db = library_path(&server);
    let review = "community_review_submission";
    for params in [json!({}), json!({"kind":1}), json!({"kind":"plugin"})] {
        assert_eq!(rpc_err(addr, review, params), "community.rejected");
    }

    // No provider. Even an expired fixture session must be reviewable locally.
    let origin = format!("http://{addr}");
    let config = rpc_ok(addr, "sync_config_load", json!({}));
    rpc_ok(
        addr,
        "sync_config_project",
        json!({"url":origin,"anonKey":"fixture-public","revision":config["revision"]}),
    );
    assert_eq!(
        rpc_err(addr, review, json!({"kind":"badge"})),
        "community.signedOut"
    );
    let sign_in = |user: &str| {
        let session = json!({
            "projectUrl":origin, "userId":user, "email":format!("{user}@example.test"),
            "accessToken":"fixture-access", "refreshToken":"fixture-renewal", "expiresAtMs":1
        });
        credentials::replace(
            &db,
            "community.supabaseSession.v1",
            Some(session.to_string()),
        )
        .expect("seed local account");
    };
    sign_in("first");
    let [badge, proof, story, art, check_in] =
        ["badge", "proof", "story", "art", "check_in"].map(|kind| {
            let result = rpc_ok(addr, review, json!({"kind":kind,"db":"ignored"}));
            let approval = result["approval"].as_str().expect("opaque approval");
            assert!(nextreader_engine::domain::valid_position_revision(approval));
            assert_eq!(
                result,
                json!({"account":"first@example.test","destination":origin,"approval":approval})
            );
            approval.to_owned()
        });
    assert_eq!(
        std::collections::HashSet::from([&badge, &proof, &story, &art, &check_in]).len(),
        5
    );
    let reviewed_stats = "community_sync_reviewed_reading_stats";
    let evaluate = "community_evaluate_reviewed_achievements";
    let [totals, speed, achievements] = ["reading_stats", "reading_stats_speed", "achievements"]
        .map(|kind| {
            let result = rpc_ok(addr, review, json!({"kind":kind}));
            result["approval"]
                .as_str()
                .expect("owner review")
                .to_owned()
        });
    let stats = |approval: &str, include_speed: bool| json!({"today":20000,"approved":true,"speedApproved":include_speed,"approval":approval});
    assert_eq!(rpc_err(addr, evaluate, json!({})), "community.rejected");
    assert_eq!(
        rpc_err(
            addr,
            reviewed_stats,
            json!({"today":20000,"approved":true,"speedApproved":false})
        ),
        "community.rejected"
    );
    assert_eq!(
        rpc_err(addr, reviewed_stats, stats(&totals, true)),
        "community.stale"
    );
    assert_eq!(
        rpc_err(addr, evaluate, json!({"approval":speed})),
        "community.stale"
    );
    let claim = "community_claim_check_in";
    assert_eq!(rpc_err(addr, claim, json!({})), "community.rejected");
    assert_eq!(
        rpc_err(addr, claim, json!({"approval":badge})),
        "community.stale"
    );
    let spend = json!({"itemType":"BADGE","itemId":"star","cost":3});
    let mut wrong = spend.clone();
    wrong["approval"] = json!(proof);
    assert_eq!(
        rpc_err(addr, "community_spend", json!({"input":wrong})),
        "community.stale"
    );
    sign_in("second");
    for (token, include_speed) in [(&totals, false), (&speed, true)] {
        assert_eq!(
            rpc_err(addr, reviewed_stats, stats(token, include_speed)),
            "community.stale"
        );
    }
    assert_eq!(
        rpc_err(addr, evaluate, json!({"approval":achievements})),
        "community.stale"
    );
    assert_eq!(
        rpc_err(addr, claim, json!({"approval":check_in})),
        "community.stale"
    );
    for (method, mut input, token) in [
        ("community_spend", spend, badge),
        (
            "community_submit_proof",
            json!({"badgeId":"star","transactionId":"123","paymentMethod":"cash","proofImageUrl":""}),
            proof,
        ),
        (
            "community_publish_book",
            json!({"title":"Night","author":"","description":"","genres":"",
                "chapterTitle":"","chapterContent":"The night began.","language":"en"}),
            story,
        ),
        (
            "community_submit_art",
            json!({"characterName":"Artist","bookTitle":"Night","bookAuthor":"",
                "imageUrl":"https://public.example/image","description":"","aiModel":"",
                "prompt":"","tags":[]}),
            art,
        ),
    ] {
        assert_eq!(
            rpc_err(addr, method, json!({"input":input})),
            "community.rejected"
        );
        input["approval"] = Value::String(token);
        assert_eq!(
            rpc_err(addr, method, json!({"input":input})),
            "community.stale"
        );
    }
}

#[cfg(target_os = "windows")]
#[test]
fn community_auth_requires_the_reviewed_project_and_revision_on_http() {
    let server = TestServer::start();
    let addr = server.addr();
    let origin = format!("http://{addr}");
    let old = rpc_ok(addr, "sync_config_load", json!({}));
    rpc_ok(
        addr,
        "sync_config_project",
        json!({
            "url":origin, "anonKey":"fixture-public", "revision":old["revision"]
        }),
    );
    let current = rpc_ok(addr, "sync_config_load", json!({}));
    let login = "community_login_at";
    let reset = "community_reset_password_at";
    let input =
        json!({"email":"reader@example.test","password":"synthetic-pass","username":"Reader"});
    assert_eq!(
        rpc_err(addr, login, json!({"input":input,"signup":true})),
        "community.rejected"
    );
    assert_eq!(
        rpc_err(addr, reset, json!({"email":input["email"]})),
        "community.rejected"
    );
    for (revision, approved) in [
        (&old["revision"], origin.as_str()),
        (&current["revision"], "https://other.example.test"),
    ] {
        for signup in [false, true] {
            assert_eq!(
                rpc_err(
                    addr,
                    login,
                    json!({
                        "input":input, "signup":signup, "revision":revision, "approvedUrl":approved
                    })
                ),
                "community.stale"
            );
        }
        assert_eq!(
            rpc_err(
                addr,
                reset,
                json!({
                    "email":input["email"], "revision":revision, "approvedUrl":approved
                })
            ),
            "community.stale"
        );
    }
}

#[cfg(target_os = "windows")]
#[test]
fn legacy_preferences_malformed_file_cannot_prevent_sign_out() {
    use nextreader_engine::data::credentials;
    let server = TestServer::start();
    let addr = server.addr();
    let old = server.data_dir().join("preferences.json");
    let key = "community.supabaseSession.v1";
    let db = library_path(&server);
    credentials::replace(&db, key, Some("active".into())).expect("active account");
    std::fs::write(&old, "{").expect("truncated settings");
    rpc_ok(addr, "community_sign_out", json!({}));
    assert!(credentials::read(&db, key).expect("signed out").is_none());
    assert_eq!(std::fs::read_to_string(&old).expect("retained"), "{");
    std::fs::write(
        &old,
        json!({"flutter.community.supabaseSession.v1":{"type":"String","value":"stale"}})
            .to_string(),
    )
    .expect("repair");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    assert!(credentials::read(&db, key).expect("after repair").is_none());
    assert!(!old.exists());
}

#[test]
fn cloud_credentials_never_cross_the_client_vault_boundary() {
    let server = TestServer::start();
    for key in [
        "storage.googleDriveTokens.v1",
        "community.supabaseSession.v1",
        "future",
        "",
    ] {
        let entry = json!({"namespace":"nextreader_cloud","key":key,"value":"private","expected":"previous"});
        for method in ["vault_read", "vault_replace"] {
            assert_eq!(
                rpc_err(server.addr(), method, entry.clone()),
                "cloud.rejected"
            );
        }
        for method in [
            "cloud_credential_read",
            "cloud_credential_replace",
            "cloud_replace_if_unchanged",
        ] {
            let error = rpc_err(server.addr(), method, entry.clone());
            assert!(error.contains("unknown RPC method"));
            assert!(!error.contains("private") && !error.contains("previous"));
        }
    }
    assert!(!server.data_dir().join("vault.json").exists());
}

#[test]
fn cloud_credentials_are_rejected_in_preferences() {
    let server = TestServer::start();
    for key in [
        "flutter.storage.googleDriveTokens.v1",
        "storage.googleDriveTokens.v1",
        "flutter.community.supabaseSession.v1",
        "community.supabaseSession.v1",
    ] {
        let error = rpc_err(
            server.addr(),
            "prefs_set",
            json!({"key": key, "valueType": "String", "value": "sensitive"}),
        );
        assert!(error.contains("vault"));
        assert!(!error.contains("sensitive"));
    }
}

#[cfg(target_os = "windows")]
#[test]
fn cloud_credentials_move_from_both_preference_stores_before_rpc_returns() {
    let server = TestServer::start();
    let addr = server.addr();
    let db = library_path(&server);
    let old = server.data_dir().join("preferences.json");
    let drive = "storage.googleDriveTokens.v1";
    let session = "community.supabaseSession.v1";
    let drive_secret = json!({"accessToken":"syntheticDrive","refreshToken":"refresh"}).to_string();
    let session_secret = json!({"accessToken":"syntheticSession"}).to_string();
    nextreader_engine::api::kv_set(
        db.clone(),
        format!("flutter.{drive}"),
        "String".into(),
        json!(drive_secret).to_string(),
    )
    .expect("seed old DB");
    std::fs::write(
        &old,
        json!({
            "storage.googleDriveTokens.v1": {"type":"String", "value":"stale"},
            "community.supabaseSession.v1": {"type":"String", "value":session_secret},
            "flutter.theme": {"type":"String", "value":"dark"}
        })
        .to_string(),
    )
    .expect("seed old file");
    let prefs = rpc_ok(addr, "prefs_get_all", json!({}));
    assert_eq!(
        prefs,
        json!({"flutter.theme":{"type":"String","value":"dark"}})
    );
    assert!(!old.exists());
    let remaining = nextreader_engine::api::kv_get_all(db.clone()).expect("read DB");
    assert_eq!(remaining.len(), 1);
    assert_eq!(remaining[0].key, "flutter.theme");
    for (key, expected) in [(drive, drive_secret), (session, session_secret)] {
        assert_eq!(
            nextreader_engine::data::credentials::read(&db, key).expect("shared secret"),
            Some(expected.clone())
        );
        let request = json!({"namespace":"nextreader_cloud","key":key});
        for method in ["vault_read", "vault_replace"] {
            assert_eq!(rpc_err(addr, method, request.clone()), "cloud.rejected");
        }
        assert_eq!(
            nextreader_engine::data::credentials::read(&db, key).expect("unchanged"),
            Some(expected)
        );
    }
    assert!(
        !server.data_dir().join("vault.json").exists(),
        "cloud credentials have a single owner"
    );
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), prefs);
}

#[cfg(target_os = "windows")]
#[test]
fn cloud_credentials_are_shared_between_windows_and_web_with_stale_refresh_protection() {
    use nextreader_engine::data::credentials;
    let server = TestServer::start();
    let addr = server.addr();
    let db = library_path(&server);
    let key = "community.supabaseSession.v1";
    let native = "synthetic-private-native-session";
    credentials::replace(&db, key, Some(native.into())).expect("native sign in");
    // Both clients use the same Rust CAS. Two renewals of the same session
    // may race, but only one can replace the observed value.
    let replace = |expected: &str, value: &str| {
        credentials::replace_if_unchanged(&db, key, Some(expected.into()), Some(value.into()))
            .expect("renewal")
    };
    let first = "synthetic-private-rotation-a";
    let second = "synthetic-private-rotation-b";
    let winner = std::thread::scope(|scope| {
        let a = scope.spawn(|| replace(native, first));
        let b = replace(native, second);
        assert_ne!(a.join().expect("concurrent renewal"), b);
        if b { second } else { first }
    });
    assert_eq!(
        credentials::read(&db, key).expect("rotated").as_deref(),
        Some(winner)
    );
    // Close the idle handles before examining the files. A concurrent WAL
    // checkpoint between these two reads can otherwise hide the envelope
    // from both byte snapshots even though the same row was just decrypted.
    nextreader_engine::api::release_idle_library(db.clone());
    let mut protected = false;
    for path in [db.clone(), format!("{db}-wal")] {
        let bytes = match std::fs::read(path) {
            Ok(data) => data,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
            Err(error) => panic!("read synthetic library: {error}"),
        };
        protected |= bytes.windows(8).any(|s| s == b"NRDPAPI1");
        for secret in [native, first, second] {
            assert!(!bytes.windows(secret.len()).any(|s| s == secret.as_bytes()));
        }
    }
    assert!(protected, "the SQL store contains DPAPI envelopes");
    credentials::replace(&db, key, None).expect("native sign out");
    assert!(!replace(winner, "late"));
    let stale = server.data_dir().join("preferences.json");
    std::fs::write(
        &stale,
        json!({"flutter.community.supabaseSession.v1":{"type":"String","value":"stale"}})
            .to_string(),
    )
    .expect("stale legacy file");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    assert!(credentials::read(&db, key).expect("signed out").is_none());
    assert!(!stale.exists());
    credentials::replace(&db, key, Some(native.into())).expect("new account");
    rpc_ok(addr, "community_sign_out", json!({}));
    assert!(!replace(native, "late"));
    credentials::import(&db, key, "legacy native value".into()).expect("old native preferences");
    assert_eq!(credentials::read(&db, key).expect("web sign out"), None);
}

#[cfg(target_os = "windows")]
#[test]
fn cloud_credentials_upgrade_preserves_other_vault_namespaces() {
    let server = TestServer::start();
    let addr = server.addr();
    let db = library_path(&server);
    let path = server.data_dir().join("vault.json");
    let previous = json!({"nextreader_cloud":{"storage.googleDriveTokens.v1":"protected"},"nextreader_lock":{"pin":"hash"}});
    let encrypted = nextreader_server::dpapi::protect_vault_bytes(previous.to_string().as_bytes())
        .expect("legacy file");
    std::fs::write(&path, encrypted).expect("old encrypted vault");
    rpc_ok(addr, "prefs_get_all", json!({}));
    assert_eq!(
        nextreader_engine::data::credentials::read(&db, "storage.googleDriveTokens.v1")
            .expect("migrated"),
        Some("protected".into())
    );
    assert_eq!(
        rpc_ok(
            addr,
            "vault_read",
            json!({"namespace":"nextreader_lock","key":"pin"})
        ),
        json!("hash")
    );
    let bytes = std::fs::read(path).expect("preserved namespace");
    assert!(bytes.starts_with(b"NRDPAPI1"));
    let clear = nextreader_server::dpapi::unprotect_vault_bytes(&bytes).expect("open");
    assert_eq!(
        serde_json::from_slice::<Value>(&clear).expect("vault"),
        json!({"nextreader_lock":{"pin":"hash"}})
    );
}

#[cfg(target_os = "windows")]
#[test]
fn cloud_credentials_after_startup_do_not_wait_on_the_library_lock() {
    use nextreader_server::{ServerState, platform, rpc};
    let data = tempfile::tempdir().expect("isolated data");
    let state = ServerState::new(ServerConfig::new(data.path())).expect("server state");
    platform::prefs_get_all(&state).expect("initial preference migration");
    let key = "community.supabaseSession.v1";
    nextreader_engine::data::credentials::replace(&state.db_path(), key, Some("local".into()))
        .expect("account");
    let state = &state;
    std::thread::scope(|scope| {
        let db = state
            .db_lock
            .lock()
            .expect("simulate an active book import");
        let (tx, rx) = std::sync::mpsc::channel();
        scope.spawn(move || {
            let result = rpc::dispatch(state, "community_sign_out", &json!({}));
            let _ = tx.send(result);
        });
        let result = rx.recv_timeout(Duration::from_secs(2));
        drop(db);
        result
            .expect("sign-out remains independent after migration")
            .expect("account sign out");
    });
    assert!(
        nextreader_engine::data::credentials::read(&state.db_path(), key)
            .expect("signed out")
            .is_none()
    );
}

#[cfg(target_os = "windows")]
#[test]
fn cloud_credentials_never_overwrite_newer_vault_or_return_after_logout() {
    use nextreader_engine::data::credentials;
    let server = TestServer::start();
    let addr = server.addr();
    let old = server.data_dir().join("preferences.json");
    let db = library_path(&server);
    let key = "community.supabaseSession.v1";
    credentials::replace(&db, key, Some("newer".into())).expect("active account");
    let stale = json!({"flutter.community.supabaseSession.v1":{"type":"String","value":"older"}});
    std::fs::write(&old, stale.to_string()).expect("simulate interrupted previous upgrade");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    assert_eq!(
        credentials::read(&db, key).expect("current").as_deref(),
        Some("newer")
    );
    assert!(!old.exists());
    std::fs::write(&old, stale.to_string()).expect("simulate interruption before sign-out");
    rpc_ok(addr, "community_sign_out", json!({}));
    assert!(!old.exists());
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    assert!(credentials::read(&db, key).expect("signed out").is_none());
}

#[cfg(target_os = "windows")]
#[test]
fn cloud_credentials_preserve_originals_when_vault_is_broken_and_retry() {
    use nextreader_engine::data::credentials;
    let server = TestServer::start();
    let addr = server.addr();
    let old = server.data_dir().join("preferences.json");
    let vault = server.data_dir().join("vault.json");
    let db = library_path(&server);
    let secret = "syntheticPrivate";
    let key = "community.supabaseSession.v1";
    nextreader_engine::api::kv_set(
        db.clone(),
        key.to_string(),
        "String".into(),
        json!(secret).to_string(),
    )
    .expect("seed DB");
    let legacy = json!({"flutter.storage.googleDriveTokens.v1":{"type":"String","value":secret}});
    std::fs::write(&old, legacy.to_string()).expect("seed file");
    std::fs::write(&vault, b"NRDPAPI1invalid").expect("unreadable vault");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    rpc_ok(
        addr,
        "prefs_set",
        json!({"key":"flutter.theme","valueType":"String","value":"light"}),
    );
    assert_eq!(
        rpc_ok(addr, "prefs_get_all", json!({})),
        json!({"flutter.theme":{"type":"String","value":"light"}})
    );
    rpc_ok(addr, "prefs_clear", json!({"prefix":""}));
    let error = rpc_err(addr, "community_sign_out", json!({}));
    assert!(matches!(
        error.as_str(),
        "cloud.storage" | "community.storage"
    ));
    assert!(!error.contains(secret));
    assert_eq!(
        std::fs::read_to_string(&old).expect("legacy original survives"),
        legacy.to_string()
    );
    assert_eq!(
        nextreader_engine::api::kv_get_all(db.clone()).expect("DB survives")[0].key,
        key
    );
    std::fs::remove_file(vault).expect("restore vault availability");
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    for imported in credentials::KEYS {
        assert_eq!(
            credentials::read(&db, imported)
                .expect("recovered account")
                .as_deref(),
            Some(secret)
        );
    }
    assert!(!old.exists());
    assert!(
        nextreader_engine::api::kv_get_all(db)
            .expect("DB cleaned")
            .is_empty()
    );
}

#[cfg(not(target_os = "windows"))]
#[test]
fn cloud_credentials_stay_private_on_an_unsupported_server() {
    let server = TestServer::start();
    let old = server.data_dir().join("preferences.json");
    std::fs::write(
        &old,
        json!({
            "flutter.theme":{"type":"String","value":"dark"},
            "flutter.storage.googleDriveTokens.v1":{"type":"String","value":"secret"}
        })
        .to_string(),
    )
    .expect("seed legacy credentials");
    assert_eq!(
        rpc_ok(server.addr(), "prefs_get_all", json!({})),
        json!({"flutter.theme":{"type":"String","value":"dark"}})
    );
    assert!(old.exists());
    assert_eq!(
        rpc_err(
            server.addr(),
            "community_review_submission",
            json!({"kind":"badge"})
        ),
        "community.storage"
    );
    let entry = json!({"namespace":"nextreader_cloud","key":"storage.googleDriveTokens.v1","value":"token"});
    for method in ["vault_read", "vault_replace"] {
        assert_eq!(
            rpc_err(server.addr(), method, entry.clone()),
            "cloud.rejected"
        );
    }
    assert!(!server.data_dir().join("vault.json").exists());
}

#[test]
fn damaged_native_vault_blocks_server_ownership_before_registration() {
    let dir = tempfile::tempdir().expect("private server profile");
    let path = dir.path().join("vault.dpapi");
    std::fs::write(&path, b"incomplete").expect("synthetic native lock");
    let mut config = ServerConfig::new(dir.path());
    config.bind = "127.0.0.1:0".into();
    let result = start_with_challenge(config, None);
    assert!(matches!(result, Err(ref reason) if reason == "profile.locked"));
    assert_eq!(std::fs::read(path).expect("retained"), b"incomplete");
    for name in [
        "vault.json",
        ".nextreader-server.v1.json",
        "library.sqlite3",
    ] {
        assert!(!dir.path().join(name).exists());
    }
}

#[test]
fn stopping_registered_server_releases_its_idle_profile_before_restart() {
    use nextreader_engine::{api, data::ownership};
    let dir = tempfile::tempdir().expect("private retry profile");
    let path = dir.path();
    let mut config = ServerConfig::new(path);
    config.bind = "127.0.0.1:0".into();
    let running = start_with_challenge(config.clone(), None).expect("start server");
    let db = path.join("library.sqlite3").to_string_lossy().into_owned();
    api::categories(db).expect("use registered profile");
    assert!(ownership::claim(path).is_err());
    running.stop();
    drop(ownership::claim(path).expect("last connection released"));
    start_with_challenge(config, None).expect("restart").stop();
}

#[test]
fn damaged_vault_cannot_open_an_unlocked_session_or_be_replaced() {
    let server = TestServer::start();
    let addr = server.addr();
    let path = server.data_dir().join("vault.json");
    let selection = json!({"namespace":"nextreader_lock","key":"nextreader.privacy.v1"});
    let set =
        json!({"namespace":"nextreader_lock","key":"nextreader.privacy.v1","value":"synthetic"});
    assert!(rpc_ok(addr, "vault_read", selection.clone()).is_null());
    rpc_ok(addr, "vault_replace", set.clone());
    let saved = std::fs::read(&path).expect("working protected file");

    for invalid in [
        &b""[..],
        b" \t\r\n",
        b"NRDPAPI1invalid",
        br#"{"nextreader_lock":{"nextreader.privacy.v1":"private"},"nextreader_lock":{}}"#,
        br#"{"nextreader_lock":{"nextreader.privacy.v1":"private","nextreader.privacy.v1":"second"}}"#,
        br#"{"private": 3}"#,
    ] {
        std::fs::write(&path, invalid).expect("damaged fixture");
        for (method, args) in [
            ("vault_read", selection.clone()),
            ("vault_replace", set.clone()),
            ("vault_replace", selection.clone()),
        ] {
            let error = rpc_err(addr, method, args);
            assert!(!error.is_empty() && !error.contains("private"));
            assert_eq!(std::fs::read(&path).expect("untouched"), invalid);
        }
    }

    std::fs::write(&path, saved).expect("restore working protected file");
    assert_eq!(rpc_ok(addr, "vault_read", selection), "synthetic");
}

#[test]
fn vault_storage_and_fonts_work_across_rpc() {
    let server = TestServer::start();
    let addr = server.addr();

    // 1. Namespaced vault CRUD
    let missing = rpc_ok(
        addr,
        "vault_read",
        json!({ "namespace": "nextreader_lock", "key": "pin" }),
    );
    assert!(missing.is_null());

    rpc_ok(
        addr,
        "vault_replace",
        json!({ "namespace": "nextreader_lock", "key": "pin", "value": "argon2id-hash" }),
    );
    rpc_ok(
        addr,
        "vault_replace",
        json!({ "namespace": "another_namespace", "key": "pin", "value": "other-ns" }),
    );
    assert_eq!(
        rpc_ok(
            addr,
            "vault_read",
            json!({ "namespace": "nextreader_lock", "key": "pin" }),
        ),
        json!("argon2id-hash")
    );
    assert_eq!(
        rpc_ok(
            addr,
            "vault_read",
            json!({ "namespace": "another_namespace", "key": "pin" }),
        ),
        json!("other-ns")
    );
    #[cfg(target_os = "windows")]
    {
        let on_disk = std::fs::read(server.data_dir().join("vault.json")).expect("vault file");
        assert!(
            on_disk.starts_with(b"NRDPAPI1"),
            "Windows server vault must be DPAPI-encrypted on disk"
        );
        assert!(
            !on_disk
                .windows(b"argon2id-hash".len())
                .any(|w| w == b"argon2id-hash"),
            "Windows server vault must not leak plaintext secrets on disk"
        );
    }
    rpc_ok(
        addr,
        "vault_replace",
        json!({ "namespace": "nextreader_lock", "key": "pin", "value": null }),
    );
    assert!(
        rpc_ok(
            addr,
            "vault_read",
            json!({ "namespace": "nextreader_lock", "key": "pin" }),
        )
        .is_null()
    );

    // 2. Backup destination folder + atomic no-overwrite write
    let dir = rpc_ok(addr, "storage_backup_dir", json!({}));
    assert!(dir["id"].as_str().is_some_and(|s| !s.is_empty()));
    assert_eq!(dir["label"], "backups");

    let payload = BASE64.encode(b"NRB-BACKUP-PAYLOAD");
    let written = rpc_ok(
        addr,
        "storage_write_backup",
        json!({ "name": "NextReader-2026-12-18T120000.nrb", "data": payload }),
    );
    assert!(
        std::path::Path::new(written.as_str().expect("written path")).is_file(),
        "backup file created on disk"
    );
    let dup = rpc_err(
        addr,
        "storage_write_backup",
        json!({ "name": "NextReader-2026-12-18T120000.nrb", "data": payload }),
    );
    assert!(dup.contains("already"), "{dup}");
    let bad = rpc_err(
        addr,
        "storage_write_backup",
        json!({ "name": "../escape.nrb", "data": payload }),
    );
    assert!(bad.contains("invalid"), "{bad}");

    // 3. Content-addressed custom reader fonts
    let font_bytes = include_bytes!("../../../app/assets/fonts/Lora.ttf");
    let digest = nextreader_source_host::runtime::sha256_hex(font_bytes);
    let bad_digest = "0".repeat(64);
    let mismatch = rpc_err(
        addr,
        "font_save",
        json!({ "digest": bad_digest, "data": BASE64.encode(font_bytes) }),
    );
    assert!(mismatch.contains("mismatch"), "{mismatch}");
    let invalid = b"fake-sfnt-font-data";
    let invalid_digest = nextreader_source_host::runtime::sha256_hex(invalid);
    let refused = rpc_err(
        addr,
        "font_save",
        json!({ "digest": invalid_digest, "data": BASE64.encode(invalid) }),
    );
    assert!(refused.contains("font.invalid"), "{refused}");

    rpc_ok(
        addr,
        "font_save",
        json!({ "digest": digest, "data": BASE64.encode(font_bytes) }),
    );
    let loaded = rpc_ok(addr, "font_read", json!({ "digest": digest }));
    assert_eq!(
        BASE64
            .decode(loaded.as_str().expect("base64 font"))
            .expect("decode"),
        font_bytes
    );

    rpc_ok(addr, "font_collect", json!({ "keep": [] }));
    assert!(rpc_ok(addr, "font_read", json!({ "digest": digest })).is_null());

    let info = rpc_ok(
        addr,
        "reader_font_save",
        json!({ "data": BASE64.encode(font_bytes) }),
    );
    assert_eq!(info["digest"], digest);
    assert_eq!(info["size"], font_bytes.len());
    assert!(info["name"].as_str().expect("font name").contains("Lora"));
    let loaded = rpc_ok(addr, "reader_font_read", info.clone());
    assert_eq!(loaded, BASE64.encode(font_bytes));
    let wrong = rpc_err(
        addr,
        "reader_font_read",
        json!({ "digest": digest, "name": "different" }),
    );
    assert!(wrong.contains("mismatch"), "{wrong}");
    // A second tab already switched fonts. Clearing its predecessor must
    // preserve that newer selection, even across collection and reopen.
    let key = "flutter.readerFont.v1";
    let selection = info.to_string();
    rpc_ok(
        addr,
        "prefs_set",
        json!({"key": key, "valueType": "String", "value": selection}),
    );
    let clear = |id: &str| rpc_ok(addr, "reader_font_deselect", json!({"digest": id}));
    clear(&bad_digest);
    assert_eq!(
        rpc_ok(addr, "prefs_get_all", json!({}))[key]["value"],
        selection
    );
    rpc_ok(addr, "reader_font_collect", json!({ "keep": [] }));
    assert_eq!(rpc_ok(addr, "reader_font_read", info.clone()), loaded);
    clear(&digest);
    clear(&digest);
    assert!(rpc_ok(addr, "prefs_get_all", json!({})).get(key).is_none());
    rpc_ok(addr, "reader_font_collect", json!({ "keep": [] }));
    assert!(rpc_ok(addr, "reader_font_read", info).is_null());

    let audio = b"RIFF\x26\0\0\0WAVEfmt \x10\0\0\0\x01\0\x01\0\x40\x1f\0\0\x80\x3e\0\0\x02\0\x10\0data\x02\0\0\0\0\0";
    rpc_ok(
        addr,
        "validate_wave",
        json!({ "header": BASE64.encode(audio), "size": audio.len() }),
    );
    rpc_err(
        addr,
        "validate_wave",
        json!({ "header": BASE64.encode(audio), "size": audio.len() + 1 }),
    );

    // 4. Server-persisted SharedPreferences (`<data-dir>/preferences.json`)
    rpc_ok(
        addr,
        "prefs_set",
        json!({ "key": "flutter.theme", "valueType": "String", "value": "dark" }),
    );
    rpc_ok(
        addr,
        "prefs_set",
        json!({ "key": "flutter.incognito", "valueType": "Bool", "value": true }),
    );
    rpc_ok(
        addr,
        "prefs_set",
        json!({ "key": "flutter.columns", "valueType": "Int", "value": 4 }),
    );
    rpc_ok(
        addr,
        "prefs_set",
        json!({ "key": "flutter.scale", "valueType": "Double", "value": 1.25 }),
    );
    rpc_ok(
        addr,
        "prefs_set",
        json!({ "key": "flutter.repos", "valueType": "StringList", "value": ["https://a.example"] }),
    );
    let all = rpc_ok(addr, "prefs_get_all", json!({}));
    assert_eq!(all["flutter.theme"]["value"], "dark");
    assert_eq!(all["flutter.incognito"]["value"], true);
    assert_eq!(all["flutter.columns"]["value"], 4);
    assert_eq!(all["flutter.scale"]["value"], 1.25);
    assert_eq!(all["flutter.repos"]["value"][0], "https://a.example");
    assert!(server.data_dir().join("library.sqlite3").is_file());
    let kv_rows = nextreader_engine::api::kv_get_all(
        server
            .data_dir()
            .join("library.sqlite3")
            .to_string_lossy()
            .into_owned(),
    )
    .expect("kv_get_all");
    assert_eq!(kv_rows.len(), 5);

    rpc_ok(addr, "prefs_remove", json!({ "key": "flutter.columns" }));
    let after_rm = rpc_ok(addr, "prefs_get_all", json!({}));
    assert!(after_rm.get("flutter.columns").is_none());

    rpc_ok(
        addr,
        "prefs_clear",
        json!({ "prefix": "flutter.", "allowList": ["flutter.theme"] }),
    );
    let after_clear = rpc_ok(addr, "prefs_get_all", json!({}));
    assert!(after_clear.get("flutter.theme").is_none());
    assert!(after_clear.get("flutter.incognito").is_some());

    // 5. The old web request shape remains valid for a real chapter.
    let saved = rpc_ok(
        addr,
        "save_book",
        json!({
            "title": "Translations", "author":"A. River",
            "chapters":[{"title":"One", "text":"First"}, {"title":"Two", "text":"Second"},{"title":"Chapter 3", "text":"Last"}]
        }),
    );
    let id = &saved["id"];
    rpc_ok(
        addr,
        "translation_save",
        json!({
            "entry": {
                "bookId": id,
                "chapterIndex": 2,
                "title": "Chapter 3",
                "sourceLang": "auto",
                "targetLang": "en",
                "sourceHash": "abc123",
                "text": "Translated chapter text.",
                "updatedAtMs": 1700000000
            }
        }),
    );
    let loaded = rpc_ok(
        addr,
        "translation_get",
        json!({ "bookId": id, "chapterIndex": 2 }),
    );
    assert_eq!(loaded["text"], "Translated chapter text.");
    assert_eq!(loaded["targetLang"], "en");

    let list = rpc_ok(addr, "translation_list", json!({ "bookId": id }));
    assert_eq!(list.as_array().expect("list").len(), 1);
    assert_eq!(list[0]["title"], "Chapter 3");
    assert_eq!(list[0]["charCount"], 24);

    rpc_ok(
        addr,
        "translation_delete",
        json!({ "bookId": id, "chapterIndex": 2 }),
    );
    assert!(
        rpc_ok(
            addr,
            "translation_get",
            json!({ "bookId": id, "chapterIndex": 2 }),
        )
        .is_null()
    );
}

fn translation_book(addr: SocketAddr) -> u32 {
    let book = rpc_ok(
        addr,
        "save_book",
        json!({
            "title": "Lighthouse", "author":"A. River",
            "chapters":[{"title":"Pier", "text":"The last ferry."}]
        }),
    );
    book["id"].as_u64().expect("id") as u32
}

#[test]
fn reviewed_book_removal_preserves_edits_until_a_fresh_confirmation() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = translation_book(addr);
    let review = "review_book_removal";
    let remove = "remove_reviewed_book";
    let book = json!({"id":id,"db":"ignored"});
    let changed = "bookRemoval.changed";
    assert_eq!(
        rpc_err(addr, review, json!({"id":-1})),
        "invalid parameter 'id'"
    );
    let old = rpc_ok(addr, review, book.clone());
    assert!(
        old.as_str()
            .is_some_and(nextreader_engine::domain::valid_position_revision)
    );
    assert_eq!(
        rpc_err(addr, remove, json!({"id":id,"review":"bad"})),
        changed
    );
    rpc_ok(addr, "bookmark", json!({"id":id,"index":0,"value":true}));
    assert_eq!(
        rpc_err(addr, remove, json!({"id":id,"review":old})),
        changed
    );
    assert_eq!(
        rpc_ok(addr, "contents", book.clone())[0]["bookmarked"],
        true
    );
    let fresh = rpc_ok(addr, review, book.clone());
    assert_ne!(fresh, old);
    let apply = json!({"id":id,"review":fresh});
    assert_eq!(rpc_ok(addr, remove, apply.clone()), Value::Null);
    assert_eq!(rpc_ok(addr, "list_books", json!({})), json!([]));
    assert_eq!(rpc_err(addr, review, book), changed);
    assert_eq!(rpc_err(addr, remove, apply), changed);
}

#[test]
fn translation_rpc_checks_the_original_and_cascades_on_removal() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = translation_book(addr);
    let key = json!({"bookId":id,"chapterIndex":0,"matching":true});
    let entry = json!({"bookId":id,"chapterIndex":0, "title":"Pier", "sourceLang":"en", "targetLang":"fr",
        "text":"Le ferry 🛥", "sourceHash":"", "updatedAtMs":1700000001234i64});
    let save = |original: &str| json!({"entry":entry,"original":original});
    let open = || rpc_ok(addr, "open_reader_chapter", json!({"id":id,"index":0}));
    let first = open();
    assert!(first["translation"].is_null());
    assert_eq!(first["translationUnavailable"], false);
    let staged = rpc_ok(addr, "preload_reader_chapter", json!({"id":id,"index":0}));
    assert!(staged["identity"].is_string());
    assert!(staged["reading"]["position"].is_null());
    assert!(staged.get("translation").is_none());
    rpc_ok(addr, "translation_save", save("The last ferry."));
    let resumed = rpc_ok(
        addr,
        "open_preloaded_chapter",
        json!({"id":id,"index":0,"identity":staged["identity"]}),
    );
    assert_eq!(resumed["translation"], entry["text"]);
    assert!(resumed.get("reading").is_none());
    let opened = open();
    assert_eq!(resumed["position"], opened["reading"]["position"]);
    assert_eq!(opened["translation"], entry["text"]);
    assert_eq!(opened["translationUnavailable"], false);
    assert_eq!(opened["reading"], first["reading"]);
    assert_eq!(
        opened["reading"],
        rpc_ok(addr, "read_prepared_chapter", json!({"id":id,"index":0}))
    );
    assert!(opened.get("sourceHash").is_none());
    let summaries = rpc_ok(addr, "translation_list", json!({}));
    assert_eq!(summaries[0]["charCount"], 11);
    assert!(summaries[0].get("text").is_none());
    assert!(summaries[0].get("sourceHash").is_none());
    assert!(
        !server
            .data_dir()
            .join(format!("translations/{id}/0.json"))
            .exists()
    );
    assert!(!rpc_err(addr, "translation_save", save("A different chapter.")).is_empty());
    let stored = rpc_ok(addr, "translation_get", key.clone());
    assert_eq!(stored["text"], entry["text"]);
    assert!(
        !stored["sourceHash"]
            .as_str()
            .expect("Rust fingerprint")
            .is_empty()
    );
    assert_eq!(stored["updatedAtMs"], 1700000001234i64);
    let db = server
        .data_dir()
        .join("library.sqlite3")
        .display()
        .to_string();
    let mut native = nextreader_engine::api::translation_get(db.clone(), id, 0, true)
        .expect("read web translation from the native engine")
        .expect("shared entry");
    assert_eq!(native.text, "Le ferry 🛥");
    native.text = "Le dernier ferry.".into();
    native.updated_at_ms += 1;
    nextreader_engine::api::translation_save(db, native, Some("The last ferry.".into()))
        .expect("save on native");
    assert_eq!(open()["translation"], "Le dernier ferry.");
    assert!(!rpc_err(addr, "translation_save", save("The last ferry.")).is_empty());
    assert_eq!(
        rpc_ok(addr, "translation_get", key.clone())["text"],
        "Le dernier ferry."
    );
    rpc_ok(addr, "remove_book", json!({"id":id}));
    assert_eq!(rpc_ok(addr, "translation_list", json!({})), json!([]));
    assert!(!rpc_err(addr, "open_reader_chapter", json!({"id":id,"index":0})).is_empty());
    assert!(rpc_ok(addr, "translation_get", key).is_null());
    assert!(!rpc_err(addr, "translation_save", save("The last ferry.")).is_empty());
}

#[test]
fn translation_rpc_upgrades_files_and_survives_an_archive_round_trip() {
    let source = TestServer::start();
    let id = translation_book(source.addr());
    let folder = source.data_dir().join("translations").join(id.to_string());
    std::fs::create_dir_all(&folder).expect("legacy folder");
    let entry = json!({"bookId":id,"chapterIndex":0,"title":"Pier","sourceLang":"en","targetLang":"es",
        "text":"El último barco.","sourceHash":"","updatedAtMs":1700000001234i64});
    std::fs::write(folder.join("0.json"), entry.to_string()).expect("legacy file");
    // Exporting before opening the saved translations screen must also migrate.
    let backup = rpc_ok(source.addr(), "backup_library", json!({}));
    let target = TestServer::start();
    let addr = target.addr();
    rpc_ok(
        addr,
        "save_book",
        json!({"title":"Other","author":"Vale",
        "chapters":[{"title":"Unrelated","text":"Other book."}]}),
    );
    let request = |apply: bool| json!({"name":"Copy.nrb","data":backup,"apply":apply});
    rpc_ok(addr, "restore_backup_upload", request(false));
    assert_eq!(rpc_ok(addr, "translation_list", json!({})), json!([]));
    rpc_ok(addr, "restore_backup_upload", request(true));
    let list = rpc_ok(addr, "translation_list", json!({}));
    assert_eq!(list.as_array().expect("summary").len(), 1);
    let new_id = &list[0]["bookId"];
    assert_ne!(new_id, &json!(id));
    let get = json!({"bookId":new_id,"chapterIndex":0,"matching":true});
    assert_eq!(rpc_ok(addr, "translation_get", get)["text"], entry["text"]);
    rpc_ok(addr, "translation_delete", json!({"bookId":new_id}));
    assert_eq!(rpc_ok(addr, "translation_list", json!({})), json!([]));
}

#[test]
fn review_rpc_migrates_before_export_and_isolates_book_and_first_chapter() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = translation_book(addr);
    let legacy = json!({"books":[{"bookId":id,"rating":4,"headline":"Light","spoiler":true,"body":"The pier","updatedAt":"2026-12-18T00:00:00.123456Z"}],
        "chapters":[{"bookId":id,"chapterIndex":0,"chapterTitle":"Pier","note":"The boat","rating":5,"updatedAt":"2026-12-18T00:00:00.000Z"}]});
    let prefs = server.data_dir().join("preferences.json");
    std::fs::write(
        &prefs,
        json!({"flutter.reviews.v1":{"type":"String","value":legacy.to_string()}}).to_string(),
    )
    .expect("legacy preferences");
    let archive = rpc_ok(addr, "backup_library", json!({}));
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    assert!(!prefs.exists());
    let book = json!({"bookId":id});
    let chapter = json!({"bookId":id,"chapterIndex":0});
    let original = rpc_ok(addr, "review_get", book.clone());
    assert_eq!(original["title"], "Light");
    assert_eq!(original["updatedAtUs"], 1_797_552_000_123_456i64);
    let mut edited = original.clone();
    edited["rating"] = json!(0);
    assert!(!rpc_err(addr, "review_save", json!({"entry":edited})).is_empty());
    assert_eq!(rpc_ok(addr, "review_get", book.clone()), original);
    edited["rating"] = json!(3);
    edited["updatedAtUs"] = json!(1_797_552_000_123_457i64);
    rpc_ok(addr, "review_save", json!({"entry":edited}));
    let row = rpc_ok(addr, "review_get", chapter.clone());
    assert_eq!(row["body"], "The boat");
    assert_eq!(rpc_ok(addr, "chapter_reviews", book.clone()), json!([row]));
    rpc_ok(addr, "review_delete", chapter.clone());
    assert_eq!(rpc_ok(addr, "chapter_review_count", book.clone()), 0);
    let restore = json!({"name":"reviews.nrb","data":archive,"apply":true});
    for _ in 0..2 {
        rpc_ok(addr, "restore_backup_upload", restore.clone());
        assert_eq!(rpc_ok(addr, "chapter_review_count", book.clone()), 1);
        assert_eq!(rpc_ok(addr, "review_get", book.clone()), edited);
    }
    rpc_ok(addr, "review_delete", book.clone());
    assert!(rpc_ok(addr, "review_get", book).is_null());
    assert_eq!(rpc_ok(addr, "review_get", chapter), row);
}

#[test]
fn quote_rpc_enforces_revisions_and_preserves_standalone_cards() {
    let server = TestServer::start();
    let addr = server.addr();
    let draft = json!({"id":"","createdAtMs":0,"updatedAtMs":0,"style":"ocean",
        "text":"Light <falls> & lingers.","bookTitle":"SÉANCE","author":"A. Walker","chapterTitle":"First"});
    let saved = rpc_ok(addr, "quote_save", json!({"entry":draft}));
    let id = saved["id"].as_str().expect("assigned id");
    assert!(!id.is_empty());
    assert_eq!(rpc_ok(addr, "quote_count", json!({})), 1);
    assert_eq!(
        rpc_ok(addr, "quote_list", json!({"query":"séa"})),
        json!([saved])
    );
    let card = json!({"id":id,"updatedAtMs":saved["updatedAtMs"],
        "background":0xff0d2538u32,"foreground":0xffe6f4fau32,"accent":0xff64b5f6u32});
    let exports = rpc_ok(addr, "quote_exports", card.clone());
    assert_eq!(
        exports["plain"],
        "“Light <falls> & lingers.”\n— SÉANCE · A. Walker · First"
    );
    assert_eq!(
        exports["markdown"],
        "> Light &lt;falls&gt; &amp; lingers.\n>\n> — *SÉANCE* · A. Walker · First"
    );
    let svg = exports["svg"].as_str().expect("SVG export");
    assert!(svg.contains("Light &lt;falls&gt; &amp; lingers.") && svg.contains("#0D2538"));
    let backup = rpc_ok(addr, "backup_library", json!({}));
    let mut next = saved.clone();
    next["text"] = json!("Sunrise.");
    let edited = rpc_ok(addr, "quote_save", json!({"entry":next}));
    assert_eq!(edited["createdAtMs"], saved["createdAtMs"]);
    assert!(!rpc_err(addr, "quote_save", json!({"entry":next})).is_empty());
    assert!(!rpc_err(addr, "quote_exports", card.clone()).is_empty());
    assert!(!rpc_err(addr, "quote_delete", card).is_empty());
    assert!(!rpc_err(addr, "quote_delete", json!({"id":id})).is_empty());
    let restore = |apply: bool| json!({"name":"quotes.nrb","data":backup,"apply":apply});
    assert_eq!(
        rpc_ok(addr, "restore_backup_upload", restore(false))["quotes"],
        1
    );
    rpc_ok(addr, "restore_backup_upload", restore(true));
    assert_eq!(rpc_ok(addr, "quote_list", json!({})), json!([edited]));
    rpc_ok(
        addr,
        "quote_delete",
        json!({"id":id,"updatedAtMs":edited["updatedAtMs"]}),
    );
    assert_eq!(rpc_ok(addr, "quote_count", json!({})), 0);
    rpc_ok(addr, "restore_backup_upload", restore(true));
    assert_eq!(rpc_ok(addr, "quote_list", json!({})), json!([saved]));
}

#[test]
fn category_rules_migrate_apply_once_and_restore_by_name_without_silent_assignment() {
    let server = TestServer::start();
    let addr = server.addr();
    let book = translation_book(addr);
    let category = rpc_ok(addr, "create_category", json!({"name":"Port"}));
    let rows = json!([{"id":"editor-1","categoryId":category,"kind":"titleContains","value":"LIGHT","enabled":true}]);
    let prefs = server.data_dir().join("preferences.json");
    std::fs::write(
        &prefs,
        json!({"flutter.categoryRules.v1":{"type":"String","value":rows.to_string()}}).to_string(),
    )
    .expect("legacy category preference");
    let get = || rpc_ok(addr, "category_overview", json!({"bookId":book}));
    let migrated = get();
    assert_eq!(migrated["rules"][0]["kind"], "titleContains");
    assert_eq!(migrated["smart"]["uncategorized"], 1);
    assert_eq!(migrated["categories"][0]["memberCount"], 0);
    assert!(!prefs.exists());
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    let mut entry = migrated["rules"][0].clone();
    entry["kind"] = json!("authorContains");
    entry["value"] = json!("river");
    let edited = rpc_ok(addr, "category_rule_save", json!({"entry":entry}));
    assert!(!rpc_err(addr, "category_rule_save", json!({"entry":entry})).is_empty());
    let backup = rpc_ok(addr, "backup_library", json!({}));
    for assigned in [1, 0] {
        assert_eq!(
            rpc_ok(addr, "apply_category_rules", json!({})),
            json!({"assigned":assigned,"rulesEvaluated":1})
        );
    }
    assert_eq!(get()["categories"][0]["checked"], true);
    assert_eq!(get()["smart"]["uncategorized"], 0);
    assert!(!rpc_err(addr, "category_rule_delete", entry).is_empty());
    rpc_ok(addr, "category_rule_delete", edited);
    assert_eq!(get()["rules"], json!([]));
    assert_eq!(get()["categories"][0]["memberCount"], 1);
    let dest = TestServer::start();
    let other = dest.addr();
    rpc_ok(other, "create_category", json!({"name":"Another"}));
    let request = |apply: bool| json!({"apply":apply,"data":backup,"name":"portable.nrb"});
    for apply in [false, true, true] {
        let report = rpc_ok(other, "restore_backup_upload", request(apply));
        assert!(
            report["warnings"]
                .as_array()
                .expect("notices")
                .contains(&json!({"kind":"categoryRules","count":1}))
        );
    }
    let restored = rpc_ok(other, "category_overview", json!({}));
    assert_eq!(restored["rules"].as_array().expect("rules").len(), 1);
    assert_eq!(
        restored["rules"][0]["categoryId"],
        restored["categories"][1]["id"]
    );
    assert_eq!(restored["categories"][1]["name"], "Port");
    assert_eq!(restored["categories"][1]["memberCount"], 0);
    assert_eq!(
        rpc_ok(other, "apply_category_rules", json!({}))["assigned"],
        1
    );
}

#[test]
fn shelf_filing_reviews_expire_before_the_first_write_and_never_downgrade() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = translation_book(addr);
    let old = rpc_ok(
        addr,
        "create_category",
        json!({"name":"Before","bookId":id}),
    );
    let next = rpc_ok(addr, "create_category", json!({"name":"After"}));
    let review = |purpose: &str| {
        rpc_ok(
            addr,
            "review_shelf_filing",
            json!({"bookIds":[id],"purpose":purpose}),
        )
    };
    let change = review("change");
    let unfile = review("unfile");
    assert_eq!(
        change["categories"].as_array().expect("categories").len(),
        2
    );
    assert_eq!(
        unfile["categories"].as_array().expect("categories").len(),
        1
    );
    assert_ne!(unfile["revision"], change["revision"]);
    assert!(
        !rpc_err(
            addr,
            "review_shelf_filing",
            json!({"bookIds":[id],"purpose":"future"})
        )
        .is_empty()
    );
    let remove = json!({"bookIds":[id],"added":[],"removed":[old]});
    rpc_ok(addr, "change_shelf_categories", remove);
    let update = json!({"bookIds":[id],"added":[next],"removed":[]});
    assert!(!rpc_err(addr, "change_shelf_categories_checked", update.clone()).is_empty());
    let add = |value: &Value| json!({"bookIds":[id],"added":[next],"removed":[],"revision":value["revision"]});
    assert_eq!(
        rpc_err(addr, "change_shelf_categories_checked", add(&change)),
        "shelf.stale"
    );
    let discard = |value: &Value| json!({"bookIds":[id],"revision":value["revision"]});
    assert_eq!(
        rpc_err(addr, "unfile_shelf_checked", discard(&unfile)),
        "shelf.stale"
    );
    assert!(
        review("unfile")["categories"]
            .as_array()
            .expect("categories")
            .is_empty()
    );
    rpc_ok(
        addr,
        "change_shelf_categories_checked",
        add(&review("change")),
    );
    assert_eq!(review("unfile")["categories"][0]["id"], next);
    assert_eq!(
        rpc_err(addr, "unfile_shelf_checked", discard(&review("change"))),
        "shelf.stale"
    );
    rpc_ok(addr, "unfile_shelf_checked", discard(&review("unfile")));
    assert!(
        review("unfile")["categories"]
            .as_array()
            .expect("categories")
            .is_empty()
    );
}

#[test]
fn shelf_queries_return_compact_scopes_and_consistent_selection_counts() {
    let server = TestServer::start();
    let addr = server.addr();
    assert!(rpc_ok(addr, "shelf_random", json!({})).is_null());
    let first = translation_book(addr);
    let second = rpc_ok(
        addr,
        "save_book",
        json!({
            "title": "Atlas", "author": "Alba River",
            "chapters": [{"title":"Port", "text":"Two boats."}]
        }),
    )["id"]
        .clone();
    let category = rpc_ok(addr, "create_category", json!({"name":"Port"}));
    rpc_ok(
        addr,
        "change_shelf_categories",
        json!({
            "bookIds":[first],"added":[category],"removed":[]
        }),
    );
    let mut q = json!({
        "order":"title", "ascending":true,
        "filters":[{"filter":"inProgress","include":false}],
        "category":-2,"search":null,"showAll":true,"showSmart":true,
        "hideCategorized":true,"limit":1
    });
    let query = |q: &serde_json::Value| rpc_ok(addr, "shelf_query", json!({"query":q}));
    let scope = query(&q);
    assert_eq!(scope["category"], -2);
    assert_eq!(scope["libraryCount"], 2);
    assert_eq!(scope["items"].as_array().expect("summaries").len(), 1);
    assert_eq!(scope["ids"], json!([second, first]));
    assert_eq!(scope["items"][0]["title"], "Atlas");
    assert!(!scope.to_string().contains("Two boats."));
    assert_eq!(scope["tabs"][0]["count"], 1);
    assert!(scope["resume"].is_null());
    let ids = json!({"ids":[first,second]});
    let page = rpc_ok(addr, "shelf_page", ids.clone());
    assert_eq!(page[0]["title"], "Lighthouse");
    assert_eq!(page[1]["id"], second);
    let groups = rpc_ok(addr, "shelf_selection_categories", ids);
    assert_eq!(groups[0]["memberCount"], 1);
    assert_eq!(groups[0]["checked"], false);
    assert!(rpc_ok(addr, "shelf_random", json!({}))["title"].is_string());
    q["search"] = json!("rIvEr");
    assert_eq!(query(&q)["ids"], json!([second, first]));
    q["limit"] = json!(129);
    assert!(!rpc_err(addr, "shelf_query", json!({"query":q})).is_empty());
    assert_eq!(
        rpc_err(addr, "shelf_page", json!({"ids":[999]})),
        "shelf.stale"
    );
}

#[test]
fn reading_rules_apply_to_prepared_chapters_without_editing_the_original() {
    let server = TestServer::start();
    let addr = server.addr();
    let book = translation_book(addr);
    let legacy = json!({"version":1, "endpoint":"https://example.org/translate",
    "source":"auto", "target":"es", "rules":[
        {"id":"r1","source":"ferry","target":"ship","kind":"replacement",
        "enabled":true,"matchCase":false,"book":book,"type":"custom","note":"local note"}
    ]});
    std::fs::write(
        server.data_dir().join("preferences.json"),
        json!({
            "flutter.translation.settings.v1":{"type":"String","value":legacy.to_string()}
        })
        .to_string(),
    )
    .expect("legacy");
    let read = || rpc_ok(addr, "read_prepared_chapter", json!({"id":book,"index":0}));
    let position = rpc_ok(addr, "reader_position", json!({"id":book}));
    assert_eq!(
        read(),
        json!({
            "title":"Pier","original":"The last ferry.","display":"The last ship.",
            "position":position
        })
    );
    let prefs = || rpc_ok(addr, "reading_preferences", json!({}));
    let first = prefs();
    assert_eq!(
        rpc_ok(addr, "reading_rules_revision", json!({})),
        first["revision"]
    );
    assert_eq!(first["server"]["target"], "es");
    assert_eq!(first["rules"][0]["bookId"], book);
    assert_eq!(first["rules"][0]["termType"], "custom");
    let mut term = json!({"id":"","source":"last ship","target":"voyage","kind":"glossary",
        "enabled":true,"matchCase":false,"isRegex":false,"termType":"place","note":"private"});
    let update = || json!({"entry":term,"revision":first["revision"]});
    let saved = rpc_ok(addr, "reading_rule_put", update());
    assert_eq!(
        rpc_ok(addr, "reading_rules_revision", json!({})),
        saved["revision"]
    );
    assert_eq!(rpc_err(addr, "reading_rule_put", update()), "rules.stale");
    let prepare = |glossary: bool| {
        rpc_ok(
            addr,
            "prepare_text",
            json!({
                "bookId":book, "text":"The last ferry.", "glossary":glossary
            }),
        )
    };
    assert_eq!(prepare(true), "The voyage.");
    assert_eq!(prepare(false), "The last ship.");
    assert_eq!(
        rpc_ok(addr, "read_chapter", json!({"id":book,"index":0}))["text"],
        "The last ferry."
    );
    term["kind"] = json!("filter");
    term["source"] = json!("(?=unsafe)");
    term["target"] = json!("");
    term["isRegex"] = json!(true);
    assert_eq!(
        rpc_err(
            addr,
            "reading_rule_put",
            json!({"entry":term,"revision":saved["revision"]})
        ),
        "rules.pattern"
    );
    let moved = rpc_ok(
        addr,
        "reading_rule_move",
        json!({"id":"r1","direction":1,"revision":saved["revision"]}),
    );
    let removed = rpc_ok(
        addr,
        "reading_rule_remove",
        json!({"id":"r1","revision":moved["revision"]}),
    );
    assert!(read()["display"].is_null());
    let cleared = rpc_ok(
        addr,
        "reading_server_set",
        json!({"server":null,"revision":removed["revision"]}),
    );
    assert!(cleared["server"].is_null());
    rpc_ok(
        addr,
        "reading_reset",
        json!({"revision":cleared["revision"]}),
    );
    assert_eq!(prefs()["rules"], json!([]));
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
}

#[test]
fn configured_folder_export_uses_only_the_server_library_and_directory() {
    let source = TestServer::start();
    let addr = source.addr();
    let restore = TestServer::start();
    let name = "NextReader-2026-12-19T150000123.nrb";
    let dest = source._data.path().join("backups");
    let other = restore._data.path().join("backups");
    let method = "backup_library_to_folder";
    rpc_ok(
        addr,
        "save_book",
        json!({
            "title":"Winter Harbor","author":"Ada",
            "chapters":[{"title":"Arrival","text":"A single lantern"}]
        }),
    );
    let grant = rpc_ok(addr, "storage_backup_dir", json!({}));
    assert_eq!(grant["id"], "server-backups");
    assert_eq!(grant["label"], "backups");
    assert!(
        rpc_ok(
            addr,
            method,
            json!({
                "name":name, "db":restore._data.path().join("library.sqlite3"),
                "directory":other, "stageForAndroid":true, "data":"not an archive"
            })
        )
        .is_null()
    );
    let archive = dest.join(name);
    assert!(!other.join(name).exists());
    let original = std::fs::read(&archive).expect("configured backup");
    assert!(!original.is_empty());
    assert_eq!(rpc_err(addr, method, json!({"name":name})), "backup.exists");
    assert_eq!(
        rpc_err(addr, method, json!({"name": format!("../{name}")})),
        "backup.name"
    );
    assert_eq!(std::fs::read(&archive).expect("untouched"), original);
    assert_eq!(
        std::fs::read_dir(&dest).expect("backup directory").count(),
        1
    );
    let restored = restore
        ._data
        .path()
        .join("library.sqlite3")
        .to_string_lossy()
        .into_owned();
    for apply in [false, true] {
        nextreader_engine::api::restore_backup(
            restored.clone(),
            archive.to_string_lossy().into_owned(),
            apply,
        )
        .expect("restore exported backup");
    }
    let books = rpc_ok(restore.addr(), "list_books", json!({}));
    assert_eq!(books[0]["title"], "Winter Harbor");
    assert_eq!(
        rpc_ok(
            restore.addr(),
            "read_chapter",
            json!({"id":books[0]["id"],"index":0})
        )["text"],
        "A single lantern"
    );
}

fn queue_book(addr: SocketAddr, source: &str, url: &str) -> Value {
    rpc_ok(
        addr,
        "link_source_book",
        json!({"details":{
            "sourceId":source,"bookUrl":"https://example.org/book/river",
            "title":"River","author":"M. Vale","synopsis":"Seasons",
            "chapters":[{"title":"Spring","url":url},
            {"title":"Summer","url":"https://example.org/chapter/next"}]
        }}),
    )["id"]
        .clone()
}

#[test]
fn reviewed_updates_queue_only_the_unchanged_displayed_selection() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = queue_book(
        addr,
        "test.fixture.novel",
        "https://example.org/chapter/first",
    );
    let method = "queue_reviewed_updates";
    let displayed = || {
        let window = rpc_ok(
            addr,
            "library_activity_window",
            json!({"query":{"history":false,"offset":0,"limit":10,"groupByNovel":false}}),
        );
        assert_eq!(window["updates"].as_array().map(Vec::len), Some(2));
        window["updates"].clone()
    };
    let old = displayed();
    for entries in [json!([]), json!([old[0], old[0]])] {
        assert_eq!(
            rpc_err(addr, method, json!({"entries":entries})),
            "downloads.invalid"
        );
    }
    rpc_ok(
        addr,
        "mark_as_read",
        json!({"id":id,"index":old[1]["index"],"value":true}),
    );
    let before = rpc_ok(addr, "downloads_load", json!({}));
    assert_eq!(before["jobs"], json!([]));
    assert_eq!(
        rpc_err(addr, method, json!({"entries":old})),
        "downloads.stale"
    );
    assert_eq!(rpc_ok(addr, "downloads_load", json!({})), before);
    let current = displayed();
    let queue = rpc_ok(addr, method, json!({"db":"ignored","entries":current}));
    assert_eq!(queue["jobs"][0]["bookId"], id);
    assert_eq!(queue["jobs"][0]["total"], 2);
    assert_eq!(queue["jobs"][0]["state"], "queued");
    assert_eq!(queue, rpc_ok(addr, "downloads_load", json!({})));
    assert!(!queue.to_string().contains("example.org"));
    assert_eq!(
        rpc_ok(addr, "downloads_pending_chapters", json!({"bookId":id})),
        json!([0, 1])
    );
}

#[test]
fn reviewed_download_eviction_binds_the_catalog_selection_and_local_copy() {
    let server = TestServer::start();
    let addr = server.addr();
    let url = "https://example.org/chapter/first";
    let id = queue_book(addr, "test.fixture.novel", url);
    let store = |url: &str, text: &str| {
        rpc_ok(
            addr,
            "store_download",
            json!({"id":id,"url":url,"text":text}),
        );
    };
    store(url, "Old copy");
    store("https://example.org/chapter/next", "Keep this copy");
    let catalog = || rpc_ok(addr, "chapter_catalog", json!({"bookId":id}));
    let review = "review_download_eviction";
    let evict = "evict_reviewed_downloads";
    let select =
        |view: &Value| json!({"bookId":id,"chapters":[0],"readRevision":view["readRevision"]});
    let apply = |token: &Value| json!({"bookId":id,"chapters":[0],"review":token});
    let old = catalog();
    assert_eq!(
        rpc_err(
            addr,
            review,
            json!({"bookId":id,"chapters":[0,0],"readRevision":old["readRevision"]})
        ),
        "downloads.invalid"
    );
    rpc_ok(
        addr,
        "mark_as_read",
        json!({"id":id,"index":0,"value":true}),
    );
    assert_eq!(rpc_err(addr, review, select(&old)), "downloads.stale");
    let selection = select(&catalog());
    let token = rpc_ok(addr, review, selection.clone());
    assert!(
        token
            .as_str()
            .is_some_and(nextreader_engine::domain::valid_position_revision)
    );
    assert_eq!(
        rpc_err(addr, evict, apply(&json!("bad"))),
        "downloads.invalid"
    );
    assert_eq!(
        rpc_err(
            addr,
            evict,
            json!({"bookId":id,"chapters":[1],"review":token})
        ),
        "downloads.stale"
    );
    store(url, "New copy");
    assert_eq!(rpc_err(addr, evict, apply(&token)), "downloads.stale");
    assert_eq!(
        rpc_ok(addr, "read_chapter", json!({"id":id,"index":0}))["text"],
        "New copy"
    );
    let fresh = rpc_ok(addr, review, selection);
    assert_ne!(token, fresh);
    let queue = rpc_ok(addr, evict, apply(&fresh));
    assert_eq!(queue, rpc_ok(addr, "downloads_load", json!({})));
    let current = catalog();
    assert_eq!(current["rows"][0]["available"], false);
    assert_eq!(current["rows"][0]["wasRead"], true);
    assert_eq!(
        rpc_ok(addr, "read_chapter", json!({"id":id,"index":1}))["text"],
        "Keep this copy"
    );
    assert_eq!(rpc_err(addr, evict, apply(&fresh)), "downloads.stale");
}

#[test]
fn shelf_selection_downloads_missing_linked_chapters_using_server_state() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = queue_book(
        addr,
        "test.fixture.novel",
        "https://example.org/chapter/first",
    );
    let method = "downloads_add_books";
    let select = |unread| {
        rpc_ok(
            addr,
            method,
            json!({
                "db":"ignored", "bookIds":[id,999999], "unreadOnly":unread
            }),
        )
    };
    rpc_ok(
        addr,
        "mark_as_read",
        json!({"id":id,"index":0,"value":true}),
    );
    let unread = select(true);
    assert_eq!(unread["selected"], 1);
    assert_eq!(unread["failed"], 0);
    assert_eq!(unread["queue"]["jobs"][0]["total"], 1);
    assert_eq!(unread["queue"]["jobs"][0]["bookId"], id);
    assert_eq!(unread["queue"], rpc_ok(addr, "downloads_load", json!({})));
    assert!(!unread.to_string().contains("example.org"));
    let paused = rpc_ok(
        addr,
        "downloads_control",
        json!({"operation":"pause","bookId":id}),
    );
    assert_eq!(paused["jobs"][0]["state"], "paused");
    for book_ids in [
        json!([]),
        json!([id, id]),
        json!([0]),
        json!((1..=129).collect::<Vec<_>>()),
    ] {
        assert_eq!(
            rpc_err(addr, method, json!({"bookIds":book_ids,"unreadOnly":true})),
            "downloads.invalid"
        );
    }
    assert!(rpc_err(addr, method, json!({"bookIds":[id]})).contains("unreadOnly"));
    assert_eq!(rpc_ok(addr, "downloads_load", json!({})), paused);
    let all = select(false);
    assert_eq!(all["selected"], 2);
    assert_eq!(all["queue"]["jobs"][0]["total"], 2);
    assert_eq!(all["queue"]["jobs"][0]["state"], "queued");
    assert_eq!(all["queue"], select(false)["queue"]);
    let paused = rpc_ok(
        addr,
        "downloads_control",
        json!({"operation":"pause","bookId":id}),
    );
    assert_eq!(
        select(true),
        json!({"queue":paused,"selected":0,"failed":1})
    );
    assert_eq!(
        rpc_err(addr, "downloads_add", json!({"bookId":id,"chapters":[1]})),
        "downloads.paused"
    );
    assert_eq!(rpc_ok(addr, "downloads_load", json!({})), paused);
    assert_eq!(
        rpc_ok(addr, "downloads_control", json!({"operation":"cancel"}))["jobs"],
        json!([])
    );
}

#[test]
fn download_requests_preserve_legacy_checkpoints_and_respond_to_controls() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = queue_book(
        addr,
        "test.fixture.novel",
        "https://example.org/chapter/first",
    );
    let legacy = json!([{"id":id,"title":"River","state":"queued","chapters":[0,1],"completed":1}]);
    std::fs::write(
        server.data_dir().join("preferences.json"),
        json!({
            "flutter.downloads.v1":{"type":"String","value":legacy.to_string()}
        })
        .to_string(),
    )
    .expect("legacy");
    let load = || rpc_ok(addr, "downloads_load", json!({}));
    let initial = load();
    assert_eq!(
        initial["jobs"][0],
        json!({"bookId":id,"title":"River","total":2,
        "completed":1,"state":"paused","failure":null})
    );
    assert_eq!(initial["wakeAfterMs"], Value::Null);
    let poll = || {
        rpc_ok(
            addr,
            "downloads_poll",
            json!({"revision":initial["revision"]}),
        )
    };
    assert_eq!(poll(), Value::Null);
    let params = json!({"bookId":id,"chapters":[0,0,1]});
    let added = rpc_ok(addr, "downloads_add", params);
    assert_eq!(added["jobs"][0]["state"], "queued");
    assert_eq!(poll(), added);
    let control = |op: &str| {
        rpc_ok(
            addr,
            "downloads_control",
            json!({"operation":op,"bookId":id}),
        )
    };
    assert_eq!(control("pause")["jobs"][0]["state"], "paused");
    assert_eq!(
        rpc_ok(
            addr,
            "downloads_exclude",
            json!({"bookId":id,"chapters":[0]})
        )["jobs"][0]["total"],
        1
    );
    assert_eq!(control("resume")["jobs"][0]["state"], "queued");
    assert!(rpc_err(addr, "downloads_control", json!({"operation":"bogus"})).contains("operation"));
    assert_eq!(control("cancel")["jobs"], json!([]));
    assert_eq!(load()["jobs"], json!([]));
}

fn wait_for_queue(addr: SocketAddr, done: impl Fn(&Value) -> bool) -> Value {
    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    loop {
        let queue = rpc_ok(addr, "downloads_load", json!({}));
        if done(&queue) {
            return queue;
        }
        assert!(std::time::Instant::now() < deadline, "queue did not settle");
        std::thread::sleep(Duration::from_millis(25));
    }
}

#[test]
#[ignore = "uses public DNS to validate the reserved example.org origin, runs in desktop CI"]
fn download_worker_opens_verification_only_after_explicit_retry_and_stores_the_result() {
    let url = "https://example.org/chapter/csr-challenge";
    let solver = Arc::new(RecordingSolver {
        page: Some(SolvedChallenge {
            final_url: url.into(),
            html: "<div id=\"chapter-body\"><p>Late afternoon.</p></div>".into(),
            cookies: vec![],
        }),
        requests: Mutex::new(Vec::new()),
    });
    let server = TestServer::start_with_solver(Some(solver.clone()));
    let addr = server.addr();
    // The fixture calls the host WebView, which validates the public origin.
    // It only needs DNS. The solver supplies a local page, never an HTTP fetch.
    rpc_ok(
        addr,
        "wasm_install_from_bytes",
        json!({
            "wasmBytes":BASE64.encode(load_fixture_wasm()),
            "approvedOrigins":["https://example.org","https://fixture.example.test"],
            "coverOrigins":[]
        }),
    );
    let id = queue_book(addr, "test.fixture.novel", url);
    rpc_ok(addr, "downloads_add", json!({"bookId":id,"chapters":[0]}));
    let start = || rpc_ok(addr, "downloads_work", json!({}));
    start();
    let failed = wait_for_queue(addr, |q| q["jobs"][0]["state"] == "failed");
    assert_eq!(failed["jobs"][0]["failure"], "verification");
    assert_eq!(failed["challenge"]["bookId"], id);
    assert!(!failed.to_string().contains(url));
    // A no-op selection can still return a pending verification. The server
    // must keep the private URL and solver handoff on its side of the bridge.
    let selection = rpc_ok(
        addr,
        "downloads_add_books",
        json!({"bookIds":[999999],"unreadOnly":false}),
    );
    assert_eq!(selection["selected"], 0);
    assert_eq!(selection["queue"], failed);
    assert!(!selection.to_string().contains(url));
    assert!(solver.requests.lock().expect("verification").is_empty());
    let mut forged = failed["challenge"].clone();
    forged["token"] = json!("replaced");
    assert_eq!(
        rpc_err(addr, "downloads_verify", json!({"expected":forged})),
        "downloads.stale"
    );
    assert!(solver.requests.lock().expect("verification").is_empty());
    rpc_ok(
        addr,
        "downloads_verify",
        json!({"expected":failed["challenge"]}),
    );
    start();
    wait_for_queue(addr, |q| q["jobs"] == json!([]));
    let chapter = rpc_ok(addr, "read_chapter", json!({"id":id,"index":0}));
    assert_eq!(chapter["text"], "Late afternoon.");
    assert_eq!(solver.requests.lock().expect("verification").len(), 1);
}

#[test]
fn reader_paper_preview_and_replacement_are_local_and_revision_bound() {
    let server = TestServer::start();
    let addr = server.addr();
    let selection = || rpc_ok(addr, "reader_paper_selection", json!({}));
    let input = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=";
    let preview = rpc_ok(addr, "reader_paper_prepare", json!({"bytes":input}));
    assert!(selection().is_null());
    assert_eq!(
        rpc_err(addr, "reader_paper_prepare", json!({"bytes":"%%%"})),
        "paper.invalid"
    );
    assert_eq!(
        rpc_err(
            addr,
            "reader_paper_prepare",
            json!({"bytes":BASE64.encode(b"not an image")})
        ),
        "paper.invalid"
    );
    let replace = |expected: &Value| json!({"bytes":preview,"expected":expected,"db":"ignored"});
    let a = rpc_ok(addr, "reader_paper_replace", replace(&Value::Null));
    assert_eq!(a.as_str().expect("opaque revision").len(), 64);
    assert_eq!(selection(), a);
    assert_eq!(
        rpc_err(addr, "reader_paper_replace", replace(&Value::Null)),
        "paper.stale"
    );
    let b = rpc_ok(addr, "reader_paper_replace", replace(&a));
    assert_ne!(a, b);
    let old = json!({"expected":a});
    assert_eq!(
        rpc_err(addr, "reader_paper_read", old.clone()),
        "paper.stale"
    );
    assert_eq!(rpc_err(addr, "reader_paper_remove", old), "paper.stale");
    let current = json!({"expected":b});
    assert_eq!(rpc_ok(addr, "reader_paper_read", current.clone()), preview);
    rpc_ok(addr, "reader_paper_remove", current);
    assert!(selection().is_null());
}

#[test]
fn media_endpoints_round_trip_font_bytes_and_check_wave_header_boundaries() {
    let server = TestServer::start();
    let addr = server.addr();
    let data = include_bytes!("../../../app/assets/fonts/Lora.ttf");
    let face = rpc_ok(
        addr,
        "reader_font_save",
        json!({"data":BASE64.encode(data)}),
    );
    assert_eq!(face["size"], data.len());
    assert_eq!(
        face["digest"],
        nextreader_source_host::runtime::sha256_hex(data)
    );
    let read = || rpc_ok(addr, "reader_font_read", face.clone());
    assert_eq!(read(), BASE64.encode(data));
    let mut bad = face.clone();
    bad["size"] = json!(42);
    assert!(rpc_err(addr, "reader_font_read", bad).starts_with("font."));
    rpc_ok(
        addr,
        "reader_font_collect",
        json!({"keep":[face["digest"]]}),
    );
    assert_eq!(read(), BASE64.encode(data));
    rpc_ok(addr, "reader_font_collect", json!({"keep":[]}));
    assert!(read().is_null());
    // A 1-second, 48 kHz, mono 16-bit PCM file only needs the bounded prefix.
    let size = 96_044u32;
    let mut prefix=b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0\x01\0\x01\0\x80\xbb\0\0\0\x77\x01\0\x02\0\x10\0data\0\0\0\0".to_vec();
    prefix[4..8].copy_from_slice(&(size - 8).to_le_bytes());
    prefix[40..44].copy_from_slice(&(size - 44).to_le_bytes());
    prefix.resize(65_544, 0);
    let request = |reported| json!({"header":BASE64.encode(&prefix),"size":reported});
    rpc_ok(addr, "validate_wave", request(size));
    assert_eq!(
        rpc_err(addr, "validate_wave", request(size - 1)),
        "audio.invalid"
    );
}

#[cfg(target_os = "windows")]
#[test]
fn drive_upload_checked_requires_the_reviewed_account_revision_before_authorization() {
    let server = TestServer::start();
    let addr = server.addr();
    let initial = rpc_ok(addr, "cloud_load", json!({"platform":"web"}));
    let reviewed = &initial["revision"];
    // Change the account configuration without ever granting network access.
    let configured = rpc_ok(
        addr,
        "drive_configure",
        json!({"clientId":"test","accountLabel":"Fixture","revision":reviewed}),
    );
    let current = &configured["revision"];
    assert_ne!(reviewed, current);
    assert_eq!(configured["drive"]["connected"], false);

    let method = "drive_upload_checked";
    let transfer = "web-upload-check";
    let request = |revision: &Value| json!({"transfer":transfer,"revision":revision});
    assert_eq!(rpc_err(addr, method, request(reviewed)), "cloud.stale");
    assert_eq!(
        rpc_err(addr, method, json!({"transfer":transfer})),
        "missing parameter 'revision'"
    );
    assert!(
        rpc_err(addr, method, request(&json!("1"))).starts_with("invalid parameter 'revision'")
    );
    assert_eq!(
        rpc_err(addr, method, json!({"revision":current})),
        "missing parameter 'transfer'"
    );
    assert_eq!(
        rpc_err(addr, method, json!({"transfer":false,"revision":current})),
        "invalid parameter 'transfer'"
    );

    assert_eq!(
        rpc_err(addr, method, request(current)),
        "drive.authorization"
    );
    let legacy = json!({"transfer":transfer});
    assert_eq!(
        rpc_err(addr, "drive_upload", legacy.clone()),
        "drive.authorization"
    );
    assert!(rpc_ok(addr, "drive_progress", legacy).is_null());
    assert_eq!(rpc_ok(addr, "cloud_revision", json!({})), *current);
}

#[cfg(target_os = "windows")]
#[test]
fn web_sync_and_drive_use_the_server_library_and_never_return_secrets() {
    let server = TestServer::start();
    let addr = server.addr();
    let book = translation_book(addr);
    rpc_ok(
        addr,
        "set_position",
        json!({"id":book,"index":0,"progress":0.375}),
    );
    let first = rpc_ok(
        addr,
        "cloud_load",
        json!({"platform":"web","db":"untrusted.db"}),
    );
    assert_eq!(first["devices"][0]["isCurrent"], true);
    assert_eq!(first["revision"], rpc_ok(addr, "cloud_revision", json!({})));
    let set = |strategy: &str| json!({"strategy":strategy,"revision":first["revision"]});
    let selected = rpc_ok(addr, "cloud_set_strategy", set("keepRemote"));
    assert_eq!(selected["strategy"], "keepRemote");
    assert_eq!(
        rpc_err(addr, "cloud_set_strategy", set("keepLocal")),
        "cloud.stale"
    );
    assert!(
        !rpc_err(addr, "cloud_set_strategy", set("sensitive-invalid"))
            .contains("sensitive-invalid")
    );
    let added = rpc_ok(
        addr,
        "cloud_register_device",
        json!({"name":"Tablet","platform":"android","revision":selected["revision"]}),
    );
    let id = added["devices"]
        .as_array()
        .expect("devices")
        .iter()
        .find(|d| d["name"] == "Tablet")
        .expect("registered")["id"]
        .clone();
    let renamed = rpc_ok(
        addr,
        "cloud_rename_device",
        json!({"name":"Spare tablet","id":id,"revision":added["revision"]}),
    );
    let revoked = rpc_ok(
        addr,
        "cloud_revoke_device",
        json!({"id":id,"revision":renamed["revision"]}),
    );
    let queued = rpc_ok(
        addr,
        "cloud_enqueue_snapshot",
        json!({"revision":revoked["revision"]}),
    );
    assert!(
        !queued["queue"]
            .as_array()
            .expect("saved snapshot")
            .is_empty()
    );
    assert_eq!(
        rpc_ok(addr, "cloud_load", json!({"platform":"windows"}))["queue"],
        queued["queue"]
    );
    for method in ["cloud_sync_library", "cloud_sync_queue"] {
        let err = rpc_err(
            addr,
            method,
            json!({"url":"http://invalid.invalid","anonKey":"synthetic-anon","includeManifest":false,"revision":queued["revision"]}),
        );
        assert!(
            matches!(
                err.as_str(),
                "cloud.account" | "cloud.config" | "cloud.requeue"
            ),
            "{err}"
        );
    }
    let configured = rpc_ok(
        addr,
        "drive_configure",
        json!({"clientId":"test","accountLabel":"Fixture","revision":queued["revision"]}),
    );
    let pending = rpc_ok(
        addr,
        "drive_begin",
        json!({"revision":configured["revision"],"reply":"Return to NextReader."}),
    );
    assert_eq!(pending["state"]["drive"]["pending"], true);
    let stopped = rpc_ok(
        addr,
        "drive_cancel_authorization",
        json!({"revision":pending["state"]["revision"]}),
    );
    let connected = rpc_ok(
        addr,
        "drive_save_token",
        json!({"accessToken":"synthetic-private","refreshToken":"synthetic-private-refresh","revision":stopped["revision"]}),
    );
    assert_eq!(connected["drive"]["hasRefreshToken"], true);
    assert!(!connected.to_string().contains("synthetic-private"));
    assert_eq!(rpc_ok(addr, "prefs_get_all", json!({})), json!({}));
    let transfer = json!({"transfer":"web-test-1"});
    assert!(rpc_ok(addr, "drive_progress", transfer.clone()).is_null());
    rpc_ok(addr, "drive_cancel", transfer);
    let signed_out = rpc_ok(
        addr,
        "drive_disconnect",
        json!({"revision":connected["revision"]}),
    );
    assert_eq!(signed_out["drive"]["connected"], false);
    assert_eq!(
        rpc_err(addr, "drive_list", json!({})),
        "drive.authorization"
    );
    let reset = rpc_ok(
        addr,
        "cloud_reset",
        json!({"revision":signed_out["revision"]}),
    );
    assert_eq!(reset["queue"], json!([]));
    assert_eq!(reset["devices"], signed_out["devices"]);
    for method in [
        "device_vault_slot",
        "device_vault_create",
        "device_vault_unlock",
    ] {
        rpc_err(addr, method, json!({}));
    }
}
