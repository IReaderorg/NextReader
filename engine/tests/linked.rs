use nextreader_engine::{
    api,
    data::linked::open,
    domain::linked::{
        LinkedChapter, LinkedDetails, LinkedRepository, evict_download, link_book, save_download,
    },
};

fn fixture() -> (tempfile::TempDir, String) {
    let parent = tempfile::tempdir().expect("temp folder");
    let path = parent.path().join("library.db").display().to_string();
    (parent, path)
}

fn book(chapters: &[u32]) -> LinkedDetails {
    LinkedDetails {
        genres: None,
        publication_status: None,
        source_id: "ireader:org.reader:-9223372036854775808".into(),
        book_url: "https://books.example/novel?story=4".into(),
        title: "Waters".into(),
        author: "E. Rivers".into(),
        synopsis: "The tides change.".into(),
        chapters: chapters
            .iter()
            .map(|n| LinkedChapter {
                uploaded_at_ms: None,
                title: format!("Chapter {n}"),
                url: format!("https://books.example/novel/{n}"),
            })
            .collect(),
    }
}

#[test]
fn source_upload_dates_follow_chapter_keys_and_survive_partial_refreshes() {
    let (_tmp, db) = fixture();
    let mut repo = open(&db).expect("open library");
    let mut details = book(&[1, 2]);
    details.chapters[0].uploaded_at_ms = Some(1_650_000_000_000);
    let saved = link_book(&mut repo, details).expect("save");
    let mut refresh = book(&[2, 1, 3]);
    refresh.chapters[0].uploaded_at_ms = Some(1_660_000_000_000);
    link_book(&mut repo, refresh).expect("refresh");
    drop(repo);
    let rows = api::contents(db, saved.id).expect("contents");
    assert_eq!(rows[0].uploaded_at_ms, Some(1_650_000_000_000));
    assert_eq!(rows[1].uploaded_at_ms, Some(1_660_000_000_000));
    assert_eq!(rows[2].uploaded_at_ms, None);
}

#[test]
fn confirmed_catalog_checks_store_status_but_keep_it_for_older_clients() {
    let (_tmp, db) = fixture();
    let mut repo = open(&db).expect("open library");
    let mut details = book(&[1, 2]);
    details.publication_status = Some(2);
    let saved = link_book(&mut repo, details.clone()).expect("save completed title");
    let conn = rusqlite::Connection::open(&db).expect("open metadata");
    let updated = || {
        conn.query_row(
            "SELECT last_updated FROM books WHERE id=?",
            [saved.id],
            |r| r.get::<_, f64>(0),
        )
        .expect("read last successful catalog check")
    };
    assert!(updated() > 0.);
    conn.execute("UPDATE books SET last_updated=1", [])
        .expect("set a prior check");
    let older: LinkedDetails =
        serde_json::from_value(serde_json::to_value(book(&[1, 2])).expect("encode old details"))
            .expect("read old client details");
    assert_eq!(older.publication_status, None);
    link_book(&mut repo, older).expect("old client");
    assert!(updated() > 1.);
    for (status, expected) in [(0, 2), (4, 4), (1, 1)] {
        details.publication_status = Some(status);
        link_book(&mut repo, details.clone()).expect("refresh linked title");
        let current = repo
            .linked_details(saved.id)
            .expect("load saved details")
            .expect("linked book");
        assert_eq!(current.publication_status, Some(expected));
    }
    let checked = updated();
    details.publication_status = Some(7);
    assert!(link_book(&mut repo, details).is_err());
    assert_eq!(updated(), checked);
}

#[test]
fn saves_metadata_and_unique_chapter_urls_without_inventing_downloads() {
    let (_tmp, db) = fixture();
    let saved = link_book(&mut open(&db).expect("open"), book(&[7, 2, 2, 3])).expect("save");
    assert_eq!(
        (saved.chapter_count, saved.unread, saved.downloaded),
        (3, 3, 0)
    );
    let mut library = open(&db).expect("restart");
    assert_eq!(library.linked_ids().expect("linked"), [saved.id]);
    assert_eq!(
        library.linked_details(saved.id).expect("source details"),
        Some(book(&[7, 2, 3]))
    );
    assert!(
        library
            .linked_details(saved.id + 1)
            .expect("unknown")
            .is_none()
    );
    assert!(
        api::contents(db.clone(), saved.id)
            .expect("contents")
            .iter()
            .all(|item| !item.available && !item.was_read)
    );
    assert!(api::read_chapter(db.clone(), saved.id, 0).is_err());
    assert!(api::export_book(db.clone(), saved.id).is_err());
    let conn = rusqlite::Connection::open(db).expect("inspect");
    assert_eq!(
        conn.query_row("SELECT sum(length(body)) FROM chapters", [], |r| r
            .get::<_, i64>(0))
            .expect("offline data"),
        0
    );
    assert_eq!(
        conn.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("schema"),
        nextreader_engine::data::sqlite::SCHEMA_VERSION
    );
}

#[test]
fn refreshing_appends_new_links_without_reordering_or_losing_saved_data() {
    let (_tmp, db) = fixture();
    let mut library = open(&db).expect("open");
    let initial = book(&[1, 2, 3]);
    let two = &initial.chapters[1].url;
    let id = link_book(&mut library, initial.clone()).expect("link").id;
    save_download(&mut library, id, two, "Quiet tide. 海").expect("chapter");
    api::bookmark(db.clone(), id, 1, true).expect("bookmark");
    api::set_favorite(db.clone(), id, true).expect("favorite");
    api::set_position(db.clone(), id, 1, 0.7).expect("position");
    api::mark_as_read(db.clone(), id, 1, true).expect("read flag");
    let mut refresh = book(&[4, 2, 4, 1]);
    refresh.title = "Updated title".into();
    refresh.author = "Updated author".into();
    refresh.synopsis = "Updated synopsis".into();
    refresh.chapters[1].title = "New heading".into();
    let mut updated = link_book(&mut library, refresh.clone()).expect("refresh");
    assert_eq!(
        (
            updated.id,
            updated.chapter_count,
            updated.downloaded,
            updated.unread
        ),
        (id, 4, 1, 3)
    );
    assert!(updated.favorite);
    assert_eq!((updated.chapter, updated.progress), (1, 0.7));
    assert_eq!(
        api::read_chapter(db.clone(), id, 1).expect("read").text,
        "Quiet tide. 海"
    );
    let joined = library
        .linked_details(id)
        .expect("details")
        .expect("linked");
    assert_eq!(
        (joined.title, joined.author, joined.synopsis),
        (
            refresh.title.clone(),
            refresh.author.clone(),
            refresh.synopsis.clone()
        )
    );
    assert_eq!(
        joined
            .chapters
            .iter()
            .map(|c| c.url.as_str())
            .collect::<Vec<_>>(),
        book(&[1, 2, 3, 4])
            .chapters
            .iter()
            .map(|c| c.url.as_str())
            .collect::<Vec<_>>()
    );
    assert_eq!(joined.chapters[1].title, "New heading");
    assert!(api::contents(db.clone(), id).expect("chapters")[1].bookmarked);
    evict_download(&mut library, id, two).expect("eviction");
    updated = link_book(&mut library, refresh).expect("repeat");
    assert_eq!(
        (updated.chapter_count, updated.downloaded, updated.unread),
        (4, 0, 3)
    );
    assert_eq!((updated.chapter, updated.progress), (1, 0.7));
    assert!(api::contents(db.clone(), id).expect("metadata")[1].bookmarked);
    assert!(api::read_chapter(db.clone(), id, 1).is_err());
    save_download(&mut library, id, two, "Back again").expect("redownload");
    assert_eq!(
        api::read_chapter(db, id, 1).expect("read after retry").text,
        "Back again"
    );
}

#[test]
fn canonical_keys_ignore_default_port_but_distinguish_source_id_and_query() {
    let (_tmp, db) = fixture();
    let mut library = open(&db).expect("open");
    let original = book(&[1]);
    let mut aliases = original.clone();
    aliases.book_url = "HTTPS://BOOKS.EXAMPLE:443/./novel?story=4".into();
    aliases.chapters[0].url = "https://Books.Example:443/novel/./1".into();
    aliases.chapters.push(original.chapters[0].clone());
    let id = link_book(&mut library, aliases).expect("canonicalize").id;
    assert_eq!(
        library.linked_details(id).expect("details"),
        Some(original.clone())
    );
    assert_eq!(
        link_book(&mut library, original.clone())
            .expect("repeat")
            .id,
        id
    );
    let mut another_source = original.clone();
    another_source.source_id = "ireader:other:-9223372036854775808".into();
    let id2 = link_book(&mut library, another_source)
        .expect("different source")
        .id;
    let mut another_query = original;
    another_query.book_url.push('5');
    let id3 = link_book(&mut library, another_query)
        .expect("different query")
        .id;
    assert_eq!(library.linked_ids().expect("source books"), [id, id2, id3]);
    assert_ne!(id, id2);
    assert_ne!(id, id3);
}

#[test]
fn rejects_invalid_urls_malformed_metadata_and_unbounded_inputs() {
    let (_tmp, db) = fixture();
    let mut library = open(&db).expect("open");
    let mut invalid = book(&[1]);
    for link in [
        "http://books.example/ch",
        "https://user@books.example/ch",
        "https://@books.example/ch",
        "https://books.example/ch#fragment",
        "https://books.example:8443/ch",
        "https://127.0.0.1/ch",
        "https://[::1]/ch",
        "https://book.internal/ch",
        "https://localhost/ch",
        "https://book.lan/ch",
        "https://bad.local/ch",
        "https://book.home/ch",
        "https://book.localhost/ch",
        "https://books.example\\x",
        "https:books.example/ch",
        "https:///books.example/",
        "https://books.example/\0",
        "javascript:alert(1)",
    ] {
        invalid.book_url = link.into();
        invalid.chapters[0].url = link.into();
        assert!(
            link_book(&mut library, invalid.clone()).is_err(),
            "accepted unsafe source link"
        );
    }
    invalid = book(&[1]);
    invalid.chapters[0].url = "https://another.example/chapter".into();
    assert!(link_book(&mut library, invalid).is_err());
    let mut invalid = book(&[1]);
    invalid.source_id = String::new();
    assert!(link_book(&mut library, invalid).is_err());
    assert!(link_book(&mut library, book(&[])).is_err());
    assert!(link_book(&mut library, book(&vec![2; 10001])).is_err());
    let mut long = book(&[1]);
    long.synopsis = "x".repeat(65537);
    assert!(link_book(&mut library, long).is_err());
    assert!(api::list_books(db).expect("empty").is_empty());
}

#[test]
fn portable_backups_keep_link_identity_content_and_the_ability_to_refresh() {
    let (tmp, db) = fixture();
    let mut repo = open(&db).expect("source");
    let mut original = book(&[7, 2, 3]);
    original.publication_status = Some(2);
    let id = link_book(&mut repo, original.clone()).expect("link").id;
    let url = &original.chapters[1].url;
    save_download(&mut repo, id, url, "A downloaded first edition.").expect("offline");
    api::set_position(db.clone(), id, 1, 0.625).expect("position");
    api::bookmark(db.clone(), id, 1, true).expect("bookmark");
    let copy = tmp.path().join("copy.nrb").display().to_string();
    let data = api::backup_library(db).expect("backup");
    assert!(data.starts_with(b"NextReader\x1a\x0f"));
    std::fs::write(&copy, data).expect("file");
    let (_other, target) = fixture();
    // The destination already has an unrelated book with the same title and ID.
    let unrelated = api::save_book(
        target.clone(),
        original.title.clone(),
        original.author.clone(),
        vec![nextreader_engine::domain::Chapter {
            title: "Local".into(),
            text: "Keep me".into(),
        }],
    )
    .expect("local");
    for apply in [false, true] {
        let report = api::restore_backup(target.clone(), copy.clone(), apply).expect("merge");
        assert_eq!(
            (report.added, report.duplicates, report.unavailable),
            (1, 0, 2)
        );
    }
    let mut repo = open(&target).expect("reopen");
    let new_id = repo.linked_ids().expect("links")[0];
    assert_ne!(new_id, unrelated.id);
    assert_eq!(
        repo.linked_details(new_id).expect("restored"),
        Some(original.clone())
    );
    assert_eq!(
        api::read_chapter(target.clone(), new_id, 1)
            .expect("body")
            .text,
        "A downloaded first edition."
    );
    assert!(api::contents(target.clone(), new_id).expect("chapters")[1].bookmarked);
    assert!(api::read_chapter(target.clone(), new_id, 0).is_err());
    let merged = link_book(&mut repo, book(&[3, 1, 7, 2])).expect("later refresh");
    assert_eq!(
        (merged.id, merged.chapter_count, merged.progress),
        (new_id, 4, 0.625)
    );
    save_download(&mut repo, new_id, url, "Newer content").expect("new text");
    let duplicate = api::restore_backup(target.clone(), copy, true).expect("repeat");
    assert_eq!((duplicate.added, duplicate.duplicates), (0, 1));
    assert_eq!(
        api::read_chapter(target, new_id, 1)
            .expect("keep edits")
            .text,
        "Newer content"
    );
}

#[test]
fn stale_or_wrong_chapter_downloads_cannot_change_other_books_or_recreated_rows() {
    let (_tmp, db) = fixture();
    let mut repo = open(&db).expect("open");
    let source = book(&[1]);
    let url = &source.chapters[0].url;
    let id = link_book(&mut repo, source.clone()).expect("link").id;
    let local = api::save_book(
        db.clone(),
        "Local".into(),
        "Reader".into(),
        vec![nextreader_engine::domain::Chapter {
            title: "Local".into(),
            text: "Untouched".into(),
        }],
    )
    .expect("local");
    assert!(save_download(&mut repo, id, "https://books.example/wrong", "Unrelated").is_err());
    assert!(save_download(&mut repo, id, "https://other.example/novel/1", "Unrelated").is_err());
    assert!(save_download(&mut repo, local.id, url, "Overwrite").is_err());
    assert!(evict_download(&mut repo, local.id, url).is_err());
    assert!(save_download(&mut repo, id, url, "   ").is_err());
    assert!(save_download(&mut repo, id, url, &"x".repeat(8 * 1024 * 1024 + 1)).is_err());
    assert!(api::read_chapter(db.clone(), id, 0).is_err());
    api::remove_book(db.clone(), id).expect("remove");
    assert!(repo.linked_ids().expect("empty").is_empty());
    let new_id = link_book(&mut repo, source.clone()).expect("relink").id;
    assert_ne!(new_id, id);
    assert!(save_download(&mut repo, id, url, "Stale response").is_err());
    assert!(api::read_chapter(db.clone(), new_id, 0).is_err());
    assert_eq!(
        api::read_chapter(db, local.id, 0).expect("preserve").text,
        "Untouched"
    );
}

#[test]
fn late_failure_rolls_back_refresh_and_retains_prior_metadata() {
    let (_tmp, db) = fixture();
    let mut repo = open(&db).expect("open");
    let id = link_book(&mut repo, book(&[1, 2])).expect("initial").id;
    let conn = rusqlite::Connection::open(&db).expect("open");
    conn.execute_batch(
        "CREATE TRIGGER rollback_refresh BEFORE INSERT ON linked_chapters
        WHEN NEW.ordinal=3 BEGIN SELECT RAISE(ABORT,'interrupted'); END;",
    )
    .expect("simulate interruption");
    let mut incoming = book(&[1, 2, 3, 4]);
    incoming.title = "Changed".into();
    incoming.chapters[0].title = "Proposed".into();
    assert!(link_book(&mut repo, incoming.clone()).is_err());
    assert_eq!(
        repo.linked_details(id).expect("metadata"),
        Some(book(&[1, 2]))
    );
    assert_eq!(api::contents(db.clone(), id).expect("chapters").len(), 2);
    assert_eq!(
        api::library_activity(db.clone(), false, 0, 100)
            .expect("activity")
            .len(),
        2
    );
    conn.execute_batch("DROP TRIGGER rollback_refresh")
        .expect("release");
    assert_eq!(
        link_book(&mut repo, incoming).expect("retry").chapter_count,
        4
    );
    assert_eq!(
        api::library_activity(db, false, 0, 100)
            .expect("activity")
            .len(),
        4
    );
}

#[test]
fn competing_refreshes_append_each_unique_chapter_exactly_once() {
    let (_tmp, db) = fixture();
    let id = link_book(&mut open(&db).expect("open"), book(&[1]))
        .expect("link")
        .id;
    let barrier = std::sync::Barrier::new(2);
    std::thread::scope(|scope| {
        for extra in [3, 4] {
            scope.spawn({
                let barrier = &barrier;
                let db = &db;
                move || {
                    let mut repo = open(db).expect("open");
                    barrier.wait();
                    assert_eq!(
                        link_book(&mut repo, book(&[1, 2, extra]))
                            .expect("refresh")
                            .id,
                        id
                    );
                }
            });
        }
    });
    let mut repo = open(&db).expect("reopen");
    let mut contents = repo
        .linked_details(id)
        .expect("source")
        .expect("metadata")
        .chapters;
    assert_eq!(contents[0].title, "Chapter 1");
    contents.sort_by(|a, b| a.url.cmp(&b.url));
    assert_eq!(contents, book(&[1, 2, 3, 4]).chapters);
    assert_eq!(api::list_books(db).expect("shelf").len(), 1);
}

#[test]
fn upgrading_v3_leaves_existing_books_unlinked_and_keeps_history_intact() {
    let (_tmp, db) = fixture();
    let old = rusqlite::Connection::open(&db).expect("old shelf");
    old.execute_batch(include_str!("../src/data/library.sql"))
        .expect("v1");
    old.execute_batch(include_str!("../src/data/categories.sql"))
        .expect("v2");
    old.execute_batch(include_str!("../src/data/activity.sql"))
        .expect("v3");
    old.execute_batch(
        "INSERT INTO books(digest,title,author,chapter_count,progress,last_read)
        VALUES(zeroblob(32),'Existing','Local',1,0.5,1234);
        INSERT INTO chapters(book_id,ordinal,title,body,bookmarked,added_at,visited_at)
        VALUES(1,0,'Known','Keep',1,1000,1234);",
    )
    .expect("v3 entries");
    let mut repo = open(&db).expect("migrate");
    assert!(repo.linked_ids().expect("linked").is_empty());
    assert!(repo.linked_details(1).expect("local").is_none());
    assert_ne!(link_book(&mut repo, book(&[1])).expect("new link").id, 1);
    assert_eq!(
        api::read_chapter(db.clone(), 1, 0)
            .expect("local text")
            .text,
        "Keep"
    );
    assert!(api::contents(db.clone(), 1).expect("bookmark")[0].bookmarked);
    let activity = api::library_activity(db, true, 0, 50).expect("activity");
    assert_eq!(activity.len(), 1);
    assert_eq!(activity[0].time, 1234.0);
    assert_eq!(
        old.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("upgraded"),
        nextreader_engine::data::sqlite::SCHEMA_VERSION
    );
}

#[test]
fn public_download_and_eviction_only_enable_epub_export_for_a_complete_copy() {
    let (_tmp, db) = fixture();
    let details = book(&[2, 4]);
    let linked = api::link_source_book(db.clone(), details.clone()).expect("link");
    assert_eq!(api::linked_ids(db.clone()).expect("sources"), [linked.id]);
    assert_eq!(
        api::linked_book(db.clone(), linked.id).expect("details"),
        Some(details.clone())
    );
    let first = &details.chapters[0].url;
    let second = &details.chapters[1].url;
    api::store_download(
        db.clone(),
        linked.id,
        first.clone(),
        "A first paragraph.".into(),
    )
    .expect("store one");
    assert!(api::export_book(db.clone(), linked.id).is_err());
    api::store_download(
        db.clone(),
        linked.id,
        second.clone(),
        "The next page.".into(),
    )
    .expect("complete");
    let bytes = api::export_book(db.clone(), linked.id).expect("complete EPUB");
    let decoded = nextreader_engine::data::epub::parse(&bytes).expect("EPUB");
    assert_eq!(decoded.chapters[1].text, "The next page.");
    api::evict_download(db.clone(), linked.id, second.clone()).expect("evict one");
    assert!(api::export_book(db.clone(), linked.id).is_err());
    assert_eq!(
        api::read_chapter(db, linked.id, 0)
            .expect("still available")
            .text,
        "A first paragraph."
    );
}

#[test]
fn refresh_cannot_accumulate_more_than_the_per_book_limit() {
    let (_tmp, db) = fixture();
    let mut repo = open(&db).expect("open");
    let first = link_book(&mut repo, book(&[0])).expect("initial");
    let incoming = book(&(1..=10_000).collect::<Vec<_>>());
    assert!(
        link_book(&mut repo, incoming)
            .expect_err("combined limit")
            .contains("10,000")
    );
    assert_eq!(
        repo.linked_details(first.id).expect("unchanged"),
        Some(book(&[0]))
    );
}
