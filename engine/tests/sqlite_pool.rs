use nextreader_engine::api;
use nextreader_engine::data::sqlite;
use nextreader_engine::domain::Chapter;

#[test]
fn repeated_calls_reuse_pooled_sqlite_connections() {
    let dir = tempfile::tempdir().expect("temp dir");
    let db = dir.path().join("library.db").to_string_lossy().into_owned();

    let book = api::save_book(
        db.clone(),
        "Pooled Novel".into(),
        "Author".into(),
        vec![Chapter {
            title: "One".into(),
            text: "First paragraph.".into(),
        }],
    )
    .expect("save book");

    let before = sqlite::pool_reuse_count();
    for _ in 0..10 {
        let listed = api::list_books(db.clone()).expect("list books");
        assert_eq!(listed.len(), 1);
        let ch = api::read_chapter(db.clone(), book.id, 0).expect("read chapter");
        assert_eq!(ch.title, "One");
    }
    let after = sqlite::pool_reuse_count();
    assert!(
        after >= before + 20,
        "expected at least 20 pooled connection reuses, got {}",
        after - before
    );

    api::release_idle_library(db.clone());
    api::release_idle_library(db.clone());
    let listed = api::list_books(db.clone()).expect("reopen released library");
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].id, book.id);
    api::release_idle_library(db);
    dir.close().expect("all cached database handles released");
}

#[test]
fn concurrent_readers_and_writers_share_pool_without_lock_errors() {
    let dir = tempfile::tempdir().expect("temp dir");
    let db = dir
        .path()
        .join("concurrent.db")
        .to_string_lossy()
        .into_owned();

    let chapters: Vec<Chapter> = (0..12)
        .map(|i| Chapter {
            title: format!("Chapter {i}"),
            text: format!("Body text for chapter {i}."),
        })
        .collect();
    let book = api::save_book(db.clone(), "Busy Novel".into(), "Writer".into(), chapters)
        .expect("seed book");

    std::thread::scope(|scope| {
        for worker in 0..4u32 {
            let db_path = db.clone();
            let book_id = book.id;
            scope.spawn(move || {
                for step in 0..12u32 {
                    let chapter_index = (worker + step) % 12;
                    api::set_position(db_path.clone(), book_id, chapter_index, 0.5)
                        .expect("set position");
                    api::bookmark(db_path.clone(), book_id, chapter_index, step % 2 == 0)
                        .expect("bookmark");
                    let ch = api::read_chapter(db_path.clone(), book_id, chapter_index)
                        .expect("read chapter");
                    assert!(ch.title.contains("Chapter"));
                }
            });
        }
    });

    let listed = api::list_books(db.clone()).expect("final list");
    assert_eq!(listed.len(), 1);
    sqlite::evict_path(&db);
}
