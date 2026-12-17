use nextreader_engine::{api::*, domain::Chapter};

fn library() -> (tempfile::TempDir, String, u32, u32) {
    let dir = tempfile::tempdir().expect("directory");
    let db = dir.path().join("shelf.sqlite").display().to_string();
    let mut ids = vec![];
    for name in ["Ocean", "Morning"] {
        ids.push(
            save_book(
                db.clone(),
                name.into(),
                "Author".into(),
                ["Light", "Sky"]
                    .iter()
                    .map(|title| Chapter {
                        title: title.to_string(),
                        text: format!("{name} {title}"),
                    })
                    .collect(),
            )
            .expect("save")
            .id,
        );
    }
    (dir, db, ids[0], ids[1])
}
fn flags(db: &str, id: u32) -> Vec<bool> {
    contents(db.into(), id)
        .expect("contents")
        .into_iter()
        .map(|c| c.was_read)
        .collect()
}

#[test]
fn batch_read_restores_only_chapter_flags_once_and_aborts_stale_undo() {
    let (_dir, db, a, b) = library();
    mark_as_read(db.clone(), a, 0, true).expect("prior read");
    bookmark(db.clone(), a, 1, true).expect("bookmark");
    set_position(db.clone(), b, 0, 0.3).expect("position");
    let before_b = flags(&db, b);
    let token = mark_shelf_read(db.clone(), vec![a, b], true)
        .expect("mark")
        .expect("changes");
    assert_eq!(flags(&db, a), vec![true, true]);
    assert_eq!(flags(&db, b), vec![true, true]);
    assert!(contents(db.clone(), a).expect("chapters")[1].bookmarked);
    assert_eq!(
        list_books(db.clone())
            .expect("books")
            .iter()
            .find(|book| book.id == b)
            .expect("second")
            .progress,
        0.3
    );
    assert!(!restore_shelf_read(db.clone(), "a".repeat(32)).expect("wrong token"));
    assert!(restore_shelf_read(db.clone(), token.clone()).expect("undo"));
    assert_eq!(flags(&db, a), vec![true, false]);
    assert_eq!(flags(&db, b), before_b);
    assert!(!restore_shelf_read(db.clone(), token).expect("spent"));
    let token = mark_shelf_read(db.clone(), vec![a, b], true)
        .expect("mark")
        .expect("changes");
    mark_as_read(db.clone(), b, 1, false).expect("user change");
    mark_as_read(db.clone(), b, 1, true).expect("changed back");
    assert!(!restore_shelf_read(db.clone(), token).expect("stale"));
    assert_eq!(flags(&db, a), vec![true, true]);
    assert_eq!(flags(&db, b), vec![true, true]);
    assert!(
        mark_shelf_read(db.clone(), vec![a, b], true)
            .expect("unchanged")
            .is_none()
    );
    assert!(mark_shelf_read(db.clone(), vec![b, b], false).is_err());
    assert!(mark_shelf_read(db.clone(), vec![b, 999], false).is_err());
    assert_eq!(flags(&db, b), vec![true, true]);
}

#[test]
fn categories_are_atomic_across_the_selection_and_keep_unrelated_memberships() {
    let (_dir, db, a, b) = library();
    let shared = create_category(db.clone(), "Both".into(), None).expect("shared");
    let old = create_category(db.clone(), "Old".into(), Some(a)).expect("old");
    let keep = create_category(db.clone(), "Keep".into(), Some(a)).expect("keep");
    assert!(change_shelf_categories(db.clone(), vec![a, b], vec![shared], vec![old, 999]).is_err());
    assert_eq!(
        categories_for_book(db.clone(), a).expect("rolled back"),
        vec![old, keep]
    );
    assert!(change_shelf_categories(db.clone(), vec![a, b], vec![old], vec![old]).is_err());
    change_shelf_categories(db.clone(), vec![a, b], vec![shared], vec![old]).expect("apply");
    assert_eq!(
        categories_for_book(db.clone(), a).expect("changed"),
        vec![shared, keep]
    );
    assert_eq!(
        categories_for_book(db.clone(), b).expect("added"),
        vec![shared]
    );
    set_favorite(db.clone(), a, true).expect("favorite");
    assert!(unfile_shelf(db.clone(), vec![a, 999]).is_err());
    assert!(
        list_books(db.clone())
            .expect("books")
            .iter()
            .find(|book| book.id == a)
            .expect("first")
            .favorite
    );
    unfile_shelf(db.clone(), vec![a]).expect("remove from favorites and collection");
    assert_eq!(category_books(db.clone(), shared).expect("others"), vec![b]);
    assert!(
        categories_for_book(db.clone(), a)
            .expect("unfiled")
            .is_empty()
    );
    assert!(
        !list_books(db.clone())
            .expect("books")
            .iter()
            .find(|book| book.id == a)
            .expect("first")
            .favorite
    );
    assert_eq!(read_chapter(db, a, 1).expect("text").text, "Ocean Sky");
}
