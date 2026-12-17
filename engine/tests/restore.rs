use nextreader_engine::{api, data::restore::restore};
use prost::Message;
use rusqlite::Connection;

#[derive(Message)]
struct Backup {
    #[prost(message, repeated, tag = "3")]
    books: Vec<Book>,
    #[prost(message, repeated, tag = "4")]
    categories: Vec<Category>,
    #[prost(message, repeated, tag = "6")]
    histories: Vec<History>,
}

#[derive(Message)]
struct Book {
    #[prost(int64, tag = "1")]
    source_id: i64,
    #[prost(string, tag = "2")]
    key: String,
    #[prost(string, tag = "3")]
    title: String,
    #[prost(string, tag = "4")]
    author: String,
    #[prost(string, tag = "8")]
    cover: String,
    #[prost(message, repeated, tag = "15")]
    chapters: Vec<Chapter>,
    #[prost(int64, repeated, packed = "false", tag = "16")]
    categories: Vec<i64>,
}

#[derive(Message)]
struct Chapter {
    #[prost(string, tag = "1")]
    key: String,
    #[prost(string, tag = "2")]
    title: String,
    #[prost(bool, tag = "4")]
    read: bool,
    #[prost(bool, tag = "5")]
    bookmark: bool,
    #[prost(string, tag = "10")]
    content: String,
    #[prost(int64, tag = "12")]
    page: i64,
}

#[derive(Message)]
struct Category {
    #[prost(string, tag = "1")]
    name: String,
    #[prost(int64, tag = "2")]
    order: i64,
}

#[derive(Message)]
struct History {
    #[prost(string, tag = "1")]
    key: String,
    #[prost(int64, tag = "2")]
    source: i64,
    #[prost(string, tag = "3")]
    chapter_key: String,
    #[prost(int64, tag = "4")]
    last_read: i64,
    #[prost(float, tag = "6")]
    progress: f32,
}

fn book(key: &str) -> Book {
    Book {
        source_id: -21,
        key: key.into(),
        title: "The Harbour".into(),
        author: "E. Rivers".into(),
        cover: "https://example.invalid/art.png".into(),
        chapters: vec![
            Chapter {
                key: "/one".into(),
                title: "One".into(),
                read: true,
                ..Default::default()
            },
            Chapter {
                key: "/two".into(),
                title: "Two".into(),
                content: r#"[{"type":"ireader.core.source.model.Text","text":"From the sea."}]"#
                    .into(),
                bookmark: true,
                page: 4,
                ..Default::default()
            },
        ],
        categories: vec![17],
    }
}

fn fixture(books: Vec<Book>) -> (tempfile::TempDir, String, String) {
    let tmp = tempfile::tempdir().expect("app directory");
    let db = tmp.path().join("library.db").display().to_string();
    let path = tmp.path().join("backup.gz").display().to_string();
    let backup = Backup {
        books,
        categories: vec![Category {
            name: "Adventure".into(),
            order: 17,
        }],
        histories: vec![History {
            source: -21,
            key: "/harbour".into(),
            chapter_key: "/two".into(),
            last_read: 1_700_000_000_000,
            progress: 0.625,
        }],
    };
    std::fs::write(&path, backup.encode_to_vec()).expect("synthetic import file");
    (tmp, db, path)
}

#[test]
fn dry_run_reports_impact_without_creating_or_mutating_a_database() {
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    let report = restore(&db, &path, false).expect("preview");
    assert_eq!(
        (report.added, report.duplicates, report.unavailable),
        (1, 0, 1)
    );
    assert!(!std::path::Path::new(&db).exists());
    assert!(
        report
            .warnings
            .iter()
            .any(|warning| warning.contains("offline"))
    );
    assert!(api::list_books(db.clone()).expect("initialize").is_empty());
    let schema = |db: &str| {
        Connection::open(db)
            .expect("open")
            .query_row("SELECT count(*) FROM sqlite_schema", [], |row| {
                row.get::<_, i64>(0)
            })
            .expect("schema rows")
    };
    let before = schema(&db);
    restore(&db, &path, false).expect("existing preview");
    assert_eq!(schema(&db), before);
    assert!(api::list_books(db).expect("shelf").is_empty());
}

#[test]
fn applies_text_history_categories_and_source_keys_and_keeps_newer_changes() {
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    let report = restore(&db, &path, true).expect("apply");
    assert_eq!(
        (report.added, report.duplicates, report.unavailable),
        (1, 0, 1)
    );
    let restored = api::list_books(db.clone()).expect("shelf");
    assert_eq!(restored.len(), 1);
    let book = &restored[0];
    assert!(book.favorite);
    assert_eq!(book.chapter, 1);
    assert_eq!(book.progress, 0.625);
    assert_eq!(book.last_read, 1_700_000_000.0);
    assert_eq!(
        api::read_chapter(db.clone(), book.id, 1)
            .expect("offline")
            .text,
        "From the sea."
    );
    assert!(api::contents(db.clone(), book.id).expect("chapter list")[1].bookmarked);
    let conn = Connection::open(&db).expect("inspect");
    let missing: (bool, bool, String) = conn
        .query_row(
            "SELECT available, was_read, body FROM chapters WHERE book_id=? AND ordinal=0",
            [book.id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .expect("chapter metadata");
    assert_eq!(missing, (false, true, String::new()));
    let source:(i64,String,String,i64)=conn.query_row("SELECT source_id,book_key,chapter_key,last_page_read FROM legacy_books JOIN legacy_chapters USING(book_id) WHERE ordinal=1",[],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?))).expect("legacy keys");
    assert_eq!(source, (-21, "/harbour".into(), "/two".into(), 4));
    let category:String=conn.query_row("SELECT name FROM membership JOIN categories ON category_id=categories.id WHERE book_id=?",[book.id],|r|r.get(0)).expect("category");
    assert_eq!(category, "Adventure");
    api::set_position(db.clone(), book.id, 1, 0.875).expect("advance");
    api::bookmark(db.clone(), book.id, 1, false).expect("clear bookmark");
    for apply in [false, true] {
        let duplicate = restore(&db, &path, apply).expect("reimport");
        assert_eq!(
            (duplicate.added, duplicate.duplicates, duplicate.unavailable),
            (0, 1, 0)
        );
    }
    let records = api::list_books(db.clone()).expect("shelf");
    assert_eq!(records.len(), 1);
    assert_eq!(records[0].progress, 0.875);
    assert!(!api::contents(db, book.id).expect("chapters")[1].bookmarked);
}

#[test]
fn aborting_a_late_chapter_rolls_back_the_entire_restore_and_all_metadata() {
    let mut second = book("/other");
    second.chapters[1].title = "Interrupt".into();
    let (_tmp, db, path) = fixture(vec![book("/harbour"), second]);
    let before = api::save_book(
        db.clone(),
        "Already here".into(),
        "A".into(),
        vec![nextreader_engine::domain::Chapter {
            title: "Initial".into(),
            text: "Existing content.".into(),
        }],
    )
    .expect("seed");
    let conn = Connection::open(&db).expect("open");
    conn.execute_batch(
        "CREATE TRIGGER fail_import BEFORE INSERT ON chapters
        WHEN NEW.title='Interrupt' BEGIN SELECT RAISE(ABORT, 'injected failure'); END;",
    )
    .expect("install failure");
    assert!(restore(&db, &path, true).is_err());
    let books = api::list_books(db.clone()).expect("existing library");
    assert_eq!(books.len(), 1);
    assert_eq!(books[0].id, before.id);
    assert_eq!(
        api::read_chapter(db.clone(), before.id, 0)
            .expect("still available")
            .text,
        "Existing content."
    );
    for query in [
        "SELECT count(*) FROM categories",
        "SELECT count(*) FROM membership",
        "SELECT count(*) FROM sqlite_schema WHERE name LIKE 'legacy_%'",
    ] {
        assert_eq!(
            conn.query_row(query, [], |row| row.get::<_, i64>(0))
                .expect("no residue"),
            0
        );
    }
    conn.execute_batch("DROP TRIGGER fail_import")
        .expect("clear failure");
    assert_eq!(restore(&db, &path, true).expect("retry").added, 2);
}

#[test]
fn two_writers_recheck_identity_under_the_same_lock() {
    use std::sync::Barrier;
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    api::list_books(db.clone()).expect("initialize");
    let barrier = Barrier::new(2);
    let (first, second) = std::thread::scope(|scope| {
        let run = || {
            barrier.wait();
            restore(&db, &path, true).expect("concurrent restore")
        };
        let a = scope.spawn(run);
        let b = scope.spawn(run);
        (a.join().expect("worker A"), b.join().expect("worker B"))
    });
    assert_eq!(first.added + second.added, 1);
    assert_eq!(first.duplicates + second.duplicates, 1);
    assert_eq!(api::list_books(db).expect("read").len(), 1);
}

#[test]
fn staged_metadata_never_creates_a_fake_chapter_and_later_accepts_content() {
    let mut empty = book("/harbour");
    empty.chapters.clear();
    let (_tmp, db, path) = fixture(vec![empty]);
    let pending = restore(&db, &path, true).expect("stage unavailable book");
    assert_eq!(pending.added, 0);
    assert!(pending.warnings.iter().any(|w| w.contains("metadata only")));
    assert!(api::list_books(db.clone()).expect("empty shelf").is_empty());
    assert_eq!(restore(&db, &path, true).expect("repeat").duplicates, 1);
    let (_other, _, full) = fixture(vec![book("/harbour")]);
    assert_eq!(restore(&db, &full, true).expect("promote").added, 1);
    assert_eq!(api::list_books(db.clone()).expect("full shelf").len(), 1);
    assert_eq!(restore(&db, &full, true).expect("again").duplicates, 1);
}
