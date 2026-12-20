//! Use the installed in-tree guest and only synthetic, preverified pages.
use nextreader_engine::{
    api,
    data::wasm_sources::{WasmFilterValue, WasmSourceSelection},
};
use std::fs;

const ORIGIN: &str = "https://fixture.example.test";
const ID: &str = "test.fixture.novel";

fn install(dir: &str, covers: Vec<String>) -> WasmSourceSelection {
    let wasm = fs::read(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
    ))
    .expect("existing compiled guest");
    let row = api::wasm_install_from_bytes(dir.into(), wasm, vec![ORIGIN.into()], covers)
        .expect("fixture");
    WasmSourceSelection::from(&row)
}

fn choose(value: &str) -> WasmFilterValue {
    WasmFilterValue {
        id: "genre".into(),
        value: value.into(),
    }
}

#[test]
fn discovery_never_needs_browser_state_and_rejects_replaced_grants() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let selected = install(dir, vec![]);
    let state = root.path().join("state");
    fs::create_dir_all(&state).expect("state");
    let file = state.join(format!("{ID}.cookies.json"));
    fs::write(&file, b"broken private state").expect("write fixture");
    let offered = api::wasm_source_filters(dir.into(), selected.clone()).expect("metadata only");
    assert_eq!(offered.len(), 1);
    assert_eq!(offered[0].id, "genre");
    assert_eq!(offered[0].options, ["All", "Fantasy", "Sci-Fi"]);
    assert_eq!(fs::read(&file).expect("preserved"), b"broken private state");
    assert!(!state.join(format!("{ID}.http_cache.json")).exists());
    let current = install(dir, vec!["https://images.example.test".into()]);
    assert_eq!(current.expected_sha256, selected.expected_sha256);
    assert_eq!(
        api::wasm_source_filters(dir.into(), selected.clone()).expect_err("new grants"),
        "source.conflict"
    );
    assert_eq!(
        api::wasm_source_filtered_books(
            dir.into(),
            selected,
            Some("popular".into()),
            None,
            1,
            vec![choose("Fantasy")]
        )
        .expect_err("stale authorization"),
        "source.conflict"
    );
}

#[test]
fn choices_are_guest_inputs_and_an_ignored_filter_never_hides_local_results() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("path");
    let selected = install(dir, vec![]);
    for (path, title) in [
        ("/popular?page=2", "Page two"),
        ("/search?q=Fixture&page=1", "Search"),
    ] {
        let url = format!("{ORIGIN}{path}");
        let receipt =
            api::wasm_source_begin_webview(dir.into(), ID.into(), url.clone()).expect("preflight");
        let body = format!(
            r#"<article class="book"><a class="link" href="/book/1"></a><h2>{title}</h2></article>"#
        );
        api::wasm_source_cache_webview_checked(
            dir.into(),
            ID.into(),
            url.clone(),
            url,
            body,
            vec![],
            receipt,
        )
        .expect("verified page");
    }
    let browse = |listing: Option<&str>, query: Option<&str>, page, filters| {
        api::wasm_source_filtered_books(
            dir.into(),
            selected.clone(),
            listing.map(str::to_owned),
            query.map(str::to_owned),
            page,
            filters,
        )
    };
    let listing = Some("popular");
    let query = Some("Fixture");
    let page = browse(listing, None, 2, vec![choose("Sci-Fi")]).expect("browse");
    assert_eq!(page.books[0].title, "Page two");
    let search = browse(None, query, 1, vec![choose("Fantasy")]).expect("search");
    assert_eq!(search.books[0].title, "Search");
    for invalid in [
        browse(listing, None, 2, vec![choose("not-offered")]),
        browse(listing, None, 2, vec![choose("All"), choose("Fantasy")]),
        browse(listing, None, 0, vec![choose("All")]),
        browse(listing, query, 1, vec![choose("All")]),
        browse(None, None, 1, vec![choose("All")]),
        browse(None, query, 1, vec![]),
        browse(Some("../private"), None, 2, vec![choose("All")]),
    ] {
        assert_eq!(
            invalid.expect_err("malformed choice or page"),
            "source.invalid"
        );
    }
    assert_eq!(
        api::wasm_source_book_list(dir.into(), ID.into(), "popular".into(), 2)
            .expect("unchanged unfiltered protocol")
            .books[0]
            .title,
        "Page two"
    );
}
