use nextreader_engine::{
    api,
    domain::source_comparison::{ComparisonSource, SourceComparison},
};
use std::time::{Duration, Instant};

fn finished(dir: &str, token: &str) -> SourceComparison {
    let deadline = Instant::now() + Duration::from_secs(10);
    let mut previous = 0;
    loop {
        let state = api::wasm_compare_poll(dir.into(), token.into(), None, None).expect("poll");
        assert!(state.done >= previous && state.done <= state.total);
        assert!(state.challenge.is_none());
        if state.finished {
            assert_eq!(state.done, state.total);
            api::wasm_compare_cancel(dir.into(), token.into()).expect("release comparison");
            return state;
        }
        assert!(state.entries.is_empty() && state.unavailable.is_empty());
        assert!(Instant::now() < deadline, "comparison did not finish");
        previous = state.done;
        std::thread::sleep(Duration::from_millis(10));
    }
}

#[test]
fn malformed_selection_cannot_start_work_and_tokens_are_directory_scoped() {
    let tmp = tempfile::tempdir().expect("isolated sources");
    let dir = tmp.path().to_string_lossy().into_owned();
    for query in [" ".into(), "x".repeat(4097)] {
        assert_eq!(
            api::wasm_compare_start(dir.clone(), query, vec![], None).expect_err("query"),
            "comparison.invalid",
        );
    }
    let bad = ComparisonSource {
        id: "../invalid".into(),
        sha256: "0".repeat(64),
    };
    assert_eq!(
        api::wasm_compare_start(dir.clone(), "book".into(), vec![bad], None).expect_err("identity"),
        "comparison.invalid",
    );
    let token = api::wasm_compare_start(dir.clone(), "book".into(), vec![], None).expect("start");
    let other = format!("{dir}-elsewhere");
    assert!(api::wasm_compare_poll(other.clone(), token.clone(), None, None).is_err());
    api::wasm_compare_cancel(other, token.clone()).expect("unrelated cancel is harmless");
    assert!(
        api::wasm_compare_poll(dir.clone(), token.clone(), Some("old".into()), Some(true)).is_err()
    );
    assert!(api::wasm_compare_poll(dir.clone(), token.clone(), None, Some(true)).is_err());
    assert_eq!(finished(&dir, &token).total, 0);
    assert!(api::wasm_compare_poll(dir.clone(), token.clone(), None, None).is_err());
    api::wasm_compare_cancel(dir, token).expect("repeated cancellation");
}

fn install(dir: &str) -> ComparisonSource {
    let bytes = std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    ))
    .expect("build the release fixture for wasm32-unknown-unknown");
    let installed = api::wasm_install_from_bytes(
        dir.into(),
        bytes,
        vec!["https://fixture.example.test".into()],
        vec![],
    )
    .expect("fixture");
    ComparisonSource {
        id: installed.id,
        sha256: installed.sha256,
    }
}

#[test]
fn cached_rendered_pages_produce_a_compact_match_alongside_an_unavailable_installation() {
    let tmp = tempfile::tempdir().expect("isolated sources");
    let dir = tmp.path().to_string_lossy().into_owned();
    let source = install(&dir);
    for (path, body) in [
        (
            "/search?q=Waves&page=1",
            r#"<article class="book"><h2>Waves</h2><a class="link" href="/book1"></a></article>"#,
        ),
        (
            "/book1",
            r#"<h1 class="title">Waves</h1><p class="summary">Private synopsis</p>"#,
        ),
        (
            "/book1/chapters?page=1",
            r#"<ul class="chapters"><li><a href="/private/chapter/1">One</a></li></ul>"#,
        ),
        ("/search?q=Missing&page=1", "<p>No matches</p>"),
    ] {
        let url = format!("https://fixture.example.test{path}");
        let receipt = api::wasm_source_begin_webview(dir.clone(), source.id.clone(), url.clone())
            .expect("approved handoff");
        api::wasm_source_cache_webview_checked(
            dir.clone(),
            source.id.clone(),
            url.clone(),
            url,
            body.into(),
            vec![],
            receipt,
        )
        .expect("cache synthetic page");
    }
    let missing = ComparisonSource {
        id: "missing.fixture".into(),
        sha256: "f".repeat(64),
    };
    let token = api::wasm_compare_start(
        dir.clone(),
        "  Waves ".into(),
        vec![source.clone(), missing],
        Some(source.id.clone()),
    )
    .expect("mixed selection");
    let result = finished(&dir, &token);
    assert_eq!(result.total, 2);
    assert_eq!(result.unavailable, ["missing.fixture"]);
    assert_eq!(result.entries.len(), 1);
    let entry = &result.entries[0];
    assert_eq!(entry.source_id, source.id);
    assert_eq!(entry.title, "Waves");
    assert_eq!(entry.book_key, "https://fixture.example.test/book1");
    assert_eq!(entry.chapter_count, Some(1));
    assert_eq!(entry.latest_chapter.as_deref(), Some("One"));
    assert!(entry.is_current_source);
    let wire = serde_json::to_string(&result).expect("wire");
    assert!(!wire.contains("/private") && !wire.contains("Private synopsis"));

    let retry = api::wasm_compare_start(dir.clone(), "Missing".into(), vec![source], None)
        .expect("new query");
    let empty = finished(&dir, &retry);
    assert!(empty.entries.is_empty() && empty.unavailable.is_empty());
}

#[test]
fn changed_disabled_and_failed_sources_report_only_ids() {
    let tmp = tempfile::tempdir().expect("isolated sources");
    let dir = tmp.path().to_string_lossy().into_owned();
    let source = install(&dir);
    let mut stale = source.clone();
    stale.sha256 = "0".repeat(64);
    let run = |selection| {
        // The fixture requests a denied origin. The production policy rejects
        // the request before any DNS lookup or external network access.
        let token = api::wasm_compare_start(
            dir.clone(),
            "__trigger_unapproved_origin__".into(),
            vec![selection],
            None,
        )
        .expect("start");
        let state = finished(&dir, &token);
        assert_eq!(state.total, 1);
        assert!(state.entries.is_empty());
        assert_eq!(state.unavailable, [source.id.as_str()]);
        let json = serde_json::to_string(&state).expect("wire");
        assert!(!json.contains("evil") && !json.contains("origin") && !json.contains("trigger"));
    };
    run(stale);
    run(source.clone());
    api::wasm_set_source_enabled(dir.clone(), source.id.clone(), false).expect("disable");
    run(source.clone());
}
