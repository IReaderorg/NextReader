//! Both guests use ABI 1. Compare release 1 with release 1 unless the candidate
//! is explicitly selected with OMNIRA_TEST_RELEASE=2 or current (3 and 2).
//! historical-1 and historical-2 use the original NextReader pairs end to end.
//! Every comparison requires same-identity v1 originals. Installation uses an
//! empty origin policy and catalog execution uses the socket-free transport below.
use super::{LinkedChapter, LinkedDetails, PathBuf, WasmSourceHost, api, read_module};
use omnira_engine::data::wasm_sources::{WasmInstalledSource, WasmSourceSelection};
use omnira_engine::domain::annotations::AnnotationDraft;
use omnira_source_host::{
    http::{HttpTransport, RawHttpResponse},
    policy::NetworkPolicy,
    repository::{SourceInstaller, manifest_origins},
    runtime::{SourceContext, sha256_hex},
    webview::WebViewChallengeCache,
};
use omnira_source_sdk::protocol::SourceManifest;
use std::{fs, path::Path, sync::Arc, time::Duration};
use url::Url;

#[derive(Clone, Copy)]
struct Guest {
    id: &'static str,
    origin: &'static str,
    file: &'static str,
    book: &'static str,
    first: [&'static str; 2],
    count: usize,
}

const TEST: Guest = Guest {
    id: "org.omnira.testsource",
    origin: "https://testsource.omnira.dev",
    file: "source_en_testsource.wasm",
    book: "/book/lanterns-of-the-salt-sea",
    first: [
        "/chapter/lanterns-of-the-salt-sea/1",
        "/chapter/lanterns-of-the-salt-sea/2",
    ],
    count: 5,
};
const HTML: Guest = Guest {
    id: "org.omnira.en.freewebnovel",
    origin: "https://freewebnovel.com",
    file: "source_en_freewebnovel.wasm",
    book: "/novel/7",
    first: ["/chapter/1", "/chapter/2"],
    count: 2,
};
const HISTORICAL_TEST: Guest = Guest {
    id: "org.nextreader.testsource",
    origin: "https://testsource.nextreader.dev",
    ..TEST
};
const HISTORICAL_HTML: Guest = Guest {
    id: "org.nextreader.en.freewebnovel",
    ..HTML
};

fn load(variable: &str, guest: Guest) -> Vec<u8> {
    let dir = PathBuf::from(std::env::var_os(variable).expect("select a compiled guest directory"));
    assert!(
        dir.is_absolute() && dir.is_dir(),
        "expected an absolute guest directory"
    );
    read_module(&dir.join(guest.file)).expect("read bounded existing guest")
}

// The same two-page book fixture as source_host/tests/external_modules.rs.
// No live transport, cookies, browser, or fallback for any other request.
struct Documents;

impl HttpTransport for Documents {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        _: &[(String, String)],
        body: Option<&[u8]>,
        _: Duration,
        _: usize,
    ) -> Result<RawHttpResponse, String> {
        assert!(method == "GET" && body.is_none());
        let data = match (url.path(), url.query()) {
            ("/novel/7", None) => {
                r#"<div class='m-desc'><h1 class='tit'>چراغ</h1></div>
<div class='inner'><p dir='rtl'>سطر اول</p><p>سطر دوم</p></div>
<div class='right'><a class='a1'>ندى</a></div>"#
            }
            ("/novel/7", Some("ajax=chapters&page=1&pageSize=200")) => {
                r#"{"totalPage":2,"html":"<li><a href='/chapter/1'>بداية</a></li>"}"#
            }
            ("/novel/7", Some("ajax=chapters&page=2&pageSize=200")) => {
                r#"{"totalPage":2,"html":"<li><a href='/chapter/2'>نهاية</a></li>"}"#
            }
            _ => return Err("unexpected fixture request".into()),
        };
        Ok(RawHttpResponse {
            status: 200,
            headers: vec![("content-type".into(), "text/html; charset=utf-8".into())],
            body: data.as_bytes().to_vec(),
        })
    }
}

fn inspect(host: &WasmSourceHost, guest: Guest, bytes: &[u8], release: u32) -> SourceManifest {
    let mut deny = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    let manifest = host
        .inspect_manifest(bytes, &mut deny)
        .expect("inspect ABI 1 manifest");
    assert_eq!(manifest.id, guest.id);
    assert_eq!(
        (manifest.version, manifest.lang.as_str(), manifest.nsfw),
        (release, "en", false)
    );
    assert_eq!(manifest.base_urls.len(), 1);
    assert_eq!(manifest.base_urls[0], guest.origin);
    assert!(manifest_origins(&manifest.base_urls).expect("canonical grant") == manifest.base_urls);
    manifest
}

fn catalog(host: &WasmSourceHost, guest: Guest, bytes: &[u8], origin: &str) -> LinkedDetails {
    let mut ctx = SourceContext::new(if guest.file == HTML.file {
        NetworkPolicy::for_local_test(vec![origin.to_owned()])
    } else {
        NetworkPolicy::strict(Vec::new())
    });
    let key = format!("{origin}{}", guest.book);
    let book = host
        .book_details(bytes, &key, &mut ctx)
        .expect("existing book");
    assert!(book.key == key);
    let first = host
        .chapters(bytes, &key, Some(1), &mut ctx)
        .expect("first page");
    let last = host
        .chapters(bytes, &key, Some(2), &mut ctx)
        .expect("last page");
    assert!(first.has_next_page && !last.has_next_page);
    let chapters: Vec<_> = first
        .chapters
        .into_iter()
        .chain(last.chapters)
        .map(|c| LinkedChapter {
            uploaded_at_ms: None,
            title: c.title,
            url: c.key,
        })
        .collect();
    assert_eq!(chapters.len(), guest.count);
    for (row, path) in chapters.iter().zip(guest.first) {
        assert!(row.url == format!("{origin}{path}"));
    }
    LinkedDetails {
        genres: None,
        publication_status: None,
        source_id: guest.id.into(),
        book_url: key,
        title: book.title,
        author: book.author.unwrap_or_default(),
        synopsis: book.description.unwrap_or_default(),
        chapters,
    }
}

fn install(dir: &str, bytes: &[u8], manifest: &SourceManifest) -> WasmInstalledSource {
    let source = api::wasm_install_from_bytes(
        dir.into(),
        bytes.to_vec(),
        manifest.base_urls.clone(),
        vec![],
    )
    .expect("local byte install");
    assert_eq!(source.id, manifest.id);
    assert_eq!(source.abi, 1);
    assert_eq!(source.version, manifest.version);
    assert_eq!(source.sha256, sha256_hex(bytes));
    assert!(source.approved_origins == manifest.base_urls && source.cover_origins.is_empty());
    assert!(source.repository_url.is_none());
    source
}

fn higher_version_fixture(dir: &Path, id: &str) -> Vec<u8> {
    // Only the disposable negative fixture models an existing newer version.
    // The primary installation and the compiled guests remain untouched.
    let path = dir.join("registry.json");
    let mut value: serde_json::Value =
        serde_json::from_slice(&fs::read(&path).expect("fixture registry")).expect("registry");
    let row = value["sources"]
        .as_array_mut()
        .expect("sources")
        .iter_mut()
        .find(|row| row["id"] == id)
        .expect("selected source");
    row["version"] = serde_json::json!(2);
    let bytes = serde_json::to_vec(&value).expect("fixture bytes");
    fs::write(path, &bytes).expect("seed higher version");
    bytes
}

const OFFLINE: &str = "Sample offline chapter.";
const SETTING: &str = "upgrade-test-order";

fn exercise(guest: Guest, other: Guest) {
    let historical = |release| {
        if guest.file == TEST.file {
            (HISTORICAL_TEST, HISTORICAL_HTML, release)
        } else {
            (HISTORICAL_HTML, HISTORICAL_TEST, release)
        }
    };
    let (guest, other, release) = match std::env::var("OMNIRA_TEST_RELEASE").as_deref() {
        Err(std::env::VarError::NotPresent) => (guest, other, 1),
        Ok("2") => (guest, other, 2),
        Ok("current") => (guest, other, if guest.file == TEST.file { 3 } else { 2 }),
        Ok("historical-1") => historical(1),
        Ok("historical-2") => historical(2),
        _ => panic!("expected OMNIRA_TEST_RELEASE unset, 2, current, historical-1 or historical-2"),
    };
    let original = load("OMNIRA_ORIGINAL_WASM_DIR", guest);
    let replacement = load("OMNIRA_TEST_WASM_DIR", guest);
    let peer_bytes = load("OMNIRA_ORIGINAL_WASM_DIR", other);
    let host = WasmSourceHost::new(
        Arc::new(Documents),
        Arc::new(WebViewChallengeCache::default()),
    );
    let manifest = inspect(&host, guest, &original, 1);
    let peer_manifest = inspect(&host, other, &peer_bytes, 1);
    let candidate = inspect(&host, guest, &replacement, release);
    let mut expected_manifest = manifest.clone();
    expected_manifest.version = release;
    if release == 3 {
        assert_eq!(manifest.id, TEST.id);
        assert_eq!(
            manifest.description,
            "Offline-friendly dummy Rust WASM source for testing NextReader."
        );
        expected_manifest.description =
            "Offline-friendly dummy Rust WASM source for testing Omnira.".into();
    }
    assert!(
        candidate == expected_manifest,
        "unexpected manifest or grant change"
    );

    let profile = tempfile::tempdir().expect("private library");
    let db = profile
        .path()
        .join("library.db")
        .to_string_lossy()
        .into_owned();
    let dir = profile
        .path()
        .join("wasm_sources")
        .to_string_lossy()
        .into_owned();
    let setup = |destination: &str, bytes: &[u8]| {
        let selected = install(destination, bytes, &manifest);
        let mut peer = install(destination, &peer_bytes, &peer_manifest);
        api::wasm_set_source_enabled(destination.into(), peer.id.clone(), false)
            .expect("disable peer");
        peer.enabled = false;
        for (src, choice) in [(&selected, "document"), (&peer, "reverse")] {
            api::wasm_source_set_setting(
                destination.into(),
                src.id.clone(),
                SETTING.into(),
                choice.into(),
            )
            .expect("store scoped setting");
        }
        (selected, peer)
    };
    let (before, peer) = setup(&dir, &original);
    let resolve = |data: &[u8]| catalog(&host, guest, data, &manifest.base_urls[0]);
    let details = resolve(&original);
    let id = api::link_source_book(db.clone(), details.clone())
        .expect("link")
        .id;
    let state = api::linked_state(db.clone(), id)
        .expect("load link")
        .expect("linked");
    assert!(state.details == details);
    let index = state.ordinals[1];
    let chapter = details.chapters[1].url.clone();
    api::store_linked_download(
        db.clone(),
        id,
        state.revision,
        index,
        chapter.clone(),
        OFFLINE.into(),
    )
    .expect("offline");
    api::bookmark(db.clone(), id, index, true).expect("bookmark");
    let note = api::create_annotation(
        db.clone(),
        AnnotationDraft {
            book_id: id,
            index,
            start_utf16: 0,
            end_utf16: 6,
            quote: "Sample".into(),
            note: "Local note.".into(),
            color: 2,
        },
    )
    .expect("note");
    assert!(note.status.is_none());
    api::set_position(db.clone(), id, index, 0.375).expect("save reading position");
    let position = api::reader_position(db.clone(), id).expect("position");
    assert!(position.chapter == index && position.progress == 0.375);
    let history = api::library_activity(db.clone(), true, 0, 10).expect("history");
    assert!(
        history
            .iter()
            .any(|a| a.book_id == id && a.index == index && a.available)
    );

    let verify = |destination: &str, expected: &WasmInstalledSource, expected_bytes: &[u8]| {
        let listed = api::wasm_list_sources(destination.into()).expect("registry");
        assert!(listed.len() == 2 && listed.contains(expected) && listed.contains(&peer));
        let installer = SourceInstaller::new(destination);
        let stored = installer.read_wasm(guest.id).expect("stored module");
        assert!(stored == expected_bytes);
        assert!(installer.read_wasm(other.id).expect("disabled peer") == peer_bytes);
        for (src, choice) in [(guest.id, "document"), (other.id, "reverse")] {
            let settings = api::wasm_source_get_settings(destination.into(), src.into())
                .expect("scoped settings");
            assert!(
                matches!(settings.as_slice(),[item] if item.key==SETTING && item.value==choice)
            );
        }
        assert_eq!(api::list_books(db.clone()).expect("library").len(), 1);
        assert!(api::linked_state(db.clone(), id).expect("link").as_ref() == Some(&state));
        let link = api::linked_catalog(
            db.clone(),
            guest.id.into(),
            details.book_url.clone(),
            Some(chapter.clone()),
        )
        .expect("catalog lookup")
        .expect("active link");
        assert_eq!(
            (
                link.book.id,
                link.ordinal,
                link.revision,
                link.book.downloaded
            ),
            (id, Some(index), state.revision, 1)
        );
        let rows = api::contents(db.clone(), id).expect("contents");
        assert!(rows[index as usize].bookmarked && rows[index as usize].available);
        assert!(
            api::list_annotations(db.clone(), id, None, 0, 10)
                .expect("annotations")
                .as_slice()
                == std::slice::from_ref(&note)
        );
        assert!(api::library_activity(db.clone(), true, 0, 10).expect("history") == history);
        assert!(api::reader_position(db.clone(), id).expect("resume") == position);
        assert!(
            api::read_chapter(db.clone(), id, index)
                .expect("offline read")
                .text
                == OFFLINE
        );
    };

    verify(&dir, &before, &original);
    let current = install(&dir, &replacement, &candidate);
    let mut expected = before.clone();
    expected.version = release;
    if release == 3 {
        expected.description = expected_manifest.description;
    }
    expected.sha256 = sha256_hex(&replacement);
    assert!(current == expected, "unexpected installed source change");
    verify(&dir, &current, &replacement);
    api::release_idle_library(db.clone());
    verify(&dir, &current, &replacement);
    assert!(
        resolve(
            &SourceInstaller::new(&dir)
                .read_wasm(guest.id)
                .expect("reopen module")
        ) == details
    );

    assert!(
        api::wasm_install_from_bytes(dir.clone(), Vec::new(), manifest.base_urls.clone(), vec![])
            .is_err()
    );
    verify(&dir, &current, &replacement);
    assert!(
        api::wasm_install_from_bytes(
            dir.clone(),
            original.clone(),
            vec![],
            manifest.base_urls.clone()
        )
        .is_err()
    );
    verify(&dir, &current, &replacement);

    let refuse_downgrade = |destination: &str, registry: &[u8]| {
        let error = api::wasm_install_from_bytes(
            destination.into(),
            original.clone(),
            manifest.base_urls.clone(),
            vec![],
        )
        .expect_err("older manifest must be refused");
        assert!(error.contains("downgrade"));
        let path = Path::new(destination).join("registry.json");
        assert!(fs::read(path).expect("unchanged registry") == registry);
        api::release_idle_library(db.clone());
    };
    let rollback = if release == 1 {
        let negative = profile.path().join("newer");
        let shadow = negative.to_string_lossy().into_owned();
        let (mut newer, _) = setup(&shadow, &replacement);
        let registry = higher_version_fixture(&negative, guest.id);
        newer.version = 2;
        refuse_downgrade(&shadow, &registry);
        verify(&shadow, &newer, &replacement);
        verify(&dir, &current, &replacement);
        install(&dir, &original, &manifest)
    } else {
        let registry = fs::read(Path::new(&dir).join("registry.json")).expect("upgraded registry");
        refuse_downgrade(&dir, &registry);
        verify(&dir, &current, &replacement);
        let selection = WasmSourceSelection {
            source_id: current.id.clone(),
            expected_sha256: current.sha256.clone(),
            expected_origins: current.approved_origins.clone(),
            expected_cover_origins: current.cover_origins.clone(),
        };
        let reviewed = api::wasm_source_rollback_candidate(dir.clone(), selection.clone())
            .expect("review rollback")
            .expect("retained release 1");
        assert!(reviewed == before);
        let denied =
            api::wasm_source_rollback(dir.clone(), selection.clone(), reviewed.clone(), false)
                .expect_err("rollback requires approval");
        assert_eq!(denied, "source.permission");
        verify(&dir, &current, &replacement);
        api::wasm_source_rollback(dir.clone(), selection, reviewed, true)
            .expect("approved rollback to release 1")
    };
    assert!(rollback == before);
    api::release_idle_library(db.clone());
    verify(&dir, &before, &original);
    assert!(
        resolve(
            &SourceInstaller::new(&dir)
                .read_wasm(guest.id)
                .expect("rollback module")
        ) == details
    );
    api::release_idle_library(db);
}

#[test]
#[ignore = "requires both original guests in OMNIRA_ORIGINAL_WASM_DIR and the selected replacement in OMNIRA_TEST_WASM_DIR"]
fn testsource_upgrade_reopen_and_rollback() {
    exercise(TEST, HTML);
}

#[test]
#[ignore = "requires both original guests in OMNIRA_ORIGINAL_WASM_DIR and the selected replacement in OMNIRA_TEST_WASM_DIR"]
fn freewebnovel_upgrade_reopen_and_rollback() {
    exercise(HTML, TEST);
}
