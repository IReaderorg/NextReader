use super::*;
use crate::data::{
    categories,
    category_rules::{categories_in, reset},
};

fn fixture() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("temporary library directory");
    let db = dir.path().join("categories.db").display().to_string();
    let mut store = SqliteLibrary::open(&db).expect("open fixture library");
    store
        .connection()
        .execute_batch("INSERT INTO categories(id,name) VALUES(1,'Zeta'),(2,'alpha'),(3,'Beta');")
        .expect("prepare test data");
    (dir, db)
}

#[test]
fn display_alone_does_not_freeze_order_and_editor_retains_empty_tabs() {
    let (_dir, db) = fixture();
    let initial = load(&db).expect("load category order");
    assert_eq!(
        initial,
        CategoryOrder {
            ids: vec![2, 3, 1],
            show_empty: true
        }
    );
    save(&db, initial, vec![2, 3, 1], false).expect("save category order");
    let mut store = SqliteLibrary::open(&db).expect("open fixture library");
    store
        .connection()
        .execute("INSERT INTO categories(id,name) VALUES(4,'April')", [])
        .expect("change fixture rows");
    assert!(
        categories::shelf_in(store.connection(), false)
            .expect("load shelf")
            .is_empty()
    );
    let current = load(&db).expect("load category order");
    assert_eq!(current.ids, [2, 4, 3, 1]);
    save(&db, current, vec![3, 4, 1, 2], false).expect("save category order");
    store
        .connection()
        .execute("INSERT INTO categories(id,name) VALUES(5,'Aardvark')", [])
        .expect("change fixture rows");
    assert_eq!(load(&db).expect("load category order").ids, [3, 4, 1, 2, 5]);
    let rows = categories_in(store.connection(), None, 0, 20).expect("get ordered categories");
    assert_eq!(
        rows.iter().map(|c| c.id).collect::<Vec<_>>(),
        [3, 4, 1, 2, 5]
    );
}

#[test]
fn rejects_stale_display_and_non_permutations_atomically() {
    let (_dir, db) = fixture();
    let initial = load(&db).expect("load category order");
    let updated =
        save(&db, initial.clone(), initial.ids.clone(), false).expect("save category order");
    assert_eq!(
        save(&db, initial, vec![1, 2, 3], true)
            .expect_err("reject invalid request to save category order"),
        CONFLICT
    );
    for ids in [vec![2, 2, 1], vec![1, 2], vec![2, 3, 99], vec![3, 1, 2, 4]] {
        assert_eq!(
            save(&db, updated.clone(), ids, true)
                .expect_err("reject invalid request to save category order"),
            CONFLICT
        );
        assert_eq!(load(&db).expect("load category order"), updated);
    }
}

#[test]
fn reset_review_detects_order_changes_and_undo_restores_both_fields() {
    let (_dir, db) = fixture();
    let stale = reset::preview(&db).expect("preview category reset");
    let ordered = save(
        &db,
        load(&db).expect("load category order"),
        vec![1, 3, 2],
        false,
    )
    .expect("save category order");
    assert_eq!(
        reset::apply(&db, &stale.preview_id, false)
            .expect_err("reject invalid request to apply reviewed reset"),
        CONFLICT
    );
    let review = reset::preview(&db).expect("preview category reset");
    reset::apply(&db, &review.preview_id, false).expect("apply reviewed reset");
    assert_eq!(
        load(&db).expect("load category order"),
        CategoryOrder {
            ids: vec![],
            show_empty: true
        }
    );
    let undo = reset::preview(&db).expect("preview category reset");
    assert!(undo.undo);
    reset::apply(&db, &undo.preview_id, true).expect("apply reviewed reset");
    assert_eq!(load(&db).expect("load category order"), ordered);
}
