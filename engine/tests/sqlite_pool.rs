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

#[cfg(windows)]
#[test]
fn metadata_rechecks_a_replaced_sidecar_without_accepting_aliases() {
    use nextreader_engine::data::ownership::database_metadata;
    use std::{fs, io, sync::Barrier};
    let dir = tempfile::tempdir().expect("private folder");
    let file = dir.path().join("library.sqlite3-shm");
    let barrier = Barrier::new(2);
    std::thread::scope(|scope| {
        let writer = scope.spawn(|| {
            barrier.wait();
            for _ in 0..192 {
                let handle = fs::File::create_new(&file).expect("temporary sidecar");
                drop(handle);
                fs::remove_file(&file).expect("retire sidecar");
            }
        });
        barrier.wait();
        for _ in 0..4096 {
            match database_metadata(&file) {
                Ok(metadata) => assert!(metadata.is_file()),
                Err(error) => assert_eq!(error.kind(), io::ErrorKind::NotFound),
            }
            if writer.is_finished() {
                break;
            }
        }
        writer.join().expect("writer");
    });
    let other = dir.path().join("unrelated");
    fs::write(&other, b"preserve").expect("unrelated");
    fs::hard_link(&other, &file).expect("alias");
    assert_eq!(
        database_metadata(&file).expect_err("no alias").kind(),
        io::ErrorKind::PermissionDenied
    );
    assert_eq!(fs::read(other).expect("untouched"), b"preserve");
}

#[test]
fn existing_empty_and_unknown_profiles_cannot_be_initialized_by_app_calls() {
    for name in ["library.sqlite3", "restored.db"] {
        for unknown in [false, true] {
            let dir = tempfile::tempdir().expect("private folder");
            let file = dir.path().join(name);
            let db = file.display().to_string();
            if unknown {
                rusqlite::Connection::open(&file)
                    .expect("other sqlite")
                    .execute_batch(
                        "CREATE TABLE originals (id INTEGER); INSERT INTO originals VALUES(42);",
                    )
                    .expect("sentinel");
            } else {
                std::fs::File::create_new(&file).expect("interrupted creation");
            }
            let original = std::fs::read(&file).expect("before");
            for _ in 0..2 {
                assert_eq!(
                    api::list_books(db.clone()).expect_err("no schema creation"),
                    "profile.damaged"
                );
                assert!(nextreader_engine::data::kv::get_all(&db).is_err());
                assert_eq!(std::fs::read(&file).expect("retained"), original);
                assert!(!dir.path().join(format!("{name}-wal")).exists());
            }
        }
    }
}

#[test]
fn first_profile_open_does_not_follow_an_alias_into_a_cached_library() {
    let original = tempfile::tempdir().expect("library");
    let source = original.path().join("library.sqlite3");
    let db = source.display().to_string();
    api::list_books(db.clone()).expect("cached");
    let other = tempfile::tempdir().expect("other profile");
    let alias = other.path().join("library.sqlite3");
    #[cfg(unix)]
    std::os::unix::fs::symlink(&source, &alias).expect("alias");
    #[cfg(windows)]
    if std::os::windows::fs::symlink_file(&source, &alias).is_err() {
        std::fs::hard_link(&source, &alias).expect("link fallback");
    }
    let error = api::list_books(alias.display().to_string()).expect_err("no alias");
    assert_eq!(error, "profile.unsafe");
    std::fs::remove_file(alias).expect("detach alias");
    assert!(
        api::list_books(db.clone())
            .expect("original remains intact")
            .is_empty()
    );
    sqlite::evict_path(&db);
}

#[test]
fn a_supported_first_schema_still_upgrades_and_reopens() {
    let dir = tempfile::tempdir().expect("private folder");
    let file = dir.path().join("library.sqlite3");
    let db = file.display().to_string();
    {
        let conn = rusqlite::Connection::open(&file).expect("v1");
        conn.execute_batch(include_str!("../src/data/library.sql"))
            .expect("schema");
        conn.execute_batch(
            "INSERT INTO books(id,digest,title,author,chapter_count,progress,last_read)
             VALUES(7,zeroblob(32),'Voyage','Writer',1,0.25,42);
             INSERT INTO chapters(book_id,ordinal,title,body,bookmarked)
             VALUES(7,0,'Arrival','A sail.',1);",
        )
        .expect("book");
    }
    for _ in 0..2 {
        let books = api::list_books(db.clone()).expect("open and upgrade");
        assert_eq!(books.len(), 1);
        assert_eq!((books[0].id, books[0].progress), (7, 0.25));
        assert!(api::contents(db.clone(), 7).expect("contents")[0].bookmarked);
        assert_eq!(
            api::read_chapter(db.clone(), 7, 0).expect("body").text,
            "A sail."
        );
        sqlite::evict_path(&db);
    }
}

#[test]
fn simultaneous_first_opens_publish_one_library_and_keep_every_insert() {
    let dir = tempfile::tempdir().expect("private folder");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let barrier = std::sync::Barrier::new(4);
    std::thread::scope(|scope| {
        for id in 0..4 {
            let path = db.clone();
            let ready = &barrier;
            scope.spawn(move || {
                ready.wait();
                api::save_book(
                    path,
                    format!("Voyage {id}"),
                    "Writer".into(),
                    vec![Chapter {
                        title: "Start".into(),
                        text: format!("Body {id}"),
                    }],
                )
                .expect("first write");
            });
        }
    });
    sqlite::evict_path(&db);
    assert_eq!(api::list_books(db.clone()).expect("cold reopen").len(), 4);
    sqlite::evict_path(&db);
    let conn = rusqlite::Connection::open(&db).expect("committed file");
    assert_eq!(
        conn.query_row("PRAGMA journal_mode", [], |row| row.get::<_, String>(0))
            .expect("mode"),
        "wal"
    );
    assert_eq!(
        conn.query_row("PRAGMA integrity_check", [], |row| row.get::<_, String>(0))
            .expect("check"),
        "ok"
    );
    drop(conn);
    assert!(
        std::fs::read_dir(dir.path())
            .expect("profile")
            .flatten()
            .all(|e| !e
                .file_name()
                .to_string_lossy()
                .starts_with(".nextreader-init-"))
    );
}
