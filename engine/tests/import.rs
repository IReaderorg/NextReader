use nextreader_engine::api::{import_file, list_books, read_chapter, set_position};

#[test]
fn imported_book_reopens_offline_and_reimport_preserves_position() {
    let dir = tempfile::tempdir().expect("create library");
    let db = dir.path().join("books.db").display().to_string();
    let source = dir.path().join("Kindred.txt");
    std::fs::write(
        &source,
        "\u{feff}Chapter 1\r\nA first line.\r\n\r\nChapter 2\r\nA second line.",
    )
    .expect("fixture");
    let path = source.display().to_string();
    let book = import_file(db.clone(), path.clone()).expect("import");
    assert_eq!(book.title, "Kindred");
    assert_eq!(book.chapter_count, 2);
    set_position(db.clone(), book.id, 1, 0.37).expect("read");
    assert_eq!(import_file(db.clone(), path).expect("reimport").id, book.id);
    std::fs::remove_file(source).expect("remove fixture");
    let shelf = list_books(db.clone()).expect("open shelf");
    assert_eq!(shelf.len(), 1);
    assert_eq!(shelf[0].chapter, 1);
    assert_eq!(shelf[0].progress, 0.37);
    let chapter = read_chapter(db.clone(), book.id, 1).expect("offline");
    assert_eq!(chapter.title, "Chapter 2");
    assert_eq!(chapter.text, "A second line.");
    assert!(set_position(db, book.id, 9, 2.0).is_err());
}

#[test]
fn downloaded_chapters_keep_order_and_reader_marks_until_removal() {
    use nextreader_engine::api::{
        bookmark, contents, cover, export_book, remove_book, save_book, set_favorite,
    };
    use nextreader_engine::domain::Chapter;
    let dir = tempfile::tempdir().expect("create library");
    let db = dir.path().join("books.db").display().to_string();
    let chapters = vec![Chapter {
        title: "One".into(),
        text: "My story".into(),
    }];
    let id = save_book(db.clone(), "Offline".into(), "A".into(), chapters)
        .expect("save")
        .id;
    set_favorite(db.clone(), id, true).expect("favorite");
    bookmark(db.clone(), id, 0, true).expect("bookmark");
    let info = contents(db.clone(), id).expect("contents");
    assert_eq!(info[0].title, "One");
    assert!(info[0].bookmarked);
    assert!(list_books(db.clone()).expect("library")[0].favorite);
    assert!(cover(db.clone(), id).expect("cover").is_none());
    let exported = export_book(db.clone(), id).expect("export");
    let book = nextreader_engine::data::epub::parse(&exported).expect("round trip");
    assert_eq!(book.chapters[0].text, "My story");
    remove_book(db.clone(), id).expect("delete");
    assert!(list_books(db.clone()).expect("library").is_empty());
    assert!(read_chapter(db, id, 0).is_err());
}
