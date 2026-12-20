use nextreader_engine::api::{
    bookmark, clear_history, clear_updates, contents, create_category, library_activity,
    library_activity_query, mark_as_read, remove_book, save_book, set_membership, set_position,
    shelf_page,
};
use nextreader_engine::domain::Chapter;
use nextreader_engine::domain::activity::{ActivityQuery, ActivityScope};
#[test]
fn reading_activity_tracks_real_chapters_without_rewriting_read_state_on_history_clear() {
    let directory = tempfile::tempdir().expect("test operation");
    let db = directory.path().join("local.db").display().to_string();
    let book = save_book(
        db.clone(),
        "Text".into(),
        "".into(),
        vec![
            Chapter {
                title: "One".into(),
                text: "first".into(),
            },
            Chapter {
                title: "Two".into(),
                text: "second".into(),
            },
        ],
    )
    .expect("test operation");
    let activity = library_activity(db.clone(), false, 0, 50).expect("test operation");
    assert_eq!(activity.len(), 2);
    assert_eq!(activity[0].book_id, book.id);
    assert!(activity[0].time > 0.0);
    assert!(
        library_activity(db.clone(), true, 0, 50)
            .expect("test operation")
            .is_empty()
    );
    set_position(db.clone(), book.id, 0, 1.0).expect("test operation");
    set_position(db.clone(), book.id, 1, 0.3).expect("test operation");
    let history = library_activity(db.clone(), true, 0, 50).expect("test operation");
    assert_eq!(history.len(), 2);
    assert_eq!(history[0].index, 1);
    assert_eq!(
        library_activity(db.clone(), true, 1, 1).expect("test operation")[0].index,
        0
    );
    assert!(contents(db.clone(), book.id).expect("test operation")[0].was_read);
    mark_as_read(db.clone(), book.id, 1, true).expect("test operation");
    clear_history(db.clone(), Some(book.id)).expect("test operation");
    assert!(
        library_activity(db.clone(), true, 0, 50)
            .expect("test operation")
            .is_empty()
    );
    assert!(contents(db.clone(), book.id).expect("test operation")[1].was_read);
    assert!(library_activity(db.clone(), true, 0, 0).is_err());
    remove_book(db.clone(), book.id).expect("test operation");
    assert!(
        library_activity(db, false, 0, 50)
            .expect("test operation")
            .is_empty()
    );
}

#[test]
fn updates_category_filter_runs_before_pagination_and_preserves_order() {
    let directory = tempfile::tempdir().expect("temp dir");
    let db = directory.path().join("local.db").display().to_string();
    let ch = |title: &str| Chapter {
        title: title.into(),
        text: "body".into(),
    };

    // Save Book A first so its chapters are older and fall beyond page 1 (limit = 2).
    let book_a = save_book(
        db.clone(),
        "Alpha".into(),
        "".into(),
        vec![ch("A1"), ch("A2")],
    )
    .expect("save book A");
    let book_b =
        save_book(db.clone(), "Beta".into(), "".into(), vec![ch("B1")]).expect("save book B");
    let book_c =
        save_book(db.clone(), "Gamma".into(), "".into(), vec![ch("C1")]).expect("save book C");
    let book_d = save_book(
        db.clone(),
        "Delta".into(),
        "".into(),
        vec![ch("D1"), ch("D2"), ch("D3")],
    )
    .expect("save book D");

    // Assign categories: A in Fantasy, B uncategorized, C in Fantasy & Sci-Fi, D in Sci-Fi.
    let fantasy =
        create_category(db.clone(), "Fantasy".into(), Some(book_a.id)).expect("create Fantasy");
    let scifi =
        create_category(db.clone(), "Sci-Fi".into(), Some(book_d.id)).expect("create Sci-Fi");
    let empty_cat = create_category(db.clone(), "Empty".into(), None).expect("create Empty");
    set_membership(db.clone(), fantasy, book_c.id, true).expect("add C to Fantasy");
    set_membership(db.clone(), scifi, book_c.id, true).expect("add C to Sci-Fi");

    let all_legacy = library_activity(db.clone(), false, 0, 50).expect("legacy updates");
    assert_eq!(all_legacy.len(), 7);

    // Scope::All matches library_activity byte-for-byte.
    let all_query = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 50,
            scope: ActivityScope::All,
            category_id: None,
        },
    )
    .expect("all query");
    assert_eq!(all_query, all_legacy);

    // Page 1 unfiltered contains only Delta's newest chapters; Fantasy match is beyond page 1.
    let page1_all = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 2,
            scope: ActivityScope::All,
            category_id: None,
        },
    )
    .expect("page 1 all");
    assert!(page1_all.iter().all(|row| row.book_id == book_d.id));

    // Filtering by Fantasy before paging returns Gamma (C1) and Alpha (A2) on page 1,
    // with no duplicates for multi-category Book C.
    let fantasy_p1 = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 2,
            scope: ActivityScope::Category,
            category_id: Some(fantasy),
        },
    )
    .expect("fantasy page 1");
    assert_eq!(
        fantasy_p1
            .iter()
            .map(|r| (r.book_id, r.index))
            .collect::<Vec<_>>(),
        vec![(book_c.id, 0), (book_a.id, 1)]
    );
    let fantasy_p2 = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: false,
            offset: 2,
            limit: 2,
            scope: ActivityScope::Category,
            category_id: Some(fantasy),
        },
    )
    .expect("fantasy page 2");
    assert_eq!(
        fantasy_p2
            .iter()
            .map(|r| (r.book_id, r.index))
            .collect::<Vec<_>>(),
        vec![(book_a.id, 0)]
    );

    // Uncategorized initially contains only Beta.
    let uncat_before = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 10,
            scope: ActivityScope::Uncategorized,
            category_id: None,
        },
    )
    .expect("uncategorized before");
    assert_eq!(
        uncat_before
            .iter()
            .map(|r| (r.book_id, r.index))
            .collect::<Vec<_>>(),
        vec![(book_b.id, 0)]
    );

    // Removing Book A from Fantasy moves it into Uncategorized.
    set_membership(db.clone(), fantasy, book_a.id, false).expect("remove A from Fantasy");
    let uncat_after = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 10,
            scope: ActivityScope::Uncategorized,
            category_id: None,
        },
    )
    .expect("uncategorized after");
    assert_eq!(
        uncat_after
            .iter()
            .map(|r| (r.book_id, r.index))
            .collect::<Vec<_>>(),
        vec![(book_b.id, 0), (book_a.id, 1), (book_a.id, 0)]
    );

    // Empty category, missing category, and offset beyond results all return empty vec.
    for (scope, category_id, offset) in [
        (ActivityScope::Category, Some(empty_cat), 0),
        (ActivityScope::Category, Some(99_999), 0),
        (ActivityScope::Category, Some(scifi), 50),
    ] {
        let rows = library_activity_query(
            db.clone(),
            ActivityQuery {
                history: false,
                offset,
                limit: 10,
                scope,
                category_id,
            },
        )
        .expect("empty query");
        assert!(rows.is_empty());
    }

    // Invalid inputs return "collection.invalid".
    for bad in [
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 0,
            scope: ActivityScope::All,
            category_id: None,
        },
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 251,
            scope: ActivityScope::All,
            category_id: None,
        },
        ActivityQuery {
            history: false,
            offset: u32::MAX,
            limit: 1,
            scope: ActivityScope::All,
            category_id: None,
        },
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 10,
            scope: ActivityScope::All,
            category_id: Some(1),
        },
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 10,
            scope: ActivityScope::Uncategorized,
            category_id: Some(1),
        },
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 10,
            scope: ActivityScope::Category,
            category_id: None,
        },
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 10,
            scope: ActivityScope::Category,
            category_id: Some(0),
        },
    ] {
        assert_eq!(
            library_activity_query(db.clone(), bad).expect_err("expected invalid query"),
            "collection.invalid"
        );
    }

    // History behavior stays identical across legacy and query APIs.
    set_position(db.clone(), book_b.id, 0, 0.5).expect("visit B0");
    set_position(db.clone(), book_d.id, 1, 0.4).expect("visit D1");
    let history_legacy = library_activity(db.clone(), true, 0, 50).expect("legacy history");
    let history_query = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: true,
            offset: 0,
            limit: 50,
            scope: ActivityScope::All,
            category_id: None,
        },
    )
    .expect("query history");
    assert_eq!(history_query, history_legacy);
    assert_eq!(history_query.len(), 2);
}

#[test]
fn clear_updates_hides_prior_chapters_without_affecting_date_fetched_history_or_new_chapters() {
    let directory = tempfile::tempdir().expect("temp dir");
    let db = directory.path().join("local.db").display().to_string();
    let ch = |title: &str| Chapter {
        title: title.into(),
        text: "body".into(),
    };
    let book_a = save_book(
        db.clone(),
        "Alpha".into(),
        "".into(),
        vec![ch("A1"), ch("A2")],
    )
    .expect("save A");
    let book_b = save_book(db.clone(), "Beta".into(), "".into(), vec![ch("B1")]).expect("save B");
    let cat = create_category(db.clone(), "Fantasy".into(), Some(book_a.id)).expect("create cat");
    set_position(db.clone(), book_a.id, 0, 1.0).expect("visit A0");
    bookmark(db.clone(), book_a.id, 1, true).expect("bookmark A1");

    assert_eq!(
        library_activity(db.clone(), false, 0, 50)
            .expect("updates before")
            .len(),
        3
    );
    let fetched_before: Vec<Option<f64>> = shelf_page(db.clone(), vec![book_a.id, book_b.id])
        .expect("shelf before")
        .into_iter()
        .map(|b| b.shelf.map(|s| s.fetched_at))
        .collect();
    assert!(fetched_before.iter().all(|v| v.is_some_and(|t| t > 0.0)));

    clear_updates(db.clone()).expect("clear updates");

    // Both legacy and query Updates APIs return empty across all scopes.
    assert!(
        library_activity(db.clone(), false, 0, 50)
            .expect("legacy updates empty")
            .is_empty()
    );
    for (scope, category_id) in [
        (ActivityScope::All, None),
        (ActivityScope::Uncategorized, None),
        (ActivityScope::Category, Some(cat)),
    ] {
        assert!(
            library_activity_query(
                db.clone(),
                ActivityQuery {
                    history: false,
                    offset: 0,
                    limit: 50,
                    scope,
                    category_id,
                },
            )
            .expect("query updates empty")
            .is_empty()
        );
    }

    // Idempotent when already empty.
    clear_updates(db.clone()).expect("clear updates again");

    // History, offline availability, read state, bookmarks, and Date Fetched stay intact.
    let history = library_activity(db.clone(), true, 0, 50).expect("history kept");
    assert_eq!(history.len(), 1);
    assert_eq!((history[0].book_id, history[0].index), (book_a.id, 0));
    let chapters = contents(db.clone(), book_a.id).expect("contents kept");
    assert!(chapters[0].available && chapters[0].was_read);
    assert!(chapters[1].available && chapters[1].bookmarked);
    let fetched_after: Vec<Option<f64>> = shelf_page(db.clone(), vec![book_a.id, book_b.id])
        .expect("shelf after")
        .into_iter()
        .map(|b| b.shelf.map(|s| s.fetched_at))
        .collect();
    assert_eq!(fetched_after, fetched_before);

    // Newly added chapters after clearing appear in Updates.
    std::thread::sleep(std::time::Duration::from_millis(15));
    let book_c = save_book(db.clone(), "Gamma".into(), "".into(), vec![ch("C1")]).expect("save C");
    let updates_after = library_activity(db.clone(), false, 0, 50).expect("updates after C");
    assert_eq!(updates_after.len(), 1);
    assert_eq!(updates_after[0].book_id, book_c.id);
    let query_after = library_activity_query(
        db.clone(),
        ActivityQuery {
            history: false,
            offset: 0,
            limit: 50,
            scope: ActivityScope::Uncategorized,
            category_id: None,
        },
    )
    .expect("query after C");
    assert_eq!(query_after.len(), 1);
    assert_eq!(query_after[0].book_id, book_c.id);

    // Malformed app_kv value falls back safely to 0.0 on read and recovers on clear_updates.
    let conn = rusqlite::Connection::open(&db).expect("open db");
    conn.execute(
        "UPDATE app_kv SET value_json='\"not-a-number\"' WHERE key='nextreader.updatesAfter.v1'",
        [],
    )
    .expect("corrupt kv");
    drop(conn);
    assert_eq!(
        library_activity(db.clone(), false, 0, 50)
            .expect("fallback read")
            .len(),
        4
    );
    clear_updates(db.clone()).expect("repair cutoff");
    assert!(
        library_activity(db, false, 0, 50)
            .expect("repaired empty")
            .is_empty()
    );
}
