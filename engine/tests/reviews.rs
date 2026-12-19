use nextreader_engine::{
    api,
    data::{
        reviews::{chapter_count, chapters, delete, get, import_legacy, save, upsert_if_newer},
        sqlite::evict_path,
    },
    domain::reviews::ReviewRecord,
};
use rusqlite::Connection;
use serde_json::{Value, json};
use std::fs;

const WHEN: i64 = 1_797_552_000_000_000;

fn fixture() -> (tempfile::TempDir, String, u32) {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let path = dir.path().join("Harbor.txt");
    fs::write(
        &path,
        "Chapter 1\nHarbor lights\nChapter 2\nThe beach\nChapter 3\nFog",
    )
    .expect("novel");
    let book = api::import_file(db.clone(), path.display().to_string()).expect("import");
    assert_eq!(book.chapter_count, 3);
    (dir, db, book.id)
}

fn review(book_id: u32, chapter_index: Option<u32>) -> ReviewRecord {
    ReviewRecord {
        book_id,
        chapter_index,
        rating: if chapter_index.is_some() { 5 } else { 4 },
        title: chapter_index
            .map_or_else(|| "Strong pacing".into(), |i| format!("Chapter {}", i + 1)),
        body: if chapter_index.is_some() {
            "🛥 The fog"
        } else {
            "海\nGreat worldbuilding"
        }
        .into(),
        spoiler: chapter_index.is_none(),
        updated_at_us: WHEN + if chapter_index.is_some() { 123_456 } else { 0 },
    }
}

fn legacy(id: u32) -> Value {
    json!({
        "books":[{"bookId":id, "rating":4, "headline":"Strong pacing","body":"海\nGreat worldbuilding","spoiler":true,"updatedAt":"2026-12-18T00:00:00.000Z"}],
        "chapters":[{"bookId":id, "chapterIndex":0, "chapterTitle":"Chapter 1", "rating":5,"note":"🛥 The fog","updatedAt":"2026-12-18T00:00:00.123456Z"}]
    })
}

#[test]
fn persists_separate_book_and_chapter_reviews_in_reading_order() {
    let (_dir, db, id) = fixture();
    assert_eq!(get(&db, id, None).expect("empty"), None);
    assert!(chapters(&db, id).expect("empty").is_empty());
    save(&db, review(id, None)).expect("book");
    for index in [2, 0, 1] {
        save(&db, review(id, Some(index))).expect("chapter");
    }
    evict_path(&db);
    let book = get(&db, id, None).expect("reopen").expect("book review");
    assert_eq!(book, review(id, None));
    let json = serde_json::to_value(&book).expect("serialize");
    assert_eq!(json["updatedAtUs"], WHEN);
    assert_eq!(json["bookId"], id);
    assert!(json["chapterIndex"].is_null());
    assert_eq!(chapter_count(&db, id).expect("count"), 3);
    assert_eq!(
        chapters(&db, id).expect("list"),
        (0..3).map(|i| review(id, Some(i))).collect::<Vec<_>>()
    );
    delete(&db, id, Some(1)).expect("one chapter");
    assert_eq!(get(&db, id, None).expect("book remains"), Some(book));
    delete(&db, id, None).expect("book review only");
    assert_eq!(get(&db, id, None).expect("gone"), None);
    assert_eq!(chapters(&db, id).expect("others").len(), 2);
    save(&db, review(id, None)).expect("recreate");
    api::remove_book(db.clone(), id).expect("delete book");
    assert_eq!(get(&db, id, None).expect("book cascade"), None);
    assert!(chapters(&db, id).expect("chapter cascade").is_empty());
}

#[test]
fn legacy_flutter_timestamps_survive_rollback_retry_and_newer_edits() {
    let (_dir, db, id) = fixture();
    let raw = legacy(id).to_string();
    let mut conn = Connection::open(&db).expect("SQL");
    let tx = conn.transaction().expect("begin");
    assert!(import_legacy(&tx, &raw).expect("convert"));
    tx.rollback().expect("interrupted");
    assert_eq!(get(&db, id, None).expect("rollback"), None);
    assert!(chapters(&db, id).expect("rollback").is_empty());
    let tx = conn.transaction().expect("retry");
    assert!(import_legacy(&tx, &raw).expect("convert"));
    tx.commit().expect("commit");
    assert_eq!(
        get(&db, id, None).expect("migrated"),
        Some(review(id, None))
    );
    assert_eq!(
        get(&db, id, Some(0)).expect("micros"),
        Some(review(id, Some(0)))
    );
    let mut edited = review(id, None);
    edited.updated_at_us += 1;
    edited.body = "newer".into();
    save(&db, edited.clone()).expect("edit");
    assert!(import_legacy(&conn, &raw).expect("idempotent replay"));
    assert!(!upsert_if_newer(&conn, &review(id, None)).expect("older restore"));
    assert!(save(&db, review(id, None)).is_err());
    assert_eq!(get(&db, id, None).expect("latest"), Some(edited));
}

#[test]
fn unsupported_reviews_preserve_the_legacy_input_and_salvage_valid_siblings() {
    let (_dir, db, id) = fixture();
    let conn = Connection::open(&db).expect("SQL");
    let mut payload = legacy(id);
    let fields = payload["books"].as_array_mut().expect("books");
    fields.push(json!({"bookId":id,"rating":0}));
    let mut orphan = fields[0].clone();
    orphan["bookId"] = json!(id + 100);
    fields.push(orphan);
    let items = payload["chapters"].as_array_mut().expect("chapters");
    for (field, value) in [
        ("chapterIndex", json!(3)),
        ("updatedAt", json!("bad")),
        ("rating", json!(6)),
        ("note", json!(12)),
    ] {
        let mut invalid = items[0].clone();
        invalid[field] = value;
        items.push(invalid);
    }
    assert!(!import_legacy(&conn, &payload.to_string()).expect("partial"));
    assert_eq!(
        get(&db, id, None).expect("salvaged"),
        Some(review(id, None))
    );
    assert_eq!(
        chapters(&db, id).expect("valid chapter only"),
        [review(id, Some(0))]
    );
    for broken in [
        "{",
        "[]",
        "{}",
        r#"{"books":{},"chapters":[]}"#,
        r#"{"books":[],"chapters":[],"future":{}}"#,
    ] {
        assert!(!import_legacy(&conn, broken).expect("recoverable"));
    }
    assert!(import_legacy(&conn, r#"{"books":[],"chapters":[]}"#).expect("empty payload"));
}

#[test]
fn rejecting_invalid_writes_preserves_rating_only_reviews() {
    let (_dir, db, id) = fixture();
    let valid = ReviewRecord {
        title: String::new(),
        body: String::new(),
        spoiler: false,
        ..review(id, None)
    };
    save(&db, valid.clone()).expect("rating only");
    for bad in [
        ReviewRecord {
            rating: 0,
            ..valid.clone()
        },
        ReviewRecord {
            rating: 6,
            ..valid.clone()
        },
        ReviewRecord {
            updated_at_us: -1,
            ..valid.clone()
        },
        ReviewRecord {
            updated_at_us: 9_007_199_254_740_992,
            ..valid.clone()
        },
        ReviewRecord {
            title: "海".repeat(2731),
            ..valid.clone()
        },
        ReviewRecord {
            body: "x".repeat(524_289),
            ..valid.clone()
        },
        ReviewRecord {
            title: "a\0b".into(),
            ..valid.clone()
        },
        ReviewRecord {
            body: "a\0b".into(),
            ..valid.clone()
        },
        ReviewRecord {
            book_id: id + 100,
            ..valid.clone()
        },
        ReviewRecord {
            chapter_index: Some(3),
            ..valid.clone()
        },
        ReviewRecord {
            spoiler: true,
            ..review(id, Some(2))
        },
    ] {
        assert!(save(&db, bad).is_err());
    }
    assert_eq!(get(&db, id, None).expect("unchanged"), Some(valid));
}

#[test]
fn a_database_error_rolls_back_import_and_interactive_edits() {
    let (_dir, db, id) = fixture();
    let mut conn = Connection::open(&db).expect("SQL");
    conn.execute_batch(
        "CREATE TRIGGER fail_chapter BEFORE INSERT ON chapter_reviews
            BEGIN SELECT RAISE(ABORT, 'interrupted'); END;",
    )
    .expect("fault");
    let raw = legacy(id).to_string();
    {
        let tx = conn.transaction().expect("begin");
        assert!(import_legacy(&tx, &raw).is_err());
    }
    assert_eq!(get(&db, id, None).expect("rolled back"), None);
    conn.execute_batch(
        "DROP TRIGGER fail_chapter; CREATE TRIGGER skip_chapter BEFORE INSERT ON chapter_reviews
            BEGIN SELECT RAISE(IGNORE); END;",
    )
    .expect("ignored write");
    assert!(!import_legacy(&conn, &raw).expect("recover incomplete"));
    conn.execute_batch(
        "DROP TRIGGER skip_chapter; CREATE TRIGGER fail_marker BEFORE INSERT ON feature_imports
            BEGIN SELECT RAISE(ABORT, 'interrupted'); END;",
    )
    .expect("fault");
    assert!(delete(&db, id, None).is_err());
    assert_eq!(
        get(&db, id, None).expect("delete rolled back"),
        Some(review(id, None))
    );
    assert!(save(&db, review(id, Some(2))).is_err());
    assert_eq!(get(&db, id, Some(2)).expect("save rolled back"), None);
    conn.execute_batch("DROP TRIGGER fail_marker")
        .expect("recover");
    assert!(import_legacy(&conn, &raw).expect("retry"));
    assert_eq!(
        get(&db, id, Some(0)).expect("saved"),
        Some(review(id, Some(0)))
    );
}

#[test]
fn bounded_merge_keeps_the_book_readable_and_preserves_overflow_input() {
    use nextreader_engine::domain::reviews::{MAX_BODY_BYTES, MAX_LIST_BYTES};
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let path = dir.path().join("Voyage.txt");
    let full = (MAX_LIST_BYTES / MAX_BODY_BYTES) as u32;
    fs::write(
        &path,
        (1..=full + 1)
            .map(|i| format!("Chapter {i}\nCrossing\n"))
            .collect::<String>(),
    )
    .expect("book");
    let id = api::import_file(db.clone(), path.display().to_string())
        .expect("import")
        .id;
    let conn = Connection::open(&db).expect("SQL");
    conn.execute(
        "INSERT INTO chapter_reviews(book_id,ordinal,rating,title,body,updated_at_us)
        SELECT book_id,ordinal,5,'',?1,1 FROM chapters WHERE book_id=?2 AND ordinal>0",
        rusqlite::params!["x".repeat(MAX_BODY_BYTES), id],
    )
    .expect("full book");
    assert_eq!(chapter_count(&db, id).expect("full"), full);
    assert!(save(&db, review(id, Some(0))).is_err());
    assert!(!import_legacy(&conn, &legacy(id).to_string()).expect("preserved original"));
    assert_eq!(
        get(&db, id, None).expect("book still migrated"),
        Some(review(id, None))
    );
    assert_eq!(chapters(&db, id).expect("readable").len(), full as usize);
    delete(&db, id, Some(full)).expect("free space");
    assert!(import_legacy(&conn, &legacy(id).to_string()).expect("fits"));
    assert_eq!(chapter_count(&db, id).expect("restored"), full);
}
