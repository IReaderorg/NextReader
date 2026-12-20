use nextreader_engine::{api::*, domain::Chapter};
use nextreader_engine::{
    data::shelf::{file_checked, review_filing},
    domain::shelf::{Filing, FilingPurpose},
};
use rusqlite::Connection;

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

#[test]
fn swapped_memberships_are_stale_even_when_the_review_counts_are_identical() {
    let (_dir, db, a, b) = library();
    let mixed = create_category(db.clone(), "Mixed".into(), Some(a)).expect("mixed");
    let target = create_category(db.clone(), "Both".into(), None).expect("target");
    let review = || review_filing(&db, &[a, b], FilingPurpose::Change).expect("review");
    let save = |revision: &str| {
        file_checked(
            &db,
            &[b, a],
            Filing::Change {
                added: &[target],
                removed: &[],
            },
            revision,
        )
    };
    let before = review();
    set_membership(db.clone(), mixed, a, false).expect("second client");
    set_membership(db.clone(), mixed, b, true).expect("second client");
    let after = review();
    assert_eq!(before.categories, after.categories);
    assert_ne!(before.revision, after.revision);
    // A write followed by rollback would hit this trigger and return storage.
    let conn = Connection::open(&db).expect("observer");
    conn.execute_batch(
        "CREATE TRIGGER reject_insert BEFORE INSERT ON membership
                        BEGIN SELECT RAISE(ABORT,'insert before compare'); END;",
    )
    .expect("guard");
    assert_eq!(save(&before.revision), Err("shelf.stale".into()));
    assert_eq!(save(&after.revision), Err("collection.storage".into()));
    assert!(
        category_books(db.clone(), target)
            .expect("target")
            .is_empty()
    );
    conn.execute_batch("DROP TRIGGER reject_insert")
        .expect("release");
    save(&after.revision).expect("reordered selection accepted");
    assert_eq!(
        category_books(db.clone(), target).expect("target"),
        vec![a, b]
    );
    assert_eq!(category_books(db, mixed).expect("untouched"), vec![b]);
}

#[test]
fn review_tracks_the_displayed_labels_and_stable_ids_not_a_matching_name_or_count() {
    let (_dir, db, a, b) = library();
    let group = create_category(db.clone(), "Label".into(), None).expect("group");
    let conn = Connection::open(&db).expect("second client");
    let review = || {
        review_filing(&db, &[a], FilingPurpose::Change)
            .expect("review")
            .revision
    };
    let file = |books: &[u32], category: u32, revision: &str| {
        file_checked(
            &db,
            books,
            Filing::Change {
                added: &[category],
                removed: &[],
            },
            revision,
        )
    };
    assert_eq!(file(&[b], group, &review()), Err("shelf.stale".into()));
    for (id, sql) in [
        (group, "UPDATE categories SET name='Renamed' WHERE id=?"),
        (a, "UPDATE books SET title='Renamed' WHERE id=?"),
        (a, "UPDATE books SET author='Different' WHERE id=?"),
        (a, "UPDATE books SET digest=zeroblob(32) WHERE id=?"),
        (
            a,
            "UPDATE books SET link_revision=link_revision+1 WHERE id=?",
        ),
    ] {
        let prior = review();
        assert_eq!(conn.execute(sql, [id]).expect("replace"), 1);
        assert_eq!(file(&[a], group, &prior), Err("shelf.stale".into()));
    }
    let prior = review();
    delete_category(db.clone(), group).expect("delete");
    let replacement = create_category(db.clone(), "Renamed".into(), None).expect("recreate");
    assert_ne!(group, replacement);
    assert_eq!(file(&[a], replacement, &prior), Err("shelf.stale".into()));
    let fresh = review();
    assert_eq!(
        file(&[a, a], replacement, &fresh),
        Err("collection.invalid".into())
    );
    assert_eq!(
        file_checked(
            &db,
            &[a],
            Filing::Change {
                added: &[replacement],
                removed: &[replacement]
            },
            &fresh
        ),
        Err("collection.invalid".into())
    );
    assert_eq!(
        file_checked(&db, &[a], Filing::Unfile, &fresh),
        Err("shelf.stale".into())
    );
    assert!(
        categories_for_book(db.clone(), a)
            .expect("no assignment")
            .is_empty()
    );
    remove_book(db.clone(), a).expect("removed after review");
    assert_eq!(file(&[a], replacement, &fresh), Err("shelf.stale".into()));
}

#[test]
fn checked_unfile_guards_new_favorites_but_keeps_reading_and_unrelated_edits() {
    let (_dir, db, a, b) = library();
    let group = create_category(db.clone(), "Shared".into(), Some(a)).expect("shared");
    let review = || {
        review_filing(&db, &[a], FilingPurpose::Unfile)
            .expect("review")
            .revision
    };
    let remove = |revision: &str| file_checked(&db, &[a], Filing::Unfile, revision);
    let old = review();
    set_favorite(db.clone(), a, true).expect("new favorite");
    let conn = Connection::open(&db).expect("second client");
    conn.execute_batch(
        "CREATE TRIGGER reject_delete BEFORE DELETE ON membership
                        BEGIN SELECT RAISE(ABORT,'delete before compare'); END;
                        CREATE TRIGGER reject_favorite BEFORE UPDATE OF favorite ON books
                        BEGIN SELECT RAISE(ABORT,'favorite before compare'); END;",
    )
    .expect("guard");
    assert_eq!(remove(&old), Err("shelf.stale".into()));
    assert_eq!(remove(&review()), Err("collection.storage".into()));
    assert_eq!(
        category_books(db.clone(), group).expect("retained"),
        vec![a]
    );
    assert!(
        list_books(db.clone())
            .expect("retained")
            .iter()
            .any(|book| book.id == a && book.favorite)
    );
    conn.execute_batch("DROP TRIGGER reject_delete; DROP TRIGGER reject_favorite")
        .expect("release");
    let fresh = review();
    mark_as_read(db.clone(), a, 0, true).expect("reading");
    set_membership(db.clone(), group, b, true).expect("other book");
    create_category(db.clone(), "Elsewhere".into(), Some(b)).expect("other label");
    assert_eq!(review(), fresh);
    remove(&fresh).expect("unchanged review");
    assert_eq!(
        category_books(db.clone(), group).expect("retained"),
        vec![b]
    );
    assert!(flags(&db, a)[0]);
    assert!(
        list_books(db)
            .expect("unfiled")
            .iter()
            .any(|book| book.id == a && !book.favorite)
    );
}

#[test]
fn filing_cannot_initialize_an_absent_profile_or_replay_across_identical_libraries() {
    let (dir, db, a, _) = library();
    let review = review_filing(&db, &[a], FilingPurpose::Unfile).expect("review");
    let remove = |target: &str| file_checked(target, &[a], Filing::Unfile, &review.revision);
    let absent = dir.path().join("absent.sqlite");
    let path = absent.to_str().expect("path");
    assert!(review_filing(path, &[a], FilingPurpose::Unfile).is_err());
    assert!(remove(path).is_err());
    assert!(!absent.exists());
    std::fs::write(&absent, []).expect("empty");
    assert!(remove(path).is_err());
    assert_eq!(std::fs::metadata(&absent).expect("untouched").len(), 0);
    let (_other_dir, other, other_a, _) = library();
    assert_eq!(a, other_a);
    assert_eq!(remove(&other), Err("shelf.stale".into()));
    assert_eq!(
        file_checked(&db, &[a], Filing::Unfile, ""),
        Err("collection.invalid".into())
    );
    assert_eq!(
        review_filing(&db, &[], FilingPurpose::Change).expect_err("empty selection"),
        "collection.invalid"
    );
    assert_eq!(
        review_filing(&db, &[a; 10_001], FilingPurpose::Change).expect_err("too many books"),
        "collection.limit"
    );
}
