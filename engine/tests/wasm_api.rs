use omnira_engine::api;
use omnira_engine::data::wasm_sources::{WasmFilterValue, WasmSourceSelection};
use omnira_engine::domain::linked::{LinkedChapter, LinkedDetails};
use omnira_source_host::{
    repository::{parse_repository_index, read_module},
    runtime::WasmSourceHost,
};
use std::io::Read;
use std::path::PathBuf;

#[path = "wasm_api/upgrade.rs"]
mod upgrade;
#[path = "../source_host/tests/external_modules/versions.rs"]
mod versions;

#[test]
#[ignore = "requires an existing staged test-source repository in OMNIRA_TEST_REPO"]
fn installs_executes_and_uninstalls_external_testsource_end_to_end() {
    let repo =
        PathBuf::from(std::env::var_os("OMNIRA_TEST_REPO").expect("select a test repository"));
    assert!(
        repo.is_absolute() && repo.is_dir(),
        "expected an absolute repository directory"
    );
    let index_path = repo.join("index.min.json");
    let selection = std::env::var_os("OMNIRA_TEST_RELEASE");
    let expected = versions::selected_release(selection.as_deref(), versions::TEST_FILE)
        .expect("select a known Test Source release");
    let wasm_path = repo.join("wasm").join(format!("{}.wasm", expected.id));

    // 1. Validate the selected repository locally without fetching from a URL.
    let mut index_bytes = vec![];
    omnira_engine::data::ownership::open_single(
        &index_path,
        std::fs::OpenOptions::new().read(true),
    )
    .expect("required index.min.json")
    .take(2 * 1024 * 1024 + 1)
    .read_to_end(&mut index_bytes)
    .expect("read index");
    let parsed = parse_repository_index(&index_bytes, false).expect("valid v1 repository index");
    assert_eq!(parsed.repo_version, 1);
    let entry = parsed
        .sources
        .iter()
        .find(|s| s.id == expected.id)
        .expect("testsource entry in index");
    if selection.is_some() {
        assert_eq!(entry.version, expected.version);
    }

    // 2. Verify SHA-256 matches compiled .wasm and inspect inside zero-network wasmi sandbox.
    let wasm_bytes = read_module(&wasm_path).expect("required compiled guest");
    // This application-level test uses the real production transport. The
    // selected synthetic guest must have no host imports, including HTTP.
    let (_, module) = WasmSourceHost::default()
        .compile_cached(&wasm_bytes)
        .expect("guest");
    assert!(
        module.imports().next().is_none(),
        "expected the offline guest"
    );
    let inspected = api::wasm_inspect_bytes(wasm_bytes.clone()).expect("inspect testsource");
    assert_eq!(inspected.id, entry.id);
    assert_eq!(inspected.sha256, entry.sha256);
    assert_eq!(inspected.version, entry.version);
    assert_eq!(inspected.lang, entry.lang);
    assert_eq!(inspected.nsfw, entry.nsfw);

    // 3. Install into an isolated temp Omnira sources dir + temp SQLite library.
    let tmp = tempfile::tempdir().expect("temp dir");
    let sources_dir = tmp
        .path()
        .join("wasm_sources")
        .to_string_lossy()
        .into_owned();
    let db = tmp.path().join("library.db").to_string_lossy().into_owned();

    let installed = api::wasm_install_from_bytes(
        sources_dir.clone(),
        wasm_bytes,
        entry.origins.clone(),
        entry.cover_origins.clone(),
    )
    .expect("install testsource");
    assert_eq!(installed.id, expected.id);
    assert_eq!(
        api::wasm_list_sources(sources_dir.clone())
            .expect("list")
            .len(),
        1
    );

    // 4. Browse, search, load details, paginated chapters, and chapter text through Omnira API.
    let page1 = api::wasm_source_book_list(
        sources_dir.clone(),
        installed.id.clone(),
        "popular".into(),
        1,
    )
    .expect("popular page 1");
    assert!(page1.has_next_page);
    assert_eq!(page1.books.len(), 2);

    let search = api::wasm_source_search(
        sources_dir.clone(),
        installed.id.clone(),
        "clockwork".into(),
        1,
    )
    .expect("search clockwork");
    assert_eq!(search.books.len(), 1);
    assert_eq!(search.books[0].title, "The Clockwork Orchard");

    let selected = WasmSourceSelection::from(&installed);
    let offered =
        api::wasm_source_filters(sources_dir.clone(), selected.clone()).expect("metadata");
    assert_eq!(offered[0].id, "genre");
    assert!(offered[0].options.iter().any(|name| name == "Historical"));
    let historical = || {
        vec![WasmFilterValue {
            id: "genre".into(),
            value: "Historical".into(),
        }]
    };
    let subset = api::wasm_source_filtered_books(
        sources_dir.clone(),
        selected.clone(),
        Some("popular".into()),
        None,
        1,
        historical(),
    )
    .expect("the existing guest filters its own list");
    assert_eq!(subset.books.len(), 1);
    assert!(!subset.has_next_page);
    let page2 = api::wasm_source_book_list(
        sources_dir.clone(),
        installed.id.clone(),
        "popular".into(),
        2,
    )
    .expect("reference page two");
    assert_eq!(subset.books[0].key, page2.books[0].key);
    // This guest advertises Genre but deliberately ignores it for search.
    let unfiltered = api::wasm_source_filtered_books(
        sources_dir.clone(),
        selected,
        None,
        Some("clockwork".into()),
        1,
        historical(),
    )
    .expect("guest search semantics");
    assert_eq!(unfiltered.books[0].key, search.books[0].key);

    let first_book = &page1.books[0];
    let details = api::wasm_source_book_details(
        sources_dir.clone(),
        installed.id.clone(),
        first_book.key.clone(),
    )
    .expect("book details");
    let catalog = api::wasm_source_catalog(
        sources_dir.clone(),
        installed.id.clone(),
        entry.sha256.clone(),
        first_book.key.clone(),
    )
    .expect("first status");
    assert_eq!(catalog.publication_status, Some(1));
    let other = api::wasm_source_catalog(
        sources_dir.clone(),
        installed.id.clone(),
        entry.sha256.clone(),
        page1.books[1].key.clone(),
    )
    .expect("second status");
    assert_eq!(other.publication_status, Some(2));
    let ch_p1 = api::wasm_source_chapters(
        sources_dir.clone(),
        installed.id.clone(),
        details.key.clone(),
        Some(1),
    )
    .expect("chapters p1");
    let ch_p2 = api::wasm_source_chapters(
        sources_dir.clone(),
        installed.id.clone(),
        details.key.clone(),
        Some(2),
    )
    .expect("chapters p2");
    assert!(ch_p1.has_next_page);
    assert!(!ch_p2.has_next_page);
    assert_eq!(ch_p1.chapters.len() + ch_p2.chapters.len(), 5);

    let pages = api::wasm_source_chapter_content(
        sources_dir.clone(),
        installed.id.clone(),
        ch_p1.chapters[0].key.clone(),
    )
    .expect("chapter 1 content");
    let joined = pages
        .iter()
        .filter_map(|p| p.text.as_deref())
        .collect::<Vec<_>>()
        .join("\n\n");
    assert!(joined.contains("lantern room"));

    // 5. Link book into Omnira SQLite library, save offline chapter, then uninstall source.
    let saved_book = api::link_source_book(
        db.clone(),
        LinkedDetails {
            genres: None,
            publication_status: catalog.publication_status,
            source_id: installed.id.clone(),
            book_url: details.key.clone(),
            title: details.title.clone(),
            author: details.author.clone().unwrap_or_default(),
            synopsis: details.description.clone().unwrap_or_default(),
            chapters: ch_p1
                .chapters
                .iter()
                .map(|c| LinkedChapter {
                    uploaded_at_ms: None,
                    title: c.title.clone(),
                    url: c.key.clone(),
                })
                .collect(),
        },
    )
    .expect("link book");
    api::store_download(
        db.clone(),
        saved_book.id,
        ch_p1.chapters[0].key.clone(),
        joined.clone(),
    )
    .expect("store offline chapter");

    let shelf = || {
        api::shelf_page(db.clone(), vec![saved_book.id])
            .expect("shelf")
            .pop()
            .expect("linked row")
            .shelf
            .expect("metadata")
    };
    let before = shelf();
    assert_eq!(before.publication_status, 1);
    assert!(before.last_updated > 0.0);
    assert!(!before.is_local);
    assert_eq!(before.source_id.as_deref(), Some(installed.id.as_str()));
    assert_eq!(before.source_language.as_deref(), Some("EN"));
    api::wasm_uninstall_source(sources_dir.clone(), installed.id.clone()).expect("uninstall");
    let after = shelf();
    assert_eq!(after.publication_status, before.publication_status);
    assert!(!after.is_local);
    assert_eq!(after.source_id, before.source_id);
    assert_eq!(after.source_language, None);
    assert!(
        api::wasm_list_sources(sources_dir)
            .expect("empty")
            .is_empty()
    );

    // Offline chapter remains readable even after removing the external WASM source.
    let offline = api::read_chapter(db.clone(), saved_book.id, 0).expect("read offline chapter");
    assert_eq!(offline.text, joined);
    omnira_engine::data::sqlite::evict_path(&db);
}
