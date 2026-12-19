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

#[test]
fn padded_text_and_markdown_keep_the_heading_without_inventing_a_new_part() {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("books.db").display().to_string();
    for (name, heading, expected) in [
        ("Padded.txt", "Chapter 1", "Chapter 1"),
        ("Padded.md", "# Harbor", "Harbor"),
    ] {
        let path = dir.path().join(name);
        let source = format!(
            "\u{feff}{heading}\r\n{}\r\n{}Night falls. 海\r\n\r\nHome.",
            " ".repeat(100_001),
            "\r\n".repeat(12)
        );
        std::fs::write(&path, source).expect("document");
        let book = import_file(db.clone(), path.display().to_string()).expect("import");
        assert_eq!(book.chapter_count, 1);
        let chapter = read_chapter(db.clone(), book.id, 0).expect("chapter");
        assert_eq!(chapter.title, expected);
        assert_eq!(chapter.text, "Night falls. 海\n\nHome.");
    }
    nextreader_engine::api::release_idle_library(db);
}

#[test]
fn a_reader_handed_an_open_document_reads_the_whole_file() {
    use nextreader_engine::data::local;
    use std::io::{Seek, SeekFrom};
    let dir = tempfile::tempdir().expect("input");
    let path = dir.path().join("story.md");
    std::fs::write(&path, b"# First\nWaves.\n# Second\nTide.").expect("fixture");
    let mut file = std::fs::File::open(&path).expect("handle");
    file.seek(SeekFrom::Start(15)).expect("previous inspection");
    let book = local::load_file(file, &path).expect("full input");
    assert_eq!(book.chapters.len(), 2);
    assert_eq!(book.chapters[0].text, "Waves.");
}

#[test]
fn epub_export_rejects_missing_or_misnumbered_rows_without_losing_recoverable_chapters() {
    use nextreader_engine::api;
    use rusqlite::Connection;
    let dir = tempfile::tempdir().expect("input");
    let db = dir.path().join("books.db").display().to_string();
    let path = dir.path().join("story.md");
    std::fs::write(&path, b"# First\nWaves.\n# Second\nTide.").expect("fixture");
    let id = import_file(db.clone(), path.display().to_string())
        .expect("import")
        .id;
    let conn = Connection::open(&db).expect("test database");
    for sql in [
        "UPDATE chapters SET ordinal=2 WHERE ordinal=1",
        "DELETE FROM chapters WHERE ordinal=2",
    ] {
        conn.execute(sql, []).expect("simulate missing chapter");
        assert!(api::export_book(db.clone(), id).is_err());
        assert_eq!(
            read_chapter(db.clone(), id, 0).expect("retained").text,
            "Waves."
        );
    }
    drop(conn);
    api::release_idle_library(db);
}

#[cfg(any(unix, windows))]
#[test]
fn explicit_book_links_preserve_ordinary_files_and_reject_non_documents() {
    use nextreader_engine::data::local;
    let dir = tempfile::tempdir().expect("private inputs");
    let folder = dir.path().join("not-a-document.txt");
    std::fs::create_dir(&folder).expect("folder");
    let error = local::load(&folder).expect_err("not a document");
    assert!(!error.contains("not-a-document"));
    let source = dir.path().join("original.txt");
    let link = dir.path().join("selected.txt");
    std::fs::write(&source, b"Safe text.").expect("document");
    #[cfg(unix)]
    {
        let path = dir.path().join("local-socket.txt");
        let _socket = std::os::unix::net::UnixListener::bind(&path).expect("non-document");
        assert!(local::load(&path).is_err());
        std::os::unix::fs::symlink(&source, &link).expect("link");
    }
    #[cfg(windows)]
    if let Err(error) = std::os::windows::fs::symlink_file(&source, &link) {
        // Most desktop accounts cannot create links. Never require elevation.
        if matches!(
            error.kind(),
            std::io::ErrorKind::PermissionDenied | std::io::ErrorKind::Unsupported
        ) || error.raw_os_error() == Some(1314)
        {
            return;
        }
        panic!("unexpected link creation failure");
    }
    let book = local::load(&link).expect("explicit user selection");
    assert_eq!(book.title, "selected");
    assert_eq!(book.chapters[0].text, "Safe text.");
}
