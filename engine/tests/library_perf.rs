use std::time::Instant;

use nextreader_engine::{api::*, domain::Chapter};

#[test]
fn retained_provider_indexes_must_match_before_a_recovery_upgrade_can_commit() {
    let temp = tempfile::tempdir().expect("temporary profile");
    let db = temp.path().join("recover.db").display().to_string();
    let book = save_book(
        db.clone(),
        "Crossing".into(),
        "Vale".into(),
        vec![Chapter {
            title: "First".into(),
            text: "Still local".into(),
        }],
    )
    .expect("seed");
    let conn = rusqlite::Connection::open(&db).expect("open");
    let index: String = conn
        .query_row(
            "SELECT sql FROM sqlite_schema WHERE name='provider_lookup'",
            [],
            |row| row.get(0),
        )
        .expect("original index");
    conn.execute_batch(
        "DROP INDEX provider_lookup;
        CREATE INDEX provider_lookup ON provider_identifiers(book_id);
        PRAGMA user_version=41;",
    )
    .expect("conflicting recovery shape");
    assert!(list_books(db.clone()).is_err());
    let version = || {
        conn.query_row("PRAGMA user_version", [], |row| row.get::<_, u32>(0))
            .expect("database schema version")
    };
    assert_eq!(version(), 41);
    assert_eq!(
        conn.query_row(
            "SELECT body FROM chapters WHERE book_id=?",
            [book.id],
            |row| row.get::<_, String>(0)
        )
        .expect("chapter retained after rejected migration"),
        "Still local"
    );
    conn.execute_batch("DROP INDEX provider_lookup")
        .expect("remove conflicting index");
    conn.execute_batch(&index).expect("restore original index");
    assert_eq!(list_books(db.clone()).expect("retry")[0].id, book.id);
    assert!(version() > 41);
    assert_eq!(list_books(db).expect("reopen")[0].id, book.id);
}

#[test]
fn upgrading_keeps_availability_counts_off_the_chapter_body_pages() {
    let dir = tempfile::tempdir().expect("directory");
    let db = dir.path().join("scan.db").display().to_string();
    let book = save_book(
        db.clone(),
        "Crossing".into(),
        "Vale".into(),
        vec![Chapter {
            title: "First".into(),
            text: "A quiet evening at the docks.".into(),
        }],
    )
    .expect("seed");
    let conn = rusqlite::Connection::open(&db).expect("open");
    conn.execute_batch("DROP INDEX IF EXISTS offline_chapters; PRAGMA user_version=11;")
        .expect("simulate previous schema");
    drop(conn);
    assert!(contents(db.clone(), book.id).expect("upgrade")[0].available);
    let conn = rusqlite::Connection::open(&db).expect("reopen after upgrade");
    let plan: String = conn
        .query_row(
            "EXPLAIN QUERY PLAN SELECT COUNT(*) FROM chapters WHERE book_id=? AND available=0",
            [book.id],
            |row| row.get(3),
        )
        .expect("plan");
    assert!(plan.contains("COVERING INDEX"), "{plan}");
    release_idle_library(db);
}

/// Long-library benchmark verifying that 1,000 books and 10,000 chapters
/// stay responsive in SQLite (list, category filter, chapter TOC, progress).
#[test]
fn long_library_thousand_books_ten_thousand_chapters_benchmark() {
    let dir = tempfile::tempdir().expect("temp dir");
    let db = dir.path().join("perf_1000.sqlite").display().to_string();

    let seed_start = Instant::now();
    let mut last_book_id = 0u32;
    let mut big_book_id = 0u32;

    for i in 0..1000u32 {
        let chapter_count = if i == 999 { 100 } else { 10 };
        let chapters: Vec<Chapter> = (0..chapter_count)
            .map(|c| Chapter {
                title: format!("Chapter {}: Trial {}", c + 1, i),
                text: format!(
                    "Paragraph content for book {i}, chapter {c}. The lantern burned steadily across the harbor."
                ),
            })
            .collect();
        let saved = save_book(
            db.clone(),
            format!("Chronicle Volume {i:04}"),
            format!("Author {}", i % 25),
            chapters,
        )
        .expect("save book");
        last_book_id = saved.id;
        if i == 999 {
            big_book_id = saved.id;
        }
    }
    let seed_elapsed = seed_start.elapsed();

    let cat_id = create_category(db.clone(), "Favorites".into(), Some(last_book_id))
        .expect("create category");

    let list_start = Instant::now();
    let books = list_books(db.clone()).expect("list 1000 books");
    let list_elapsed = list_start.elapsed();
    assert_eq!(books.len(), 1000);

    let toc_start = Instant::now();
    let toc = contents(db.clone(), big_book_id).expect("load 100-chapter toc");
    let toc_elapsed = toc_start.elapsed();
    assert_eq!(toc.len(), 100);

    let progress_start = Instant::now();
    set_position(db.clone(), big_book_id, 42, 0.75).expect("set position");
    mark_as_read(db.clone(), big_book_id, 42, true).expect("mark read");
    let cats = categories_for_book(db.clone(), last_book_id).expect("book categories");
    let progress_elapsed = progress_start.elapsed();
    assert_eq!(cats, vec![cat_id]);

    eprintln!(
        "[library_perf] seed(1000 books, 10090 chapters)={:?} list_books={:?} contents(100)={:?} progress+cats={:?}",
        seed_elapsed, list_elapsed, toc_elapsed, progress_elapsed
    );

    // Generous regression guards that catch O(N^2) SQLite bugs without CI flake.
    assert!(
        list_elapsed.as_secs_f64() < 3.0,
        "list_books(1000) took too long: {:?}",
        list_elapsed
    );
    assert!(
        toc_elapsed.as_secs_f64() < 1.0,
        "contents(100) took too long: {:?}",
        toc_elapsed
    );
    assert!(
        progress_elapsed.as_secs_f64() < 1.0,
        "progress+cats took too long: {:?}",
        progress_elapsed
    );
}
