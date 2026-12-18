use nextreader_engine::api;
use nextreader_engine::domain::linked::{LinkedChapter, LinkedDetails};
use nextreader_source_host::repository::parse_repository_index;
use std::path::PathBuf;

#[test]
fn installs_executes_and_uninstalls_external_testsource_end_to_end() {
    let sibling_repo =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../nextreader-sources/repo");
    let index_path = sibling_repo.join("index.min.json");
    let wasm_path = sibling_repo.join("wasm/org.nextreader.testsource.wasm");
    if !index_path.exists() || !wasm_path.exists() {
        return;
    }

    // 1. Validate the published repository index.min.json from nextreader-sources.
    let index_bytes = std::fs::read(&index_path).expect("read index.min.json");
    let parsed = parse_repository_index(&index_bytes, false).expect("valid v1 repository index");
    assert_eq!(parsed.repo_version, 1);
    let entry = parsed
        .sources
        .iter()
        .find(|s| s.id == "org.nextreader.testsource")
        .expect("testsource entry in index");

    // 2. Verify SHA-256 matches compiled .wasm and inspect inside zero-network wasmi sandbox.
    let wasm_bytes = std::fs::read(&wasm_path).expect("read compiled testsource.wasm");
    let inspected = api::wasm_inspect_bytes(wasm_bytes.clone()).expect("inspect testsource");
    assert_eq!(inspected.id, entry.id);
    assert_eq!(inspected.sha256, entry.sha256);

    // 3. Install into an isolated temp NextReader sources dir + temp SQLite library.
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
    assert_eq!(installed.id, "org.nextreader.testsource");
    assert_eq!(
        api::wasm_list_sources(sources_dir.clone())
            .expect("list")
            .len(),
        1
    );

    // 4. Browse, search, load details, paginated chapters, and chapter text through NextReader API.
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

    let first_book = &page1.books[0];
    let details = api::wasm_source_book_details(
        sources_dir.clone(),
        installed.id.clone(),
        first_book.key.clone(),
    )
    .expect("book details");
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

    // 5. Link book into NextReader SQLite library, save offline chapter, then uninstall source.
    let saved_book = api::link_source_book(
        db.clone(),
        LinkedDetails {
            source_id: installed.id.clone(),
            book_url: details.key.clone(),
            title: details.title.clone(),
            author: details.author.clone().unwrap_or_default(),
            synopsis: details.description.clone().unwrap_or_default(),
            chapters: ch_p1
                .chapters
                .iter()
                .map(|c| LinkedChapter {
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

    api::wasm_uninstall_source(sources_dir.clone(), installed.id.clone()).expect("uninstall");
    assert!(
        api::wasm_list_sources(sources_dir)
            .expect("empty")
            .is_empty()
    );

    // Offline chapter remains readable even after removing the external WASM source.
    let offline = api::read_chapter(db.clone(), saved_book.id, 0).expect("read offline chapter");
    assert_eq!(offline.text, joined);
    nextreader_engine::data::sqlite::evict_path(&db);
}
