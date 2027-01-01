use super::*;
use omnira_source_host::repository::InstalledWasmSource;
use std::fs;
use std::io::Cursor;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Condvar, Mutex, mpsc};
use std::thread;

const SOURCE: &str = "offline.example";
// A numeric public address skips DNS. The injected transport never opens a socket.
const IMAGE: &str = "https://8.8.8.8/cover.png";

struct Fixture {
    dir: tempfile::TempDir,
    row: InstalledWasmSource,
}

impl Fixture {
    fn new() -> Self {
        Self::in_dir(tempfile::tempdir().expect("create isolated source directory"))
    }

    fn in_dir(dir: tempfile::TempDir) -> Self {
        let binary = b"synthetic module identity, never executed";
        let sha256 = sha256_hex(binary);
        let wasm_filename = format!("{SOURCE}-{}.wasm", &sha256[..12]);
        let wasm = dir.path().join("wasm");
        fs::create_dir(&wasm).expect("fixture wasm dir");
        fs::write(wasm.join(&wasm_filename), binary).expect("fixture digest");
        let fixture = Self {
            dir,
            row: InstalledWasmSource {
                id: SOURCE.into(),
                name: "Synthetic".into(),
                lang: "en".into(),
                version: 1,
                abi: 1,
                nsfw: false,
                enabled: true,
                sha256,
                wasm_filename,
                approved_origins: vec!["https://books.example.org".into()],
                cover_origins: vec!["https://8.8.8.8".into()],
                repository_url: None,
                description: String::new(),
            },
        };
        fixture.save(&fixture.row);
        fixture
    }

    fn save(&self, source: &InstalledWasmSource) {
        let registry = serde_json::json!({"version":1,"repositories":[],"sources":[source]});
        fs::write(self.dir.path().join("registry.json"), registry.to_string())
            .expect("fixture registry");
    }

    fn dir(&self) -> &str {
        self.dir.path().to_str().expect("utf-8 fixture path")
    }

    fn request<'a>(&'a self, transport: &'a dyn HttpTransport) -> Request<'a> {
        Request {
            dir: self.dir(),
            id: &self.row.id,
            expected: Some(&self.row.sha256),
            image: IMAGE,
            transport,
        }
    }
}

struct Transport<'a>(&'a (dyn Fn() -> RawHttpResponse + Sync));

impl HttpTransport for Transport<'_> {
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        _: &[(String, String)],
        _: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        assert_eq!(url.host_str(), Some("8.8.8.8"));
        assert_eq!(method, "GET");
        assert!(timeout <= Duration::from_secs(45));
        assert_eq!(max_bytes, 4 * 1024 * 1024);
        Ok((self.0)())
    }
}

fn png(w: u32, h: u32) -> Vec<u8> {
    let mut value = 42u32;
    let image = image::RgbImage::from_fn(w, h, |_, _| {
        value ^= value << 13;
        value ^= value >> 17;
        value ^= value << 5;
        let [a, b, c, _] = value.to_le_bytes();
        image::Rgb([a, b, c])
    });
    let mut data = Cursor::new(Vec::new());
    image
        .write_to(&mut data, image::ImageFormat::Png)
        .expect("fixture PNG");
    data.into_inner()
}

fn response(body: Vec<u8>) -> RawHttpResponse {
    RawHttpResponse {
        status: 200,
        headers: vec![],
        body,
    }
}

// Keep strict source and cover permissions on separate origins. Numeric hosts
// avoid DNS. Only the two fixture requests reach the loopback HTTP provider.
const CATALOG: &str = "https://8.8.8.8:8443";

struct Loopback(AtomicUsize);

impl HttpTransport for Loopback {
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        use crate::data::{
            service_fixture::{Reply, provider},
            service_http,
        };

        assert_eq!(method, "GET");
        assert!(body.is_none());
        let (path, payload) = match self.0.fetch_add(1, Ordering::SeqCst) {
            0 => {
                assert_eq!(url.as_str(), format!("{CATALOG}/popular?page=1"));
                let html = format!(
                    r#"<article class="book"><h2>Forest</h2><a class="link" href="/forest">Read</a><img class="cover" src="{IMAGE}"></article>"#
                );
                ("/popular?page=1", html.into_bytes())
            }
            1 => {
                assert_eq!(url.as_str(), IMAGE);
                assert!(timeout <= PREVIEW_TIMEOUT);
                assert!(headers.iter().any(|(name, value)| {
                    name.eq_ignore_ascii_case("accept") && value.contains("image/webp")
                }));
                assert!(headers.iter().any(|(name, value)| {
                    name.eq_ignore_ascii_case("accept-language") && !value.is_empty()
                }));
                ("/cover.png", png(480, 720))
            }
            _ => panic!("unexpected extra request"),
        };
        let headers: Vec<_> = headers
            .iter()
            .map(|(k, v)| (k.as_str(), v.as_str()))
            .collect();
        let (result, received) = provider(url.as_str(), vec![Reply(200, payload, None)], || {
            service_http::send_bytes_timeout(
                method,
                url.as_str(),
                &headers,
                None,
                max_bytes,
                timeout,
            )
        });
        assert_eq!(received[0].line, format!("GET {path} HTTP/1.1\r\n"));
        let (status, body) = result?;
        Ok(RawHttpResponse {
            status,
            headers: vec![],
            body,
        })
    }
}

#[test]
fn compiled_source_lists_a_cover_over_http_and_reuses_the_approved_thumbnail() {
    use omnira_source_host::{runtime::WasmSourceHost, webview::UnavailableWebView};
    use std::sync::Arc;

    let transport = Arc::new(Loopback(AtomicUsize::new(0)));
    let host = WasmSourceHost::new(transport.clone(), Arc::new(UnavailableWebView));
    let tmp = tempfile::tempdir().expect("isolated installation");
    let dir = tmp.path().to_str().expect("fixture path");
    let module = fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    ))
    .expect("build the release fixture for wasm32-unknown-unknown");
    let row = SourceInstaller::new(dir)
        .install_wasm(
            &host,
            &module,
            None,
            vec![CATALOG.into()],
            vec!["https://8.8.8.8".into()],
            None,
        )
        .expect("install compiled source");
    let (_, wasm, mut context) = super::super::load_source_runtime(dir, &row.id).expect("runtime");
    context.settings.insert("base_url".into(), CATALOG.into());
    let page = host
        .book_list(&wasm, "popular", 1, Vec::new(), &mut context)
        .expect("fixture listing");
    let image = page.books[0]
        .cover_url
        .as_deref()
        .expect("cover from listing");
    assert_eq!(image, IMAGE);
    // Installed sources are trusted with any public HTTPS origin, so the
    // cover host is reachable even though it is listed only for artwork.
    assert!(context.policy.allow_public_https);
    assert!(context.policy.validate_request_url(image, false).is_ok());

    let request = Request {
        dir,
        id: &row.id,
        expected: Some(&row.sha256),
        image,
        transport: transport.as_ref(),
    };
    let cache = cache::Cache::default();
    let preview = || {
        cache
            .preview(&request, "db")
            .expect("preview")
            .expect("thumbnail")
    };
    let cold = preview();
    let warm = preview();
    assert!(Arc::ptr_eq(&cold, &warm));
    assert_eq!(transport.0.load(Ordering::SeqCst), 2);
    let decoded = image::load_from_memory(&cold).expect("decode preview");
    assert_eq!((decoded.width(), decoded.height()), (360, 540));
    assert!(!tmp.path().join("state").exists());
}

#[test]
fn cover_trace_distinguishes_transfer_from_cache_hit_and_hides_location() {
    use crate::data::telemetry::{self, Layer, Level};
    let root = tempfile::tempdir().expect("isolated profile");
    let fixture = Fixture::in_dir(tempfile::tempdir_in(root.path()).expect("sources"));
    let db = root.path().join("library.sqlite3");
    let db = db.to_str().expect("path");
    let cache = cache::Cache::default();
    let raw = png(120, 160);
    let transport = Transport(&|| response(raw.clone()));
    let request = fixture.request(&transport);
    telemetry::configure(root.path(), Level::Detailed).expect("enable");
    let first = cache.preview(&request, db).expect("load").expect("preview");
    let second = cache.preview(&request, db).expect("hit").expect("preview");
    assert!(std::sync::Arc::ptr_eq(&first, &second));

    let rows = telemetry::events(root.path(), None).expect("events");
    let cached = rows
        .iter()
        .filter(|row| row.layer == Layer::Cache)
        .collect::<Vec<_>>();
    assert_eq!(cached.len(), 2);
    let miss = cached
        .iter()
        .find(|row| row.cache_hit == Some(false))
        .expect("miss");
    let hit = cached
        .iter()
        .find(|row| row.cache_hit == Some(true))
        .expect("hit");
    assert!(miss.queue_us.is_some());
    assert_eq!(hit.queue_us, None);
    assert_eq!(hit.response_bytes, Some(first.len() as u64));
    let source = rows
        .iter()
        .filter(|row| row.layer == Layer::Source)
        .collect::<Vec<_>>();
    assert_eq!(source.len(), 1);
    assert_eq!(source[0].id, miss.id);
    assert_eq!(source[0].response_bytes, Some(raw.len() as u64));
    let json = serde_json::to_string(&rows).expect("report");
    for private in [
        SOURCE,
        IMAGE,
        fixture.row.sha256.as_str(),
        "library.sqlite3",
    ] {
        assert!(!json.contains(private));
    }
}

#[test]
fn browse_accepts_raster_covers_by_content_and_saves_only_still_pixels() {
    let fixture = Fixture::new();
    for format in [
        image::ImageFormat::Bmp,
        image::ImageFormat::Gif,
        image::ImageFormat::Ico,
        image::ImageFormat::Tiff,
        image::ImageFormat::Qoi,
        image::ImageFormat::Pnm,
        image::ImageFormat::Farbfeld,
    ] {
        let mut raw = Cursor::new(Vec::new());
        let image = match format {
            image::ImageFormat::Farbfeld => image::DynamicImage::new_rgba16(32, 48),
            image::ImageFormat::Pnm => image::DynamicImage::new_rgb8(32, 48),
            _ => image::DynamicImage::new_rgba8(32, 48),
        };
        image.write_to(&mut raw, format).expect("encode cover");
        let transport = Transport(&|| response(raw.get_ref().clone()));
        let req = fixture.request(&transport);
        let preview = cache::Cache::default()
            .preview(&req, "db")
            .expect("preview result")
            .expect("preview bytes");
        let full =
            crate::data::cover::source_cover(raw.into_inner(), false).expect("full source cover");
        for bytes in [preview.as_ref(), full.as_slice()] {
            assert!(bytes.starts_with(b"\x89PNG"), "{format:?}");
            crate::data::cover::validate_remote(bytes).expect("valid remote cover");
            let decoded = image::load_from_memory(bytes).expect("decode still cover");
            assert_eq!((decoded.width(), decoded.height()), (32, 48));
        }
    }
}

#[test]
fn animated_gif_uses_only_the_first_frame_and_rejects_excess_dimensions() {
    use crate::data::cover::source_cover;
    let mut raw = Vec::new();
    {
        let mut encoder = image::codecs::gif::GifEncoder::new(&mut raw);
        for color in [[255, 0, 0, 255], [0, 255, 0, 255]] {
            let pixels = image::RgbaImage::from_pixel(4, 5, image::Rgba(color));
            encoder
                .encode_frame(image::Frame::new(pixels))
                .expect("encode gif frame");
        }
    }
    for preview in [true, false] {
        let still = source_cover(raw.clone(), preview).expect("still cover");
        let pixels = image::load_from_memory(&still)
            .expect("decode still gif")
            .into_rgba8();
        assert_eq!(pixels.get_pixel(0, 0).0, [255, 0, 0, 255]);
    }
    raw[6..8].copy_from_slice(&4097_u16.to_le_bytes());
    assert!(source_cover(raw, true).is_err());
    for invalid in [b"BM".as_slice(), b"GIF89a", b"<svg/>", b"<html>"] {
        assert!(source_cover(invalid.to_vec(), true).is_err());
    }
}

#[test]
fn still_webp_is_decoded_for_browse_without_exposing_the_original_file() {
    let fixture = Fixture::new();
    let mut raw = Cursor::new(Vec::new());
    image::DynamicImage::new_rgb8(480, 720)
        .write_to(&mut raw, image::ImageFormat::WebP)
        .expect("encode webp");
    let transport = Transport(&|| response(raw.get_ref().clone()));
    let req = fixture.request(&transport);
    let preview = cache::Cache::default()
        .preview(&req, "db")
        .expect("webp preview result")
        .expect("webp preview bytes");
    assert!(preview.starts_with(b"\x89PNG"));
    let decoded = image::load_from_memory(&preview).expect("decode webp preview");
    assert_eq!((decoded.width(), decoded.height()), (360, 540));
    let full =
        crate::data::cover::source_cover(raw.into_inner(), false).expect("full webp source cover");
    crate::data::cover::validate_remote(&full).expect("valid webp remote cover");
    let saved = image::load_from_memory(&full).expect("decode saved webp cover");
    assert_eq!((saved.width(), saved.height()), (480, 720));
    assert!(crate::data::cover::source_cover(b"RIFFxxxxWEBP".to_vec(), true).is_err());
}

#[test]
fn one_thumbnail_replaces_two_full_image_transfers() {
    let cache = cache::Cache::default();
    let fixture = Fixture::new();
    let calls = AtomicUsize::new(0);
    let raw = png(900, 1350);
    let transport = Transport(&|| {
        calls.fetch_add(1, Ordering::SeqCst);
        response(raw.clone())
    });
    let req = fixture.request(&transport);
    let start = Instant::now();
    let bytes = cache
        .preview(&req, "db")
        .expect("preview")
        .expect("new thumbnail");
    let cold = start.elapsed();
    let start = Instant::now();
    let hit = cache
        .preview(&req, "db")
        .expect("preview")
        .expect("cache hit");
    let warm = start.elapsed();
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    assert!(std::sync::Arc::ptr_eq(&bytes, &hit));
    let image = image::load_from_memory(&bytes).expect("decoded thumbnail");
    assert_eq!((image.width(), image.height()), (360, 540));
    let b64 = |n: usize| n.div_ceil(3) * 4;
    let before = 2 * b64(raw.len()) + b64(bytes.len());
    let after = b64(bytes.len());
    eprintln!(
        "single image bytes {} -> {}, base64 bodies {before} -> {after}, cold {cold:?}, warm {warm:?}",
        raw.len(),
        bytes.len()
    );
    assert!(raw.len() < 4 * 1024 * 1024);
    assert!(after * 8 < before);
    assert!(!fixture.dir.path().join("state").exists());
}

#[test]
fn isolated_by_database_root_permissions_settings_and_session() {
    let cache = cache::Cache::default();
    // Legacy cookie merges inspect the installed guest before touching the
    // jar. A digest-only cache fixture cannot establish that contract.
    let cookie = || super::super::WasmCookie {
        name: "session".into(),
        value: "new".into(),
        domain: "8.8.8.8".into(),
        path: "/".into(),
        secure: true,
        expires_at_unix: None,
    };
    let unchecked = Fixture::new();
    assert_eq!(
        super::super::source_merge_cookies(unchecked.dir(), SOURCE, vec![cookie()]),
        Err("source.permission".into())
    );
    assert!(!unchecked.dir.path().join("state").exists());

    let module = super::super::browser_tests::fixture();
    let install = || {
        let dir = tempfile::tempdir().expect("isolated installation");
        let row = SourceInstaller::new(dir.path())
            .install_wasm(
                super::super::host(),
                &module,
                None,
                vec![CATALOG.into()],
                vec!["https://8.8.8.8".into()],
                None,
            )
            .expect("install legacy browser fixture");
        Fixture { dir, row }
    };
    let fixture = install();
    let other = install();
    let id = fixture.row.id.as_str();
    let calls = AtomicUsize::new(0);
    let transport = Transport(&|| {
        calls.fetch_add(1, Ordering::SeqCst);
        response(png(3, 3))
    });
    let mut req = fixture.request(&transport);
    let load = |r: &Request<'_>, db| assert!(cache.preview(r, db).expect("available").is_some());
    load(&req, "db");
    load(&req, "db");
    load(&req, "db2");
    load(&other.request(&transport), "db");
    assert_eq!(calls.load(Ordering::SeqCst), 3);

    let installer = SourceInstaller::new(fixture.dir());
    installer
        .save_settings(id, &[("v".into(), "new".into())].into())
        .expect("settings");
    load(&req, "db");
    assert_eq!(calls.load(Ordering::SeqCst), 4);
    super::super::source_merge_cookies(fixture.dir(), id, vec![cookie()]).expect("cookie change");
    load(&req, "db");
    load(&req, "db");
    load(&other.request(&transport), "db");
    assert_eq!(calls.load(Ordering::SeqCst), 5);
    let mut changed = fixture.row.clone();
    changed.version += 1;
    fixture.save(&changed);
    load(&req, "db");
    assert_eq!(calls.load(Ordering::SeqCst), 6);
    req.expected = Some("stale");
    assert_eq!(cache.preview(&req, "db"), Err(UNAVAILABLE));
    req.expected = Some(&fixture.row.sha256);
    changed.cover_origins.clear();
    fixture.save(&changed);
    // Clearing cover_origins no longer blocks public HTTPS cover art.
    assert!(cache.preview(&req, "db").is_ok());
    installer.uninstall(id).expect("remove source");
    assert_eq!(cache.preview(&req, "db"), Err(UNAVAILABLE));
    assert_eq!(calls.load(Ordering::SeqCst), 7);
}

#[test]
fn stale_module_oversized_state_and_unauthorized_urls_fail_before_transport() {
    let fixture = Fixture::new();
    let transport = Transport(&|| panic!("unauthorized HTTP"));
    let cache = cache::Cache::default();
    let mut req = fixture.request(&transport);
    for url in [
        "https://127.0.0.1/image",
        "https://user@8.8.8.8/i",
        "http://127.0.0.1/i",
        "ftp://8.8.8.8/i",
    ] {
        req.image = url;
        assert_eq!(cache.preview(&req, "db"), Err(UNAVAILABLE));
    }
    req.image = IMAGE;
    fs::write(
        fixture
            .dir
            .path()
            .join("wasm")
            .join(&fixture.row.wasm_filename),
        b"bad module",
    )
    .expect("changed binary");
    assert_eq!(cache.preview(&req, "db"), Err(UNAVAILABLE));
    let state = fixture.dir.path().join("state");
    fs::create_dir(&state).expect("state");
    fs::write(
        state.join(format!("{SOURCE}.cookies.json")),
        vec![b' '; 1024 * 1024 + 1],
    )
    .expect("oversize state");
    assert_eq!(req.key("db").err(), Some(UNAVAILABLE));
}

#[test]
fn changed_permissions_block_redirect_and_preserve_newer_session() {
    let cache = cache::Cache::default();
    let fixture = Fixture::new();
    let installer = SourceInstaller::new(fixture.dir());
    let calls = AtomicUsize::new(0);
    let transport = Transport(&|| {
        assert_eq!(calls.fetch_add(1, Ordering::SeqCst), 0);
        let mut changed = fixture.row.clone();
        changed.enabled = false;
        fixture.save(&changed);
        installer
            .save_settings(SOURCE, &[("page".into(), "new".into())].into())
            .expect("new settings");
        RawHttpResponse {
            status: 302,
            headers: vec![("location".into(), "/next".into())],
            body: vec![],
        }
    });
    assert_eq!(
        cache.preview(&fixture.request(&transport), "db"),
        Err(UNAVAILABLE)
    );
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    assert_eq!(installer.load_settings(SOURCE)["page"], "new");
}

#[test]
fn no_cache_or_state_write_after_a_late_success_or_invalid_image() {
    let cache = cache::Cache::default();
    let fixture = Fixture::new();
    let installer = SourceInstaller::new(fixture.dir());
    let calls = AtomicUsize::new(0);
    let transport = Transport(&|| match calls.fetch_add(1, Ordering::SeqCst) {
        0 => {
            installer
                .save_settings(SOURCE, &[("session".into(), "new".into())].into())
                .expect("late edit");
            response(png(3, 2))
        }
        1 => response(b"\x89PNG\r\n\x1a\ninvalid".to_vec()),
        _ => response(png(3, 2)),
    });
    let req = fixture.request(&transport);
    assert_eq!(cache.preview(&req, "db"), Err(UNAVAILABLE));
    assert_eq!(installer.load_settings(SOURCE)["session"], "new");
    assert_eq!(cache.preview(&req, "db"), Err(UNAVAILABLE));
    assert!(cache.preview(&req, "db").expect("retry").is_some());
    assert_eq!(calls.load(Ordering::SeqCst), 3);
    assert_eq!(
        fs::read_dir(fixture.dir.path().join("state"))
            .expect("state")
            .count(),
        1
    );
}

#[test]
fn simultaneous_clients_coalesce_bound_work_and_drop_obsolete_responses() {
    let cache = cache::Cache::default();
    let fixture = Fixture::new();
    let (sent, received) = mpsc::channel();
    let gate = (Mutex::new(false), Condvar::new());
    let transport = Transport(&|| {
        sent.send(()).expect("started");
        let _release = gate
            .1
            .wait_timeout_while(
                gate.0.lock().expect("lock"),
                Duration::from_secs(8),
                |value| !*value,
            )
            .expect("release gate");
        response(png(3, 2))
    });
    let req = fixture.request(&transport);
    thread::scope(|scope| {
        let first = scope.spawn(|| cache.preview(&req, "db"));
        received
            .recv_timeout(Duration::from_secs(4))
            .expect("first start");
        let duplicate = scope.spawn(|| cache.preview(&req, "db"));
        assert!(cache.wait_for_clients(2));
        let other = scope.spawn(|| cache.preview(&req, "db2"));
        received
            .recv_timeout(Duration::from_secs(4))
            .expect("second start");
        let mut waiters = Vec::new();
        for _ in 0..31 {
            waiters.push(scope.spawn(|| cache.preview(&req, "db3")));
        }
        assert!(cache.wait_for_clients(34));
        assert_eq!(cache.preview(&req, "overflow"), Ok(None));
        assert!(received.try_recv().is_err());
        {
            let _guard = super::super::source_write_guard();
            cache.invalidate(&source_key(fixture.dir(), SOURCE));
        }
        *gate.0.lock().expect("release") = true;
        gate.1.notify_all();
        for client in waiters.into_iter().chain([first, other, duplicate]) {
            assert_eq!(client.join().expect("completed"), Ok(None));
        }
    });
    assert!(received.try_recv().is_err());
    assert!(cache.preview(&req, "db").expect("new session").is_some());
    received.try_recv().expect("raw request after invalidation");
}
