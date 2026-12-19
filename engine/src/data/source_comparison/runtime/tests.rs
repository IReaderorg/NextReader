use super::super::tests::{fixture, until};
use super::*;
use nextreader_source_host::webview::WEBVIEW_REQUIRED_MARKER;
use nextreader_source_sdk::protocol::{ChapterItem, ChapterPage};
use std::cell::Cell;
use std::thread;

const ORIGIN: &str = "https://fixture.example.test";
const URL: &str = "https://fixture.example.test/book?page=2";

fn runtime<'a>(job: &'a Job, execute: &'a Execute<'a>) -> Runtime<'a> {
    let source = &job.sources[0];
    let (installer, _, context) =
        wasm_sources::load_source_runtime(&job.dir, &source.id).expect("installed");
    Runtime {
        job,
        source,
        installer,
        saved_settings: context.settings.clone(),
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
    Job::new(&dir, "Title", vec![source], None).expect("job")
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
            wasm_sources::source_cache_webview(
                &job.dir,
                &job.sources[0].id,
                URL,
                URL,
                "verified".into(),
                vec![],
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
