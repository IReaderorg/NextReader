use super::{INVALID, STALE, STORAGE, all_preview, cleanup, clear_all, preview};
use crate::{
    api,
    data::{downloads, health, linked},
    domain::{
        Chapter,
        linked::{LinkedChapter, LinkedDetails, link_book},
    },
};
use rusqlite::Connection;

fn add(db: &str, name: &str) -> u32 {
    let url = format!("https://books.example/{name}");
    let book = link_book(
        &mut linked::open(db).expect("open"),
        LinkedDetails {
            source_id: "synthetic.external".into(),
            book_url: url.clone(),
            title: name.into(),
            author: "Fixture".into(),
            synopsis: String::new(),
            genres: None,
            publication_status: None,
            chapters: (0..7)
                .map(|i| LinkedChapter {
                    title: format!("Chapter {i}"),
                    url: format!("{url}/{i}"),
                    uploaded_at_ms: None,
                })
                .collect(),
        },
    )
    .expect("link")
    .id;
    let conn = Connection::open(db).expect("fixture");
    conn.execute(
        "UPDATE chapters SET available=1,body='sample text',was_read=(ordinal=0),bookmarked=(ordinal=2)
         WHERE book_id=?", [book],
    ).expect("copies");
    // Writing a chapter completes pending work. Reserve the existing copy
    // for repair only after its body and availability are in place.
    let token = health::scan(db, book, 0)
        .expect("inspect offline copies")
        .issues
        .into_iter()
        .find(|issue| issue.index == 5)
        .and_then(|issue| issue.repair_token)
        .expect("repairable chapter");
    downloads::repair(db, book, vec![5], vec![token]).expect("pending repair");
    conn.execute(
        "UPDATE books SET chapter=3,progress=0.25,last_read=20 WHERE id=?",
        [book],
    )
    .expect("reading position");
    conn.execute(
        "INSERT INTO annotations(book_id,ordinal,start_utf16,end_utf16,quote,note,color,body_hash,prefix,suffix)
         VALUES(?,4,0,6,'sample','keep',0,zeroblob(32),'',' text')", [book],
    ).expect("annotation");
    conn.execute(
        "DELETE FROM linked_chapters WHERE book_id=? AND ordinal=6",
        [book],
    )
    .expect("unmapped original");
    book
}

fn available(conn: &Connection, book: u32) -> Vec<u32> {
    let mut query = conn.prepare(
        "SELECT ordinal FROM chapters WHERE book_id=? AND available=1 AND body='sample text' ORDER BY ordinal",
    ).expect("copies");
    query
        .query_map([book], |row| row.get(0))
        .expect("rows")
        .collect::<Result<_, _>>()
        .expect("ordinals")
}

#[test]
fn bulk_removal_requires_its_own_preview_and_preserves_protected_copies() {
    let root = tempfile::tempdir().expect("fixture");
    let db = root.path().join("library.db").display().to_string();
    let first = add(&db, "first");
    let second = add(&db, "second");
    let mixed = add(&db, "mixed");
    let local = api::save_book(
        db.clone(),
        "Local".into(),
        "Fixture".into(),
        vec![Chapter {
            title: "Opening".into(),
            text: "sample text".into(),
        }],
    )
    .expect("local")
    .id;
    let conn = Connection::open(&db).expect("fixture");
    conn.execute("UPDATE books SET link_revision=1 WHERE id=?", [mixed])
        .expect("mixed edition");
    assert!(matches!(preview(&db, None, false), Err(e) if e == INVALID));
    let review = all_preview(&db).expect("review");
    assert_eq!((review.books, review.chapters), (2, 4));
    assert_eq!(
        cleanup(&db, None, false, &review.preview_id)
            .expect_err("reject invalid request to clean downloads"),
        INVALID
    );
    let read = preview(&db, None, true).expect("read only");
    assert_eq!(
        clear_all(&db, &read.preview_id)
            .expect_err("reject invalid request to remove eligible downloads"),
        STALE
    );
    assert_eq!(clear_all(&db, &review.preview_id).expect("confirmed"), 4);
    assert_eq!(
        clear_all(&db, &review.preview_id)
            .expect_err("reject invalid request to remove eligible downloads"),
        STALE
    );
    for book in [first, second] {
        assert_eq!(available(&conn, book), vec![2, 3, 4, 5, 6]);
        let progress: (u32, f64) = conn
            .query_row(
                "SELECT chapter,progress FROM books WHERE id=?",
                [book],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .expect("progress");
        assert_eq!(progress, (3, 0.25));
    }
    assert_eq!(available(&conn, mixed), vec![0, 1, 2, 3, 4, 5, 6]);
    assert_eq!(available(&conn, local), vec![0]);
    assert_eq!(all_preview(&db).expect("empty").chapters, 0);
}

#[test]
fn new_bookmark_invalidates_approval_and_a_late_write_failure_rolls_back() {
    let root = tempfile::tempdir().expect("fixture");
    let db = root.path().join("library.db").display().to_string();
    let first = add(&db, "first");
    let second = add(&db, "second");
    let conn = Connection::open(&db).expect("fixture");
    let original = all_preview(&db).expect("initial");
    conn.execute(
        "UPDATE chapters SET bookmarked=1 WHERE book_id=? AND ordinal=1",
        [first],
    )
    .expect("new bookmark");
    assert_eq!(
        clear_all(&db, &original.preview_id)
            .expect_err("reject invalid request to remove eligible downloads"),
        STALE
    );
    let changed = all_preview(&db).expect("updated");
    assert_eq!(changed.chapters, 3);
    conn.execute_batch(&format!(
        "CREATE TRIGGER stop_cleanup BEFORE UPDATE OF available ON chapters
         WHEN NEW.book_id={second} BEGIN SELECT RAISE(ABORT,'fixture'); END;"
    ))
    .expect("fail second book");
    assert_eq!(
        clear_all(&db, &changed.preview_id)
            .expect_err("reject invalid request to remove eligible downloads"),
        STORAGE
    );
    for book in [first, second] {
        assert_eq!(available(&conn, book), vec![0, 1, 2, 3, 4, 5, 6]);
    }
    conn.execute_batch("DROP TRIGGER stop_cleanup")
        .expect("allow retry");
    assert_eq!(clear_all(&db, &changed.preview_id).expect("retry"), 3);
    assert_eq!(available(&conn, first), vec![1, 2, 3, 4, 5, 6]);
}
