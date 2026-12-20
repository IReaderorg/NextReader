use super::{MAGIC, encode_frames, export, fixture, frames, restore, seed};
use nextreader_engine::{api, data::reviews as stored, domain::reviews::ReviewRecord};
use rusqlite::Connection;

fn save(db: &str, book_id: u32, chapter_index: Option<u32>, body: &str, updated_at_us: i64) {
    stored::save(
        db,
        ReviewRecord {
            book_id,
            chapter_index,
            rating: 4,
            title: if chapter_index.is_none() {
                "Ocean 🌊"
            } else {
                "Sunset"
            }
            .into(),
            body: body.into(),
            spoiler: chapter_index.is_none(),
            updated_at_us,
        },
    )
    .expect("save review");
}

fn body(db: &str, id: u32, chapter: Option<u32>) -> Option<String> {
    stored::get(db, id, chapter)
        .expect("query review")
        .map(|r| r.body)
}

#[test]
fn v7_round_trip_remaps_ids_and_preserves_other_sections() {
    let (_tmp, db, path, target) = fixture();
    let id = seed(&db, "High tide");
    super::translate(&db, id, 1, "Marée haute", 12);
    assert_eq!(export(&db).expect("translation-only")[MAGIC.len() - 1], 6);
    save(
        &db,
        id,
        None,
        "An ending worth waiting for",
        1_700_000_000_000_123,
    );
    save(&db, id, Some(0), "The opening chapter", 123);
    let bytes = export(&db).expect("include reviews");
    assert_eq!(bytes[MAGIC.len() - 1], 7);
    std::fs::write(&path, bytes).expect("archive");
    let unrelated = seed(&target, "A different book");
    assert_eq!(unrelated, id);
    assert_eq!(restore(&target, &path, false).expect("preview").added, 1);
    assert!(body(&target, unrelated, None).is_none());
    assert_eq!(restore(&target, &path, true).expect("restore").added, 1);
    let local = api::list_books(target.clone())
        .expect("library")
        .into_iter()
        .find(|book| book.id != unrelated)
        .expect("restored book")
        .id;
    let book = stored::get(&target, local, None)
        .expect("read")
        .expect("restored review");
    assert_eq!(book.book_id, local);
    assert_eq!(book.rating, 4);
    assert_eq!(book.title, "Ocean 🌊");
    assert_eq!(book.body, "An ending worth waiting for");
    assert_eq!(book.updated_at_us, 1_700_000_000_000_123);
    assert!(book.spoiler);
    let active: bool = Connection::open(&target)
        .expect("destination")
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM feature_imports WHERE name='reviews.v1')",
            [],
            |row| row.get(0),
        )
        .expect("review preference retired");
    assert!(active);
    assert_eq!(
        body(&target, local, Some(0)).as_deref(),
        Some("The opening chapter")
    );
    assert_eq!(
        super::translated_text(&target, local, 1).as_deref(),
        Some("Marée haute")
    );
    assert!(body(&target, unrelated, None).is_none());
}

#[test]
fn duplicate_reviews_keep_strictly_newer_changes_and_retry_after_rollback() {
    let (_tmp, db, path, target) = fixture();
    let old = seed(&db, "High tide");
    save(&db, old, None, "New book review", 30);
    save(&db, old, Some(0), "Old note", 30);
    save(&db, old, Some(1), "New note", 30);
    std::fs::write(&path, export(&db).expect("export")).expect("archive");
    seed(&target, "Unrelated");
    let local = seed(&target, "High tide");
    save(&target, local, None, "Old book review", 29);
    save(&target, local, Some(0), "Keep local", 31);
    let conn = Connection::open(&target).expect("target");
    conn.execute_batch(
        "CREATE TRIGGER stop_restore BEFORE INSERT ON chapter_reviews
        WHEN NEW.ordinal=1 BEGIN SELECT RAISE(ABORT,'interrupt restore'); END;",
    )
    .expect("interrupt");
    assert!(restore(&target, &path, true).is_err());
    assert_eq!(
        body(&target, local, None).as_deref(),
        Some("Old book review")
    );
    assert!(body(&target, local, Some(1)).is_none());
    conn.execute_batch("DROP TRIGGER stop_restore")
        .expect("retry");
    for _ in 0..2 {
        assert_eq!(restore(&target, &path, true).expect("merge").duplicates, 1);
        assert_eq!(
            body(&target, local, None).as_deref(),
            Some("New book review")
        );
        assert_eq!(body(&target, local, Some(0)).as_deref(), Some("Keep local"));
        assert_eq!(body(&target, local, Some(1)).as_deref(), Some("New note"));
    }
    save(&target, local, Some(1), "Equal timestamp", 30);
    restore(&target, &path, true).expect("repeat");
    assert_eq!(
        body(&target, local, Some(1)).as_deref(),
        Some("Equal timestamp")
    );
}

#[test]
fn merging_two_valid_review_lists_cannot_exceed_the_per_book_budget() {
    use nextreader_engine::domain::{
        Chapter,
        reviews::{MAX_BODY_BYTES, MAX_LIST_BYTES},
    };
    let (_tmp, db, path, target) = fixture();
    let count = MAX_LIST_BYTES / MAX_BODY_BYTES;
    let seed_many = |db: &str| {
        let chapters = (0..count)
            .map(|index| Chapter {
                title: format!("Chapter {index}"),
                text: format!("Story {index}"),
            })
            .collect();
        api::save_book(db.into(), "Long book".into(), "Author".into(), chapters)
            .expect("create book")
            .id
    };
    let id = seed_many(&db);
    let local = seed_many(&target);
    let note = "a".repeat(MAX_BODY_BYTES);
    // Each half fits independently. Together the notes consume the full
    // allowance before the first byte of chapter titles is counted.
    for index in 0..count {
        let (dest, book) = if index % 2 == 0 {
            (&db, id)
        } else {
            (&target, local)
        };
        save(dest, book, Some(index as u32), &note, 50);
    }
    std::fs::write(&path, export(&db).expect("export")).expect("archive");
    assert!(restore(&target, &path, true).is_err());
    assert!(body(&target, local, Some(0)).is_none());
    assert_eq!(
        body(&target, local, Some(1)).as_deref(),
        Some(note.as_str())
    );
}

#[test]
fn linked_reviews_follow_urls_even_when_unavailable_and_ignore_removed_chapters() {
    let (_tmp, db, path, target) = fixture();
    let mut book = super::linked_book();
    let id = api::link_source_book(db.clone(), book.clone())
        .expect("link")
        .id;
    save(&db, id, Some(0), "Removed", 15);
    save(&db, id, Some(1), "Keep", 20);
    book.chapters.reverse();
    book.chapters[1].url = "https://fiction.example/river/replacement".into();
    for (version, bytes) in super::linked_archives(&db, 7) {
        assert_eq!(bytes[MAGIC.len() - 1], version);
        std::fs::write(&path, bytes).expect("archive");
        let target = format!("{target}-{version}");
        let local = api::link_source_book(target.clone(), book.clone())
            .expect("link target")
            .id;
        restore(&target, &path, true).expect("reorder");
        assert_eq!(body(&target, local, Some(0)).as_deref(), Some("Keep"));
        assert!(body(&target, local, Some(1)).is_none());
    }
}

#[test]
fn imported_reviews_follow_legacy_chapter_keys_after_reordering() {
    #[derive(prost::Message)]
    struct Legacy {
        #[prost(message, repeated, tag = "3")]
        books: Vec<Book>,
    }
    #[derive(prost::Message)]
    struct Book {
        #[prost(int64, tag = "1")]
        source: i64,
        #[prost(string, tag = "2")]
        key: String,
        #[prost(string, tag = "3")]
        title: String,
        #[prost(message, repeated, tag = "15")]
        chapters: Vec<Chapter>,
    }
    #[derive(prost::Message)]
    struct Chapter {
        #[prost(string, tag = "1")]
        key: String,
        #[prost(string, tag = "2")]
        title: String,
    }
    let (tmp, db, path, target) = fixture();
    let metadata = tmp.path().join("legacy.pb").display().to_string();
    let import = |dest: &str, keys: [&str; 2]| {
        let archive = Legacy {
            books: vec![Book {
                source: -12,
                key: "/sea".into(),
                title: "Sea".into(),
                chapters: keys
                    .map(|key| Chapter {
                        key: key.into(),
                        title: "Same title".into(),
                    })
                    .into(),
            }],
        };
        std::fs::write(&metadata, prost::Message::encode_to_vec(&archive)).expect("metadata");
        api::restore_backup(dest.into(), metadata.clone(), true).expect("import");
        api::list_books(dest.into()).expect("book")[0].id
    };
    let id = import(&db, ["/one", "/two"]);
    save(&db, id, Some(1), "Two", 30);
    std::fs::write(&path, export(&db).expect("export")).expect("archive");
    let local = import(&target, ["/two", "/one"]);
    assert_eq!(restore(&target, &path, true).expect("merge").duplicates, 1);
    assert_eq!(body(&target, local, Some(0)).as_deref(), Some("Two"));
    assert!(body(&target, local, Some(1)).is_none());
}

// Build independent v7 frames on top of a two-chapter v1 book. The book
// review omits field 1, while a first-chapter review explicitly encodes zero.
fn with_reviews(raw: &[u8], records: &[&[u8]]) -> Vec<u8> {
    let size = |start| u32::from_le_bytes(raw[start..start + 4].try_into().expect("length"));
    let book = 4 + size(0) as usize;
    let next = book + 4 + size(book) as usize;
    let mut out = raw[..book].to_vec();
    out.extend((size(book) + 3).to_le_bytes());
    out.extend(&raw[book + 4..next]);
    out.extend([0x80, 1, records.len() as u8]); // review_count, field 16
    out.extend(&raw[next..]);
    for record in records {
        out.extend((record.len() as u32).to_le_bytes());
        out.extend(*record);
    }
    let mut bytes = encode_frames(&out);
    bytes[MAGIC.len() - 1] = 7;
    bytes
}

#[test]
fn v7_checks_review_contract_before_opening_destination() {
    let (_tmp, db, path, target) = fixture();
    seed(&db, "The tide returns.");
    let raw = frames(&export(&db).expect("v1 archive"));
    let book: &[u8] = &[16, 5, 40, 1, 48, 9];
    let chapter: &[u8] = &[8, 0, 16, 3, 48, 10];
    let valid = with_reviews(&raw, &[book, chapter]);
    std::fs::write(&path, &valid).expect("archive");
    let preview = restore(&target, &path, false).expect("v7 preview");
    assert_eq!(preview.reviews, 2);
    let mut downgraded = valid;
    downgraded[MAGIC.len() - 1] = 6;
    for (case, forged) in [
        ("wrong version", downgraded),
        ("unnecessary version", with_reviews(&raw, &[])),
        ("duplicate book review", with_reviews(&raw, &[book, book])),
        ("duplicate chapter", with_reviews(&raw, &[chapter, chapter])),
        ("out of order", with_reviews(&raw, &[chapter, book])),
        ("missing chapter", with_reviews(&raw, &[&[8, 2, 16, 5]])),
        (
            "chapter spoiler",
            with_reviews(&raw, &[&[8, 1, 16, 3, 40, 1]]),
        ),
        ("invalid rating", with_reviews(&raw, &[&[16, 6]])),
        (
            "unsafe timestamp",
            with_reviews(&raw, &[&[16, 3, 48, 128, 128, 128, 128, 128, 128, 128, 16]]),
        ),
        ("invalid title", with_reviews(&raw, &[&[16, 3, 26, 1, 0]])),
        ("oversize", with_reviews(&raw, &[&vec![0; 1024 * 1024]])),
    ] {
        std::fs::write(&path, forged).expect("archive");
        for apply in [false, true] {
            let error = restore(&target, &path, apply).expect_err(case);
            if case == "oversize" {
                assert!(error.contains("limits"));
            }
            assert!(!std::path::Path::new(&target).exists());
        }
    }
}
