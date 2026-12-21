use super::*;
use crate::{
    data::linked,
    domain::{
        linked::{LinkedChapter, LinkedDetails, link_book},
        migration::refresh_linked_book_counted,
    },
};
use rusqlite::{Connection, params};

fn chapter(key: &str, title: &str) -> LinkedChapter {
    LinkedChapter {
        uploaded_at_ms: None,
        title: title.into(),
        url: format!("https://books.example/chapter/{key}"),
    }
}

fn original() -> LinkedDetails {
    LinkedDetails {
        genres: None,
        publication_status: None,
        source_id: "org.nextreader.testsource".into(),
        book_url: "https://books.example/story".into(),
        title: "Original".into(),
        author: "Author".into(),
        synopsis: "Description".into(),
        chapters: vec![chapter("one", "First"), chapter("two", "Second")],
    }
}

struct Fixture {
    _root: tempfile::TempDir,
    db: String,
    id: u32,
}

impl Fixture {
    fn new() -> Self {
        let root = tempfile::tempdir().expect("private store");
        let db = root.path().join("library.db").display().to_string();
        let id = link_book(&mut linked::open(&db).expect("library"), original())
            .expect("link")
            .id;
        Self {
            _root: root,
            db,
            id,
        }
    }
    fn connection(&self) -> Connection {
        let conn = Connection::open(&self.db).expect("fixture");
        conn.execute_batch("PRAGMA foreign_keys=ON").expect("keys");
        conn
    }
    fn review(&self) -> (RefreshTarget, [u8; 32]) {
        snapshot(&self.db, self.id).expect("review")
    }
    fn read_and_mark(&self) {
        let conn = self.connection();
        conn.execute("UPDATE books SET chapter=0,progress=0.6,last_read=12,favorite=1,cover=X'0102' WHERE id=?",[self.id]).expect("reading");
        conn.execute("UPDATE chapters SET bookmarked=1,was_read=1,body='Offline chapter',available=1 WHERE book_id=? AND ordinal=0",[self.id]).expect("download");
        conn.execute("INSERT INTO annotations(book_id,ordinal,start_utf16,end_utf16,quote,note,color,body_hash,prefix,suffix) VALUES(?,0,0,7,'Offline','Note',1,?,'',' chapter')",params![self.id,&sha2::Sha256::digest(b"Offline chapter")[..]]).expect("mark");
    }
    fn preserved(&self) {
        let kept=self.connection().query_row(
            "SELECT count(*) FROM books b JOIN chapters c ON b.id=c.book_id
            JOIN annotations a USING(book_id,ordinal) JOIN linked_chapters l USING(book_id,ordinal)
            WHERE b.id=? AND b.chapter=0 AND b.progress=0.6 AND b.last_read=12 AND b.favorite AND b.cover=X'0102'
                AND c.ordinal=0 AND c.bookmarked AND c.was_read AND c.available AND c.body='Offline chapter'
                AND c.title='First' AND a.note='Note' AND l.chapter_url='https://books.example/chapter/one'",
            [self.id],|r|r.get::<_,u32>(0)
        ).expect("read state");
        assert_eq!(kept, 1);
    }
    fn metadata(&self) -> (String, String, String) {
        self.connection().query_row(
            "SELECT title,author,synopsis FROM books b JOIN linked_books l ON b.id=l.book_id WHERE b.id=?",
            [self.id],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?))
        ).expect("metadata")
    }
}

#[test]
fn details_change_only_present_fields_and_keep_reading_and_chapter_data() {
    let lib = Fixture::new();
    let (target, token) = lib.review();
    lib.read_and_mark();
    assert_eq!(lib.review().1, token, "reading does not alter review");
    lib.connection().execute_batch("CREATE TRIGGER forbid_chapter_edit BEFORE UPDATE ON chapters BEGIN SELECT RAISE(ABORT,'chapter edit'); END;").expect("protect");
    let result =
        details(&lib.db, &target, &token, "Updated", None, Some("  "), None).expect("title only");
    assert_eq!((result.added, result.book.chapter_count), (0, 2));
    assert_eq!(
        lib.metadata(),
        ("Updated".into(), "Author".into(), "Description".into())
    );
    lib.preserved();
    let (target, token) = lib.review();
    details(
        &lib.db,
        &target,
        &token,
        "Updated",
        Some("New author"),
        Some("New description"),
        Some(2),
    )
    .expect("remaining fields");
    assert_eq!(
        lib.connection()
            .query_row("SELECT publication_status FROM books", [], |row| row
                .get::<_, u32>(0))
            .expect("read the reviewed publication status"),
        2
    );
    assert_eq!(
        lib.metadata(),
        (
            "Updated".into(),
            "New author".into(),
            "New description".into()
        )
    );
    lib.preserved();
}

#[test]
fn omitted_fields_never_receive_an_update_or_bypass_size_checks() {
    let lib = Fixture::new();
    let (target, token) = lib.review();
    let oversized = " ".repeat(4097);
    assert_eq!(
        details(
            &lib.db,
            &target,
            &token,
            "Updated",
            Some(&oversized),
            None,
            None
        )
        .expect_err("oversize"),
        "refresh.invalid"
    );
    lib.connection().execute_batch(
        "CREATE TRIGGER forbid_author BEFORE UPDATE OF author ON books BEGIN SELECT RAISE(ABORT,'author'); END;
         CREATE TRIGGER forbid_synopsis BEFORE UPDATE OF synopsis ON linked_books BEGIN SELECT RAISE(ABORT,'synopsis'); END;"
    ).expect("absent fields are protected");
    details(&lib.db, &target, &token, "Updated", None, Some("\n "), None).expect("title only");
    assert_eq!(
        lib.metadata(),
        ("Updated".into(), "Author".into(), "Description".into())
    );
}

#[test]
fn complete_list_only_appends_new_keys_after_sparse_local_rows() {
    let lib = Fixture::new();
    let conn = lib.connection();
    conn.execute(
        "DELETE FROM linked_chapters WHERE book_id=? AND ordinal=1",
        [lib.id],
    )
    .expect("local-only row");
    conn.execute_batch("CREATE TRIGGER forbid_title BEFORE UPDATE OF title,author ON books BEGIN SELECT RAISE(ABORT,'metadata'); END;
        CREATE TRIGGER forbid_synopsis BEFORE UPDATE ON linked_books BEGIN SELECT RAISE(ABORT,'metadata'); END;
        CREATE TRIGGER forbid_rename BEFORE UPDATE OF title ON chapters BEGIN SELECT RAISE(ABORT,'rename'); END;").expect("guard");
    let (target, token) = lib.review();
    lib.read_and_mark();
    let mut same = chapter("one", "Ignore replacement");
    same.url = "https://BOOKS.example:443/chapter/one".into();
    let incoming = vec![
        chapter("three", "Third"),
        same,
        chapter("four", "Fourth"),
        chapter("three", "Duplicate"),
    ];
    let result = chapters(&lib.db, &target, &token, incoming.clone()).expect("append");
    assert_eq!((result.added, result.book.chapter_count), (2, 4));
    let titles = conn
        .prepare("SELECT title FROM chapters WHERE book_id=? ORDER BY ordinal")
        .expect("query")
        .query_map([lib.id], |r| r.get::<_, String>(0))
        .expect("titles")
        .collect::<Result<Vec<_>, _>>()
        .expect("titles");
    assert_eq!(titles, ["First", "Second", "Third", "Fourth"]);
    assert_eq!(
        lib.metadata(),
        ("Original".into(), "Author".into(), "Description".into())
    );
    lib.preserved();
    assert_eq!(
        chapters(&lib.db, &target, &token, incoming.clone()).expect_err("old approval"),
        "refresh.stale"
    );
    let (target, token) = lib.review();
    assert_eq!(
        chapters(&lib.db, &target, &token, incoming)
            .expect("reviewed repeat")
            .added,
        0
    );
    lib.preserved();
}

#[test]
fn review_rejects_changed_metadata_links_revision_and_same_count_edits() {
    for statement in [
        "UPDATE linked_books SET synopsis='Replacement'",
        "UPDATE books SET author='Different'",
        "UPDATE books SET publication_status=5",
        "UPDATE books SET last_updated=last_updated+1",
        "UPDATE linked_chapters SET chapter_url='https://books.example/revised' WHERE ordinal=1",
        "UPDATE chapters SET title='New heading' WHERE ordinal=1",
        "UPDATE books SET link_revision=link_revision+1",
        "DELETE FROM linked_chapters WHERE ordinal=1",
        "DELETE FROM linked_books",
        "DELETE FROM books",
    ] {
        let lib = Fixture::new();
        let (target, token) = lib.review();
        lib.connection()
            .execute_batch(statement)
            .expect("concurrent change");
        assert_eq!(
            details(&lib.db, &target, &token, "Stale", None, None, None)
                .expect_err("stale details"),
            "refresh.stale"
        );
        assert_eq!(
            chapters(&lib.db, &target, &token, vec![chapter("three", "New")])
                .expect_err("stale list"),
            "refresh.stale"
        );
    }
    let lib = Fixture::new();
    let (mut target, token) = lib.review();
    target.book_url = "https://books.example/other".into();
    assert_eq!(
        details(&lib.db, &target, &token, "Wrong", None, None, None).expect_err("wrong key"),
        "refresh.stale"
    );
}

#[test]
fn malformed_input_has_no_effect_and_a_missing_library_is_never_created() {
    let lib = Fixture::new();
    let (target, token) = lib.review();
    for list in [
        Vec::new(),
        vec![chapter("three", " ")],
        vec![
            chapter("three", "New"),
            LinkedChapter {
                uploaded_at_ms: None,
                title: "Bad".into(),
                url: "https://other.example/chapter/2".into(),
            },
        ],
        vec![chapter("three", "New"); 10_001],
    ] {
        assert_eq!(
            chapters(&lib.db, &target, &token, list).expect_err("invalid list"),
            "refresh.invalid"
        );
    }
    for (title, author, synopsis) in [
        ("", None, None),
        ("Name", Some("X\0"), None),
        ("Name", None, Some("X\0")),
    ] {
        assert_eq!(
            details(&lib.db, &target, &token, title, author, synopsis, None)
                .expect_err("invalid metadata"),
            "refresh.invalid"
        );
    }
    assert_eq!(lib.review(), (target.clone(), token));
    let missing = lib._root.path().join("missing.db");
    let db = missing.to_str().expect("path");
    assert!(snapshot(db, lib.id).is_err());
    assert!(details(db, &target, &token, "Wrong", None, None, None).is_err());
    assert!(!missing.exists());
}

#[test]
fn late_insert_and_synopsis_failures_roll_back_each_action() {
    let lib = Fixture::new();
    let (target, token) = lib.review();
    let conn = lib.connection();
    conn.execute_batch("CREATE TRIGGER stop_append BEFORE INSERT ON linked_chapters WHEN NEW.ordinal=3 BEGIN SELECT RAISE(ABORT,'blocked'); END;
        CREATE TRIGGER stop_synopsis BEFORE UPDATE OF synopsis ON linked_books BEGIN SELECT RAISE(ABORT,'blocked'); END;").expect("fail late");
    assert_eq!(
        chapters(
            &lib.db,
            &target,
            &token,
            vec![chapter("three", "Third"), chapter("four", "Fourth")]
        )
        .expect_err("rollback"),
        "refresh.storage"
    );
    assert_eq!(
        details(
            &lib.db,
            &target,
            &token,
            "Partial",
            Some("Other"),
            Some("Other"),
            Some(3)
        )
        .expect_err("rollback"),
        "refresh.storage"
    );
    assert_eq!(lib.review(), (target, token));
}

#[test]
fn newly_added_exact_key_attaches_a_pending_visit_in_the_same_transaction() {
    let lib = Fixture::new();
    let (target, token) = lib.review();
    let incoming = chapter("three", "Third");
    let identity = crate::data::statistics::pending::token(
        linked::linked_digest(&target.source_id, &target.book_url),
        &incoming.url,
    );
    let conn = lib.connection();
    conn.execute(
        "INSERT INTO reading_sessions(session_id,book_key,ordinal,day,elapsed_ms,listening,words)
        SELECT 'session-pending-0001',digest,8,19723,60000,0,1 FROM books WHERE id=?",
        [lib.id],
    )
    .expect("earlier visit");
    conn.execute("INSERT INTO reading_pending_chapters(session_id,book_id,identity) VALUES('session-pending-0001',?,?)",params![lib.id,&identity[..]]).expect("pending");
    conn.execute_batch("CREATE TRIGGER stop_promote BEFORE DELETE ON reading_pending_chapters BEGIN SELECT RAISE(ABORT,'full'); END;").expect("guard");
    assert_eq!(
        chapters(&lib.db, &target, &token, vec![incoming.clone()]).expect_err("rollback"),
        "refresh.storage"
    );
    assert_eq!(lib.review().1, token);
    conn.execute_batch("DROP TRIGGER stop_promote")
        .expect("retry");
    assert_eq!(
        chapters(&lib.db, &target, &token, vec![incoming])
            .expect("append")
            .added,
        1
    );
    assert_eq!(
        conn.query_row(
            "SELECT book_id,ordinal,elapsed_ms,(SELECT count(*) FROM reading_pending_chapters)
        FROM reading_sessions WHERE session_id='session-pending-0001'",
            [],
            |r| Ok((
                r.get::<_, u32>(0)?,
                r.get::<_, u32>(1)?,
                r.get::<_, u32>(2)?,
                r.get::<_, u32>(3)?
            ))
        )
        .expect("attached"),
        (lib.id, 2, 60000, 0)
    );
}

#[test]
fn ordinary_catalog_refresh_still_updates_matched_headings() {
    let lib = Fixture::new();
    let mut data = original();
    data.chapters[0].title = "Ordinary refresh".into();
    refresh_linked_book_counted(
        &mut super::super::open(&lib.db).expect("migration"),
        lib.id,
        0,
        data,
    )
    .expect("refresh");
    assert_eq!(
        lib.connection()
            .query_row(
                "SELECT title FROM chapters WHERE book_id=? AND ordinal=0",
                [lib.id],
                |r| r.get::<_, String>(0)
            )
            .expect("title"),
        "Ordinary refresh"
    );
}
