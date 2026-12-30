//! Installed fixture with an offline transport. A catalog is publishable only
//! when complete, even when a later manual read may reuse earlier GETs.
use super::*;
use crate::data::wasm_sources::{TEST_HOST, access, browser_tests::fixture, install_from_bytes};
use omnira_source_host::{
    http::{HttpTransport, RawHttpResponse},
    runtime::WasmSourceHost,
    webview::UnavailableWebView,
};
use std::sync::{Arc, Mutex, OnceLock};

const ORIGIN: &str = "https://fixture.example.test";
const BOOK: &str = "https://fixture.example.test/book/1";

#[derive(Clone, Copy, PartialEq)]
enum Scenario {
    Retry,
    RotateCookie,
    NoStore,
    Pause,
}

struct Offline {
    calls: Mutex<[usize; 3]>,
    dir: String,
    scenario: Scenario,
}

impl HttpTransport for Offline {
    fn offline_replay(&self) -> bool {
        true
    }

    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        _: &[(String, String)],
        body: Option<&[u8]>,
        _: Duration,
        _: usize,
    ) -> Result<RawHttpResponse, String> {
        assert_eq!(method, "GET");
        assert!(body.is_none());
        let mut headers = Vec::new();
        let mut calls = self.calls.lock().expect("calls");
        let html = match url.as_str().strip_prefix(BOOK).expect("approved book") {
            "" => {
                calls[0] += 1;
                if self.scenario == Scenario::RotateCookie {
                    headers.push(("set-cookie".into(), "demo=synthetic; Path=/; Secure".into()));
                } else if self.scenario == Scenario::NoStore {
                    headers.push(("cache-control".into(), "no-store".into()));
                }
                r#"<h1 class="title">Harbor</h1>"#
            }
            "/chapters?page=1" => {
                calls[1] += 1;
                r#"<ul class="chapters"><li><a href="/1">One</a></li></ul><a class="next-chapters">Next</a>"#
            }
            "/chapters?page=2" => {
                calls[2] += 1;
                if self.scenario == Scenario::Pause {
                    access::pause(&self.dir);
                }
                if calls[2] <= 3 {
                    return Err("source.network".into());
                }
                r#"<ul class="chapters"><li><a href="/2">Two</a></li></ul>"#
            }
            _ => panic!("unexpected request"),
        };
        Ok(RawHttpResponse {
            status: 200,
            headers,
            body: html.as_bytes().to_vec(),
        })
    }
}

fn run(
    host: &'static OnceLock<WasmSourceHost>,
    scenario: Scenario,
    check: impl FnOnce(&str, WasmInstalledSource, &Offline),
) {
    // Leave the other foreground worker slots free for concurrent engine tests.
    static SERIAL: Mutex<()> = Mutex::new(());
    let _serial = SERIAL.lock().unwrap_or_else(|e| e.into_inner());
    let root = tempfile::tempdir().expect("private profile");
    let dir = root.path().to_str().expect("profile");
    let offline = Arc::new(Offline {
        calls: Mutex::default(),
        dir: dir.to_owned(),
        scenario,
    });
    let host =
        host.get_or_init(|| WasmSourceHost::new(offline.clone(), Arc::new(UnavailableWebView)));
    struct Restore(Option<&'static WasmSourceHost>);
    impl Drop for Restore {
        fn drop(&mut self) {
            TEST_HOST.set(self.0);
        }
    }
    let _restore = Restore(TEST_HOST.replace(Some(host)));
    let source = install_from_bytes(dir, &fixture(), vec![ORIGIN.into()], vec![]).expect("install");
    check(dir, source, &offline);
}

#[test]
fn manual_retry_reuses_only_successful_gets_and_does_not_stack_host_retries() {
    static HOST: OnceLock<WasmSourceHost> = OnceLock::new();
    run(&HOST, Scenario::Retry, |dir, source, offline| {
        let read = || source_catalog_reviewed(dir, &source, BOOK);
        assert_eq!(read().expect_err("no partial catalog"), "source.network");
        assert_eq!(*offline.calls.lock().expect("calls"), [1, 1, 3]);
        let catalog = read().expect("explicit retry");
        assert_eq!(catalog.info.title, "Harbor");
        assert_eq!(catalog.chapters.len(), 2);
        assert_eq!(*offline.calls.lock().expect("calls"), [1, 1, 4]);
    });
}

#[test]
fn manual_retry_refetches_no_store_details_but_keeps_the_first_chapter_page() {
    static HOST: OnceLock<WasmSourceHost> = OnceLock::new();
    run(&HOST, Scenario::NoStore, |dir, source, offline| {
        let read = || source_catalog_reviewed(dir, &source, BOOK);
        assert_eq!(read().expect_err("interrupted"), "source.network");
        assert_eq!(read().expect("manual retry").chapters.len(), 2);
        assert_eq!(*offline.calls.lock().expect("calls"), [2, 1, 4]);
    });
}

#[test]
fn interrupted_catalog_never_commits_a_rotated_session() {
    static HOST: OnceLock<WasmSourceHost> = OnceLock::new();
    run(&HOST, Scenario::RotateCookie, |dir, source, _| {
        assert_eq!(
            source_catalog_reviewed(dir, &source, BOOK).expect_err("interrupted"),
            "source.network"
        );
        let installer = SourceInstaller::new(dir);
        assert!(installer.load_cookies(&source.id).is_empty());
        assert!(installer.load_http_cache(&source.id).is_empty());
    });
}

#[test]
fn profile_pause_during_page_two_stops_host_retries_and_cache_publication() {
    static HOST: OnceLock<WasmSourceHost> = OnceLock::new();
    run(&HOST, Scenario::Pause, |dir, source, offline| {
        let read = source_catalog_checked(dir, &source.id, &source.sha256, BOOK, true, &|| false);
        assert_eq!(read.expect_err("paused"), "catalog.cancelled");
        assert_eq!(*offline.calls.lock().expect("calls"), [1, 1, 1]);
        assert!(
            SourceInstaller::new(dir)
                .load_http_cache(&source.id)
                .is_empty()
        );
    });
}
