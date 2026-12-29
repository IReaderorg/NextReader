use super::super::tests::{fixture, until};
use super::*;
use omnira_source_host::webview::WEBVIEW_REQUIRED_MARKER;
use omnira_source_sdk::protocol::{ChapterItem, ChapterPage};
use std::cell::Cell;
use std::thread;

const ORIGIN: &str = "https://fixture.example.test";
const URL: &str = "https://fixture.example.test/book?page=2";

fn runtime<'a>(job: &'a Job, execute: &'a Execute<'a>) -> Runtime<'a> {
    let source = &job.sources[0];
    let (session, _, context) =
        wasm_sources::load_source_runtime(&job.dir, &source.id).expect("installed");
    Runtime {
        job,
        source,
        installer: SourceInstaller::new(&job.dir),
        session,
        context,
        attempts: 0,
        execute,
    }
}

fn installed(tmp: &tempfile::TempDir) -> Job {
    let dir = tmp.path().to_string_lossy();
    let row = wasm_sources::install_from_bytes(&dir, &fixture(), vec![ORIGIN.into()], vec![])
        .expect("fixture");
    let source = ComparisonSource {
        id: row.id,
        sha256: row.sha256,
    };
    let mut job = Job::new(&dir, "Title", vec![source], None).expect("job");
    job.bind(wasm_sources::list_sources(&dir).expect("source selection"));
    job
}

fn challenge() -> String {
    format!(
        r#"private diagnostic: {WEBVIEW_REQUIRED_MARKER}{{"url":"{URL}","wait_selector":"article","private":"discard"}}"#
    )
}

fn approve(job: &Job) {
    until(|| !job.progress().pending.is_empty());
    let challenge = job
        .snapshot(None)
        .expect("poll")
        .challenge
        .expect("challenge");
    assert_eq!(challenge.source_id, job.sources[0].id);
    assert!(!challenge.marker.contains("private") && !challenge.marker.contains("discard"));
    job.snapshot(Some((challenge.id, true))).expect("resume");
}

fn request() -> SourceRequest {
    SourceRequest::Chapters {
        book_key: "book".into(),
        page: Some(2),
    }
}

#[test]
fn a_foreground_setting_change_wins_over_the_pending_comparison() {
    let tmp = tempfile::tempdir().expect("sources");
    let job = installed(&tmp);
    let id = &job.sources[0].id;
    let execute = |_: &SourceRequest, context: &mut SourceContext| {
        // The host must have released its source lock during network work.
        // Simulate the user changing settings while the old request runs.
        context.settings.insert("language".into(), "stale".into());
        wasm_sources::source_set_setting(&job.dir, id, "language".into(), "current".into())
            .expect("update source setting");
        Ok(SourceResponse::ChapterPage {
            page: ChapterPage {
                chapters: vec![],
                has_next_page: false,
            },
        })
    };
    let mut source = runtime(&job, &execute);
    source.request(request()).expect("in-flight request");
    assert!(
        source.persist().is_err(),
        "stale comparison must not write its context"
    );
    assert_eq!(source.installer.load_settings(id)["language"], "current");
    assert!(source.request(request()).is_err());
}

fn verified_cookie() -> wasm_sources::WasmCookie {
    wasm_sources::WasmCookie {
        name: "session".into(),
        value: "fixture".into(),
        domain: "fixture.example.test".into(),
        path: "/".into(),
        secure: true,
        expires_at_unix: None,
    }
}

#[test]
fn rejected_browser_redirect_cannot_replace_the_session_or_cache() {
    let tmp = tempfile::tempdir().expect("sources");
    let job = installed(&tmp);
    let id = &job.sources[0].id;
    let receipt = wasm_sources::source_begin_webview(&job.dir, id, URL).expect("approved handoff");
    let error = wasm_sources::source_cache_webview_checked(
        &job.dir,
        id,
        URL,
        "https://removed.example.test/return",
        "old".into(),
        vec![verified_cookie()],
        &receipt,
    )
    .expect_err("origin revoked");
    assert_eq!(error, "source.permission");
    let installer = SourceInstaller::new(&job.dir);
    assert!(installer.load_cookies(id).is_empty());
    assert!(installer.load_http_cache(id).is_empty());
}

#[test]
fn a_cookie_change_outside_verification_blocks_the_stale_comparison() {
    let tmp = tempfile::tempdir().expect("sources");
    let job = installed(&tmp);
    let id = &job.sources[0].id;
    let execute = |_: &SourceRequest, _: &mut SourceContext| {
        wasm_sources::source_merge_cookies(&job.dir, id, vec![verified_cookie()])
            .expect("foreground change");
        Ok(SourceResponse::ChapterPage {
            page: ChapterPage {
                chapters: vec![],
                has_next_page: false,
            },
        })
    };
    let mut source = runtime(&job, &execute);
    source.request(request()).expect("in-flight request");
    assert!(source.persist().is_err());
    assert!(!source.installer.load_cookies(id).is_empty());
    assert!(source.request(request()).is_err());
}

#[test]
fn verification_replays_the_interrupted_page_with_fresh_host_context() {
    let tmp = tempfile::tempdir().expect("sources");
    let job = installed(&tmp);
    let attempts = Cell::new(0);
    let execute = |operation: &SourceRequest, context: &mut SourceContext| {
        assert_eq!(operation, &request());
        attempts.set(attempts.get() + 1);
        if attempts.get() == 1 {
            return Err(challenge());
        }
        let cached = context.http_cache.get_url(URL).expect("rendered page");
        assert_eq!(cached.body, "verified");
        assert!(!context.cookies.is_empty());
        Ok(SourceResponse::ChapterPage {
            page: ChapterPage {
                chapters: vec![ChapterItem {
                    key: "two".into(),
                    title: "Two".into(),
                    number: None,
                    date_upload: None,
                }],
                has_next_page: false,
            },
        })
    };
    thread::scope(|scope| {
        scope.spawn(|| {
            until(|| !job.progress().pending.is_empty());
            let receipt = wasm_sources::source_begin_webview(&job.dir, &job.sources[0].id, URL)
                .expect("approved handoff");
            wasm_sources::source_cache_webview_checked(
                &job.dir,
                &job.sources[0].id,
                URL,
                URL,
                "verified".into(),
                vec![verified_cookie()],
                &receipt,
            )
            .expect("cache WebView reply");
            approve(&job);
        });
        let result = runtime(&job, &execute)
            .request(request())
            .expect("verified");
        assert!(matches!(result, SourceResponse::ChapterPage { .. }));
    });
    assert_eq!(attempts.get(), 2);
}

#[test]
fn repeated_verification_is_bounded_and_stale_sources_cannot_resume() {
    for disable in [false, true] {
        let tmp = tempfile::tempdir().expect("sources");
        let job = installed(&tmp);
        let attempts = Cell::new(0);
        let execute = |_: &SourceRequest, _: &mut SourceContext| {
            attempts.set(attempts.get() + 1);
            Err(challenge())
        };
        thread::scope(|scope| {
            scope.spawn(|| {
                if disable {
                    until(|| !job.progress().pending.is_empty());
                    wasm_sources::set_source_enabled(&job.dir, &job.sources[0].id, false)
                        .expect("disable");
                    approve(&job);
                } else {
                    for _ in 0..MAX_VERIFICATIONS {
                        approve(&job);
                    }
                }
            });
            assert!(runtime(&job, &execute).request(request()).is_err());
        });
        assert_eq!(
            attempts.get(),
            if disable { 1 } else { MAX_VERIFICATIONS + 1 }
        );
        assert!(job.progress().pending.is_empty());
    }
}

#[test]
fn comparisons_do_not_send_a_query_after_same_digest_approval_changes() {
    let tmp = tempfile::tempdir().expect("sources");
    let original = installed(&tmp);
    let dir = &original.dir;
    let rows = wasm_sources::list_sources(dir).expect("selection");
    let job = Job::terminal(dir, "Sensitive", rows).expect("approved selection");
    for (origins, covers) in [
        (
            vec![ORIGIN.into(), "https://new.example.test".into()],
            vec![],
        ),
        (
            vec![ORIGIN.into()],
            vec!["https://images.example.test".into()],
        ),
    ] {
        let changed = wasm_sources::install_from_bytes(dir, &fixture(), origins, covers)
            .expect("same guest, new approval");
        assert_eq!(job.sources[0].sha256, changed.sha256);
        let execute =
            |_: &SourceRequest, _: &mut SourceContext| -> Result<SourceResponse, String> {
                panic!("the query must not reach a changed installation")
            };
        for selection in [&original, &job] {
            let mut source = runtime(selection, &execute);
            assert!(source.request(request()).is_err());
        }
    }
}
