//! Public cleanup behavior, including the sparse links left by a source switch.
use nextreader_engine::{
    api,
    data::{
        downloads::{self, storage},
        linked,
    },
    domain::{
        Chapter,
        downloads::DownloadAction,
        linked::{LinkedChapter, LinkedDetails, link_book},
    },
};
use rusqlite::Connection;

struct Fixture {
    root: tempfile::TempDir,
    db: String,
}

impl Fixture {
    fn new() -> Self {
        let root = tempfile::tempdir().expect("private fixture");
        let db = root.path().join("library.sqlite3").display().to_string();
        api::list_books(db.clone()).expect("initialize");
        Self { root, db }
    }
    fn linked(&self, name: &str) -> u32 {
        let book_url = format!("https://books.example/{name}");
        let chapters = (0..4)
            .map(|i| LinkedChapter {
                uploaded_at_ms: None,
                title: format!("Chapter {i}"),
                url: format!("{book_url}/{i}"),
            })
            .collect();
        let id = link_book(
            &mut linked::open(&self.db).expect("library"),
            LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: "synthetic.external".into(),
                book_url,
                title: name.to_string(),
                author: "A".into(),
                synopsis: String::new(),
                chapters,
            },
        )
        .expect("book")
        .id;
        self.sql(&format!(
            "UPDATE chapters SET available=1, body='private',was_read=(ordinal<>1),bookmarked=1
             WHERE book_id={id} AND ordinal<3;
             DELETE FROM linked_chapters WHERE book_id={id} AND ordinal=2;"
        ));
        id
    }
    fn local(&self) -> u32 {
        let book = api::save_book(
            self.db.clone(),
            "Local".into(),
            "A".into(),
            vec![Chapter {
                title: "Local chapter".into(),
                text: "durable".into(),
            }],
        )
        .expect("import");
        self.sql(&format!(
            "UPDATE chapters SET was_read=1 WHERE book_id={}",
            book.id
        ));
        book.id
    }
    fn sql(&self, sql: &str) {
        Connection::open(&self.db)
            .expect("connection")
            .execute_batch(sql)
            .expect("fixture setup");
    }
    fn body(&self, id: u32, index: u32) -> String {
        api::read_chapter(self.db.clone(), id, index)
            .expect("available")
            .text
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        api::release_idle_library(self.db.clone());
    }
}

#[test]
fn offline_is_not_the_same_as_removable_and_every_page_has_full_totals() {
    let f = Fixture::new();
    let empty = storage::list(&f.db, None, 1).expect("empty page");
    assert_eq!(
        (
            empty.books,
            empty.chapters,
            empty.items.len(),
            empty.next_cursor
        ),
        (0, 0, 0, None)
    );
    let local = f.local();
    let first = f.linked("First");
    let second = f.linked("Second");
    let report = storage::list(&f.db, None, 2).expect("first page");
    assert_eq!(
        (
            report.books,
            report.chapters,
            report.linked,
            report.offline,
            report.reclaimable
        ),
        (3, 9, 2, 7, 2)
    );
    assert_eq!(report.items.len(), 2);
    assert_eq!(report.items[0].book.id, first);
    assert_eq!(report.items[1].book.id, second);
    for row in &report.items {
        assert!(row.linked);
        assert_eq!(
            (
                row.book.downloaded,
                row.book.chapter_count,
                row.removable,
                row.read_removable
            ),
            (3, 4, 2, 1)
        );
    }
    let next = storage::list(&f.db, report.next_cursor.as_deref(), 2).expect("last page");
    assert_eq!((next.books, next.offline, next.reclaimable), (3, 7, 2));
    assert!(next.next_cursor.is_none());
    assert_eq!(next.items.len(), 1);
    let row = &next.items[0];
    assert_eq!(
        (row.book.id, row.linked, row.book.downloaded, row.removable),
        (local, false, 1, 0)
    );
    let encoded = serde_json::to_string(&report).expect("bounded response");
    assert!(!encoded.contains("private") && !encoded.contains("https://"));
    let preview = storage::preview(&f.db, None, true).expect("read preview");
    assert_eq!((preview.books, preview.chapters), (2, 2));
    assert_eq!(f.body(first, 0), "private");
    let actual = storage::cleanup(&f.db, None, true, &preview.preview_id).expect("one transaction");
    assert_eq!(actual, 2);
    assert_eq!(
        storage::list(&f.db, report.next_cursor.as_deref(), 2)
            .expect_err("offline counts changed since the previous page"),
        "downloads.stale"
    );
    assert_eq!(
        storage::cleanup(&f.db, None, true, &preview.preview_id)
            .expect_err("selection was already removed"),
        "downloads.stale"
    );
    assert_eq!(f.body(local, 0), "durable");
    assert_eq!(f.body(first, 2), "private");
    assert_eq!(f.body(first, 1), "private");
    let chapters = api::contents(f.db.clone(), first).expect("contents");
    assert!(!chapters[0].available && chapters[0].bookmarked && chapters[0].was_read);
    let one = storage::preview(&f.db, Some(first), false).expect("single-book all");
    assert_eq!(
        (one.book_title.as_deref(), one.chapters),
        (Some("First"), 1)
    );
    assert_eq!(
        storage::cleanup(&f.db, Some(first), false, &one.preview_id).expect("all linked only"),
        1
    );
    assert_eq!(f.body(first, 2), "private");
    assert_eq!(f.body(second, 1), "private");
}

#[test]
fn approval_binds_exact_state_even_for_identical_counts_and_same_length_text() {
    let f = Fixture::new();
    let a = f.linked("One");
    let b = f.linked("Two");
    for update in [
        format!("UPDATE chapters SET title='New heading' WHERE book_id={a} AND ordinal=0"),
        format!("UPDATE chapters SET body='changed' WHERE book_id={a} AND ordinal=0"),
        format!("UPDATE chapters SET was_read=1-was_read WHERE book_id={a} AND ordinal IN (0,1)"),
        format!(
            "UPDATE linked_chapters SET chapter_url='https://books.example/One/new' WHERE book_id={a} AND ordinal=1"
        ),
    ] {
        let preview = storage::preview(&f.db, Some(a), true).expect("before change");
        f.sql(&update);
        assert_eq!(
            storage::cleanup(&f.db, Some(a), true, &preview.preview_id)
                .expect_err("chapter changed since review"),
            "downloads.stale"
        );
    }
    let before = storage::preview(&f.db, Some(a), true).expect("before unrelated change");
    assert_eq!(
        storage::cleanup(&f.db, Some(b), true, &before.preview_id)
            .expect_err("review belongs to another book"),
        "downloads.stale"
    );
    assert_eq!(
        storage::cleanup(&f.db, Some(a), false, &before.preview_id)
            .expect_err("review scope changed"),
        "downloads.stale"
    );
    f.sql(&format!("UPDATE books SET progress=0.4 WHERE id={a}; UPDATE chapters SET body='replaced' WHERE book_id={b} AND ordinal=0"));
    assert_eq!(
        storage::cleanup(&f.db, Some(a), true, &before.preview_id)
            .expect("other book and progress excluded"),
        1
    );
    assert_eq!(f.body(a, 0), "changed");
    let before = storage::preview(&f.db, Some(a), false).expect("download remaining");
    f.sql(&format!(
        "UPDATE books SET link_revision=link_revision+1 WHERE id={a}"
    ));
    assert_eq!(
        storage::cleanup(&f.db, Some(a), false, &before.preview_id)
            .expect_err("source revision changed"),
        "downloads.stale"
    );
    assert_eq!(f.body(a, 0), "changed");
}

#[test]
fn failed_apply_rolls_back_all_books_and_keeps_unrelated_pending_work() {
    let f = Fixture::new();
    let a = f.linked("One");
    let b = f.linked("Two");
    downloads::add(&f.db, a, vec![3]).expect("unrelated missing chapter");
    let before = downloads::control(&f.db, DownloadAction::Pause, Some(a)).expect("pause");
    let preview = storage::preview(&f.db, None, true).expect("preview");
    f.sql(&format!(
        "CREATE TRIGGER reject_cleanup BEFORE UPDATE OF available ON chapters
        WHEN NEW.book_id={b} BEGIN SELECT RAISE(ABORT,'private'); END;"
    ));
    assert_eq!(
        storage::cleanup(&f.db, None, true, &preview.preview_id)
            .expect_err("database rejected the update"),
        "downloads.storage"
    );
    assert_eq!(
        (f.body(a, 0), f.body(b, 0)),
        ("private".to_owned(), "private".to_owned())
    );
    f.sql("DROP TRIGGER reject_cleanup");
    api::release_idle_library(f.db.clone());
    assert_eq!(
        storage::cleanup(&f.db, None, true, &preview.preview_id).expect("retry"),
        2
    );
    let after = downloads::load(&f.db).expect("pending after cleanup");
    assert_eq!(before.revision, after.revision);
    assert_eq!(after.jobs.len(), 1);
    assert_eq!(after.jobs[0].book_id, a);
}

#[test]
fn oversized_or_damaged_chapter_aborts_cleanup_without_changing_other_books() {
    let f = Fixture::new();
    let first = f.linked("First");
    let large = f.linked("Large");
    let before = storage::preview(&f.db, None, true).expect("before change");
    f.sql(&format!("UPDATE chapters SET body=CAST(zeroblob(8388609) AS TEXT) WHERE book_id={large} AND ordinal=0"));
    assert_eq!(
        storage::cleanup(&f.db, None, true, &before.preview_id)
            .expect_err("changed body exceeds the download limit"),
        "downloads.limit"
    );
    assert_eq!(
        storage::preview(&f.db, Some(first), true)
            .expect("smaller selection")
            .chapters,
        1
    );
    f.sql(&format!(
        "UPDATE chapters SET body='  ' WHERE book_id={large} AND ordinal=0"
    ));
    assert_eq!(
        storage::preview(&f.db, None, true).expect_err("damaged chapter text"),
        "downloads.invalid"
    );
    assert_eq!(f.body(first, 0), "private");
}

#[test]
fn rejects_malformed_input_and_invalid_links_without_losing_offline_text() {
    let f = Fixture::new();
    let local = f.local();
    let a = f.linked("Sparse");
    for limit in [0, 129, u32::MAX] {
        assert_eq!(
            storage::list(&f.db, None, limit).expect_err("page size out of bounds"),
            "downloads.invalid"
        );
    }
    for cursor in ["", "-2", "v1.private.1", "v1.1.abc", &"a".repeat(256)] {
        assert_eq!(
            storage::list(&f.db, Some(cursor), 1).expect_err("malformed page cursor"),
            "downloads.invalid"
        );
    }
    for (book, read) in [(Some(0), true), (None, false)] {
        assert_eq!(
            storage::preview(&f.db, book, read).expect_err("invalid review scope"),
            "downloads.invalid"
        );
    }
    assert_eq!(
        storage::preview(&f.db, Some(local), false).expect_err("local book is protected"),
        "downloads.unavailable"
    );
    assert_eq!(
        storage::cleanup(&f.db, Some(a), true, "bad").expect_err("malformed preview ID"),
        "downloads.invalid"
    );
    f.sql(&format!(
        "UPDATE linked_chapters SET chapter_url='invalid' WHERE book_id={a} AND ordinal=0"
    ));
    assert_eq!(
        storage::preview(&f.db, None, true).expect_err("invalid chapter URL"),
        "downloads.invalid"
    );
    assert_eq!(f.body(a, 0), "private");
    assert_eq!(f.body(local, 0), "durable");
}

#[test]
fn hundreds_of_books_are_complete_in_bounded_round_trips() {
    let f = Fixture::new();
    f.sql(
        "BEGIN;
        WITH RECURSIVE seq(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seq WHERE i<500)
        INSERT INTO books(digest,title,author,chapter_count)
        SELECT CAST(printf('%032d',i) AS BLOB), 'Volume ' || i, 'Author', 1 FROM seq;
        INSERT INTO chapters(book_id,ordinal,title,body,available,was_read)
        SELECT id,0,'Chapter','local',1,1 FROM books;
        COMMIT;",
    );
    let mut ids = Vec::new();
    let mut cursor = None;
    let mut calls = 0;
    loop {
        let page = api::storage_list(f.db.clone(), cursor, 128).expect("bounded page");
        calls += 1;
        assert_eq!(
            (
                page.books,
                page.offline,
                page.protected_chapters,
                page.reclaimable
            ),
            (500, 500, 500, 0)
        );
        assert!(page.items.len() <= 128);
        ids.extend(page.items.into_iter().map(|row| row.book.id));
        cursor = page.next_cursor;
        if cursor.is_none() {
            break;
        }
        assert!(calls < 4);
    }
    assert_eq!(calls, 4);
    assert_eq!(ids, (1..=500).collect::<Vec<_>>());
    assert_eq!(
        api::storage_preview(f.db.clone(), None, true)
            .expect("empty")
            .chapters,
        0
    );
}

#[path = "support/legacy.rs"]
mod legacy;

#[test]
fn restored_text_stays_protected_through_relink_undo_and_backup() {
    use nextreader_engine::domain::migration::MigrationDraft;
    let (root, db, path) = legacy::fixture(vec![legacy::book("/harbour")]);
    let f = Fixture { root, db };
    api::restore_backup(f.db.clone(), path, true).expect("IReader restore");
    let id = api::list_books(f.db.clone()).expect("restored book")[0].id;
    api::mark_as_read(f.db.clone(), id, 1, true).expect("mark restored chapter");
    let switch = |edition: &str| {
        let book_url = format!("https://books.example/{edition}");
        let draft = MigrationDraft {
            book_id: id,
            choices: Vec::new(),
            target: LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: format!("synthetic.{edition}"),
                book_url: book_url.clone(),
                title: "The Harbour".into(),
                author: "E. Rivers".into(),
                synopsis: String::new(),
                chapters: ["One", "Two", "Three"]
                    .into_iter()
                    .map(|title| LinkedChapter {
                        uploaded_at_ms: None,
                        title: title.into(),
                        url: format!("{book_url}/{title}"),
                    })
                    .collect(),
            },
        };
        let plan = api::preview_migration(f.db.clone(), draft.clone()).expect("map edition");
        assert_eq!(plan.rows[1].target_index, Some(1));
        api::apply_migration(f.db.clone(), draft, plan.token).expect("switch edition");
    };
    switch("first");
    api::store_linked_download(
        f.db.clone(),
        id,
        1,
        2,
        "https://books.example/first/Three".into(),
        "new download".into(),
    )
    .expect("new text");
    api::mark_as_read(f.db.clone(), id, 2, true).expect("mark new chapter");
    let first = storage::preview(&f.db, None, true).expect("first edition");
    assert_eq!((first.books, first.chapters), (1, 1));
    switch("next");
    assert_eq!(
        storage::cleanup(&f.db, None, true, &first.preview_id).expect_err("edition switched"),
        "downloads.stale"
    );
    api::undo_migration(f.db.clone(), id, 2).expect("return to first edition");
    assert_eq!(
        storage::cleanup(&f.db, None, true, &first.preview_id)
            .expect_err("undo changed the source revision"),
        "downloads.stale"
    );

    let restored = Fixture::new();
    let archive = restored.root.path().join("library.nrb");
    std::fs::write(&archive, api::backup_library(f.db.clone()).expect("backup"))
        .expect("test archive");
    api::restore_backup(restored.db.clone(), archive.display().to_string(), true)
        .expect("NextReader restore");

    for library in [&f, &restored] {
        let report = storage::list(&library.db, None, 1).expect("protected and new chapters");
        let row = &report.items[0];
        let book_id = row.book.id;
        assert_eq!(
            (row.book.downloaded, row.removable, row.read_removable),
            (2, 1, 1)
        );
        assert_eq!(report.protected_chapters, 1);
        let health = api::chapter_health(library.db.clone(), book_id, 0).expect("health");
        let issue = |index| {
            health
                .issues
                .iter()
                .find(|row| row.index == index)
                .expect("short")
        };
        assert!(!issue(1).can_repair && issue(1).repair_token.is_none());
        assert!(issue(2).can_repair && issue(2).repair_token.is_some());
        let all = storage::preview(&library.db, Some(book_id), false).expect("single-book all");
        assert_eq!(all.chapters, 1);
        let preview = storage::preview(&library.db, None, true).expect("all read");
        assert_eq!(
            storage::cleanup(&library.db, None, true, &preview.preview_id)
                .expect("remove verified"),
            1
        );
        assert_eq!(library.body(book_id, 1), "From the sea.");
        assert_eq!(
            storage::preview(&library.db, Some(book_id), false)
                .expect("protected only")
                .chapters,
            0
        );
    }
    f.sql("DROP TABLE legacy_chapters");
    assert_eq!(
        storage::preview(&f.db, None, true).expect_err("missing legacy protection table"),
        "downloads.storage"
    );
    assert_eq!(f.body(id, 1), "From the sea.");
}

#[test]
fn an_external_queue_owner_blocks_cleanup_but_never_preview() {
    let f = Fixture::new();
    let id = f.linked("First");
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(format!("{}.downloads.lock", f.db))
        .expect("sidecar");
    lock.try_lock().expect("another owner");
    let preview = storage::preview(&f.db, None, true).expect("review");
    assert_eq!(
        storage::cleanup(&f.db, None, true, &preview.preview_id).expect_err("held"),
        "downloads.busy"
    );
    assert_eq!(f.body(id, 0), "private");
    drop(lock);
    assert_eq!(
        storage::cleanup(&f.db, None, true, &preview.preview_id).expect("retry"),
        1
    );
}

#[test]
fn repair_intent_preserves_the_original_from_an_earlier_cleanup_review() {
    let f = Fixture::new();
    let id = f.linked("First");
    let before = storage::preview(&f.db, None, true).expect("before repair");
    assert_eq!(before.chapters, 1);
    let issue = api::chapter_health(f.db.clone(), id, 0)
        .expect("health")
        .issues
        .remove(0);
    let queue = api::downloads_repair(
        f.db.clone(),
        id,
        vec![0],
        vec![issue.repair_token.expect("review")],
    )
    .expect("queue");
    assert_eq!(
        storage::cleanup(&f.db, None, true, &before.preview_id).expect_err("new repair"),
        "downloads.stale"
    );
    let report = storage::list(&f.db, None, 4).expect("reserved copy");
    assert_eq!((report.reclaimable, report.protected_chapters), (0, 2));
    assert_eq!(report.items[0].removable, 1);
    let fresh = storage::preview(&f.db, Some(id), false).expect("other download");
    assert_eq!(fresh.chapters, 1);
    assert_eq!(
        storage::cleanup(&f.db, Some(id), false, &fresh.preview_id).expect("unreserved"),
        1
    );
    assert_eq!(downloads::load(&f.db).expect("unchanged"), queue);
    assert_eq!(f.body(id, 0), "private");
    downloads::control(&f.db, DownloadAction::Cancel, Some(id)).expect("cancel repair");
    assert_eq!(
        storage::preview(&f.db, None, true)
            .expect("after cancellation")
            .chapters,
        1
    );
}
