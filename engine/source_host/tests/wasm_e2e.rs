use flate2::Compression;
use flate2::write::GzEncoder;
use nextreader_source_host::cookies::StoredCookie;
use nextreader_source_host::http::UreqTransport;
use nextreader_source_host::policy::NetworkPolicy;
use nextreader_source_host::repository::{
    REPO_SCHEMA_VERSION, RepoSourceEntry, RepositoryIndex, SourceInstaller, WasmVerification,
    parse_repository_index,
};
use nextreader_source_host::runtime::{ExecutionLimits, SourceContext, WasmSourceHost, sha256_hex};
use nextreader_source_host::webview::{WebViewChallengeCache, WebViewFetcher, WebViewResult};
use nextreader_source_sdk::protocol::{
    ABI_VERSION, ChapterPageContent, HostHttpResponse, HostWebViewRequest,
};
use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;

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

struct MockWebView;

impl WebViewFetcher for MockWebView {
    fn fetch(&self, request: &HostWebViewRequest) -> Result<WebViewResult, String> {
        let host = url::Url::parse(&request.url)
            .ok()
            .and_then(|u| u.host_str().map(ToString::to_string))
            .unwrap_or_else(|| "127.0.0.1".into());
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
                domain: host,
                path: "/".into(),
                secure: false,
                expires_at_unix: None,
            }],
        })
    }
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

    // 8. Native WebView fallback + harvested `cf_clearance` cookie merged into Rust cookie jar
    let csr = host
        .chapter_content(&wasm, "/chapter/csr-challenge", &mut ctx)
        .expect("webview chapter");
    assert!(
        matches!(&csr[0], ChapterPageContent::Text { text } if text == "Rendered via native WebView.")
    );
    let target_url = url::Url::parse(&format!("{}/chapter/1", server.base_url)).expect("url");
    let cookie_hdr = ctx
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
    assert!(loop_err.contains("fuel"), "unexpected error: {loop_err}");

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
        origin_err.contains("origin not approved"),
        "got: {origin_err}"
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
        ssrf_err.contains("HTTPS") || ssrf_err.contains("blocked"),
        "got: {ssrf_err}"
    );

    // 5. Pre-cancelled token aborts immediately
    let mut cancel_ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    cancel_ctx.cancelled.store(true, Ordering::Relaxed);
    let cancel_err = host
        .inspect_manifest(&wasm, &mut cancel_ctx)
        .expect_err("cancelled operation must fail");
    assert!(cancel_err.contains("cancelled"));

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
    let server = LocalTestServer::start();
    let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(vec![server.base_url.clone()]));
    ctx.settings
        .insert("base_url".into(), server.base_url.clone());

    // 1. First attempt fails with the structured challenge marker naming the URL.
    let error = host
        .chapter_content(&wasm, "/chapter/csr-challenge", &mut ctx)
        .expect_err("challenge required before WebView solve");
    let request = nextreader_source_host::webview::find_webview_required(&error)
        .expect("structured WebView request in host error");
    let url = format!("{}/chapter/csr-challenge", server.base_url);
    assert_eq!(request.url, url);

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
                domain: "127.0.0.1".into(),
                path: "/".into(),
                secure: false,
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
    let target = url::Url::parse(&format!("{}/chapter/1", server.base_url)).expect("url");
    let cookie_hdr = ctx
        .cookies
        .cookie_header(&target)
        .expect("harvested cookie merged");
    assert!(cookie_hdr.contains("cf_clearance=solved_token"));
}
