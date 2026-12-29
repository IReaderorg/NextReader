//! One inline ABI 1 catalog guest. The injected transport owns the entire
//! exchange, including the unfollowed API redirect. No WebView or DNS calls.
use crate::data::wasm_sources::{
    TEST_HOST, WasmCookie, install_from_bytes, source_begin_webview_read, source_book_list,
    source_cache_webview_checked,
};
use omnira_source_host::{
    http::{HttpTransport, RawHttpResponse},
    repository::SourceInstaller,
    runtime::WasmSourceHost,
    webview::{UnavailableWebView, parse_webview_required},
};
use omnira_source_sdk::protocol::pack_ptr_len;
use std::{
    sync::{Arc, LazyLock, Mutex},
    time::Duration,
};
use url::Url;

const ID: &str = "test.public.api.retry";
const SITE: &str = "https://books.example.test";
const API: &str = "https://api.books.example.test";
const PAGE: &str = "https://books.example.test/check";
const GET: &str = "https://api.books.example.test/manga?limit=20&offset=40";
const VALUE: &str = "synthetic-browser-only-58";

struct Offline;

// Keep only whether this exact hop carried the approved cookie, never its value.
static HOPS: Mutex<Vec<bool>> = Mutex::new(Vec::new());

impl HttpTransport for Offline {
    fn offline_replay(&self) -> bool {
        true
    }

    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        _: Duration,
        _: usize,
    ) -> Result<RawHttpResponse, String> {
        assert_eq!(method, "GET");
        assert_eq!(url.as_str(), GET);
        assert!(body.is_none());
        assert!(
            !headers
                .iter()
                .any(|(k, _)| k.eq_ignore_ascii_case("authorization"))
        );
        let mut cookies = headers
            .iter()
            .filter(|(key, _)| key.eq_ignore_ascii_case("cookie"));
        let approved = if let Some((_, value)) = cookies.next() {
            assert!(value.as_str() == format!("reviewed={VALUE}"));
            assert!(cookies.next().is_none());
            true
        } else {
            false
        };
        HOPS.lock().expect("fixture hops").push(approved);
        Ok(if approved {
            RawHttpResponse {
                status: 200,
                headers: vec![("content-type".into(), "application/json".into())],
                body: br#"{"title":"Fern"}"#.to_vec(),
            }
        } else {
            RawHttpResponse {
                status: 307,
                headers: vec![("location".into(), PAGE.into())],
                body: Vec::new(),
            }
        })
    }
}

// Nonnegative LEB128 immediates for this small module. Leave the sign
// bit clear so the same encoding works for i32.const and i64.const.
fn number(out: &mut Vec<u8>, mut value: u64) {
    while value >= 64 {
        out.push((value as u8 & 127) | 128);
        value >>= 7;
    }
    out.push(value as u8);
}

fn block(out: &mut Vec<u8>, bytes: &[u8]) {
    number(out, bytes.len() as u64);
    out.extend_from_slice(bytes);
}

fn guest() -> Vec<u8> {
    // Function 0 imports omnira_host.http_request. Functions 1..=3
    // export the same ABI as the manifest-only fixture in the parent.
    let mut module = b"\0asm\x01\0\0\0\
        \x01\x10\x03\x60\0\x01\x7f\x60\x01\x7f\x01\x7f\x60\x02\x7f\x7f\x01\x7e\
        \x02\x1c\x01\x0bomnira_host\x0chttp_request\0\x02\
        \x03\x04\x03\0\x01\x02\x05\x03\x01\0\x01\
        \x07\x3c\x04\x06memory\x02\0\x12omnira_abi_version\0\x01\
        \x0comnira_alloc\0\x02\x0bomnira_call\0\x03"
        .to_vec();
    let manifest = serde_json::json!({
        "kind": "manifest", "manifest": {
            "id": ID, "name": "Public API fixture", "lang": "en",
            "version": 1, "base_urls": [SITE, API]
        }
    })
    .to_string();
    let request = serde_json::json!({
        "url": GET, "method": "GET", "allow_redirects": false, "use_cookies": true
    })
    .to_string();
    let challenge = r#"{"kind":"error","message":"source.verification"}"#;
    let page = r#"{"kind":"book_page","page":{"books":[{"key":"fern","title":"____"}]}}"#;
    let mut data = vec![4];
    for (offset, text) in [
        (512, manifest.as_str()),
        (1024, request.as_str()),
        (1536, challenge),
        (2048, page),
    ] {
        assert!(text.len() < 512);
        data.extend([0, 0x41]);
        number(&mut data, offset);
        data.push(0x0b);
        block(&mut data, text.as_bytes());
    }
    let reply = |code: &mut Vec<u8>, offset, text: &str| {
        code.push(0x42);
        number(code, pack_ptr_len(offset, text.len() as i32) as u64);
        code.push(0x0f);
    };

    // Only book_list invokes HTTP. The allocator reuses address 4096
    // once the input command has been read.
    let mut call = vec![0, 0x20, 0, 0x2d, 0, 7, 0x41];
    number(&mut call, u64::from(b'b')); // {"op":"book_list", ...}
    call.extend([0x47, 0x04, 0x40]); // if op[0] != 'b'
    reply(&mut call, 512, &manifest);
    call.extend([0x0b, 0x41]);
    number(&mut call, 1024);
    call.push(0x41);
    number(&mut call, request.len() as u64);
    call.extend([0x10, 0, 0xa7, 0x21, 1]); // http_request, save returned length

    // Compare the status in the SDK's serialized Ok(HostHttpResponse).
    // A transport error or any other status traps instead of yielding a book.
    for status in [b"307,", b"200,"] {
        call.push(0x41);
        number(&mut call, 4096 + br#"{"Ok":{"status":"#.len() as u64);
        call.extend([0x28, 0, 0, 0x41]);
        number(&mut call, u32::from_le_bytes(*status).into());
        call.extend([0x46, 0x04, 0x40]);
        if status == b"307," {
            reply(&mut call, 1536, challenge);
        } else {
            // Copy the four-byte title from the API body into the guest
            // response. A cached browser page cannot produce this title.
            call.push(0x41);
            number(
                &mut call,
                2048 + page.find("____").expect("title slot") as u64,
            );
            call.push(0x41);
            let suffix = br#"\"}"}}"#;
            number(&mut call, 4096 - (4 + suffix.len()) as u64);
            call.extend([0x20, 1, 0x6a, 0x28, 0, 0, 0x36, 0, 0]);
            reply(&mut call, 2048, page);
        }
        call.push(0x0b);
    }
    call.extend([0, 0x0b]); // unreachable, end
    let mut code = vec![3];
    block(&mut code, &[0, 0x41, 1, 0x0b]);
    block(&mut code, &[0, 0x41, 0x80, 0x20, 0x0b]);
    block(&mut code, &call);
    module.push(10);
    block(&mut module, &code);
    module.push(11);
    block(&mut module, &data);
    module
}

fn deliver(dir: &str, receipt: &str, domain: &str, body: &str) -> Result<(), String> {
    source_cache_webview_checked(
        dir,
        ID,
        PAGE,
        PAGE,
        body.into(),
        vec![WasmCookie {
            name: "reviewed".into(),
            value: VALUE.into(),
            domain: domain.into(),
            ..super::cookie()
        }],
        receipt,
    )
}

fn assert_private(dir: &str) {
    let installer = SourceInstaller::new(dir);
    assert!(installer.load_cookies(ID).is_empty());
    assert!(installer.load_http_cache(ID).is_empty());
    // Check the actual isolated files too. A discarded or undecodable
    // cache entry must not hide an accidental plaintext write.
    let mut pending = vec![std::path::PathBuf::from(dir)];
    while let Some(folder) = pending.pop() {
        for entry in std::fs::read_dir(folder).expect("isolated source directory") {
            let entry = entry.expect("profile entry");
            let kind = entry.file_type().expect("fixture file type");
            if kind.is_dir() {
                pending.push(entry.path());
            } else if kind.is_file() {
                let data = std::fs::read(entry.path()).expect("fixture bytes");
                for secret in [VALUE, "private-page-58"] {
                    assert!(
                        !data
                            .windows(secret.len())
                            .any(|bytes| bytes == secret.as_bytes())
                    );
                }
            }
        }
    }
}

#[test]
fn interrupted_public_api_get_replays_only_on_the_reviewed_installation() {
    static HOST: LazyLock<WasmSourceHost> =
        LazyLock::new(|| WasmSourceHost::new(Arc::new(Offline), Arc::new(UnavailableWebView)));
    struct Restore(Option<&'static WasmSourceHost>);
    impl Drop for Restore {
        fn drop(&mut self) {
            TEST_HOST.set(self.0);
        }
    }
    let _restore = Restore(TEST_HOST.replace(Some(&HOST)));
    let root = tempfile::tempdir().expect("reviewed profile");
    let other = tempfile::tempdir().expect("independent profile");
    let dir = root.path().to_str().expect("reviewed directory");
    let second = other.path().to_str().expect("other directory");
    let bytes = guest();
    for profile in [dir, second] {
        install_from_bytes(profile, &bytes, vec![API.into(), SITE.into()], vec![])
            .expect("install two approved synthetic origins");
    }
    let read = |profile: &str| source_book_list(profile, ID, "popular", 3);
    let marker = read(dir).expect_err("anonymous API redirect interrupts the read");
    assert_eq!(
        parse_webview_required(&marker).expect("host challenge").url,
        PAGE
    );
    assert!(source_begin_webview_read(second, ID, &marker).is_err());
    let begin = || source_begin_webview_read(dir, ID, &marker).expect("bound read receipt");
    let refused = begin();
    assert!(refused.starts_with("verify1."));
    assert_eq!(refused.split_once('|').map(|(_, origin)| origin), Some(API));
    assert_eq!(
        deliver(dir, &refused, ".books.example.test", "private-page-58")
            .err()
            .as_deref(),
        Some("source.permission")
    );
    let host_only = begin();
    assert_eq!(
        deliver(dir, &host_only, "books.example.test", "")
            .err()
            .as_deref(),
        Some("catalog.verification")
    );
    assert!(deliver(dir, &host_only, ".books.example.test", "").is_err());
    let receipt = begin();
    deliver(dir, &receipt, ".books.example.test", "").expect("cookie-only approval");
    assert!(deliver(dir, &receipt, ".books.example.test", "").is_err());
    assert!(source_begin_webview_read(dir, ID, &marker).is_err());
    assert_private(dir);

    let page = read(dir).expect("same catalog command resumes the public GET");
    assert_eq!(page.books.len(), 1);
    assert_eq!(page.books[0].title, "Fern");
    assert_eq!(page.books[0].key, "fern");
    assert!(!page.has_next_page);
    let unrelated = read(second).expect_err("the other installation remains anonymous");
    assert_eq!(
        parse_webview_required(&unrelated)
            .expect("separate challenge")
            .url,
        PAGE
    );
    assert_eq!(
        HOPS.lock().expect("fixture hops").as_slice(),
        &[false, true, false]
    );
    assert_private(dir);
    super::revoke(dir, None);
    super::revoke(second, None);
}
