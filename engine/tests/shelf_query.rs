use nextreader_engine::{
    api,
    data::shelf_query::{page, query, random, selection_categories},
    domain::{
        Chapter,
        shelf_query::{ShelfConstraint, ShelfFilter, ShelfOrder, ShelfQuery},
    },
};

#[path = "support/legacy.rs"]
mod legacy;

#[test]
fn shelf_keeps_ireader_local_and_signed_source_ids_without_rounding() {
    let mut books = Vec::new();
    for (i, id) in [i64::MAX, i64::MAX - 1, -200, -21].into_iter().enumerate() {
        let mut book = legacy::book(&format!("/item-{i}"));
        book.source_id = id;
        books.push(book);
    }
    let (_dir, db, path) = legacy::fixture(books);
    api::restore_backup(db.clone(), path, true).expect("import");
    let sorted = ids(&db, ShelfOrder::Source, true);
    let pages = page(&db, sorted).expect("metadata");
    let info = pages
        .iter()
        .map(|b| b.shelf.as_ref().expect("origin"))
        .collect::<Vec<_>>();
    assert_eq!(
        info.iter().map(|m| m.is_local).collect::<Vec<_>>(),
        [true, false, false, false]
    );
    assert_eq!(
        info.iter()
            .map(|m| m.source_id.as_deref().expect("ID"))
            .collect::<Vec<_>>(),
        ["-200", "-21", "9223372036854775806", "9223372036854775807"]
    );
    assert!(info.iter().all(|m| m.source_language.is_none()));
}

#[test]
fn shelf_metadata_upgrades_v26_preserving_legacy_books_and_rolls_back_bad_shapes() {
    use rusqlite::Connection;
    for conflict in [true, false] {
        let (_dir, db, path) = legacy::fixture(vec![legacy::book("/upgrade")]);
        api::restore_backup(db.clone(), path, true).expect("import");
        api::release_idle_library(db.clone());
        let conn = Connection::open(&db).expect("library");
        let count = |table: &str| {
            conn.query_row(
            "SELECT count(*) FROM pragma_table_info(?) WHERE name IN ('publication_status','last_updated')",
            [table], |row| row.get::<_,u32>(0)).expect("columns")
        };
        for table in ["books", "legacy_books", "migration_undo"] {
            if count(table) != 0 {
                conn.execute_batch(&format!(
                    "ALTER TABLE {table} DROP COLUMN publication_status;
                    ALTER TABLE {table} DROP COLUMN last_updated;"
                ))
                .expect("v26");
            }
        }
        if conflict {
            conn.execute_batch("ALTER TABLE legacy_books ADD COLUMN last_updated TEXT")
                .expect("insert conflicting column");
        }
        conn.pragma_update(None, "user_version", 26)
            .expect("old schema");
        let result = query(&db, view());
        if conflict {
            assert!(result.is_err());
            assert_eq!(count("books"), 0);
            assert_eq!(
                conn.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
                    .expect("read schema after failed upgrade"),
                26
            );
            conn.execute_batch("ALTER TABLE legacy_books DROP COLUMN last_updated")
                .expect("repair");
        }
        assert_eq!(query(&db, view()).expect("upgrade").ids.len(), 1);
        for table in ["books", "legacy_books", "migration_undo"] {
            assert_eq!(count(table), 2);
        }
        conn.execute_batch("UPDATE books SET publication_status=2,last_updated=10.5")
            .expect("save publication metadata");
        api::release_idle_library(db.clone());
        assert_eq!(query(&db, view()).expect("reopen").ids.len(), 1);
        assert_eq!(
            conn.query_row(
                "SELECT publication_status,last_updated FROM books",
                [],
                |r| Ok((r.get::<_, u32>(0)?, r.get::<_, f64>(1)?))
            )
            .expect("read saved metadata"),
            (2, 10.5)
        );
        api::release_idle_library(db.clone());
    }
}

#[test]
fn publication_completion_and_last_update_are_independent_of_reading_and_fetch_dates() {
    let (_dir, db) = database();
    let a = book(&db, "A", "A", 2);
    let b = book(&db, "B", "B", 2);
    let c = book(&db, "C", "C", 2);
    set_flags(&db, b, 2, 2, true, 100., (1, 1.));
    let conn = rusqlite::Connection::open(&db).expect("open test library");
    for (id, status, updated, fetched) in [(a, 2, 23.5, 12.), (b, 4, 0., 20.), (c, 1, 16., 8.)] {
        conn.execute(
            "UPDATE books SET publication_status=?2,last_updated=?3 WHERE id=?1",
            rusqlite::params![id, status, updated],
        )
        .expect("set publication dates");
        conn.execute(
            "UPDATE chapters SET added_at=? WHERE book_id=?",
            rusqlite::params![fetched, id],
        )
        .expect("set chapter addition dates");
    }
    let matching = |rule, include| {
        query(
            &db,
            ShelfQuery {
                filters: vec![filter(rule, include)],
                limit: 1,
                ..view()
            },
        )
        .expect("query by publication or progress")
        .ids
    };
    assert_eq!(matching(ShelfFilter::Completed, true), [a]);
    assert_eq!(matching(ShelfFilter::Completed, false), [b, c]);
    assert_eq!(matching(ShelfFilter::Finished, true), [b]);
    assert_eq!(ids(&db, ShelfOrder::LastUpdated, false), [a, c, b]);
    assert_eq!(ids(&db, ShelfOrder::LastUpdated, true), [b, c, a]);
    assert_eq!(ids(&db, ShelfOrder::DateFetched, false), [b, a, c]);
    let books = page(&db, vec![a, c, b]).expect("publication page");
    let info = books[0].shelf.as_ref().expect("shelf metadata");
    assert_eq!(
        (info.publication_status, info.last_updated, info.fetched_at),
        (2, 23.5, 12.)
    );
}

fn database() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    (dir, db)
}

fn book(db: &str, title: &str, author: &str, count: usize) -> u32 {
    api::save_book(
        db.to_owned(),
        title.into(),
        author.into(),
        (0..count)
            .map(|i| Chapter {
                title: format!("Chapter {i}"),
                text: format!("From {title} {i}"),
            })
            .collect(),
    )
    .expect("book")
    .id
}

fn view() -> ShelfQuery {
    ShelfQuery {
        order: ShelfOrder::Title,
        ascending: true,
        filters: vec![],
        category: 0,
        search: None,
        show_all: true,
        show_smart: false,
        hide_categorized: false,
        limit: 2,
    }
}

#[test]
fn prose_successors_require_the_adjacent_text_or_its_own_live_chapter_link() {
    use nextreader_engine::domain::BookSummary;
    use rusqlite::{Connection, params};

    let (_dir, db) = database();
    let readable = book(&db, "Available", "A", 4);
    let last = book(&db, "Ending", "B", 3);
    let gap = book(&db, "Gap", "C", 4);
    let linked = book(&db, "Linked", "D", 4);
    set_flags(&db, readable, 1, 4, false, 1., (1, 0.25));
    set_flags(&db, last, 2, 3, false, 2., (2, 0.25));
    set_flags(&db, gap, 1, 4, false, 3., (1, 0.25));
    set_flags(&db, linked, 1, 4, false, 4., (1, 0.25));

    let conn = Connection::open(&db).expect("fixture");
    // Ordinal three still exists in both books. Neither a missing row nor an
    // unavailable row authorizes skipping directly to that later chapter.
    conn.execute("DELETE FROM chapters WHERE book_id=? AND ordinal=2", [gap])
        .expect("sparse catalog");
    conn.execute(
        "UPDATE chapters SET available=0,body='' WHERE book_id=? AND ordinal=2",
        [linked],
    )
    .expect("uncached chapter");
    conn.execute(
        "INSERT INTO linked_books(book_id,source_id,book_url,synopsis)
         VALUES(?1,?2,'https://example.org/book','')",
        params![linked, "org.nextreader.testsource"],
    )
    .expect("linked book");
    conn.execute(
        "INSERT INTO linked_chapters(book_id,ordinal,chapter_url)
         VALUES(?1,2,'https://example.org/book/2')",
        [linked],
    )
    .expect("linked successor");

    let next = |row: &BookSummary| row.shelf.as_ref().expect("shelf metadata").next_chapter;
    let snapshot = || query(&db, ShelfQuery { limit: 1, ..view() }).expect("shelf");
    let first = snapshot();
    assert_eq!(first.ids, [readable, last, gap, linked]);
    assert_eq!(next(&first.items[0]), Some(2));
    let resume = first.resume.expect("off-page resume");
    assert_eq!((resume.id, next(&resume)), (linked, Some(2)));
    let rest = page(&db, first.ids[1..].to_vec()).expect("remaining metadata");
    assert_eq!(
        rest.iter().map(next).collect::<Vec<_>>(),
        [None, None, Some(2)]
    );

    conn.execute(
        "DELETE FROM linked_chapters WHERE book_id=? AND ordinal=2",
        [linked],
    )
    .expect("remove only the immediate link");
    let resume = snapshot().resume.expect("reading position retained");
    assert_eq!(
        (resume.id, resume.chapter, next(&resume)),
        (linked, 1, None)
    );
    let refreshed = page(&db, vec![linked, readable]).expect("fresh metadata");
    assert_eq!(
        refreshed.iter().map(next).collect::<Vec<_>>(),
        [None, Some(2)]
    );
}

#[test]
fn page_follows_the_captured_order_across_additions_and_rejects_disappearing_books() {
    let (_dir, db) = database();
    let z = book(&db, "Zenith", "A", 1);
    let a = book(&db, "A", "B", 1);
    let c = book(&db, "C", "C", 1);
    let b = book(&db, "B", "D", 1);
    let first = query(&db, view()).expect("first page");
    assert_eq!(first.library_count, 4);
    assert_eq!(first.ids, [a, b, c, z]);
    assert_eq!(first.items.iter().map(|b| b.id).collect::<Vec<_>>(), [a, b]);
    book(&db, "AA", "E", 1);
    let rest = page(&db, first.ids[2..].to_owned()).expect("more");
    assert_eq!(rest.iter().map(|b| b.id).collect::<Vec<_>>(), [c, z]);
    api::remove_book(db.clone(), c).expect("removed");
    assert!(page(&db, first.ids[2..].to_owned()).is_err());
    assert!(!query(&db, view()).expect("refresh").ids.contains(&c));
}

#[test]
fn shelf_keeps_local_and_source_identity_separate_from_downloads_and_reading() {
    let (dir, db) = database();
    let local = book(&db, "A", "A", 2);
    let linked = book(&db, "B", "B", 2);
    let earlier = book(&db, "Z", "C", 2);
    set_flags(&db, linked, 1, 2, false, 8.0, (0, 0.3));
    set_flags(&db, local, 0, 0, false, 1.0, (0, 0.0));
    let conn = rusqlite::Connection::open(&db).expect("snapshot fixture");
    for (id, source) in [
        (linked, "org.nextreader.testsource"),
        (earlier, "org.nextreader.en.freewebnovel"),
    ] {
        conn.execute(
            "INSERT INTO linked_books(book_id,source_id,book_url,synopsis) VALUES(?1,?2,'https://example.org/books/1','')",
            rusqlite::params![id,source],
        ).expect("existing link metadata");
    }
    // The latest addition need not have the largest ordinal or the most recent visit.
    conn.execute(
        "UPDATE chapters SET added_at=CASE
        WHEN book_id=?1 AND ordinal=0 THEN 33 WHEN book_id=?2 THEN 0 ELSE 22 END",
        [linked, earlier],
    )
    .expect("chapter times");
    drop(conn);
    let mut request = view();
    request.limit = 1;
    let first = query(&db, request).expect("first");
    let filed = first.items[0].shelf.as_ref().expect("local metadata");
    assert!(filed.is_local);
    assert_eq!(filed.source_id, None);
    let recent = first.resume.expect("resume outside page");
    assert_eq!(recent.id, linked);
    let info = recent.shelf.expect("source metadata");
    assert!(!info.is_local);
    assert_eq!(info.source_id.as_deref(), Some("org.nextreader.testsource"));
    assert_eq!(info.source_language, None);
    assert_eq!(info.fetched_at, 33.0);
    assert!(!dir.path().join("wasm_sources").exists());
    assert_eq!(ids(&db, ShelfOrder::Source, true), [local, earlier, linked]);
    assert_eq!(
        ids(&db, ShelfOrder::Source, false),
        [linked, earlier, local]
    );
    assert_eq!(
        ids(&db, ShelfOrder::DateFetched, true),
        [earlier, local, linked]
    );
    assert_eq!(
        ids(&db, ShelfOrder::DateFetched, false),
        [linked, local, earlier]
    );
    // A missing or unreadable optional installation cannot break offline paging.
    let catalog = dir.path().join("wasm_sources");
    std::fs::create_dir(&catalog).expect("profile");
    std::fs::write(catalog.join("registry.json"), b"{").expect("incomplete metadata");
    api::release_idle_library(db.clone());
    let other = api::shelf_page(db.clone(), vec![linked, local]).expect("reopen");
    assert_eq!(other[0].shelf.as_ref(), Some(&info));
    assert_eq!(other[1].shelf.as_ref(), Some(filed));
    let window = api::shelf_window(
        db,
        ShelfQuery {
            order: ShelfOrder::Source,
            ..view()
        },
        1,
    )
    .expect("window");
    assert_eq!(window.total, 3);
    assert_eq!(window.items[0].id, earlier);
    assert_eq!(window.items[1].shelf.as_ref(), Some(&info));
}

fn ids(db: &str, order: ShelfOrder, ascending: bool) -> Vec<u32> {
    query(
        db,
        ShelfQuery {
            order,
            ascending,
            ..view()
        },
    )
    .expect("query")
    .ids
}

fn set_flags(
    db: &str,
    id: u32,
    read: u32,
    available: u32,
    favorite: bool,
    last: f64,
    (chapter, progress): (u32, f64),
) {
    use rusqlite::{Connection, params};
    let conn = Connection::open(db).expect("database");
    conn.execute(
        "UPDATE books SET favorite=?2,last_read=?3,chapter=?4,progress=?5 WHERE id=?1",
        params![id, favorite, last, chapter, progress],
    )
    .expect("flags");
    conn.execute(
        "UPDATE chapters SET was_read=ordinal<?2,available=ordinal<?3 WHERE book_id=?1",
        params![id, read, available],
    )
    .expect("chapters");
}

#[test]
fn all_seven_sort_orders_preserve_id_ties_even_when_descending() {
    use ShelfOrder::*;
    let (_dir, db) = database();
    let a = book(&db, "Alpha", "Zulu", 3);
    let b = book(&db, "ALPHA", "Beta", 3);
    let c = book(&db, "Charlie", "BETA", 2);
    set_flags(&db, a, 1, 0, false, 4.0, (1, 0.5));
    set_flags(&db, b, 3, 1, true, 7.0, (2, 1.0));
    set_flags(&db, c, 0, 2, true, 4.0, (1, 0.0));
    for (order, asc, desc) in [
        (Title, [a, b, c], [c, a, b]),
        (Author, [b, c, a], [a, b, c]),
        (LastRead, [a, c, b], [b, a, c]),
        (DateAdded, [a, b, c], [c, b, a]),
        (Unread, [b, a, c], [a, c, b]),
        (Total, [c, a, b], [a, b, c]),
        (Progress, [a, c, b], [b, a, c]),
    ] {
        assert_eq!(ids(&db, order, true), asc, "ascending {order:?}");
        assert_eq!(ids(&db, order, false), desc, "descending {order:?}");
    }
    let resume = |ascending| {
        query(
            &db,
            ShelfQuery {
                ascending,
                limit: 1,
                ..view()
            },
        )
        .expect("recent")
        .resume
        .expect("resume")
        .id
    };
    assert_eq!(resume(true), a);
    assert_eq!(resume(false), c);
    let first = query(
        &db,
        ShelfQuery {
            order: LastRead,
            ascending: false,
            limit: 1,
            ..view()
        },
    )
    .expect("first");
    assert_eq!(first.items[0].id, b);
    assert_eq!(first.resume.expect("resume outside first page").id, a);
}

#[test]
fn literal_unicode_search_and_utf16_order_keep_blank_search_distinct_from_all() {
    let (_dir, db) = database();
    let private = book(&db, "\u{e000}", "X", 1);
    let emoji = book(&db, "📚", "Núñez_100%", 1);
    let first = book(&db, "Éclair", "Nunez", 1);
    let category = api::create_category(db.clone(), "Only".into(), Some(first)).expect("category");
    let search = |needle: Option<&str>| {
        query(
            &db,
            ShelfQuery {
                category: i64::from(category),
                search: needle.map(str::to_owned),
                show_smart: true,
                hide_categorized: true,
                ..view()
            },
        )
        .expect("search")
    };
    assert_eq!(search(None).ids, [first]);
    let global = search(Some(" "));
    assert_eq!(global.category, 0);
    assert!(global.tabs.is_empty());
    assert!(global.resume.is_none());
    assert_eq!(global.ids, [first, emoji, private]);
    for needle in ["NÚÑEZ", " _100% ", "%", "_", "📚"] {
        assert_eq!(search(Some(needle)).ids, [emoji]);
    }
    assert_eq!(search(Some("\u{feff}éClA")).ids, [first]);
    assert!(search(Some("['*")).ids.is_empty());
}

#[test]
fn by_author_pages_keep_exact_review_and_unicode_peers_in_utf16_order() {
    let (_dir, db) = database();
    let selected = book(&db, "Selected", "Núñez", 1);
    let exact = book(&db, "\u{e000}", "Núñez", 1);
    let folded = book(&db, "📚", "NÚÑEZ", 1);
    book(&db, "Núñez", "Núñez and Co.", 1);

    let first = api::shelf_by_author(db.clone(), selected, "Núñez".into(), false, 1)
        .expect("reviewed author");
    assert_eq!(first.library_count, 4);
    assert_eq!(first.ids, [folded, exact]);
    assert_eq!(first.items.len(), 1);
    assert_eq!(first.items[0].id, folded);
    let rest = page(&db, first.ids[1..].to_vec()).expect("remaining peer");
    assert_eq!(rest[0].id, exact);
    assert_eq!(
        api::shelf_by_author(db, selected, "NÚÑEZ".into(), false, 1)
            .expect_err("reviewed label changed"),
        "shelf.stale"
    );
}


fn filter(filter: ShelfFilter, include: bool) -> ShelfConstraint {
    ShelfConstraint { filter, include }
}

#[test]
fn tri_state_filters_apply_to_smart_user_and_hidden_all_counts_before_paging() {
    use ShelfFilter::*;
    let (_dir, db) = database();
    let a = book(&db, "Alpha", "A", 3);
    let b = book(&db, "Beta", "B", 3);
    let c = book(&db, "Charlie", "C", 2);
    let d = book(&db, "Delta", "D", 2);
    set_flags(&db, a, 1, 0, false, 4.0, (1, 0.5));
    set_flags(&db, b, 3, 1, true, 7.0, (1, 0.0));
    set_flags(&db, c, 0, 2, true, 4.0, (1, 1.0));
    set_flags(&db, d, 0, 0, false, 0.0, (0, 0.0));
    let travel = api::create_category(db.clone(), "travel".into(), Some(a)).expect("travel");
    let books = api::create_category(db.clone(), "Books".into(), Some(b)).expect("books");
    api::set_membership(db.clone(), books, a, true).expect("second category");
    let load = |category, filters| {
        query(
            &db,
            ShelfQuery {
                category,
                filters,
                hide_categorized: true,
                show_smart: true,
                limit: 1,
                ..view()
            },
        )
        .expect("filtered")
    };
    let all = load(0, vec![]);
    assert_eq!(all.library_count, 4);
    assert_eq!(all.ids, [c, d]);
    assert!(all.resume.is_none());
    let categories = |s: &nextreader_engine::domain::shelf_query::ShelfSnapshot| {
        s.tabs
            .iter()
            .map(|tab| (tab.id, tab.count))
            .collect::<Vec<_>>()
    };
    let (travel, books) = (i64::from(travel), i64::from(books));
    assert_eq!(
        categories(&all),
        [
            (0, 2),
            (-1, 1),
            (-2, 3),
            (-3, 2),
            (-4, 1),
            (-5, 2),
            (-6, 2),
            (books, 2),
            (travel, 1)
        ]
    );
    assert!(all.tabs[..7].iter().all(|tab| tab.name.is_empty()));
    assert_eq!(all.tabs[7].name, "Books");
    for (tab, scope) in [
        (-1, vec![a]),
        (-2, vec![a, c, d]),
        (-3, vec![b, c]),
        (-4, vec![b]),
        (-5, vec![b, c]),
        (-6, vec![c, d]),
        (books, vec![a, b]),
        (travel, vec![a]),
    ] {
        assert_eq!(load(tab, vec![]).ids, scope, "{tab}");
    }
    let filtered = load(books, vec![filter(Unread, true), filter(Downloaded, false)]);
    assert_eq!(filtered.ids, [a]);
    assert_eq!(
        categories(&filtered),
        [
            (0, 1),
            (-1, 1),
            (-2, 2),
            (-3, 0),
            (-4, 0),
            (-5, 0),
            (-6, 1),
            (books, 1),
            (travel, 1)
        ]
    );
    assert_eq!(load(-2, vec![filter(Started, false)]).ids, [d]);
    assert_eq!(load(-2, vec![filter(InProgress, true)]).ids, [a]);
    assert_eq!(load(books, vec![filter(Finished, true)]).ids, [b]);
    assert_eq!(load(books, vec![filter(Favorites, false)]).ids, [a]);
    assert_eq!(load(books, vec![]).resume.expect("category resume").id, b);
}

#[test]
fn missing_or_hidden_tabs_fall_back_and_selection_counts_the_complete_id_scope() {
    let (_dir, db) = database();
    let load = |category, show_smart| {
        query(
            &db,
            ShelfQuery {
                category,
                show_smart,
                show_all: false,
                ..view()
            },
        )
        .expect("shelf")
    };
    assert_eq!(load(2, false).category, 0);
    assert_eq!(load(0, true).category, -1);
    assert!(random(&db).expect("empty").is_none());
    let a = book(&db, "A", "One", 1);
    assert_eq!(random(&db).expect("random").expect("book").id, a);
    let b = book(&db, "B", "Two", 1);
    let c = book(&db, "C", "Two", 1);
    let zero = api::create_category(db.clone(), "Zero".into(), Some(c)).expect("none");
    let one = api::create_category(db.clone(), "One".into(), Some(a)).expect("some");
    let two = api::create_category(db.clone(), "Two".into(), Some(a)).expect("all");
    api::set_membership(db.clone(), two, b, true).expect("both");
    api::set_membership(db.clone(), two, c, true).expect("outside");
    assert_eq!(load(0, false).category, i64::from(one));
    assert_eq!(load(-4, false).category, i64::from(one));
    assert_eq!(load(i64::from(u32::MAX), true).category, -1);
    let entries = selection_categories(&db, vec![b, a]).expect("counts");
    assert_eq!(
        entries
            .iter()
            .map(|entry| (entry.id, entry.member_count, entry.checked))
            .collect::<Vec<_>>(),
        [(one, 1, false), (two, 2, true), (zero, 0, false)]
    );
    api::delete_category(db.clone(), one).expect("removed");
    assert_eq!(load(i64::from(one), false).category, i64::from(two));
    api::remove_book(db.clone(), c).expect("removed book");
    assert_eq!(
        selection_categories(&db, vec![a, c]).expect_err("stale selection"),
        "shelf.stale"
    );
}

#[test]
fn malformed_requests_are_bounded_before_listing() {
    let (_dir, db) = database();
    for bad in [
        ShelfQuery { limit: 0, ..view() },
        ShelfQuery {
            limit: 129,
            ..view()
        },
        ShelfQuery {
            category: -7,
            ..view()
        },
        ShelfQuery {
            category: i64::from(u32::MAX) + 1,
            ..view()
        },
        ShelfQuery {
            filters: vec![
                filter(ShelfFilter::Started, false),
                filter(ShelfFilter::Started, true),
            ],
            ..view()
        },
    ] {
        assert!(query(&db, bad).is_err());
    }
    let a = book(&db, "A", "A", 1);
    for ids in [vec![], vec![0], vec![a, a]] {
        assert!(page(&db, ids.clone()).is_err());
        assert!(selection_categories(&db, ids).is_err());
    }
    assert!(page(&db, (1..=129).collect()).is_err());
    assert_eq!(
        page(&db, vec![a + 1]).expect_err("stale page"),
        "shelf.stale"
    );
}

#[test]
fn ten_thousand_books_and_many_tabs_return_one_bounded_page_and_the_entire_selection_scope() {
    use std::time::Instant;
    let (_dir, db) = database();
    api::categories(db.clone()).expect("schema");
    let conn = rusqlite::Connection::open(&db).expect("database");
    conn.execute_batch(
        "
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<10000)
        INSERT INTO books(id,digest,title,author,chapter_count)
            SELECT i,randomblob(32),printf('Volume %05d',10001-i),'Author',1 FROM n;
        INSERT INTO chapters(book_id,ordinal,title,body)
            SELECT id,0,'First','Private prose' FROM books;
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<200)
        INSERT INTO categories(id,name) SELECT i,printf('Shelf %03d',i) FROM n;
        INSERT INTO membership(book_id,category_id)
            SELECT b.id,c.id FROM books b CROSS JOIN categories c WHERE b.id%100=c.id%100;
    ",
    )
    .expect("books");
    let start = Instant::now();
    let snapshot = query(
        &db,
        ShelfQuery {
            show_smart: true,
            limit: 40,
            ..view()
        },
    )
    .expect("query");
    let elapsed = start.elapsed();
    assert_eq!(snapshot.ids.len(), 10000);
    assert_eq!(snapshot.ids[0], 10000);
    assert_eq!(snapshot.items.len(), 40);
    assert_eq!(snapshot.tabs.len(), 207);
    assert!(snapshot.tabs[7..].iter().all(|tab| tab.count == 100));
    let json = serde_json::to_string(&snapshot).expect("response");
    assert!(!json.contains("Private prose") && !json.contains("Volume 10000"));
    let start = Instant::now();
    let last = page(&db, snapshot.ids[9960..].to_owned()).expect("last");
    assert_eq!(last.last().expect("final book").id, 1);
    eprintln!(
        "10k shelf, 20k memberships, 200 categories: snapshot {elapsed:?}, last page {:?}, response {} bytes",
        start.elapsed(),
        json.len()
    );
    let selection = selection_categories(&db, snapshot.ids).expect("all selected");
    assert!(
        selection
            .iter()
            .all(|row| row.member_count == 100 && !row.checked)
    );
}

#[test]
fn a_fresh_snapshot_sees_edits_from_another_connection_without_holding_the_reader_open() {
    let (_dir, db) = database();
    let id = book(&db, "Lights", "Owner", 2);
    let cat = api::create_category(db.clone(), "New".into(), None).expect("category");
    let selected = ShelfQuery {
        category: i64::from(cat),
        filters: vec![filter(ShelfFilter::Favorites, true)],
        ..view()
    };
    assert!(
        query(&db, selected.clone())
            .expect("initial")
            .ids
            .is_empty()
    );
    let other = rusqlite::Connection::open(&db).expect("other connection");
    other
        .busy_timeout(std::time::Duration::ZERO)
        .expect("no waiting");
    other.execute_batch("BEGIN IMMEDIATE;
        INSERT INTO membership(book_id,category_id) SELECT b.id,c.id FROM books b CROSS JOIN categories c;
        UPDATE books SET title='Updated', favorite=1,cover=zeroblob(1048576);
        UPDATE chapters SET was_read=1,available=0 WHERE ordinal=0;
        COMMIT;").expect("competing write");
    let updated = query(&db, selected).expect("refreshed");
    assert_eq!(updated.ids, [id]);
    assert_eq!(updated.items[0].title, "Updated");
    assert_eq!(updated.items[0].unread, 1);
    assert_eq!(updated.items[0].downloaded, 1);
    assert!(updated.items[0].has_cover);
    assert!(serde_json::to_vec(&updated).expect("metadata only").len() < 1024);
    let checkpoint: i32 = other
        .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |r| r.get(0))
        .expect("release reader");
    assert_eq!(checkpoint, 0);
}
