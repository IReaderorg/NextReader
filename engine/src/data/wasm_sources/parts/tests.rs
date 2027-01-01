use super::*;
use omnira_source_host::runtime::sha256_hex;
use std::fs;
use std::io::Cursor;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

const SOURCE: &str = "org.omnira.testsource";
const CHAPTER: &str = "https://books.example.org/chapter/1";
// As in cover_preview tests, numeric public image URLs skip DNS. All requests
// go only to a supplied in-memory transport. There is no socket fallback.
const IMAGE: &str = "https://8.8.8.8/page.png?variant=private";
const COVER: &str = "https://1.1.1.1/cover.png";

struct Fixture {
    dir: tempfile::TempDir,
    sha: String,
}

impl Fixture {
    fn new() -> Self {
        let dir = tempfile::tempdir().expect("private registry");
        let opaque = b"test-only digest material, never executed";
        let sha = sha256_hex(opaque);
        let name = format!("{SOURCE}-{}.wasm", &sha[..12]);
        let wasm = dir.path().join("wasm");
        fs::create_dir(&wasm).expect("module directory");
        fs::write(wasm.join(&name), opaque).expect("module identity");
        let json = serde_json::json!({"version":1,"repositories":[],"sources":[{
            "id":SOURCE,"name":"Test Source","version":1,"lang":"en","abi":1,
            "nsfw":false,"enabled":true,"sha256":sha,"wasm_filename":name,
            "approved_origins":["https://books.example.org","https://8.8.8.8"],
            "cover_origins":["https://1.1.1.1"],"repository_url":null
        }]});
        fs::write(dir.path().join("registry.json"), json.to_string()).expect("registry");
        Self { dir, sha }
    }
    fn access<'a>(&'a self, transport: &'a dyn HttpTransport) -> Access<'a> {
        Access {
            dir: self.dir.path().to_str().expect("path"),
            source_id: SOURCE,
            expected_sha256: &self.sha,
            chapter_key: CHAPTER,
            transport,
            current: &|| true,
        }
    }
}

struct Transport<F>(F);
impl<F: Fn(&url::Url, usize) -> Result<RawHttpResponse, String> + Send + Sync> HttpTransport
    for Transport<F>
{
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        assert!(matches!(url.host_str(), Some("8.8.8.8" | "1.1.1.1")));
        assert!(method == "GET" && body.is_none());
        assert!(
            !headers
                .iter()
                .any(|(name, _)| name.eq_ignore_ascii_case("cookie"))
        );
        assert!(timeout <= Duration::from_secs(600));
        assert!(max_bytes > 0 && max_bytes <= 4 * 1024 * 1024);
        (self.0)(url, max_bytes)
    }
}

fn png() -> Vec<u8> {
    let image = image::RgbImage::from_pixel(2, 1, image::Rgb([11, 21, 31]));
    let mut output = Cursor::new(Vec::new());
    image
        .write_to(&mut output, image::ImageFormat::Png)
        .expect("test PNG");
    let mut bytes = output.into_inner();
    bytes.splice(
        33..33,
        b"\0\0\0\x16tEXtSource\0sample-metadata\x44\xa2\x6f\xc6"
            .iter()
            .copied(),
    );
    bytes
}

fn response(body: Vec<u8>) -> RawHttpResponse {
    RawHttpResponse {
        status: 200,
        headers: vec![],
        body,
    }
}
fn no_request(_: &url::Url, _: usize) -> Result<RawHttpResponse, String> {
    panic!("unexpected HTTP")
}
fn text(value: &str) -> WasmChapterPageContent {
    WasmChapterPageContent {
        kind: "text".into(),
        text: Some(value.into()),
        html: None,
        url: None,
        alt: None,
    }
}
fn image(url: &str) -> WasmChapterPageContent {
    WasmChapterPageContent {
        kind: "image_url".into(),
        url: Some(url.into()),
        text: None,
        html: None,
        alt: Some("Page one".into()),
    }
}

#[test]
fn legacy_text_and_html_keep_exact_trimming_without_registry_io() {
    let transport = Transport(no_request);
    let access = Access {
        dir: "",
        source_id: "",
        expected_sha256: "",
        chapter_key: "",
        transport: &transport,
        current: &|| panic!("no image authorization"),
    };
    let mut html = text("  ");
    html.kind = "html".into();
    html.html = Some("  <p>Raw</p>  ".into());
    let pages = vec![text(" \nα  "), text("\n "), html, text("  End\n")];
    let parts = assemble(pages, access).expect("legacy text");
    assert_eq!(parts.text, "α\n\n<p>Raw</p>\n\nEnd");
    assert!(parts.images.is_empty());
    assert_eq!(
        assemble(vec![text(" ")], access).err(),
        Some(Failure::Invalid)
    );
}

#[test]
fn repeated_images_have_distinct_positions_and_share_one_sanitized_asset() {
    let fixture = Fixture::new();
    let calls = AtomicUsize::new(0);
    let transport = Transport(|_: &url::Url, _: usize| {
        calls.fetch_add(1, Ordering::Relaxed);
        Ok(response(png()))
    });
    let pages = vec![
        image(IMAGE),
        text(" 水 "),
        text(" "),
        image(IMAGE),
        image(IMAGE),
        text("é"),
        image(IMAGE),
    ];
    let parts = assemble(pages, fixture.access(&transport)).expect("mixed chapter");
    assert_eq!(parts.text, "水\n\né");
    let locations: Vec<_> = parts
        .images
        .iter()
        .map(|p| (p.sequence, p.text_offset))
        .collect();
    assert_eq!(locations, [(0, 0), (3, 3), (4, 3), (6, 7)]);
    assert_eq!(calls.load(Ordering::Relaxed), 1);
    let first = &parts.images[0];
    assert_eq!(first.alt.as_deref(), Some("Page one"));
    assert!(parts.images.iter().all(|p| Arc::ptr_eq(&p.png, &first.png)));
    assert!(!first.png.windows(15).any(|s| s == b"sample-metadata"));
    let decoded = image::load_from_memory(&first.png)
        .expect("sanitized PNG")
        .into_rgba8();
    assert_eq!(decoded.dimensions(), (2, 1));
    assert_eq!(decoded.get_pixel(0, 0).0, [11, 21, 31, 255]);
    let mut signed = image(IMAGE);
    signed.alt = signed.url.clone();
    let only =
        assemble(vec![signed, image(IMAGE)], fixture.access(&transport)).expect("image-only");
    assert!(only.text.is_empty());
    assert_eq!(only.images.len(), 2);
    assert!(only.images[0].alt.is_none());
    assert!(only.images.iter().all(|p| p.text_offset == 0));
    assert_eq!(calls.load(Ordering::Relaxed), 2, "no cross-call reuse");
}

#[test]
fn failed_required_asset_never_degrades_to_partial_text() {
    let fixture = Fixture::new();
    for (status, data, failure) in [
        (200, png()[..33].to_vec(), Failure::Invalid),
        (200, b"GIF89a".to_vec(), Failure::Invalid),
        (206, png(), Failure::Invalid),
        (503, vec![], Failure::Network),
    ] {
        let transport = Transport(|_: &url::Url, _: usize| {
            Ok(RawHttpResponse {
                status,
                ..response(data.clone())
            })
        });
        let pages = vec![text("visible"), image(IMAGE)];
        assert_eq!(
            assemble(pages, fixture.access(&transport)).err(),
            Some(failure)
        );
    }
    let transport = Transport(|url: &url::Url, _: usize| {
        if url.path() == "/page.png" {
            Ok(response(png()))
        } else {
            Err("private response".into())
        }
    });
    assert_eq!(
        assemble(
            vec![image(IMAGE), image("https://8.8.8.8/missing")],
            fixture.access(&transport)
        )
        .err(),
        Some(Failure::Network)
    );
}

#[test]
fn missing_denied_or_ambiguous_references_are_refused_before_sending() {
    let fixture = Fixture::new();
    let transport = Transport(no_request);
    let access = fixture.access(&transport);
    let mut missing = image(IMAGE);
    missing.url = None;
    let mut unknown = text("partial");
    unknown.kind = "unrecognized".into();
    let mut ambiguous = image(IMAGE);
    ambiguous.text = Some("partial".into());
    for part in [
        missing,
        unknown,
        ambiguous,
        image(""),
        image("file:///private"),
        image("https://127.0.0.1/private.png"),
    ] {
        assert!(assemble(vec![text("before"), part], access).is_err());
    }
    let wrong = Access {
        expected_sha256: &"f".repeat(64),
        ..access
    };
    assert_eq!(
        assemble(vec![image(IMAGE)], wrong).err(),
        Some(Failure::Changed)
    );
    let wrong = Access {
        chapter_key: COVER,
        ..access
    };
    assert_eq!(
        assemble(vec![image(IMAGE)], wrong).err(),
        Some(Failure::Changed)
    );
}

#[test]
fn cancellation_and_revocation_discard_late_images() {
    let fixture = Fixture::new();
    let active = AtomicBool::new(true);
    let current = || active.load(Ordering::Relaxed);
    let cancel = Transport(|_: &url::Url, _: usize| {
        active.store(false, Ordering::Relaxed);
        Ok(response(png()))
    });
    assert_eq!(
        assemble(
            vec![image(IMAGE)],
            Access {
                current: &current,
                ..fixture.access(&cancel)
            }
        )
        .err(),
        Some(Failure::Cancelled)
    );
    let never = Transport(no_request);
    assert_eq!(
        assemble(
            vec![image(IMAGE)],
            Access {
                current: &current,
                ..fixture.access(&never)
            }
        )
        .err(),
        Some(Failure::Cancelled)
    );
    let revoke = Transport(|_: &url::Url, _: usize| {
        let dir = fixture.dir.path().to_str().expect("path");
        super::super::set_source_enabled(dir, SOURCE, false).expect("revoke during transfer");
        Ok(response(png()))
    });
    assert_eq!(
        assemble(vec![image(IMAGE)], fixture.access(&revoke)).err(),
        Some(Failure::Changed)
    );
}

#[test]
fn callback_can_edit_settings_and_void_the_response_before_acceptance() {
    let fixture = Fixture::new();
    let sent = AtomicBool::new(false);
    let transport = Transport(|_: &url::Url, _: usize| {
        sent.store(true, Ordering::Relaxed);
        Ok(response(png()))
    });
    let current = || {
        if sent.swap(false, Ordering::Relaxed) {
            // A callback must never run under the installation read lock.
            let _guard = super::super::source_write_guard();
            SourceInstaller::new(fixture.dir.path().to_str().expect("path"))
                .save_settings(SOURCE, &BTreeMap::from([("color".into(), "dark".into())]))
                .expect("change settings");
        }
        true
    };
    let access = Access {
        current: &current,
        ..fixture.access(&transport)
    };
    assert_eq!(
        assemble(vec![image(IMAGE)], access).err(),
        Some(Failure::Changed)
    );
}

#[test]
fn repeated_references_exhaust_the_chapter_budget_with_only_one_request() {
    let fixture = Fixture::new();
    let calls = AtomicUsize::new(0);
    let transport = Transport(|_: &url::Url, _: usize| {
        calls.fetch_add(1, Ordering::Relaxed);
        let mut output = Cursor::new(Vec::new());
        image::GrayImage::new(512, 512)
            .write_to(&mut output, image::ImageFormat::Png)
            .expect("test PNG");
        Ok(response(output.into_inner()))
    });
    let pages = vec![image(IMAGE); 65];
    assert_eq!(
        assemble(pages, fixture.access(&transport)).err(),
        Some(Failure::Limit)
    );
    assert_eq!(calls.load(Ordering::Relaxed), 1);
}

#[test]
fn private_redirect_has_no_second_request_while_public_cdn_redirect_succeeds() {
    let fixture = Fixture::new();
    let calls = AtomicUsize::new(0);
    let private_redirect = Transport(|_: &url::Url, _: usize| {
        calls.fetch_add(1, Ordering::Relaxed);
        Ok(RawHttpResponse {
            status: 302,
            headers: vec![("location".into(), "https://127.0.0.1/private.png".into())],
            body: Vec::new(),
        })
    });
    assert!(assemble(vec![image(IMAGE)], fixture.access(&private_redirect)).is_err());
    assert_eq!(calls.load(Ordering::Relaxed), 1);

    let cdn_calls = AtomicUsize::new(0);
    let public_redirect = Transport(|url: &url::Url, _: usize| {
        cdn_calls.fetch_add(1, Ordering::Relaxed);
        if url.host_str() == Some("8.8.8.8") {
            Ok(RawHttpResponse {
                status: 302,
                headers: vec![("location".into(), COVER.into())],
                body: Vec::new(),
            })
        } else {
            Ok(response(png()))
        }
    });
    let parts = assemble(vec![image(IMAGE)], fixture.access(&public_redirect))
        .expect("public CDN redirect succeeds");
    assert_eq!(parts.images.len(), 1);
    assert_eq!(cdn_calls.load(Ordering::Relaxed), 2);
}

#[test]
fn limits_count_encoded_input_and_every_persisted_reference() {
    let fixture = Fixture::new();
    let never = Transport(no_request);
    let access = fixture.access(&never);
    assert_eq!(
        assemble(vec![image(IMAGE); MAX_IMAGES + 1], access).err(),
        Some(Failure::Limit)
    );
    let mut huge = image(IMAGE);
    huge.alt = Some("x".repeat(MAX_ALT + 1));
    assert_eq!(assemble(vec![huge], access).err(), Some(Failure::Limit));
    let oversized = Transport(|_: &url::Url, max: usize| Ok(response(vec![0; max + 1])));
    assert_eq!(
        assemble(vec![image(IMAGE)], fixture.access(&oversized)).err(),
        Some(Failure::Limit)
    );
    let mut budget = Remaining {
        bytes: 7,
        pixels: 5,
    };
    budget.charge(4, 2).expect("first occurrence");
    assert_eq!(budget.charge(4, 2).err(), Some(Failure::Limit));
    assert_eq!(budget.charge(2, 4).err(), Some(Failure::Limit));
    assert_eq!((budget.bytes, budget.pixels), (3, 3));
}
