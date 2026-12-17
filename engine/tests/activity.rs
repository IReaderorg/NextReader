use nextreader_engine::api::{
    clear_history, contents, library_activity, mark_as_read, remove_book, save_book, set_position,
};
use nextreader_engine::domain::Chapter;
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
