use super::{MAGIC, encode_frames, export, fixture, restore, seed};
use nextreader_engine::{api, data::quotes, domain::statistics::ReadingSession};
use prost::Message;
use rusqlite::Connection;

// Exercise the portable contract independently of the production encoder.
#[derive(Message)]
struct Header {
    #[prost(uint32, tag = "6")]
    quotes: u32,
}

#[derive(Message)]
struct Card {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(string, tag = "2")]
    text: String,
    #[prost(string, tag = "3")]
    book_title: String,
    #[prost(string, tag = "4")]
    author: String,
    #[prost(string, tag = "5")]
    chapter_title: String,
    #[prost(string, tag = "6")]
    style: String,
    #[prost(int64, tag = "7")]
    created_at_ms: i64,
    #[prost(int64, tag = "8")]
    updated_at_ms: i64,
}

fn card(id: &str, text: &str, updated_at_ms: i64) -> Card {
    Card {
        id: id.into(),
        text: text.into(),
        book_title: "Sea 🌊".into(),
        author: "E. Rivers".into(),
        chapter_title: "Dawn".into(),
        style: "midnight".into(),
        created_at_ms: 10,
        updated_at_ms,
    }
}

fn frame(value: &impl Message) -> Vec<u8> {
    let mut bytes = (value.encoded_len() as u32).to_le_bytes().to_vec();
    bytes.extend(value.encode_to_vec());
    bytes
}

fn v8(raw: &[u8]) -> Vec<u8> {
    let mut archive = encode_frames(raw);
    archive[MAGIC.len() - 1] = 8;
    archive
}

fn archive(cards: &[Card]) -> Vec<u8> {
    let mut bytes = frame(&Header {
        quotes: cards.len() as u32,
    });
    for item in cards {
        bytes.extend(frame(item));
    }
    v8(&bytes)
}

#[test]
fn preview_accepts_quote_cards_without_library_books_or_chapters() {
    let (_tmp, _, path, target) = fixture();
    let bytes = archive(&[card("q-1", "The tide returns.", 11)]);
    std::fs::write(&path, bytes).expect("quote-only archive");
    let report = restore(&target, &path, false).expect("preview quote-only backup");
    assert_eq!((report.added, report.duplicates), (0, 0));
    assert_eq!(report.quotes, 1);
    assert!(!std::path::Path::new(&target).exists());
}

#[test]
fn quote_only_round_trip_retains_independent_metadata_styles_and_stable_ids() {
    let (_tmp, db, path, target) = fixture();
    let cards = ["paper", "midnight", "sepia", "ocean", "forest"].map(|style| Card {
        style: style.into(),
        ..card(style, "Morning light.\n海 🌊", 1_700_000_000_123)
    });
    std::fs::write(&path, archive(&cards)).expect("cards");
    restore(&db, &path, true).expect("seed cards");
    let bytes = export(&db).expect("export");
    assert_eq!(bytes[MAGIC.len() - 1], 8);
    std::fs::write(&path, bytes).expect("archive");
    for _ in 0..2 {
        let report = restore(&target, &path, true).expect("restore");
        assert_eq!((report.added, report.duplicates, report.quotes), (0, 0, 5));
        assert!(api::list_books(target.clone()).expect("library").is_empty());
        assert_eq!(quotes::count(&target).expect("cards"), 5);
    }
    let conn = Connection::open(&target).expect("target");
    let retired: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM feature_imports WHERE name='reading.quotes.v1')",
            [],
            |row| row.get(0),
        )
        .expect("legacy key retired");
    assert!(retired);
    for entry in cards {
        let saved = quotes::get(&target, &entry.id).expect("quote");
        assert_eq!(saved.style.key(), entry.style);
        assert_eq!(saved.id, entry.id);
        assert_eq!(saved.text, entry.text);
        assert_eq!(saved.book_title, entry.book_title);
        assert_eq!(saved.author, entry.author);
        assert_eq!(saved.chapter_title, entry.chapter_title);
        assert_eq!(saved.created_at_ms, entry.created_at_ms);
        assert_eq!(saved.updated_at_ms, entry.updated_at_ms);
        quotes::delete(&target, &saved.id, saved.updated_at_ms).expect("delete");
    }
    assert_eq!(export(&target).expect("empty library")[MAGIC.len() - 1], 1);
}

#[test]
fn cards_after_statistics_roll_back_with_library_and_only_newer_edits_win() {
    let (_tmp, db, path, target) = fixture();
    let id = seed(&db, "An unrelated book.");
    api::record_reading(
        db.clone(),
        ReadingSession {
            local_hour: None,
            session_id: "reading-session-001".into(),
            book_id: id,
            index: 0,
            day: 19_723,
            elapsed_ms: 60_000,
            progress: 0.3,
            listening: false,
        },
    )
    .expect("session");
    assert_eq!(export(&db).expect("reading only")[MAGIC.len() - 1], 5);
    std::fs::write(
        &path,
        archive(&[
            card("older", "Imported newer edit", 20),
            card("equal", "Incoming tie", 20),
            card("newer", "Stale", 20),
            card("new", "New card", 20),
        ]),
    )
    .expect("archive");
    restore(&db, &path, true).expect("seed source");
    std::fs::write(
        &path,
        archive(&[
            card("older", "Original", 19),
            card("equal", "Local tie", 20),
            card("newer", "Local edit", 21),
        ]),
    )
    .expect("archive");
    restore(&target, &path, true).expect("seed destination");
    std::fs::write(&path, export(&db).expect("mixed snapshot")).expect("write");
    let conn = Connection::open(&target).expect("open");
    let sessions = || {
        conn.query_row("SELECT count(*) FROM reading_sessions", [], |r| {
            r.get::<_, u32>(0)
        })
        .expect("session count")
    };
    let text = |id| quotes::get(&target, id).expect("card").text;
    conn.execute_batch(
        "CREATE TRIGGER stop_quotes BEFORE INSERT ON saved_quotes
        WHEN NEW.id='new' BEGIN SELECT RAISE(ABORT, 'stop'); END;",
    )
    .expect("interrupt");
    assert_eq!(restore(&target, &path, false).expect("preview").quotes, 4);
    assert!(restore(&target, &path, true).is_err());
    assert_eq!(sessions(), 0);
    assert_eq!(text("older"), "Original");
    assert!(api::list_books(target.clone()).expect("shelf").is_empty());
    conn.execute_batch("DROP TRIGGER stop_quotes")
        .expect("retry");
    for _ in 0..2 {
        assert_eq!(restore(&target, &path, true).expect("replay").quotes, 4);
        assert_eq!(sessions(), 1);
        assert_eq!(api::list_books(target.clone()).expect("shelf").len(), 1);
        assert_eq!(text("older"), "Imported newer edit");
        assert_eq!(text("newer"), "Local edit");
        assert_eq!(text("equal"), "Local tie");
        assert_eq!(text("new"), "New card");
    }
}

#[test]
fn capacity_applies_to_distinct_ids_and_does_not_block_updates_at_the_limit() {
    let (tmp, _, path, target) = fixture();
    let cards: Vec<_> = (0..499)
        .map(|n| card(&format!("q-{n}"), "Original", 12))
        .collect();
    std::fs::write(&path, archive(&cards)).expect("existing collection");
    restore(&target, &path, true).expect("seed collection");
    std::fs::write(
        &path,
        archive(&[card("q-0", "Changed", 13), card("extra", "Overflow", 13)]),
    )
    .expect("pending import");
    assert_eq!(restore(&target, &path, false).expect("one slot").quotes, 2);
    // The preview cannot reserve the last slot. An intervening write must
    // cause the whole pending transaction to fail, including its earlier edit.
    let competing = tmp.path().join("other.nrb").display().to_string();
    std::fs::write(&competing, archive(&[card("last", "Final slot", 12)])).expect("other archive");
    restore(&target, &competing, true).expect("fill last slot");
    for apply in [false, true] {
        assert!(restore(&target, &path, apply).is_err());
        assert_eq!(
            quotes::get(&target, "q-0").expect("preserved").text,
            "Original"
        );
        assert_eq!(quotes::count(&target).expect("full"), 500);
    }
    std::fs::write(&path, archive(&[card("q-0", "Changed", 13)])).expect("only edit");
    for apply in [false, true] {
        assert_eq!(restore(&target, &path, apply).expect("replace").quotes, 1);
    }
    assert_eq!(
        quotes::get(&target, "q-0").expect("changed").text,
        "Changed"
    );
}

#[test]
fn malformed_cards_fail_before_opening_the_destination() {
    let (_tmp, _, path, target) = fixture();
    let good = || card("q-1", "Hello", 20);
    let mut wrong = archive(&[good()]);
    wrong[MAGIC.len() - 1] = 7;
    let mut large = frame(&Header { quotes: 1 });
    large.extend((8193u32).to_le_bytes());
    for (case, bytes) in [
        ("wrong version", wrong),
        ("unnecessary v8", archive(&[])),
        ("missing card", v8(&frame(&Header { quotes: 1 }))),
        ("excess count", v8(&frame(&Header { quotes: 501 }))),
        ("excess bytes", v8(&large)),
        (
            "duplicate ID",
            archive(&[good(), card("q-1", "Different", 21)]),
        ),
        ("empty ID", archive(&[card("", "Hello", 20)])),
        ("empty text", archive(&[card("q", " ", 20)])),
        (
            "invalid style",
            archive(&[Card {
                style: "unsupported".into(),
                ..good()
            }]),
        ),
        (
            "broken metadata",
            archive(&[Card {
                author: "a\0b".into(),
                ..good()
            }]),
        ),
        (
            "oversize text",
            archive(&[Card {
                text: "🌊".repeat(501),
                ..good()
            }]),
        ),
        (
            "negative time",
            archive(&[Card {
                created_at_ms: -1,
                ..good()
            }]),
        ),
        ("reversed times", archive(&[card("q", "Hello", 9)])),
        (
            "unsafe time",
            archive(&[card("q", "Hello", 9_007_199_254_740_992)]),
        ),
    ] {
        std::fs::write(&path, bytes).expect("archive");
        for apply in [false, true] {
            let error = restore(&target, &path, apply).expect_err(case);
            if case.starts_with("excess") {
                assert!(error.contains("limits"));
            }
            assert!(!std::path::Path::new(&target).exists());
        }
    }
}
