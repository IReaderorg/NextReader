use nextreader_engine::{
    api,
    data::{
        kv::{self, KvEntry, LegacySource},
        quotes::{count, delete, get, list, save},
        sqlite::evict_path,
    },
    domain::quotes::{MAX_QUOTES, QuoteRecord, QuoteStyle},
};
use rusqlite::Connection;
use serde_json::{Value, json};

fn quote() -> QuoteRecord {
    QuoteRecord {
        id: String::new(),
        text: "Through the mist 🛥".into(),
        book_title: "Harbor".into(),
        author: "M. Vale".into(),
        chapter_title: "Lanterns".into(),
        style: QuoteStyle::Ocean,
        created_at_ms: 0,
        updated_at_ms: 0,
    }
}

fn database() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    (dir, db)
}

fn snapshot(rows: Vec<Value>) -> KvEntry {
    KvEntry {
        key: "flutter.reading.quotes.v1".into(),
        value_type: "String".into(),
        value_json: serde_json::to_string(&Value::Array(rows).to_string()).expect("double JSON"),
    }
}

fn legacy(id: &str, time: i64) -> Value {
    json!({"id":id,"text":"The harbor mist lifted slowly.","bookTitle":"Lanterns",
        "author":"M. Vale","chapterTitle":"Chapter 1","style":"ocean","createdAtMs":time})
}

#[test]
fn imports_valid_siblings_in_stable_order_and_preserves_recovery_without_replaying_deletes() {
    let (_dir, db) = database();
    let mut bad = legacy("bad", 12);
    bad["style"] = json!("unknown");
    let input = snapshot(vec![
        legacy("z", 123),
        bad,
        legacy("b", 234),
        json!(null),
        legacy("a", 234),
        legacy("z", 78),
    ]);
    kv::import_legacy(&db, LegacySource::Native, vec![input.clone()]).expect("migrate");
    let all = list(&db, None).expect("all");
    assert_eq!(
        all.iter().map(|q| q.id.as_str()).collect::<Vec<_>>(),
        ["a", "b", "z"]
    );
    assert_eq!(all[0].style, QuoteStyle::Ocean);
    assert_eq!(all[0].created_at_ms, 234);
    assert_eq!(all[0].updated_at_ms, 234);
    let sql = Connection::open(&db).expect("SQL");
    let recovery: String = sql
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name='reading.quotes.v1'",
            [],
            |row| row.get(0),
        )
        .expect("original");
    assert_eq!(recovery, input.value_json);
    for item in all {
        delete(&db, &item.id, item.updated_at_ms).expect("delete");
    }
    kv::import_legacy(&db, LegacySource::Server, vec![input]).expect("other client");
    assert_eq!(count(&db).expect("no replay"), 0);
}

#[test]
fn enforces_limit_without_silently_discarding_existing_rows_or_blocking_edits() {
    let (_dir, db) = database();
    let rows = (0..=MAX_QUOTES)
        .map(|i| legacy(&format!("q{i}"), i as i64))
        .collect();
    let input = snapshot(rows);
    kv::import_legacy(&db, LegacySource::Server, vec![input.clone()]).expect("migrate");
    assert_eq!(count(&db).expect("cap"), MAX_QUOTES as u32);
    assert!(save(&db, quote()).is_err());
    let mut first = get(&db, "q0").expect("existing");
    first.style = QuoteStyle::Midnight;
    let edited = save(&db, first).expect("edit at cap");
    assert_eq!(edited.style, QuoteStyle::Midnight);
    assert_eq!(edited.created_at_ms, 0);
    delete(&db, &edited.id, edited.updated_at_ms).expect("room");
    save(&db, quote()).expect("replace deleted slot");
    assert_eq!(count(&db).expect("cap"), MAX_QUOTES as u32);
    let sql = Connection::open(&db).expect("SQL");
    let recovery: String = sql
        .query_row(
            "SELECT recovery_json FROM feature_imports WHERE name='reading.quotes.v1'",
            [],
            |row| row.get(0),
        )
        .expect("overflow retained");
    assert_eq!(recovery, input.value_json);
}

#[test]
fn failed_snapshot_migration_rolls_back_and_retries() {
    let (_dir, db) = database();
    let input = snapshot(vec![legacy("q1", 1), legacy("q2", 2)]);
    assert_eq!(count(&db).expect("init"), 0);
    let conn = Connection::open(&db).expect("SQL");
    conn.execute_batch(
        "CREATE TRIGGER fail_quote BEFORE INSERT ON saved_quotes WHEN NEW.id='q2'
                        BEGIN SELECT RAISE(ABORT,'interrupted'); END;",
    )
    .expect("fault");
    assert!(kv::import_legacy(&db, LegacySource::Server, vec![input.clone()]).is_err());
    assert!(!kv::imported(&db, LegacySource::Server).expect("marker"));
    assert_eq!(count(&db).expect("rollback"), 0);
    conn.execute_batch("DROP TRIGGER fail_quote;")
        .expect("repair");
    kv::import_legacy(&db, LegacySource::Server, vec![input]).expect("retry");
    assert_eq!(count(&db).expect("all"), 2);
}

#[test]
fn assigns_stable_identity_and_prevents_stale_writes_between_clients() {
    let (_dir, db) = database();
    let first = save(&db, quote()).expect("new quote");
    assert_eq!(first.id.len(), 32);
    assert!(first.created_at_ms > 0);
    assert_eq!(first.updated_at_ms, first.created_at_ms);
    let other = save(&db, quote()).expect("another quote");
    assert_ne!(other.id, first.id);
    assert_eq!(count(&db).expect("count"), 2);
    evict_path(&db);
    assert_eq!(get(&db, &first.id).expect("reopen"), first);
    let mut changed = first.clone();
    changed.style = QuoteStyle::Forest;
    changed.text = "New text".into();
    let edited = save(&db, changed).expect("edit");
    assert_eq!(edited.id, first.id);
    assert_eq!(edited.created_at_ms, first.created_at_ms);
    assert!(edited.updated_at_ms > first.updated_at_ms);
    assert!(save(&db, first.clone()).is_err());
    assert!(delete(&db, &first.id, first.updated_at_ms).is_err());
    assert_eq!(get(&db, &edited.id).expect("newest"), edited);
    delete(&db, &edited.id, edited.updated_at_ms).expect("delete");
    assert!(get(&db, &first.id).is_err());
    assert!(save(&db, edited).is_err());
    assert_eq!(list(&db, None).expect("other remains"), [other]);
}

#[test]
fn validates_identity_utf16_lengths_and_timestamp_bounds() {
    let mut valid = quote();
    valid.id = "🛥".repeat(64);
    valid.text = "🛥".repeat(500);
    valid.book_title = "🛥".repeat(100);
    valid.validate().expect("Dart UTF16 limits");
    for bad in [
        QuoteRecord {
            text: "🛥".repeat(501),
            ..valid.clone()
        },
        QuoteRecord {
            id: "🛥".repeat(65),
            ..valid.clone()
        },
        QuoteRecord {
            text: "\t\n".into(),
            ..valid.clone()
        },
        QuoteRecord {
            book_title: " ".into(),
            ..valid.clone()
        },
        QuoteRecord {
            book_title: "🛥".repeat(101),
            ..valid.clone()
        },
        QuoteRecord {
            author: "x".repeat(201),
            ..valid.clone()
        },
        QuoteRecord {
            chapter_title: "x".repeat(201),
            ..valid.clone()
        },
        QuoteRecord {
            author: "x\0".into(),
            ..valid.clone()
        },
        QuoteRecord {
            created_at_ms: -1,
            ..valid.clone()
        },
        QuoteRecord {
            updated_at_ms: 9_007_199_254_740_992,
            ..valid.clone()
        },
        QuoteRecord {
            created_at_ms: 10,
            updated_at_ms: 9,
            ..valid.clone()
        },
    ] {
        assert!(bad.validate().is_err());
    }
    assert_eq!(MAX_QUOTES, 500);
    let (_dir, db) = database();
    assert!(save(&db, valid).is_err());
    assert!(
        save(
            &db,
            QuoteRecord {
                created_at_ms: 1,
                ..quote()
            }
        )
        .is_err()
    );
}

#[test]
fn quotes_remain_after_removing_the_book() {
    let (dir, db) = database();
    let path = dir.path().join("Harbor.txt");
    std::fs::write(&path, "Chapter 1\nThrough the mist").expect("book");
    let book = api::import_file(db.clone(), path.display().to_string()).expect("import");
    let saved = save(&db, quote()).expect("quote");
    api::remove_book(db.clone(), book.id).expect("delete book");
    assert_eq!(list(&db, None).expect("book-independent"), [saved]);
}

#[test]
fn searches_text_book_title_and_author_with_unicode_case_and_literal_punctuation() {
    let (_dir, db) = database();
    let first = save(
        &db,
        QuoteRecord {
            text: "Été on the river at 80%".into(),
            book_title: "ВОСХОД".into(),
            author: "MÜLLER".into(),
            chapter_title: "Hidden chapter".into(),
            ..quote()
        },
    )
    .expect("first");
    save(&db, quote()).expect("another");
    for query in [" été ", "восход", "müller", "%"] {
        assert_eq!(
            list(&db, Some(query.into())).expect("query"),
            std::slice::from_ref(&first)
        );
    }
    assert!(
        list(&db, Some("hidden chapter".into()))
            .expect("skip chapter title")
            .is_empty()
    );
    assert_eq!(list(&db, Some("  ".into())).expect("blank").len(), 2);
}

#[test]
fn trims_editor_fields_before_validation_on_both_create_and_edit() {
    let (_dir, db) = database();
    let created = save(
        &db,
        QuoteRecord {
            text: format!(" \t{}\r\n", "海".repeat(1000)),
            book_title: "\u{feff} Harbor \u{feff}".into(),
            author: "  M. Vale \n".into(),
            chapter_title: "   ".into(),
            ..quote()
        },
    )
    .expect("valid after trimming");
    assert_eq!(created.text, "海".repeat(1000));
    assert_eq!(created.book_title, "Harbor");
    assert_eq!(created.author, "M. Vale");
    assert_eq!(created.chapter_title, "");
    let changed = save(
        &db,
        QuoteRecord {
            text: " \n First line\nSecond line \n ".into(),
            chapter_title: "\tChapter 1 \n".into(),
            ..created
        },
    )
    .expect("edit");
    assert_eq!(changed.text, "First line\nSecond line");
    assert_eq!(changed.chapter_title, "Chapter 1");
    assert_eq!(get(&db, &changed.id).expect("stored"), changed);
}

#[test]
fn concurrent_edits_allow_one_winner_even_if_the_device_clock_moves_back() {
    let (_dir, db) = database();
    let future = 8_000_000_000_000_000;
    let input = snapshot(vec![legacy("q1", future)]);
    kv::import_legacy(&db, LegacySource::Native, vec![input]).expect("future timestamp");
    let original = get(&db, "q1").expect("quote");
    let barrier = std::sync::Barrier::new(2);
    let edit = |text: &str| {
        let mut changed = original.clone();
        changed.text = text.into();
        barrier.wait();
        save(&db, changed)
    };
    let results = std::thread::scope(|scope| {
        let first = scope.spawn(|| edit("Native"));
        let second = scope.spawn(|| edit("Web"));
        [first.join().expect("native"), second.join().expect("web")]
    });
    let mut saved = results.into_iter().flatten();
    let winner = saved.next().expect("at least one writer");
    assert!(saved.next().is_none());
    assert_eq!(winner.created_at_ms, future);
    assert_eq!(winner.updated_at_ms, future + 1);
    assert_eq!(get(&db, "q1").expect("winner"), winner);
}

#[test]
fn exports_escape_untrusted_markup_and_wrap_every_grapheme_and_credit() {
    let (_dir, db) = database();
    let mut draft = quote();
    draft.text = format!(
        "کتاب\n{}{}\r\n<script> & [x](y)\nFinal",
        "届".repeat(610),
        "🌍".repeat(100)
    );
    draft.author = "Author *[a]*".into();
    draft.book_title = format!("{}See you", "A".repeat(175));
    draft.chapter_title = "Over the horizon".into();
    let saved = save(&db, draft).expect("card");
    let card = api::quote_exports(
        db.clone(),
        saved.id.clone(),
        saved.updated_at_ms,
        0xff0d2538,
        0xffe6f4fa,
        0xff64b5f6,
    )
    .expect("exports");
    assert!(card.plain.contains("<script> & [x](y)"));
    assert!(card.markdown.contains(r"&lt;script&gt; &amp; \[x\](y)"));
    assert!(card.markdown.contains(r"Author \*\[a\]\*"));
    assert!(card.markdown.lines().all(|line| line.starts_with('>')));
    let xml = roxmltree::Document::parse(&card.svg).expect("XML");
    let text: String = xml
        .descendants()
        .filter(|n| n.is_text())
        .filter_map(|n| n.text())
        .collect();
    assert!(text.contains("Final") && text.contains("<script> & [x](y)"));
    assert_eq!(text.matches('届').count(), 610);
    assert_eq!(text.matches('🌍').count(), 100);
    assert!(text.contains("See you") && text.contains("Over the horizon"));
    assert!(!xml.descendants().any(|n| n.has_tag_name("script")));
    assert!(card.svg.contains(r#"direction="rtl""#));
    assert!(api::quote_exports(db, saved.id, saved.updated_at_ms - 1, 0, 0, 0).is_err());
}
