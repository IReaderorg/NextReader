use super::{BackupSelection, MAGIC, ORGANIZATION_MAGIC, export, export_custom, restore};
use crate::{
    api,
    data::{category_rules, sqlite::SqliteLibrary},
    domain::Chapter,
};
use rusqlite::Connection;

fn add(db: &str, name: &str) -> u32 {
    api::save_book(
        db.into(),
        name.into(),
        "Synthetic".into(),
        vec![Chapter {
            title: "Opening".into(),
            text: format!("Standalone text for {name}"),
        }],
    )
    .expect("import")
    .id
}

fn category(db: &str, name: &str) -> u32 {
    let mut store = SqliteLibrary::open(db).expect("open");
    let conn = store.connection();
    conn.execute("INSERT INTO categories(name) VALUES(?)", [name])
        .expect("category");
    conn.last_insert_rowid() as u32
}

fn state(db: &str) -> Vec<(String, bool, i64, String)> {
    let conn = Connection::open(db).expect("reopen");
    let mut query = conn
        .prepare(
            "SELECT b.title,coalesce(o.archived,0),coalesce(o.pinned_order,0),coalesce(c.name,'')
         FROM books b LEFT JOIN book_organization o ON b.id=o.book_id
         LEFT JOIN membership m ON b.id=m.book_id LEFT JOIN categories c ON c.id=m.category_id
         ORDER BY b.title,c.name",
        )
        .expect("books");
    query
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .expect("rows")
        .collect::<Result<_, _>>()
        .expect("state")
}

fn layout(db: &str) -> (Vec<(String, i64)>, Option<bool>) {
    use rusqlite::OptionalExtension;
    let conn = Connection::open(db).expect("reopen");
    let mut ranked = conn
        .prepare(
            "SELECT c.name,o.position FROM category_order o JOIN categories c ON c.id=o.category_id
         ORDER BY o.position",
        )
        .expect("ranked");
    let rows = ranked
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
        .expect("positions")
        .collect::<Result<_, _>>()
        .expect("names");
    let show = conn
        .query_row(
            "SELECT show_empty FROM category_display WHERE singleton=1",
            [],
            |r| r.get(0),
        )
        .optional()
        .expect("display");
    (rows, show)
}

#[test]
fn category_layout_uses_names_and_never_replaces_destination_preferences() {
    let root = tempfile::tempdir().expect("fixture");
    let path = |name: &str| root.path().join(name).display().to_string();
    let db = path("source.db");
    add(&db, "Book");
    category(&db, "First");
    category(&db, "Second");
    category(&db, "Unranked");
    let source = Connection::open(&db).expect("source");
    source
        .execute_batch(
            "INSERT INTO category_order SELECT id,1 FROM categories WHERE name='Second';
         INSERT INTO category_order SELECT id,2 FROM categories WHERE name='First';
         INSERT INTO category_display VALUES(1,0);",
        )
        .expect("custom layout");
    let archive = export(&db).expect("export layout");
    assert!(archive.starts_with(ORGANIZATION_MAGIC));
    let selected = export_custom(
        &db,
        BackupSelection {
            categories: false,
            ..BackupSelection::full(false)
        },
    )
    .expect("omit categories");
    assert!(selected.starts_with(MAGIC));
    let file = path("backup.nrb");
    std::fs::write(&file, selected).expect("selected backup");
    let excluded = path("excluded.db");
    restore(&excluded, &file, true).expect("selected restore");
    assert_eq!(layout(&excluded), (Vec::new(), None));
    std::fs::write(&file, archive).expect("full backup");
    let target = path("target.db");
    category(&target, "Discarded");
    let dest = Connection::open(&target).expect("target");
    dest.execute_batch("DELETE FROM categories")
        .expect("different local IDs");
    restore(&target, &file, true).expect("initial restore");
    assert_eq!(
        layout(&target),
        (vec![("Second".into(), 1), ("First".into(), 2)], Some(false))
    );
    dest.execute_batch(
        "DELETE FROM category_order;
         INSERT INTO category_order SELECT id,1 FROM categories WHERE name='Unranked';
         UPDATE category_display SET show_empty=1;",
    )
    .expect("local changes");
    restore(&target, &file, true).expect("repeat merge");
    assert_eq!(layout(&target), (vec![("Unranked".into(), 1)], Some(true)));
    let existing = path("existing.db");
    category(&existing, "Local only");
    restore(&existing, &file, true).expect("merge into existing library");
    assert_eq!(layout(&existing), (Vec::new(), None));
}

// Clear confirmations share one process-wide, single-use receipt.
pub(super) static CLEAR_REVIEW: std::sync::Mutex<()> = std::sync::Mutex::new(());

// Exercise the device-key setup on Windows too, even though it uses DPAPI for clearing.
pub(super) fn unlock_test_vault(db: &str) -> impl Drop + use<> {
    use crate::data::credentials::device;

    struct Slot(String);
    impl Drop for Slot {
        fn drop(&mut self) {
            device::release_slot(&self.0);
        }
    }

    let slot = Slot(device::slot(db).expect("test vault slot"));
    let key = device::create(db).expect("test vault key");
    device::unlock(db, key).expect("unlock test vault");
    slot
}

#[test]
fn clear_requires_a_live_exact_backup_and_rolls_back_an_unrecoverable_library() {
    let _guard = CLEAR_REVIEW.lock().unwrap_or_else(|e| e.into_inner());
    let root = tempfile::tempdir().expect("private fixture");
    let db = root.path().join("books.db").display().to_string();
    let archive = root.path().join("full.nrb").display().to_string();
    let book = add(&db, "Book");
    let _vault = unlock_test_vault(&db);
    let conn = Connection::open(&db).expect("fixture");
    category(&db, "Keep");
    conn.execute(
        "INSERT INTO book_organization(book_id,archived,pinned_order) VALUES(?,1,5)",
        [book],
    )
    .expect("organize");
    let clear = |id: Option<&str>| {
        super::clear_books(&db, std::fs::File::open(&archive).expect("reselect"), id)
    };
    let backup = || std::fs::write(&archive, export(&db).expect("full backup")).expect("save");
    backup();
    let scope = clear(None).expect("preview");
    assert_eq!((scope.books, scope.chapters, scope.archived), (1, 1, 1));
    conn.execute("UPDATE chapters SET bookmarked=1", [])
        .expect("edit");
    assert_eq!(
        clear(Some(&scope.preview_id))
            .expect_err("reject invalid request to clear reviewed library"),
        "libraryClear.changed"
    );
    assert_eq!(
        clear(None).expect_err("reject invalid request to clear reviewed library"),
        "libraryClear.backup"
    );
    backup();
    conn.execute_batch(
        "CREATE TRIGGER reject_restore BEFORE INSERT ON books
         BEGIN SELECT RAISE(ABORT,'fixture'); END;",
    )
    .expect("simulate restore failure");
    let scope = clear(None).expect("new review");
    assert_eq!(
        clear(Some(&scope.preview_id))
            .expect_err("reject invalid request to clear reviewed library"),
        "libraryClear.protected"
    );
    assert_eq!(state(&db).len(), 1);
    conn.execute_batch("DROP TRIGGER reject_restore")
        .expect("allow restore");
    assert_eq!(
        clear(Some(&scope.preview_id))
            .expect_err("reject invalid request to clear reviewed library"),
        "libraryClear.changed"
    );
    let scope = clear(None).expect("review");
    clear(Some(&scope.preview_id)).expect("confirmed clear");
    assert!(state(&db).is_empty());
    let kept: String = conn
        .query_row("SELECT name FROM categories", [], |r| r.get(0))
        .expect("kept");
    assert_eq!(kept, "Keep");
    assert_eq!(restore(&db, &archive, true).expect("recover").added, 1);
    assert_eq!(state(&db), vec![("Book".into(), true, 5, String::new())]);
}

#[test]
fn selected_categories_quotes_and_organization_survive_only_as_requested() {
    let root = tempfile::tempdir().expect("fixture");
    let path = |name: &str| root.path().join(name).display().to_string();
    let db = path("source.db");
    let group = category(&db, "Original");
    category_rules::choose_default(&db, 0, group.into()).expect("default");
    let book = add(&db, "Alpha");
    assert!(export(&db).expect("compatible archive").starts_with(MAGIC));
    let source = Connection::open(&db).expect("source");
    source
        .execute(
            "INSERT INTO book_organization(book_id,archived,pinned_order) VALUES(?,1,13)",
            [book],
        )
        .expect("organize");
    source.execute_batch(
        "INSERT INTO saved_quotes(id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms)
         VALUES('sample','One line','Alpha','Synthetic','Opening','paper',1000,1000);",
    ).expect("quote");
    let mut full = export(&db).expect("full backup");
    assert!(full.starts_with(ORGANIZATION_MAGIC));
    let custom = export_custom(
        &db,
        BackupSelection {
            categories: false,
            quotes: false,
            ..BackupSelection::full(false)
        },
    )
    .expect("custom backup");
    let file = path("archive.nrb");
    for (bytes, target, expected, quotes) in [
        (&full, path("full.db"), "Original", 1),
        (&custom, path("selected.db"), "", 0),
    ] {
        std::fs::write(&file, bytes).expect("fixture archive");
        let local = category(&target, "Destination");
        category_rules::choose_default(&target, 0, local.into()).expect("local filing");
        assert_eq!(restore(&target, &file, false).expect("preview").added, 1);
        assert!(state(&target).is_empty());
        assert_eq!(restore(&target, &file, true).expect("restore").added, 1);
        assert_eq!(
            state(&target),
            vec![("Alpha".into(), true, 13, expected.into())]
        );
        let count: i32 = Connection::open(&target)
            .expect("target")
            .query_row("SELECT count(*) FROM saved_quotes", [], |row| row.get(0))
            .expect("quotes");
        assert_eq!(count, quotes);
        assert_eq!(
            category_rules::default_category(&target)
                .expect("default")
                .id,
            i64::from(local)
        );
    }
    full[..MAGIC.len()].copy_from_slice(MAGIC);
    std::fs::write(&file, full).expect("false old header");
    assert!(restore(&path("rejected.db"), &file, false).is_err());
}

#[test]
fn collisions_append_in_pin_order_and_ask_never_refiles_duplicates_or_restores() {
    let root = tempfile::tempdir().expect("fixture");
    let path = |name: &str| root.path().join(name).display().to_string();
    let db = path("source.db");
    for (name, order) in [("Alpha", 7), ("Beta", 2), ("Local", 8)] {
        let id = add(&db, name);
        Connection::open(&db)
            .expect("source")
            .execute(
                "INSERT INTO book_organization(book_id,archived,pinned_order) VALUES(?,1,?)",
                rusqlite::params![id, order],
            )
            .expect("organization");
    }
    let file = path("full.nrb");
    std::fs::write(&file, export(&db).expect("backup")).expect("archive");
    let target = path("target.db");
    let group = category(&target, "Chosen");
    category_rules::choose_default(&target, 0, -1).expect("ask");
    let id = add(&target, "Local");
    assert!(category_rules::pending_choice(&target, id).expect("prompt"));
    category_rules::finish_choice(&target, id, Some(group)).expect("file");
    assert!(category_rules::finish_choice(&target, id, None).is_err());
    assert_eq!(add(&target, "Local"), id);
    assert!(!category_rules::pending_choice(&target, id).expect("no duplicate prompt"));
    let conn = Connection::open(&target).expect("destination");
    conn.execute(
        "INSERT INTO book_organization(book_id,pinned_order) VALUES(?,2)",
        [id],
    )
    .expect("local pin");
    let expected: Vec<(String, bool, i64, String)> = vec![
        ("Alpha".into(), true, 4, String::new()),
        ("Beta".into(), true, 3, String::new()),
        ("Local".into(), false, 2, "Chosen".into()),
    ];
    for added in [2, 0] {
        assert_eq!(restore(&target, &file, true).expect("merge").added, added);
        assert_eq!(state(&target), expected);
        let prompts: i32 = conn
            .query_row("SELECT count(*) FROM category_prompts", [], |r| r.get(0))
            .expect("prompts");
        assert_eq!(prompts, 0);
    }
}
