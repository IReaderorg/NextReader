//! Offline ABI 1 fixtures for reviewed sessions and public API verification.
#[path = "verification_replay.rs"]
mod verification_replay;

use super::super::{
    WasmCookie, browser, clear_session, install_from_bytes, source_begin_webview,
    source_cache_webview_checked,
};
use super::*;
use url::Url;

const ID: &str = "test.reviewed.cookies";
const ORIGIN: &str = "https://fixture.example.test";
const SECOND: &str = "https://second.example.test";
const URL: &str = "https://fixture.example.test/reader?part=1";

fn install(dir: &str) -> WasmSourceSelection {
    // One memory page, input at 2048. omnira_call returns a 512-byte
    // manifest at offset 512 for the host's offline declaration review.
    let mut module = b"\0asm\x01\0\0\0\
        \x01\x10\x03\x60\0\x01\x7f\x60\x01\x7f\x01\x7f\x60\x02\x7f\x7f\x01\x7e\
        \x03\x04\x03\0\x01\x02\x05\x03\x01\0\x01\
        \x07\x3c\x04\x06memory\x02\0\x12omnira_abi_version\0\0\
        \x0comnira_alloc\0\x01\x0bomnira_call\0\x02\
        \x0a\x17\x03\x04\0\x41\x01\x0b\x05\0\x41\x80\x10\x0b\
        \x0a\0\x42\x80\x84\x80\x80\x80\xc0\0\x0b\
        \x0b\x88\x04\x01\0\x41\x80\x04\x0b\x80\x04"
        .to_vec();
    let mut body = serde_json::to_vec(&serde_json::json!({
        "kind":"manifest",
        "manifest":{"id":ID,"name":"Review fixture","lang":"en","version":1,
                    "base_urls":[ORIGIN,SECOND]},
        "extensions":{"capabilities":[
            {"id":"host.http","version":2,"required":true},
            {"id":"host.http.cookies","version":1,"required":true},
            {"id":"host.http.csrf","version":1,"required":true}
        ]}
    }))
    .expect("manifest");
    assert!(body.len() <= 512);
    body.resize(512, b' ');
    module.extend(body);
    let row = install_from_bytes(dir, &module, vec![ORIGIN.into(), SECOND.into()], vec![])
        .expect("install fixture");
    WasmSourceSelection::from(&row)
}

fn approve(dir: &str, selection: &WasmSourceSelection, origin: &str, cookies: bool) {
    review(
        dir,
        selection,
        Some(WasmRequestApproval {
            origin: origin.into(),
            cookies,
            writes: false,
            events: false,
            sockets: false,
            keep_account: false,
            consent: true,
            bearer: String::new(),
            refresh_bearer: String::new(),
        }),
    )
    .expect("explicit decision");
}

fn cookie() -> WasmCookie {
    WasmCookie {
        name: "fixture".into(),
        value: "synthetic".into(),
        domain: "fixture.example.test".into(),
        path: "/".into(),
        secure: true,
        expires_at_unix: None,
    }
}

fn complete(dir: &str, receipt: &str, url: &str, destination: &str) -> Result<(), String> {
    source_cache_webview_checked(
        dir,
        ID,
        url,
        destination,
        "<html>synthetic private page</html>".into(),
        vec![cookie()],
        receipt,
    )
}

#[test]
fn csrf_browser_uses_only_the_reviewed_foreground_jar() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let selection = install(dir);
    let installer = SourceInstaller::new(dir);
    let profile = Profile(dir.into());
    let jar = |origin| {
        profile
            .cookies(ID, &selection.expected_sha256, origin)
            .expect("live jar")
    };
    assert!(browser::require_legacy_merge(&installer, ID).is_err());
    assert!(source_begin_webview(dir, ID, URL).is_err());
    approve(dir, &selection, SECOND, true);
    assert!(source_begin_webview(dir, ID, URL).is_err());
    approve(dir, &selection, ORIGIN, true);
    let obsolete = source_begin_webview(dir, ID, URL).expect("earlier");
    let receipt = source_begin_webview(dir, ID, URL).expect("current");
    assert!(receipt.starts_with("session1."));
    complete(dir, &receipt, URL, URL).expect("approved");
    assert!(complete(dir, &receipt, URL, URL).is_err());
    assert!(complete(dir, &obsolete, URL, URL).is_err());
    let target = Url::parse(URL).expect("fixture URL");
    assert_eq!(
        jar(ORIGIN)
            .lock()
            .expect("jar")
            .cookie_header(&target)
            .as_deref(),
        Some("fixture=synthetic")
    );
    assert!(jar(SECOND).lock().expect("other jar").is_empty());
    assert!(profile.cookies(ID, &"0".repeat(64), ORIGIN).is_none());
    assert!(
        profile
            .cookies("test.other", &selection.expected_sha256, ORIGIN)
            .is_none()
    );
    assert!(installer.load_http_cache(ID).is_empty());
    assert!(installer.load_cookies(ID).is_empty());
    approve(dir, &selection, ORIGIN, true);
    assert!(jar(ORIGIN).lock().expect("renewed").is_empty());
    revoke(dir, None);
}

#[test]
fn a_late_delivery_or_account_renewal_cannot_replace_the_live_jar() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let selection = install(dir);
    approve(dir, &selection, ORIGIN, true);
    let digest = &selection.expected_sha256;
    let profile = Profile(dir.into());
    let live = || profile.cookies(ID, digest, ORIGIN).expect("live jar");
    let before = live();
    let ticket = super::browser::Ticket::begin(dir, ID, digest.clone(), ORIGIN).expect("grant");
    assert_eq!(
        ticket
            .deliver(dir, ID, ORIGIN, CookieJar::new(), || false)
            .err()
            .as_deref(),
        Some(STALE)
    );
    assert!(Arc::ptr_eq(&before, &live()));
    let receipt = source_begin_webview(dir, ID, URL).expect("reviewed");
    let site = website(dir, ID, digest, ORIGIN);
    grants()
        .get_mut(&site)
        .expect("grant")
        .retire_browser_session();
    assert!(!Arc::ptr_eq(&before, &live()));
    // Keep the old handle alive to exercise identity, not just a failed weak upgrade.
    assert!(complete(dir, &receipt, URL, URL).is_err());
    assert!(before.lock().expect("retired jar").is_empty());
    assert!(live().lock().expect("new jar").is_empty());
    revoke(dir, None);
}

#[test]
fn csrf_receipt_cannot_overwrite_a_newer_session_response() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let selection = install(dir);
    approve(dir, &selection, ORIGIN, true);
    let profile = Profile(dir.into());
    let current = || {
        profile
            .cookies(ID, &selection.expected_sha256, ORIGIN)
            .expect("approved")
    };
    let receipt = source_begin_webview(dir, ID, URL).expect("approved");
    let target = Url::parse(URL).expect("fixture URL");
    current()
        .lock()
        .expect("jar")
        .store_set_cookie("fixture=newer; Secure", &target);
    assert_eq!(
        complete(dir, &receipt, URL, URL).err().as_deref(),
        Some(STALE)
    );
    assert_eq!(
        current()
            .lock()
            .expect("jar")
            .cookie_header(&target)
            .as_deref(),
        Some("fixture=newer")
    );
    let key = source_begin_webview(dir, ID, URL).expect("fresh receipt");
    complete(dir, &key, URL, URL).expect("explicit retry");
    assert_eq!(
        current()
            .lock()
            .expect("jar")
            .cookie_header(&target)
            .as_deref(),
        Some("fixture=synthetic")
    );
    revoke(dir, None);
}

#[test]
fn invalid_browser_batches_do_not_partially_publish_or_reuse_a_receipt() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let selection = install(dir);
    approve(dir, &selection, ORIGIN, true);
    let profile = Profile(dir.into());
    let other = || WasmCookie {
        name: "other".into(),
        ..cookie()
    };
    for cookies in [
        vec![],
        vec![cookie(), cookie()],
        vec![
            cookie(),
            WasmCookie {
                domain: ".example.test".into(),
                ..other()
            },
        ],
        vec![
            cookie(),
            WasmCookie {
                path: "/read".into(),
                ..other()
            },
        ],
        vec![
            cookie(),
            WasmCookie {
                name: "bad;name".into(),
                ..other()
            },
        ],
        vec![
            cookie(),
            WasmCookie {
                value: "bad\r\nvalue".into(),
                ..other()
            },
        ],
        vec![
            cookie(),
            WasmCookie {
                value: "bad; pair".into(),
                ..other()
            },
        ],
        vec![
            cookie(),
            WasmCookie {
                name: "__Host-example".into(),
                secure: false,
                ..other()
            },
        ],
        vec![cookie(); 129],
    ] {
        let key = source_begin_webview(dir, ID, URL).expect("reviewed");
        let denied = source_cache_webview_checked(
            dir,
            ID,
            URL,
            URL,
            "fixture private body".into(),
            cookies,
            &key,
        );
        assert!(matches!(
            denied.err().as_deref(),
            Some("source.permission" | "catalog.limit" | "catalog.verification")
        ));
        assert!(complete(dir, &key, URL, URL).is_err());
        assert!(
            profile
                .cookies(ID, &selection.expected_sha256, ORIGIN)
                .expect("session")
                .lock()
                .expect("jar")
                .is_empty()
        );
    }
    let installer = SourceInstaller::new(dir);
    assert!(installer.load_http_cache(ID).is_empty());
    assert!(installer.load_cookies(ID).is_empty());
    let key = source_begin_webview(dir, ID, URL).expect("new review");
    complete(dir, &key, URL, URL).expect("valid retry");
    revoke(dir, None);
}

#[test]
fn csrf_receipts_do_not_survive_swaps_renewal_revocation_or_lock() {
    let root = tempfile::tempdir().expect("profile");
    let other = tempfile::tempdir().expect("other profile");
    let dir = root.path().to_str().expect("path");
    let second = other.path().to_str().expect("path");
    let selection = install(dir);
    let other_selection = install(second);
    approve(dir, &selection, ORIGIN, true);
    approve(second, &other_selection, ORIGIN, true);
    let begin = || source_begin_webview(dir, ID, URL).expect("reviewed");
    for (profile, request, destination) in [
        (second, URL, URL),
        (dir, ORIGIN, URL),
        (dir, URL, SECOND),
        (dir, URL, ""),
    ] {
        let key = begin();
        assert!(complete(profile, &key, request, destination).is_err());
        assert!(complete(dir, &key, URL, URL).is_err());
    }
    let key = begin();
    approve(dir, &selection, ORIGIN, true);
    assert!(complete(dir, &key, URL, URL).is_err());
    let key = begin();
    approve(dir, &selection, ORIGIN, false);
    assert!(source_begin_webview(dir, ID, URL).is_err());
    approve(dir, &selection, ORIGIN, true);
    assert!(complete(dir, &key, URL, URL).is_err());
    let key = begin();
    pause(dir);
    assert!(complete(dir, &key, URL, URL).is_err());
    approve(dir, &selection, ORIGIN, true);
    let key = begin();
    clear_session(dir, ID, &selection.expected_sha256).expect("clear");
    assert!(complete(dir, &key, URL, URL).is_err());
    assert!(source_begin_webview(dir, ID, URL).is_err());
    assert!(
        Profile(second.into())
            .cookies(ID, &other_selection.expected_sha256, ORIGIN)
            .expect("other profile")
            .lock()
            .expect("jar")
            .is_empty()
    );
    revoke(second, None);
}
