use flate2::Compression;
use flate2::write::GzEncoder;
use omnira_source_host::cookies::StoredCookie;
use omnira_source_host::http::UreqTransport;
use omnira_source_host::policy::NetworkPolicy;
use omnira_source_host::repository::{
    REPO_SCHEMA_VERSION, RepoSourceEntry, RepositoryIndex, SourceInstaller, WasmVerification,
    parse_repository_index,
};
use omnira_source_host::runtime::{ExecutionLimits, SourceContext, WasmSourceHost, sha256_hex};
use omnira_source_host::webview::{WebViewChallengeCache, WebViewFetcher, WebViewResult};
use omnira_source_sdk::protocol::{
    ABI_VERSION, ChapterPageContent, HostHttpResponse, HostWebViewRequest, SourceManifest,
    SourceRequest, SourceResponse,
};
use serde_json::json;
use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;

#[test]
#[ignore = "requires existing Fixture Novel compiled with --features extensions"]
fn direct_sdk_negotiates_media_and_complete_reader_supplied_pages() {
    use omnira_source_host::page::Document;
    use omnira_source_sdk::media::{Direction, Part, Request};
    use omnira_source_sdk::page::Action;
    let path = std::env::var_os("OMNIRA_TEST_EXTENDED_FIXTURE").expect("compiled opt-in fixture");
    let wasm = omnira_source_host::repository::read_module(&PathBuf::from(path)).expect("fixture");
    let host = WasmSourceHost::default();
    let origin = "https://fixture.example.test";
    let mut ctx = SourceContext::new(NetworkPolicy::strict(vec![origin.into()]));
    ctx.settings
        .insert("base_url".into(), "https://other.invalid".into());
    let review = host.inspect_media(&wasm, &ctx).expect("direct SDK");
    assert_eq!(review.manifest.id, "test.fixture.novel");
    assert_eq!(review.manifest.base_urls, [origin]);
    assert_eq!(review.page_actions, [Action::BookDetails, Action::Chapters]);
    let request = |name: &str| Request {
        work_key: "work_9".into(),
        media_kind: name.into(),
    };
    for kind in ["novel", "manga", "manhua", "movie", "serial"] {
        let reply = host.media(&wasm, &request(kind), &ctx).expect("descriptor");
        assert_eq!(reply.work_key, "work_9");
        assert_eq!(reply.media_kind, kind);
        let first = &reply.items[0];
        match kind {
            "novel" => assert!(matches!(
                first.parts.as_slice(),
                [Part::Text { .. }, Part::Image { .. }, Part::Text { .. }]
            )),
            "manga" | "manhua" => {
                assert!(matches!(
                    first.parts.as_slice(),
                    [Part::Image { .. }, Part::Image { .. }]
                ));
                assert!(matches!(
                    (&first.direction, kind),
                    (Some(Direction::Rtl), "manga") | (Some(Direction::Vertical), "manhua")
                ));
            }
            _ => {
                let Part::Video { choices, .. } = &first.parts[0] else {
                    panic!("video")
                };
                assert_eq!(choices[0].subtitles[0].language, "en");
                if kind == "serial" {
                    assert_eq!(reply.items.len(), 2);
                    assert_eq!(reply.items[1].episode, Some(2));
                } else {
                    assert_eq!(reply.items.len(), 1);
                }
            }
        }
    }
    assert_eq!(
        host.media(&wasm, &request("later"), &ctx)
            .expect_err("unknown"),
        "media.unsupported"
    );
    let denied = SourceContext::new(NetworkPolicy::strict(vec![]));
    assert_eq!(
        host.media(&wasm, &request("movie"), &denied)
            .expect_err("missing grant"),
        "media.permission"
    );
    let key = format!("{origin}/work/9");
    let body = r#"<h1 class="title">Paper</h1><p class="author">Writer</p>
        <ul class="chapters"><li><a href="/chapter/1">One</a></li><li><a href="/chapter/2">Two</a></li></ul>"#;
    let (page, _) = Document::review(&key, body).expect("page");
    let details = host
        .parse_book_page(&wasm, &key, &page, Action::BookDetails, &ctx)
        .expect("details");
    assert!(
        matches!(details,SourceResponse::BookDetails{details} if details.title=="Paper" && details.key==key)
    );
    let list = host
        .parse_book_page(&wasm, &key, &page, Action::Chapters, &ctx)
        .expect("complete list");
    assert!(
        matches!(list,SourceResponse::ChapterPage{page} if page.chapters.len()==2 && page.chapters[1].key==format!("{origin}/chapter/2"))
    );
    let partial = format!(r#"{body}<a class="next-chapters" href="/page/2">More</a>"#);
    let (page, _) = Document::review(&key, &partial).expect("page");
    assert!(
        host.parse_book_page(&wasm, &key, &page, Action::Chapters, &ctx)
            .is_err()
    );
}

#[test]
fn supplied_page_operations_are_optional_and_strictly_negotiated() {
    use omnira_source_sdk::page::Action;
    let inspect = |extension: &str| {
        let reply = format!(
            r#"{{"kind":"manifest","manifest":{{"id":"test.fixture.novel","name":"Fixture Novel","lang":"en","version":1,"base_urls":[]}},"extensions":{{"page":{extension}}}}}"#
        );
        omnira_source_host::media::decode_manifest(reply.as_bytes())
    };
    let allowed = inspect(r#"{"version":1,"actions":["book_details","chapters","later"]}"#)
        .expect("known actions");
    assert_eq!(
        allowed.page_actions,
        [Action::BookDetails, Action::Chapters]
    );
    assert!(
        inspect(r#"{"version":2,"actions":["book_details"]}"#)
            .expect("future version")
            .page_actions
            .is_empty()
    );
    for invalid in [
        "null",
        "[]",
        "{}",
        r#"{"version":0,"actions":["chapters"]}"#,
        r#"{"version":1,"actions":[]}"#,
        r#"{"version":1,"actions":["chapters","chapters"]}"#,
        r#"{"version":1,"actions":["chapters"],"actions":["book_details"]}"#,
        r#"{"version":1,"actions":["bad value"]}"#,
    ] {
        assert!(inspect(invalid).is_err());
    }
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

fn fixture_manifest_reply() -> SourceResponse {
    let mut denied = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    let reply = WasmSourceHost::default()
        .execute(&load_fixture_wasm(), &SourceRequest::Manifest, &mut denied)
        .expect("inspect compiled fixture without network grants");
    assert!(denied.policy.approved_origins.is_empty());
    assert!(denied.policy.cover_origins.is_empty());
    assert!(denied.cookies.is_empty());
    assert!(denied.settings.is_empty());
    reply
}

#[test]
fn v1_fixture_accepts_the_original_manifest_literal_and_wire_shape() {
    assert_eq!(ABI_VERSION, 1);
    assert_eq!(json!(SourceRequest::Manifest), json!({"op":"manifest"}));
    let SourceResponse::Manifest { manifest } = fixture_manifest_reply() else {
        panic!("expected the original manifest reply");
    };
    // Keep the old public struct literal valid for independently built guests.
    let original = SourceManifest {
        id: "test.fixture.novel".into(),
        name: manifest.name.clone(),
        lang: "en".into(),
        version: 1,
        nsfw: false,
        base_urls: vec!["https://fixture.example.test".into()],
        supports_latest: true,
        description: manifest.description.clone(),
    };
    assert_eq!(manifest, original);
    let wire = json!({
        "kind": "manifest",
        "manifest": {
            "id": original.id, "name": original.name, "lang": original.lang,
            "version": original.version, "nsfw": original.nsfw,
            "base_urls": original.base_urls, "supports_latest": original.supports_latest,
            "description": original.description,
        },
    });
    assert_eq!(json!(SourceResponse::Manifest { manifest }), wire);
    let mut extended = wire;
    extended["extensions"] = json!({"media": {
        "version": 1, "kinds": ["novel"], "capabilities": ["text", "future_audio"],
    }});
    let legacy: SourceResponse =
        serde_json::from_value(extended).expect("v1 ignores optional keys");
    assert_eq!(legacy, SourceResponse::Manifest { manifest: original });
    assert!(serde_json::from_value::<SourceRequest>(json!({"op":"future_audio"})).is_err());
}

mod manifest_extensions {
    use super::*;
    use serde_json::Value;

    fn reviewed_envelope(bytes: &[u8]) -> Result<Value, String> {
        let reviewed = omnira_source_host::media::decode_manifest(bytes)?;
        let mut wire = json!(SourceResponse::Manifest {
            manifest: reviewed.manifest
        });
        if let Some(media) = reviewed.media {
            wire["extensions"] = json!({"media":media});
        }
        Ok(wire)
    }

    #[test]
    fn a_missing_extension_is_legacy_and_a_declared_one_survives_review() {
        let original = json!(fixture_manifest_reply());
        let encode = |value: &Value| serde_json::to_vec(value).expect("fixture JSON");
        assert_eq!(
            reviewed_envelope(&encode(&original)).expect("legacy"),
            original
        );
        let mut advertised = original.clone();
        advertised["extensions"] = json!({"media": {
            "version": 1,
            "kinds": ["novel", "manga", "manhua", "movie", "serial", "future_kind"],
            "capabilities": ["text", "images", "video", "future_audio"],
        }});
        let inspected = reviewed_envelope(&encode(&advertised)).expect("bounded advertisement");
        assert_eq!(inspected["manifest"], original["manifest"]);
        assert_eq!(inspected["extensions"], advertised["extensions"]);
        // A declared string is data, never a new ABI v1 operation.
        for token in ["future_kind", "future_audio"] {
            assert!(serde_json::from_value::<SourceRequest>(json!({"op":token})).is_err());
        }
    }

    #[test]
    fn declared_broken_metadata_must_not_silently_become_an_old_guest() {
        let mut reply = json!(fixture_manifest_reply());
        let valid = json!({"version":1,"kinds":["novel"],"capabilities":["text"]});
        let mut malformed = vec![
            Value::Null,
            json!([]),
            json!({"media":null}),
            json!({"media":{}}),
        ];
        for (field, invalid) in [
            ("version", json!(false)),
            ("version", json!("1")),
            ("version", json!(0)),
            ("version", json!(1.5)),
            ("kinds", json!("novel")),
            ("kinds", json!([])),
            ("kinds", json!(["novel", "novel"])),
            ("kinds", json!([""])),
            ("kinds", json!(["x".repeat(4097)])),
            ("capabilities", json!([true])),
            ("capabilities", json!(["text\nimages"])),
            ("capabilities", json!(["text", "text"])),
        ] {
            let mut media = valid.clone();
            media[field] = invalid;
            malformed.push(json!({"media":media}));
        }
        for (index, bad) in malformed.into_iter().enumerate() {
            reply["extensions"] = bad;
            let bytes = serde_json::to_vec(&reply).expect("valid JSON");
            assert!(
                reviewed_envelope(&bytes).is_err(),
                "accepted invalid declaration {index}"
            );
        }
    }

    #[test]
    fn repeated_declaration_keys_are_rejected_before_projection_to_a_map() {
        let manifest = json!(fixture_manifest_reply())["manifest"].to_string();
        let media = r#"{"version":1,"kinds":["novel"],"capabilities":["text"]}"#;
        let bytes = format!(
            r#"{{"kind":"manifest","manifest":{manifest},"extensions":{{"media":{media},"media":{media}}}}}"#
        );
        assert!(reviewed_envelope(bytes.as_bytes()).is_err());
    }
}

#[test]
fn legacy_fixture_declines_the_new_operation_without_inheriting_session_state() {
    use omnira_source_sdk::media::Request;
    let guest = load_fixture_wasm();
    let host = WasmSourceHost::default();
    let mut ctx = SourceContext::new(NetworkPolicy::strict(vec![
        "https://fixture.example.test".into(),
    ]));
    ctx.settings
        .insert("base_url".into(), "https://alternate.example.test".into());
    let review = host.inspect_media(&guest, &ctx).expect("old guest");
    assert_eq!(review.manifest.base_urls, ["https://fixture.example.test"]);
    assert!(review.media.is_none());
    let request = Request {
        work_key: "fixture".into(),
        media_kind: "novel".into(),
    };
    assert_eq!(
        host.media(&guest, &request, &ctx)
            .expect_err("no advertisement"),
        "media.unsupported"
    );
    assert_eq!(ctx.settings["base_url"], "https://alternate.example.test");
    assert!(ctx.cookies.is_empty());
    ctx.cancelled.store(true, Ordering::Relaxed);
    assert!(host.inspect_media(&guest, &ctx).is_err());
    assert!(host.media(&guest, &request, &ctx).is_err());
}

#[test]
fn incompatible_required_metadata_and_duplicate_keys_fail_closed() {
    use omnira_source_host::media::decode_manifest;
    let original = json!(fixture_manifest_reply());
    let mut reply = original.clone();
    let future = json!({"version":2,"kinds":["novel"],"capabilities":["text"]});
    reply["extensions"] = json!({"media":future});
    let review = decode_manifest(reply.to_string().as_bytes()).expect("optional future version");
    assert_eq!(json!(review.media), future);
    for declaration in [
        json!({"version":2,"kinds":["novel"],"capabilities":["text"],"required":true}),
        json!({"version":1,"kinds":["unknown"],"capabilities":["images"],"required":true}),
        json!({"version":1,"kinds":["novel"],"capabilities":["future_audio"],"required":true}),
        json!({"version":1,"kinds":["novel"],"capabilities":["text"],"required":"true"}),
        json!([1, ["novel"], ["text"]]),
    ] {
        reply["extensions"] = json!({"media":declaration});
        assert!(decode_manifest(reply.to_string().as_bytes()).is_err());
    }
    let raw = format!(
        r#"{{"kind":"manifest","manifest":{},"extensions":{{"media":{{"version":2,"version":1,"kinds":["novel"],"capabilities":["text"]}}}}}}"#,
        original["manifest"]
    );
    assert!(decode_manifest(raw.as_bytes()).is_err());
    let mut large = original;
    large["manifest"]["description"] = json!("x".repeat(66_000));
    assert!(decode_manifest(large.to_string().as_bytes()).is_ok());
    large["extensions"] = json!({"media":future});
    assert_eq!(
        decode_manifest(large.to_string().as_bytes()).expect_err("metadata budget"),
        "media.limit"
    );
}

struct LocalTestServer {
    base_url: String,
    stop: Arc<AtomicBool>,
    handle: Option<thread::JoinHandle<()>>,
}

impl LocalTestServer {
    fn start() -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind local test server");
        listener
            .set_nonblocking(true)
            .expect("set nonblocking listener");
        let addr = listener.local_addr().expect("local addr");
        let base_url = format!("http://127.0.0.1:{}", addr.port());
        let stop = Arc::new(AtomicBool::new(false));
        let stop_flag = Arc::clone(&stop);

        let handle = thread::spawn(move || {
            while !stop_flag.load(Ordering::Relaxed) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        let _ = stream.set_nonblocking(false);
                        let mut buf = [0u8; 8192];
                        let n = stream.read(&mut buf).unwrap_or(0);
                        if n == 0 {
                            continue;
                        }
                        let req = String::from_utf8_lossy(&buf[..n]);
                        let first_line = req.lines().next().unwrap_or("");
                        let path = first_line.split_whitespace().nth(1).unwrap_or("/");
                        let has_session_cookie = req.lines().any(|l| {
                            l.to_ascii_lowercase().starts_with("cookie:")
                                && l.contains("nr_sess=ok42")
                        });
                        let response = handle_route(path, has_session_cookie);
                        let _ = stream.write_all(&response);
                        let _ = stream.flush();
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(std::time::Duration::from_millis(5));
                    }
                    Err(_) => break,
                }
            }
        });

        Self {
            base_url,
            stop,
            handle: Some(handle),
        }
    }
}

impl Drop for LocalTestServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
    }
}

fn http_response(status: &str, headers: &[(&str, &str)], body: &[u8]) -> Vec<u8> {
    let mut out = format!(
        "HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n",
        body.len()
    );
    for (k, v) in headers {
        out.push_str(&format!("{k}: {v}\r\n"));
    }
    out.push_str("\r\n");
    let mut bytes = out.into_bytes();
    bytes.extend_from_slice(body);
    bytes
}

fn gzip_bytes(input: &[u8]) -> Vec<u8> {
    let mut enc = GzEncoder::new(Vec::new(), Compression::default());
    enc.write_all(input).expect("gzip write");
    enc.finish().expect("gzip finish")
}

fn handle_route(path: &str, has_session_cookie: bool) -> Vec<u8> {
    match path {
        "/popular?page=1" => {
            // Serve gzipped HTML to verify transparent bounded decompression.
            let html = r#"<html><body>
                <article class="book">
                    <h2>Starlight Harbor</h2>
                    <a class="link" href="/book/starlight">Open</a>
                    <span class="author">M. Vale</span>
                    <img class="cover" src="/covers/starlight.png" />
                </article>
                <a class="next" href="/popular?page=2">Next</a>
            </body></html>"#;
            let gz = gzip_bytes(html.as_bytes());
            http_response(
                "200 OK",
                &[
                    ("Content-Type", "text/html; charset=utf-8"),
                    ("Content-Encoding", "gzip"),
                ],
                &gz,
            )
        }
        "/search?q=harbor&page=1" => {
            // Redirect to verify safe hop-by-hop redirect handling.
            http_response("302 Found", &[("Location", "/search-results/harbor")], b"")
        }
        "/search-results/harbor" => {
            let html = r#"<html><body>
                <article class="book">
                    <h2>Starlight Harbor</h2>
                    <a class="link" href="/book/starlight">Open</a>
                    <span class="author">M. Vale</span>
                </article>
            </body></html>"#;
            http_response(
                "200 OK",
                &[("Content-Type", "text/html; charset=utf-8")],
                html.as_bytes(),
            )
        }
        "/book/starlight" => {
            let html = r#"<html><body>
                <h1 class="title">Starlight Harbor</h1>
                <div class="author">M. Vale</div>
                <p class="summary">A quiet novel about lanterns and tides.</p>
                <img class="cover" src="/covers/starlight.png" />
            </body></html>"#;
            http_response(
                "200 OK",
                &[("Content-Type", "text/html; charset=utf-8")],
                html.as_bytes(),
            )
        }
        "/book/starlight/chapters?page=1" => {
            let html = r#"<html><body>
                <ul class="chapters">
                    <li><a href="/chapter/1">Chapter 1: Dusk</a></li>
                    <li><a href="/chapter/next-ssr">Chapter 2: Hydration</a></li>
                </ul>
                <a class="next-chapters" href="/book/starlight/chapters?page=2">Next</a>
            </body></html>"#;
            http_response(
                "200 OK",
                &[("Content-Type", "text/html; charset=utf-8")],
                html.as_bytes(),
            )
        }
        "/book/starlight/chapters?page=2" => {
            let html = r#"<html><body>
                <ul class="chapters">
                    <li><a href="/chapter/cookie-gated">Chapter 3: Locked Vault</a></li>
                </ul>
            </body></html>"#;
            http_response(
                "200 OK",
                &[("Content-Type", "text/html; charset=utf-8")],
                html.as_bytes(),
            )
        }
        "/chapter/1" => {
            let html = r#"<html><body><div id="chapter-body">
                <p>The harbor bells rang twice.</p>
                <p>Rain drifted across the pier.</p>
                <img src="/covers/starlight.png" alt="Harbor sketch" />
            </div></body></html>"#;
            http_response(
                "200 OK",
                &[("Content-Type", "text/html; charset=utf-8")],
                html.as_bytes(),
            )
        }
        "/chapter/next-ssr" => {
            // Simulates a Next.js SSR/hydration page with embedded JSON state.
            let html = r#"<html><body>
                <div id="__next">Loading...</div>
                <script id="__NEXT_DATA__" type="application/json">
                {"props":{"pageProps":{"chapter":{"paragraphs":["Hydrated line one.","Hydrated line two."],"illustration":"/covers/starlight.png"}}}}
                </script>
            </body></html>"#;
            http_response(
                "200 OK",
                &[("Content-Type", "text/html; charset=utf-8")],
                html.as_bytes(),
            )
        }
        "/auth/session" => http_response(
            "200 OK",
            &[
                ("Content-Type", "text/plain"),
                ("Set-Cookie", "nr_sess=ok42; Path=/; HttpOnly"),
            ],
            b"ok",
        ),
        "/chapter/session" if has_session_cookie => http_response(
            "200 OK",
            &[("Content-Type", "text/html; charset=utf-8")],
            r#"<div id="chapter-body"><p dir="rtl">سلام دنیا</p></div>"#.as_bytes(),
        ),
        "/chapter/session" => http_response("401 Unauthorized", &[], b"sign in"),
        "/chapter/cookie-gated" => {
            if has_session_cookie {
                let html = r#"<html><body><div id="chapter-body"><p>Unlocked by session cookie.</p></div></body></html>"#;
                http_response(
                    "200 OK",
                    &[("Content-Type", "text/html; charset=utf-8")],
                    html.as_bytes(),
                )
            } else {
                http_response(
                    "403 Forbidden",
                    &[("Content-Type", "text/plain")],
                    b"missing cookie",
                )
            }
        }
        "/covers/starlight.png" => {
            // Minimal valid PNG signature + header bytes for magic verification.
            let png = [
                0x89u8, b'P', b'N', b'G', 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13,
            ];
            http_response("200 OK", &[("Content-Type", "image/png")], &png)
        }
        _ => http_response(
            "404 Not Found",
            &[("Content-Type", "text/plain")],
            b"not found",
        ),
    }
}

const BROWSER_ORIGIN: &str = "https://publisher.test";

fn browser_context() -> SourceContext {
    // Never resolve the reserved .test domain. The WebView still validates
    // HTTPS, the exact origin grant and the returned document independently.
    let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![BROWSER_ORIGIN.into()]));
    ctx.settings
        .insert("base_url".into(), BROWSER_ORIGIN.into());
    ctx
}

struct MockWebView;

impl WebViewFetcher for MockWebView {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String> {
        let url = url::Url::parse(&request.url).expect("valid fixture URL");
        Ok(WebViewResult {
            response: HostHttpResponse {
                status: 200,
                final_url: request.url.clone(),
                headers: BTreeMap::new(),
                body: r#"<html><body><div id="chapter-body"><p>Rendered via native WebView.</p></div></body></html>"#
                    .into(),
            },
            cookies: vec![StoredCookie {
                name: "cf_clearance".into(),
                value: "passed_token".into(),
                domain: url.host_str().expect("fixture host").into(),
                path: "/".into(),
                secure: true,
                expires_at_unix: None,
            }],
        })
    }
}

#[test]
fn foreground_reader_recovers_each_http_get_without_replaying_cached_reads() {
    use omnira_source_host::http::{Access, HttpTransport, RawHttpResponse, Url};
    use std::sync::atomic::AtomicUsize;
    use std::time::Duration;

    #[derive(Default)]
    struct Reads(AtomicUsize);
    impl Access for Reads {
        fn foreground(&self) -> bool {
            true
        }
    }
    impl HttpTransport for Reads {
        fn offline_replay(&self) -> bool {
            true
        }

        fn send_once(
            &self,
            url: &Url,
            method: &str,
            _: &[(String, String)],
            body: Option<&[u8]>,
            _: Duration,
            _: usize,
        ) -> Result<RawHttpResponse, String> {
            assert_eq!(method, "GET");
            assert!(body.is_none());
            let (status, text) = match (self.0.fetch_add(1, Ordering::Relaxed), url.path()) {
                (0, "/book/starlight") => return Err("source.network".into()),
                (1, "/book/starlight") => (200, "<h1 class='title'>Recovered</h1>"),
                (2, "/book/starlight/chapters") => (502, ""),
                (3, "/book/starlight/chapters") => (
                    200,
                    "<ul class='chapters'><li><a href='/chapter/1'>One</a></li></ul>",
                ),
                (4, "/chapter/1") => (503, ""),
                (5, "/chapter/1") => (200, "<div id='chapter-body'><p>Saved text.</p></div>"),
                _ => panic!("unexpected additional read"),
            };
            Ok(RawHttpResponse {
                status,
                headers: vec![("cache-control".into(), "public, max-age=300".into())],
                body: text.as_bytes().to_vec(),
            })
        }
    }

    let wasm = load_fixture_wasm();
    let reads = Arc::new(Reads::default());
    let host = WasmSourceHost::new(reads.clone(), Arc::new(MockWebView))
        .with_http_access(reads.clone())
        .for_source("test.fixture.novel")
        .expect("fixture");
    let origin = "https://fixture.example.test";
    let mut ctx = SourceContext::new(NetworkPolicy::strict(vec![origin.to_owned()]));
    ctx.settings.insert("base_url".into(), origin.to_owned());
    for _ in 0..2 {
        let details = host
            .book_details(&wasm, "/book/starlight", &mut ctx)
            .expect("details");
        assert_eq!(details.title, "Recovered");
        let page = host
            .chapters(&wasm, "/book/starlight", Some(1), &mut ctx)
            .expect("chapters");
        assert_eq!(page.chapters.len(), 1);
        let content = host
            .chapter_content(&wasm, "/chapter/1", &mut ctx)
            .expect("chapter");
        assert!(matches!(&content[0], ChapterPageContent::Text { text } if text == "Saved text."));
    }
    assert_eq!(reads.0.load(Ordering::Relaxed), 6);
}

#[test]
fn executes_real_compiled_wasm_against_live_http_server() {
    let wasm = load_fixture_wasm();
    let server = LocalTestServer::start();
    let host = WasmSourceHost::new(Arc::new(UreqTransport::new()), Arc::new(MockWebView));

    let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![server.base_url.clone()]));
    ctx.settings
        .insert("base_url".into(), server.base_url.clone());

    // 1. Manifest, listings, filters & module caching
    let manifest = host.inspect_manifest(&wasm, &mut ctx).expect("manifest");
    assert_eq!(manifest.id, "test.fixture.novel");
    assert_eq!(manifest.version, 1);
    let listings = host.listings(&wasm, &mut ctx).expect("listings");
    assert_eq!(listings.len(), 2);
    let filters = host.filters(&wasm, &mut ctx).expect("filters");
    assert_eq!(filters.len(), 1);
    assert_eq!(host.cached_module_count(), 1);

    // 2. Gzip-compressed popular list
    let popular = host
        .book_list(&wasm, "popular", 1, Vec::new(), &mut ctx)
        .expect("popular");
    assert!(popular.has_next_page);
    assert_eq!(popular.books.len(), 1);
    assert_eq!(popular.books[0].title, "Starlight Harbor");
    assert_eq!(popular.books[0].author.as_deref(), Some("M. Vale"));

    // 3. Search through 302 redirect
    let search = host
        .search(&wasm, "harbor", 1, Vec::new(), &mut ctx)
        .expect("search");
    assert_eq!(search.books.len(), 1);
    assert_eq!(search.books[0].title, "Starlight Harbor");

    // 4. Book details & paginated TOC (2 pages)
    let details = host
        .book_details(&wasm, "/book/starlight", &mut ctx)
        .expect("details");
    assert_eq!(details.title, "Starlight Harbor");
    assert!(
        details
            .description
            .as_deref()
            .unwrap_or("")
            .contains("lanterns")
    );

    let toc1 = host
        .chapters(&wasm, "/book/starlight", Some(1), &mut ctx)
        .expect("toc page 1");
    assert!(toc1.has_next_page);
    assert_eq!(toc1.chapters.len(), 2);
    let toc2 = host
        .chapters(&wasm, "/book/starlight", Some(2), &mut ctx)
        .expect("toc page 2");
    assert!(!toc2.has_next_page);
    assert_eq!(toc2.chapters.len(), 1);

    // 5. Mixed text + image chapter pages
    let ch1 = host
        .chapter_content(&wasm, "/chapter/1", &mut ctx)
        .expect("chapter 1");
    assert_eq!(ch1.len(), 3);
    assert!(matches!(&ch1[0], ChapterPageContent::Text { text } if text.contains("harbor bells")));
    assert!(
        matches!(&ch1[2], ChapterPageContent::ImageUrl { url, .. } if url.ends_with("/covers/starlight.png"))
    );

    // 6. Bypassing Next.js SSR/hydration via embedded `__NEXT_DATA__` JSON
    let ssr = host
        .chapter_content(&wasm, "/chapter/next-ssr", &mut ctx)
        .expect("ssr chapter");
    assert_eq!(ssr.len(), 3);
    assert!(matches!(&ssr[0], ChapterPageContent::Text { text } if text == "Hydrated line one."));
    assert!(matches!(&ssr[2], ChapterPageContent::ImageUrl { .. }));

    // 7. Per-source cookie jar persisted across requests
    let gated = host
        .chapter_content(&wasm, "/chapter/cookie-gated", &mut ctx)
        .expect("cookie gated chapter");
    assert!(
        matches!(&gated[0], ChapterPageContent::Text { text } if text == "Unlocked by session cookie.")
    );

    // 8. A loopback HTTP grant for the transport cannot authorize a browser.
    let denied = host
        .chapter_content(&wasm, "/chapter/csr-challenge", &mut ctx)
        .expect_err("insecure WebView handoff");
    assert_eq!(denied, "source.permission");
    assert!(omnira_source_host::webview::find_webview_required(&denied).is_none());
    let mut browser = browser_context();
    let csr = host
        .chapter_content(&wasm, "/chapter/csr-challenge", &mut browser)
        .expect("webview chapter");
    assert!(
        matches!(&csr[0], ChapterPageContent::Text { text } if text == "Rendered via native WebView.")
    );
    let target_url = url::Url::parse(&format!("{BROWSER_ORIGIN}/chapter/1")).expect("url");
    assert!(ctx.cookies.cookie_header(&target_url).is_none());
    let cookie_hdr = browser
        .cookies
        .cookie_header(&target_url)
        .expect("cookie header");
    assert!(cookie_hdr.contains("cf_clearance=passed_token"));

    // 9. Cover image validation
    let cover = host
        .fetch_cover(
            &format!("{}/covers/starlight.png", server.base_url),
            &mut ctx,
        )
        .expect("cover");
    assert!(cover.starts_with(&[0x89, b'P', b'N', b'G']));

    // Module remained cached throughout all calls
    assert_eq!(host.cached_module_count(), 1);
}

#[test]
fn signed_in_pages_follow_the_active_session_and_current_approval() {
    let wasm = load_fixture_wasm();
    let server = LocalTestServer::start();
    let host = WasmSourceHost::new(Arc::new(UreqTransport::new()), Arc::new(MockWebView));
    let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![server.base_url.clone()]));
    ctx.settings
        .insert("base_url".into(), server.base_url.clone());
    let read = |key: &str, ctx: &mut SourceContext| host.chapter_content(&wasm, key, ctx);
    assert!(read("/chapter/session", &mut ctx).is_err());
    read("/chapter/cookie-gated", &mut ctx).expect("handshake");
    let signed = read("/chapter/session", &mut ctx).expect("session page");
    assert_eq!(
        signed,
        vec![ChapterPageContent::Text {
            text: "سلام دنیا".into()
        }]
    );

    // A cached result cannot override revoked approval or log the user back in.
    ctx.policy.approved_origins.clear();
    assert!(read("/chapter/session", &mut ctx).is_err());
    ctx.policy.approved_origins.push(server.base_url.clone());
    ctx.cookies.clear();
    assert!(read("/chapter/session", &mut ctx).is_err());
    assert!(ctx.cookies.is_empty());

    read("/chapter/cookie-gated", &mut ctx).expect("fresh handshake");
    assert!(!ctx.cookies.is_empty());
    assert_eq!(read("/chapter/session", &mut ctx).expect("retry"), signed);
}

#[test]
fn sandbox_distinguishes_fuel_exhaustion_from_deadline_and_cancellation() {
    let wasm = load_fixture_wasm();
    let host = WasmSourceHost::default();
    let mut ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    // Warm the same module with a bounded guest call that needs no HTTP.
    let listings = host.listings(&wasm, &mut ctx).expect("offline listings");
    assert_eq!(listings.len(), 2);

    let fuel = ctx.limits.max_fuel;
    ctx.limits.max_fuel = 0;
    let exhausted = host
        .listings(&wasm, &mut ctx)
        .expect_err("no guest instruction budget");
    assert_eq!(exhausted, "source.limit");

    ctx.limits.max_fuel = fuel;
    ctx.limits.deadline = std::time::Duration::ZERO;
    let expired = host
        .listings(&wasm, &mut ctx)
        .expect_err("elapsed deadline with full fuel");
    assert_eq!(expired, "source.timeout");

    ctx.cancelled.store(true, Ordering::Relaxed);
    let cancelled = host
        .listings(&wasm, &mut ctx)
        .expect_err("cancellation takes precedence over the deadline");
    assert_eq!(cancelled, "source.cancelled");
}

#[test]
fn sandbox_stops_infinite_loops_memory_bombs_ssrf_and_cancellation() {
    let wasm = load_fixture_wasm();
    let host = WasmSourceHost::default();

    // 1. Infinite loop stopped deterministically by fuel limit
    let mut ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    ctx.limits = ExecutionLimits {
        max_fuel: 200_000,
        ..ExecutionLimits::default()
    };
    let loop_err = host
        .search(&wasm, "__trigger_infinite_loop__", 1, Vec::new(), &mut ctx)
        .expect_err("infinite loop must fail");
    assert_eq!(loop_err, "source.limit", "guest loop must run out of fuel");

    // 2. Memory bomb stopped by linear memory ResourceLimiter
    let mut mem_ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    mem_ctx.limits.max_memory_bytes = 8 * 1024 * 1024;
    let mem_err = host
        .search(
            &wasm,
            "__trigger_memory_bomb__",
            1,
            Vec::new(),
            &mut mem_ctx,
        )
        .expect_err("memory bomb must trap");
    assert!(!mem_err.is_empty());

    // 3. Unapproved origin denied
    let mut origin_ctx = SourceContext::new(NetworkPolicy::strict(vec![
        "https://allowed.example.org".into(),
    ]));
    let origin_err = host
        .search(
            &wasm,
            "__trigger_unapproved_origin__",
            1,
            Vec::new(),
            &mut origin_ctx,
        )
        .expect_err("unapproved origin must be denied");
    assert!(
        origin_err == "source.permission",
        "expected only the origin denial code"
    );

    // 4. SSRF loopback blocked in strict mode
    let mut ssrf_ctx = SourceContext::new(NetworkPolicy::strict(vec![
        "https://allowed.example.org".into(),
    ]));
    let ssrf_err = host
        .search(
            &wasm,
            "__trigger_ssrf_loopback__",
            1,
            Vec::new(),
            &mut ssrf_ctx,
        )
        .expect_err("loopback must be blocked");
    assert!(
        ssrf_err == "source.permission",
        "expected only the loopback denial code"
    );

    // 5. Pre-cancelled token aborts immediately
    let mut cancel_ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    cancel_ctx.cancelled.store(true, Ordering::Relaxed);
    let cancel_err = host
        .inspect_manifest(&wasm, &mut cancel_ctx)
        .expect_err("cancelled operation must fail");
    assert!(
        cancel_err == "source.cancelled",
        "expected only the cancellation code"
    );

    // 6. Malformed WASM bytes rejected
    let mut bad_ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    assert!(
        host.inspect_manifest(b"not valid wasm", &mut bad_ctx)
            .is_err()
    );
}

#[test]
fn external_repository_and_installer_verify_sha256_and_keep_zero_hardcoded_sources() {
    let wasm = load_fixture_wasm();
    let digest = sha256_hex(&wasm);
    let tmp = tempfile::tempdir().expect("temp dir");
    let installer = SourceInstaller::new(tmp.path());
    let host = WasmSourceHost::default();

    // Fresh app has zero repositories and zero hardcoded sources.
    assert!(installer.list_repositories().expect("repos").is_empty());
    assert!(installer.list_sources().expect("sources").is_empty());

    // User adds an external HTTPS repository URL.
    let repo_url = "https://sources.example.org/index.json";
    installer.add_repository(repo_url).expect("add repo");
    assert_eq!(
        installer.list_repositories().expect("repos"),
        vec![repo_url]
    );

    // Validate external index.json schema.
    let index = RepositoryIndex {
        repo_version: REPO_SCHEMA_VERSION,
        name: "Community Sources".into(),
        sources: vec![RepoSourceEntry {
            id: "test.fixture.novel".into(),
            name: "Fixture Novel".into(),
            lang: "en".into(),
            version: 1,
            abi: ABI_VERSION,
            nsfw: false,
            origins: vec!["https://fixture.example.test".into()],
            cover_origins: vec!["https://cdn.example.test".into()],
            wasm_url: "https://sources.example.org/wasm/fixture_novel.wasm".into(),
            sha256: digest.clone(),
            icon_url: None,
            description: "External Rust WASM source.".into(),
        }],
    };
    let index_bytes = serde_json::to_vec(&index).expect("encode index");
    let parsed = parse_repository_index(&index_bytes, false).expect("parse index");
    assert_eq!(parsed.sources.len(), 1);

    // Tampered SHA-256 must fail closed before writing anything.
    let bad_sha = "0".repeat(64);
    assert!(
        installer
            .install_wasm(
                &host,
                &wasm,
                Some(&bad_sha),
                vec!["https://fixture.example.test".into()],
                Vec::new(),
                Some(repo_url.into()),
            )
            .is_err()
    );
    assert!(installer.list_sources().expect("still empty").is_empty());

    // Valid SHA-256 installs atomically and round-trips verified bytes.
    let installed = installer
        .install_wasm(
            &host,
            &wasm,
            Some(&digest),
            vec!["https://fixture.example.test".into()],
            vec!["https://cdn.example.test".into()],
            Some(repo_url.into()),
        )
        .expect("install wasm");
    assert_eq!(installed.id, "test.fixture.novel");
    assert_eq!(installed.sha256, digest);
    assert_eq!(
        installer.read_wasm("test.fixture.novel").expect("read"),
        wasm
    );

    // Disable & uninstall cleanly.
    installer
        .set_enabled("test.fixture.novel", false)
        .expect("disable");
    assert!(!installer.list_sources().expect("list")[0].enabled);

    installer
        .uninstall("test.fixture.novel")
        .expect("uninstall");
    assert!(installer.list_sources().expect("empty").is_empty());
}

#[test]
fn installer_rejects_a_rating_change_even_when_disabled() {
    let tmp = tempfile::tempdir().expect("profile");
    let installer = SourceInstaller::new(tmp.path());
    let host = WasmSourceHost::default();
    let wasm = load_fixture_wasm();
    let install = |bytes: &[u8]| {
        installer.install_wasm(
            &host,
            bytes,
            None,
            vec!["https://fixture.example.test".into()],
            vec![],
            None,
        )
    };
    let row = install(&wasm).expect("install");
    installer.set_enabled(&row.id, false).expect("disable");
    // Model a pre-existing private installation without adding another guest.
    let path = tmp.path().join("registry.json");
    let mut registry: serde_json::Value =
        serde_json::from_slice(&std::fs::read(&path).expect("read")).expect("registry");
    registry["sources"][0]["nsfw"] = json!(true);
    let original = serde_json::to_vec(&registry).expect("encode");
    std::fs::write(&path, &original).expect("private rating");
    let mut update = wasm.clone();
    update.extend_from_slice(&[0, 1, 0]);
    for candidate in [&wasm, &update] {
        assert_eq!(
            install(candidate).expect_err("rating changed"),
            "source.conflict"
        );
        assert_eq!(std::fs::read(&path).expect("unchanged registry"), original);
        assert_eq!(installer.read_wasm(&row.id).expect("original guest"), wasm);
    }
}

#[test]
fn installer_keeps_the_browser_handoff_if_reapproval_cannot_commit() {
    let tmp = tempfile::tempdir().expect("profile");
    let root = tmp.path();
    let installer = SourceInstaller::new(root);
    let host = WasmSourceHost::default();
    let wasm = load_fixture_wasm();
    let site = "https://fixture.example.test";
    let approve =
        |covers| installer.install_wasm(&host, &wasm, None, vec![site.into()], covers, None);
    let row = approve(vec![]).expect("install");
    let file = root.join("wasm").join(&row.wasm_filename);
    std::fs::OpenOptions::new()
        .write(true)
        .open(&file)
        .expect("module")
        .set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_700_000_000))
        .expect("distinct previous revision");
    let revision = || {
        installer
            .webview_revision(&row.id, site)
            .expect("browser approval")
    };
    let before = revision();
    let stage = root.join("registry.json.tmp");
    std::fs::create_dir(&stage).expect("block registry replacement");
    let covers = vec!["https://images.example.test".to_owned()];
    assert_eq!(
        approve(covers.clone()).expect_err("blocked"),
        "registry.unavailable"
    );
    assert_eq!(installer.list_sources().expect("registry").remove(0), row);
    assert_eq!(revision(), before);
    std::fs::remove_dir(stage).expect("unblock");
    assert_eq!(
        approve(covers.clone()).expect("retry").cover_origins,
        covers
    );
    assert_ne!(revision(), before);
    std::fs::write(&file, b"damaged").expect("damage");
    approve(covers).expect("repair identical registered digest");
    assert_eq!(installer.read_wasm(&row.id).expect("repaired"), wasm);
}

#[test]
fn installer_normalizes_root_grants_without_authorizing_cover_pages() {
    let tmp = tempfile::tempdir().expect("profile");
    let installer = SourceInstaller::new(tmp.path());
    let host = WasmSourceHost::default();
    let wasm = load_fixture_wasm();
    let site = "https://fixture.example.test";
    let images = "https://images.example.test";
    let install = |origin: String| {
        installer.install_wasm(
            &host,
            &wasm,
            None,
            vec![origin],
            vec![format!("{images}/")],
            None,
        )
    };
    let row = install(format!("{site}/")).expect("install root grants");
    let reopened = SourceInstaller::new(tmp.path());
    let saved = reopened.list_sources().expect("registry").remove(0);
    assert_eq!(saved.approved_origins, [site]);
    assert_eq!(saved.cover_origins, [images]);
    reopened.webview_revision(&row.id, site).expect("page");
    assert!(reopened.webview_revision(&row.id, images).is_err());
    assert!(install(format!("{site}/unapproved")).is_err());
    assert_eq!(reopened.list_sources().expect("unchanged"), [saved]);
}

#[test]
fn repository_install_binds_the_selected_id_before_writing() {
    let tmp = tempfile::tempdir().expect("temp dir");
    let root = tmp.path().join("sources");
    let installer = SourceInstaller::new(&root);
    let host = WasmSourceHost::default();
    let original = load_fixture_wasm();
    let mut update = original.clone();
    // An empty custom section changes only the digest of the compiled fixture.
    update.extend_from_slice(&[0, 1, 0]);
    let digest = sha256_hex(&update);
    let install_entry = |source_id: &str, sha256: &str, version, abi, nsfw, lang: &str| {
        installer.install_wasm_verified(
            &host,
            &update,
            Some(WasmVerification::Repository {
                source_id,
                sha256,
                version,
                abi,
                nsfw,
                lang,
            }),
            vec!["https://approved.example.test".into()],
            vec!["https://covers.example.test".into()],
            Some("https://repository.example.test/index.json".into()),
        )
    };

    let install =
        |source_id: &str, sha256: &str| install_entry(source_id, sha256, 1, 1, false, "en");
    let selected_id = "test.fixture.other";
    let rejected = install(selected_id, &digest);
    assert!(
        !root.exists(),
        "a mismatched module created installation files"
    );
    assert_eq!(rejected.expect_err("ID mismatch"), "source.id_mismatch");

    let existing = installer
        .install_wasm(
            &host,
            &original,
            None,
            vec!["https://fixture.example.test".into()],
            Vec::new(),
            None,
        )
        .expect("install the local fixture");
    installer.set_enabled(&existing.id, false).expect("disable");
    let settings = BTreeMap::from([("theme".into(), "dark".into())]);
    installer
        .save_settings(&existing.id, &settings)
        .expect("settings");
    let registry = std::fs::read(root.join("registry.json")).expect("snapshot");

    assert_eq!(
        install("test.fixture.Novel", &digest).expect_err("ID comparison is exact"),
        "source.id_mismatch",
    );
    assert!(install(&existing.id, &existing.sha256).is_err());
    for (version, abi, nsfw, lang) in [
        (2, 1, false, "en"),
        (1, 2, false, "en"),
        (1, 1, true, "en"),
        (1, 1, false, "es"),
    ] {
        assert_eq!(
            install_entry(&existing.id, &digest, version, abi, nsfw, lang)
                .expect_err("wrong metadata"),
            "source.metadata_mismatch",
        );
    }
    assert_eq!(
        std::fs::read(root.join("registry.json")).expect("registry"),
        registry
    );
    assert_eq!(
        installer.read_wasm(&existing.id).expect("original binary"),
        original
    );
    assert_eq!(
        std::fs::read_dir(root.join("wasm"))
            .expect("modules")
            .count(),
        1
    );
    assert_eq!(installer.load_settings(&existing.id), settings);

    let installed = install(&existing.id, &digest).expect("matching ID and digest");
    assert_eq!(installed.id, existing.id);
    assert_eq!(installed.sha256, digest);
    assert!(!installed.enabled);
    assert_eq!(
        installer.read_wasm(&existing.id).expect("new binary"),
        update
    );
    assert_eq!(installer.load_settings(&existing.id), settings);
}

#[test]
fn webview_challenge_cache_round_trip_serves_solved_page() {
    let wasm = load_fixture_wasm();
    let cache = Arc::new(WebViewChallengeCache::default());
    let host = WasmSourceHost::new(Arc::new(UreqTransport::new()), cache.clone());
    let mut ctx = browser_context();

    // 1. First attempt fails with the structured challenge marker naming the URL.
    let error = host
        .chapter_content(&wasm, "/chapter/csr-challenge", &mut ctx)
        .expect_err("challenge required before WebView solve");
    let request = omnira_source_host::webview::find_webview_required(&error)
        .expect("structured WebView request in host error");
    let url = format!("{BROWSER_ORIGIN}/chapter/csr-challenge");
    assert_eq!(request.url, url);
    assert!(omnira_source_host::webview::webview_read_scope(&error).is_some());

    // 2. UI solves the challenge and stores the rendered HTML + harvested cookies.
    cache.store(
        &url,
        WebViewResult {
            response: HostHttpResponse {
                status: 200,
                final_url: url.clone(),
                headers: BTreeMap::new(),
                body: r#"<html><body><div id="chapter-body"><p>Solved in native WebView.</p></div></body></html>"#
                    .into(),
            },
            cookies: vec![StoredCookie {
                name: "cf_clearance".into(),
                value: "solved_token".into(),
                domain: "publisher.test".into(),
                path: "/".into(),
                secure: true,
                expires_at_unix: None,
            }],
        },
    );

    // 3. Retried call consumes the cached page and merges its cookies into the jar.
    let content = host
        .chapter_content(&wasm, "/chapter/csr-challenge", &mut ctx)
        .expect("cached webview page");
    assert!(
        matches!(&content[0], ChapterPageContent::Text { text } if text == "Solved in native WebView.")
    );
    let target = url::Url::parse(&format!("{BROWSER_ORIGIN}/chapter/1")).expect("url");
    let cookie_hdr = ctx
        .cookies
        .cookie_header(&target)
        .expect("harvested cookie merged");
    assert!(cookie_hdr.contains("cf_clearance=solved_token"));
}
