//! All guest requests in this suite use the fixture's WebView-only path.
//! Never resolve a provider or call HTTP to verify a cache miss.
use super::*;
use omnira_source_host::{cache::MAX_CACHED_ENTRY_BYTES, webview::find_webview_required};

const ORIGIN: &str = "https://fixture.example.test";
const ID: &str = "test.fixture.novel";

pub(super) fn fixture() -> Vec<u8> {
    std::fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
    ))
    .expect("compiled fixture")
}

fn install(dir: &str) {
    install_from_bytes(dir, &fixture(), vec![ORIGIN.into()], vec![]).expect("install");
}

fn session(value: &str) -> WasmCookie {
    WasmCookie {
        name: "session".into(),
        value: value.into(),
        domain: "fixture.example.test".into(),
        path: "/".into(),
        secure: true,
        expires_at_unix: None,
    }
}

fn save(dir: &str, url: &str, text: &str) {
    let html = format!("<div id='chapter-body'><p>{text}</p></div>");
    let receipt = source_begin_webview(dir, ID, url).expect("approved handoff");
    source_cache_webview_checked(dir, ID, url, url, html, vec![session("first")], &receipt)
        .expect("solved page");
}

fn read(dir: &str, url: &str) -> Result<String, String> {
    let (_, module, mut context) = load_source_runtime(dir, ID)?;
    // The test module takes webview_fetch for csr-challenge, never http_request.
    context.policy.allow_loopback = true;
    let pages = host().chapter_content(&module, url, &mut context)?;
    let [ChapterPageContent::Text { text }] = pages.as_slice() else {
        return Err("unexpected fixture output".into());
    };
    Ok(text.clone())
}

fn pending(dir: &str, url: &str) {
    let message = read(dir, url).expect_err("old verified page must be unavailable");
    assert_eq!(
        find_webview_required(&message)
            .expect("fresh verification")
            .url,
        url
    );
}

#[test]
fn clearing_only_the_reviewed_session_fences_empty_guests_and_receipts() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    install(dir);
    let digest = sha256_hex(&fixture());
    let url = format!("{ORIGIN}/chapter/csr-challenge/reset");
    let installer = SourceInstaller::new(dir);
    source_set_setting(dir, ID, "reader".into(), "rtl".into()).expect("setting");
    let (mut guest, _, mut context) = load_source_runtime(dir, ID).expect("empty guest");
    let receipt = source_begin_webview(dir, ID, &url).expect("handoff");
    save(dir, &url, "private");
    assert!(clear_session(dir, "../invalid", &digest).is_err());
    assert!(clear_session(dir, ID, &"0".repeat(64)).is_err());
    assert_eq!(read(dir, &url).expect("still signed in"), "private");
    clear_session(dir, ID, &digest).expect("clear");
    assert!(installer.load_cookies(ID).is_empty());
    assert_eq!(installer.load_settings(ID)["reader"], "rtl");
    pending(dir, &url);
    assert!(guest.after_verification(&installer, &mut context).is_err());
    assert!(guest.finish(&installer, &context).is_err());
    assert!(
        source_cache_webview_checked(
            dir,
            ID,
            &url,
            &url,
            "late".into(),
            vec![session("late")],
            &receipt,
        )
        .is_err()
    );
    clear_session(dir, ID, &digest).expect("repeat");
    save(dir, &url, "fresh");
    assert_eq!(read(dir, &url).expect("same grants"), "fresh");
}

#[test]
fn same_url_never_reuses_another_profile_or_previous_browser_session() {
    let a = tempfile::tempdir().expect("profile A");
    let b = tempfile::tempdir().expect("profile B");
    let primary = a.path().to_str().expect("path A");
    let secondary = b.path().to_str().expect("path B");
    install(primary);
    install(secondary);
    let key = format!("{ORIGIN}/chapter/csr-challenge/scoped");
    save(primary, &key, "profile A");
    assert_eq!(read(primary, &key).expect("replay"), "profile A");
    pending(secondary, &key);
    assert!(SourceInstaller::new(secondary).load_cookies(ID).is_empty());

    source_merge_cookies(primary, ID, vec![session("second")]).expect("changed browser account");
    pending(primary, &key);
    save(primary, &key, "next page");
    assert_eq!(read(primary, &key).expect("verified again"), "next page");
    source_set_setting(primary, ID, "reader".into(), "rtl".into()).expect("setting");
    pending(primary, &key);
}

#[test]
fn only_successful_replacements_invalidate_verified_responses() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    install(dir);
    let key = format!("{ORIGIN}/chapter/csr-challenge/grants");
    save(dir, &key, "original");
    assert!(install_from_bytes(dir, b"invalid guest", vec![ORIGIN.into()], vec![]).is_err());
    assert_eq!(read(dir, &key).expect("previous installation"), "original");

    let (mut current, _, context) = load_source_runtime(dir, ID).expect("selected source");
    install_from_bytes(
        dir,
        &fixture(),
        vec![ORIGIN.into()],
        vec!["https://images.example.test".into()],
    )
    .expect("same guest, revised cover grants");
    let installer = SourceInstaller::new(dir);
    assert_eq!(
        current
            .finish(&installer, &context)
            .expect_err("stale publication"),
        "catalog.stale"
    );
    pending(dir, &key);
    save(dir, &key, "updated");
    assert_eq!(read(dir, &key).expect("updated"), "updated");
    install_from_bytes(
        dir,
        &fixture(),
        vec!["https://elsewhere.example.test".into()],
        vec![],
    )
    .expect("revoke page origin");
    assert!(read(dir, &key).is_err());
    assert_eq!(
        source_begin_webview(dir, ID, &key).expect_err("no longer approved"),
        "source.permission"
    );
    install(dir);
    pending(dir, &key);
    save(dir, &key, "restored");
    uninstall_source(dir, ID).expect("uninstall");
    install(dir);
    pending(dir, &key);
}

#[test]
fn guest_resumes_an_exact_chapter_and_login_rejection_retires_it() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    install(dir);
    let page = format!("{ORIGIN}/chapter/csr-challenge/selection");
    let installer = SourceInstaller::new(dir);
    let (mut caller, bytes, mut context) = load_source_runtime(dir, ID).expect("fixture selection");
    context.policy.allow_loopback = true;
    let err = host()
        .chapter_content(&bytes, &page, &mut context)
        .expect_err("needs browser");
    assert_eq!(
        find_webview_required(&err).expect("browser request").url,
        page
    );
    caller
        .finish(&installer, &context)
        .expect("bind interrupted command");
    save(dir, &page, "selected");
    assert!(installer.load_http_cache(ID).get_url(&page).is_none());
    assert_eq!(read(dir, &page).expect("selected body"), "selected");
    let before = serde_json::to_value(installer.load_cookies(ID)).expect("original cookie state");
    let ticket = source_begin_webview(dir, ID, &page).expect("next receipt");
    assert!(
        source_cache_webview_checked(
            dir,
            ID,
            &page,
            &page,
            "<form><input type=password></form>".into(),
            vec![session("no-change")],
            &ticket,
        )
        .is_err()
    );
    assert_eq!(
        serde_json::to_value(installer.load_cookies(ID)).expect("unchanged cookie state"),
        before
    );
    pending(dir, &page);
}

#[test]
fn oversized_verification_cannot_restore_an_old_page_or_publish_new_cookies() {
    let root = tempfile::tempdir().expect("source");
    let dir = root.path().to_str().expect("path");
    install(dir);
    let key = format!("{ORIGIN}/chapter/csr-challenge/oversize");
    save(dir, &key, "old page");
    let installer = SourceInstaller::new(dir);
    let original = serde_json::to_value(installer.load_cookies(ID)).expect("original");
    let receipt = source_begin_webview(dir, ID, &key).expect("approved handoff");
    let error = source_cache_webview_checked(
        dir,
        ID,
        &key,
        &key,
        "x".repeat(MAX_CACHED_ENTRY_BYTES + 1),
        vec![session("replacement")],
        &receipt,
    )
    .expect_err("oversized page");
    assert_eq!(error, "catalog.limit");
    assert_eq!(
        serde_json::to_value(installer.load_cookies(ID)).expect("current"),
        original
    );
    pending(dir, &key);
    save(dir, &key, "retry");
    assert_eq!(read(dir, &key).expect("verified again"), "retry");
}

fn complete(dir: &str, url: &str, receipt: &str) -> Result<(), String> {
    source_cache_webview_checked(
        dir,
        ID,
        url,
        url,
        "<div id='chapter-body'><p>attempt</p></div>".into(),
        vec![session("obsolete")],
        receipt,
    )
}

fn interrupt(dir: &str, url: &str) -> String {
    let (mut caller, bytes, mut context) = load_source_runtime(dir, ID).expect("fixture");
    context.policy.allow_loopback = true;
    let raw = host()
        .chapter_content(&bytes, url, &mut context)
        .expect_err("needs WebView");
    let marker = verified_marker(&raw, [ORIGIN]).expect("approved origin");
    caller
        .finish(&SourceInstaller::new(dir), &context)
        .expect("save pending read");
    marker
}

#[test]
fn a_new_read_at_the_same_url_invalidates_both_the_marker_and_open_browser() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    install(dir);
    let page = format!("{ORIGIN}/chapter/csr-challenge/same");
    let first = interrupt(dir, &page);
    let ticket = source_begin_webview_read(dir, ID, &first).expect("first browser");
    let duplicate = interrupt(dir, &page);
    assert_ne!(webview_read_scope(&first), webview_read_scope(&duplicate));
    assert_eq!(
        source_begin_webview_read(dir, ID, &first).expect_err("replaced read marker"),
        "source.conflict"
    );
    assert_eq!(
        complete(dir, &page, &ticket).expect_err("replaced browser ticket"),
        "source.conflict"
    );
    let unbound = omnira_source_host::webview::webview_required_error(
        &find_webview_required(&duplicate).expect("request"),
    );
    assert_eq!(
        source_begin_webview_read(dir, ID, &unbound).expect_err("unbound marker"),
        "source.conflict"
    );
    assert!(SourceInstaller::new(dir).load_cookies(ID).is_empty());
    let latest = source_begin_webview_read(dir, ID, &duplicate).expect("fresh window");
    assert!(latest.starts_with(&format!(
        "read1.{}.",
        webview_read_scope(&duplicate).expect("scope")
    )));
    complete(dir, &page, &latest).expect("one delivery");
    assert!(source_begin_webview_read(dir, ID, &duplicate).is_err());
    assert!(complete(dir, &page, &latest).is_err());
    assert_eq!(read(dir, &page).expect("selected body"), "attempt");
}

#[test]
fn cancellation_before_final_publication_keeps_page_and_jar_unchanged() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    install(dir);
    let page = format!("{ORIGIN}/chapter/csr-challenge/cancel");
    let marker = interrupt(dir, &page);
    let ticket = source_begin_webview_read(dir, ID, &marker).expect("browser");
    let calls = std::cell::Cell::new(0);
    let result = source_cache_webview_if_current(
        dir,
        ID,
        &page,
        VerifiedSourcePage {
            final_url: page.clone(),
            body: "<div id='chapter-body'><p>cancelled</p></div>".into(),
            cookies: vec![session("retired").into()],
        },
        &ticket,
        &|| {
            calls.set(calls.get() + 1);
            calls.get() < 3
        },
    );
    assert_eq!(result.expect_err("cancelled read"), "source.cancelled");
    assert!(SourceInstaller::new(dir).load_cookies(ID).is_empty());
    pending(dir, &page);
    assert!(complete(dir, &page, &ticket).is_err());
}

#[test]
fn handoff_checks_current_account_grants_and_scope_before_publishing() {
    let a = tempfile::tempdir().expect("profile A");
    let b = tempfile::tempdir().expect("profile B");
    let dir = a.path().to_str().expect("path A");
    let other = b.path().to_str().expect("path B");
    install(dir);
    install(other);
    let key = format!("{ORIGIN}/chapter/csr-challenge/receipt");
    let prepare = || source_begin_webview(dir, ID, &key).expect("preflight");
    let denied =
        |attempt: Result<(), String>| assert_eq!(attempt.expect_err("rejected"), "source.conflict");
    let installer = SourceInstaller::new(dir);

    let changed = prepare();
    source_merge_cookies(dir, ID, vec![session("fresh")]).expect("another account");
    let fresh = serde_json::to_value(installer.load_cookies(ID)).expect("current session");
    denied(complete(dir, &key, &changed));
    assert_eq!(
        serde_json::to_value(installer.load_cookies(ID)).expect("current"),
        fresh
    );
    pending(dir, &key);

    let changed = prepare();
    source_set_setting(dir, ID, "topic".into(), "history".into()).expect("preferences");
    denied(complete(dir, &key, &changed));
    let changed = prepare();
    install_from_bytes(
        dir,
        &fixture(),
        vec![ORIGIN.into()],
        vec!["https://images.example.test".into()],
    )
    .expect("grant revision, original URL remains approved");
    denied(complete(dir, &key, &changed));
    let changed = prepare();
    uninstall_source(dir, ID).expect("uninstall");
    install(dir);
    denied(complete(dir, &key, &changed));
    assert!(installer.load_cookies(ID).is_empty());

    let swapped = prepare();
    denied(complete(other, &key, &swapped));
    denied(complete(dir, &key, &swapped));
    denied(complete(dir, &format!("{key}/different"), &prepare()));
    assert!(SourceInstaller::new(other).load_cookies(ID).is_empty());
    assert!(installer.load_http_cache(ID).is_empty());

    let retained = prepare();
    assert!(install_from_bytes(dir, b"broken", vec![ORIGIN.into()], vec![]).is_err());
    complete(dir, &key, &retained).expect("previous installation still current");
    assert_eq!(read(dir, &key).expect("accepted handoff"), "attempt");
    denied(complete(dir, &key, &retained));
    for name in ["cookies", "http_cache"] {
        let data =
            std::fs::read_to_string(a.path().join("state").join(format!("{ID}.{name}.json")))
                .expect("state file");
        assert!(!data.contains(&retained));
    }
}

#[test]
fn old_unbound_clients_and_unapproved_origins_cannot_publish() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    install(dir);
    let key = format!("{ORIGIN}/chapter/csr-challenge/unbound");
    assert_eq!(
        crate::api::wasm_source_cache_webview(
            dir.into(),
            ID.into(),
            key.clone(),
            key,
            "page".into(),
            vec![session("old")]
        )
        .expect_err("missing receipt"),
        "source.conflict"
    );
    for url in [
        "https://removed.example.test/",
        "https://user@fixture.example.test/",
        "http://fixture.example.test/",
    ] {
        assert_eq!(
            source_begin_webview(dir, ID, url).expect_err("not approved"),
            "source.permission"
        );
    }
    let installer = SourceInstaller::new(dir);
    assert!(installer.load_http_cache(ID).is_empty());
    assert!(installer.load_cookies(ID).is_empty());
}
