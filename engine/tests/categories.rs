use nextreader_engine::api::{
    categories, categories_for_book, category_books, create_category, delete_category,
    read_chapter, save_book, set_membership,
};
use nextreader_engine::domain::Chapter;

#[test]
fn categories_persist_independently_of_book_deletion() {
    let dir = tempfile::tempdir().expect("test directory");
    let db = dir.path().join("shelf.sqlite").display().to_string();
    let book = save_book(
        db.clone(),
        "Example".into(),
        "Author".into(),
        vec![Chapter {
            title: "First".into(),
            text: "Prose".into(),
        }],
    )
    .expect("save");
    assert!(create_category(db.clone(), "Stale".into(), Some(book.id + 1)).is_err());
    assert!(categories(db.clone()).expect("rolled back").is_empty());
    let id = create_category(db.clone(), "On the train".into(), Some(book.id)).expect("category");
    assert_eq!(
        categories_for_book(db.clone(), book.id).expect("assigned"),
        vec![id]
    );
    assert!(create_category(db.clone(), "  ".into(), None).is_err());
    set_membership(db.clone(), id, book.id, true).expect("assign");
    set_membership(db.clone(), id, book.id, true).expect("repeat");
    assert_eq!(
        category_books(db.clone(), id).expect("filter"),
        vec![book.id]
    );
    assert_eq!(
        categories(db.clone()).expect("categories")[0].name,
        "On the train"
    );
    delete_category(db.clone(), id).expect("delete");
    assert!(categories(db.clone()).expect("empty").is_empty());
    assert!(read_chapter(db, book.id, 0).is_ok());
}
