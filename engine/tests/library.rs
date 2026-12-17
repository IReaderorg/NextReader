use nextreader_engine::api::{chapter, library};
use std::collections::HashSet;

#[test]
fn sample_library_has_unique_books_that_open_offline() {
    let books = library();
    assert!(!books.is_empty());
    let mut ids = HashSet::new();
    for book in books {
        assert!(ids.insert(book.id.clone()));
        assert!(!book.title.is_empty());
        let text = chapter(book.id).expect("listed book should open");
        assert!(text.split_whitespace().count() > 40);
    }
    assert_eq!(chapter("missing".to_string()), None);
}
