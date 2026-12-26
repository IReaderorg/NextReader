use nextreader_engine::{
    api,
    data::annotations::open,
    data::restore::RestoreNoticeKind,
    domain::{
        Chapter,
        annotations::{
            AnnotationDraft, batch_chapters, create_annotation, delete_annotation, edit_annotation,
            evict_chapters, list_annotations, search_book,
        },
    },
};

fn fixture() -> (tempfile::TempDir, String) {
    let dir = tempfile::tempdir().expect("workspace");
    let db = dir.path().join("reader.db").display().to_string();
    (dir, db)
}
fn seed(db: &str, text: &str) -> u32 {
    api::save_book(
        db.into(),
        "Harbour".into(),
        "A. Rivers".into(),
        vec![
            Chapter {
                title: "Opening".into(),
                text: text.into(),
            },
            Chapter {
                title: "Ending".into(),
                text: "A tide and a sunrise.".into(),
            },
        ],
    )
    .expect("book")
    .id
}
fn draft(book_id: u32, quote: &str, start: u32) -> AnnotationDraft {
    AnnotationDraft {
        book_id,
        index: 0,
        start_utf16: start,
        end_utf16: start + quote.encode_utf16().count() as u32,
        quote: quote.into(),
        note: "Remember this passage.".into(),
        color: 2,
    }
}
#[test]
fn selections_use_original_utf16_ranges_and_survive_reopen_edit_and_delete() {
    let (_tmp, db) = fixture();
    let id = seed(&db, "A 🌊 tide in the bay.");
    let first = create_annotation(&mut open(&db).expect("open"), draft(id, "🌊 tide", 2))
        .expect("highlight");
    assert_eq!(
        (
            first.book_id,
            first.index,
            first.start_utf16,
            first.end_utf16
        ),
        (id, 0, 2, 9)
    );
    assert_eq!(first.quote, "🌊 tide");
    assert_eq!(first.note, "Remember this passage.");
    assert_eq!(first.color, 2);
    assert_eq!(first.revision, 1);
    assert!(first.updated_at > 0.0);
    assert!(first.status.is_none());
    let mut repo = open(&db).expect("restart");
    assert_eq!(
        create_annotation(&mut repo, draft(id, "🌊 tide", 2))
            .expect("duplicate")
            .id,
        first.id
    );
    let rows = list_annotations(&mut repo, id, None, 0, 25).expect("all");
    assert_eq!(rows.len(), 1);
    assert!(
        list_annotations(&mut repo, id, Some(1), 0, 25)
            .expect("other chapter")
            .is_empty()
    );
    let edited = edit_annotation(&mut repo, first.id, first.revision, "Changed", 5).expect("edit");
    assert_eq!(
        (edited.note.as_str(), edited.color, edited.revision),
        ("Changed", 5, 2)
    );
    assert!(edit_annotation(&mut repo, first.id, first.revision, "Lost change", 1).is_err());
    assert!(delete_annotation(&mut repo, first.id, first.revision).is_err());
    assert_eq!(
        list_annotations(&mut repo, id, Some(0), 0, 5).expect("current")[0].note,
        "Changed"
    );
    delete_annotation(&mut repo, first.id, edited.revision).expect("delete");
    assert!(
        list_annotations(&mut repo, id, None, 0, 5)
            .expect("empty")
            .is_empty()
    );
}

fn linked(db: &str) -> (u32, String, String) {
    use nextreader_engine::domain::linked::{LinkedChapter, LinkedDetails};
    let a = "https://book.example/a".to_string();
    let b = "https://book.example/b".to_string();
    let book = api::link_source_book(
        db.into(),
        LinkedDetails {
            genres: None,
            publication_status: None,
            source_id: "test".into(),
            book_url: "https://book.example/".into(),
            title: "Remote".into(),
            author: "".into(),
            synopsis: "".into(),
            chapters: vec![
                LinkedChapter {
                    uploaded_at_ms: None,
                    title: "First".into(),
                    url: a.clone(),
                },
                LinkedChapter {
                    uploaded_at_ms: None,
                    title: "Next".into(),
                    url: b.clone(),
                },
            ],
        },
    )
    .expect("link");
    (book.id, a, b)
}

#[test]
fn relocated_highlights_need_unambiguous_context_and_survive_download_removal() {
    let (_tmp, db) = fixture();
    let (id, url, _) = linked(&db);
    let mut repo = open(&db).expect("open");
    let save =
        |body: &str| api::store_download(db.clone(), id, url.clone(), body.into()).expect("save");
    let read = |repo: &mut _| {
        list_annotations(repo, id, None, 0, 10)
            .expect("read")
            .remove(0)
    };
    assert!(create_annotation(&mut repo, draft(id, "tide", 2)).is_err());
    save("A tide.");
    let mark = create_annotation(&mut repo, draft(id, "tide", 2)).expect("highlight");
    save("🌊 A tide. A low tide.");
    let moved = read(&mut repo);
    assert_eq!(
        (moved.start_utf16, moved.end_utf16, moved.status),
        (5, 9, None)
    );
    save("A tide. A tide.");
    let ambiguous = read(&mut repo);
    assert_eq!(
        ambiguous.status.as_deref(),
        Some("The original passage has changed.")
    );
    save("A ship.");
    assert!(read(&mut repo).status.is_some());
    api::evict_download(db.clone(), id, url.clone()).expect("evict");
    let pending = read(&mut repo);
    assert_eq!(
        pending.status.as_deref(),
        Some("This chapter is unavailable offline.")
    );
    assert_eq!(pending.quote, "tide");
    let edited =
        edit_annotation(&mut repo, mark.id, mark.revision, "At sea", 3).expect("offline edit");
    assert_eq!(edited.status, pending.status);
    save("A tide.");
    let restored = read(&mut repo);
    assert_eq!(
        (restored.start_utf16, restored.end_utf16, restored.status),
        (2, 6, None)
    );
    assert_eq!(restored.note, "At sea");
    api::remove_book(db, id).expect("remove");
    assert!(
        list_annotations(&mut repo, id, None, 0, 10)
            .expect("deleted")
            .is_empty()
    );
}

#[test]
fn malformed_selections_and_stale_drafts_do_not_create_or_overwrite_notes() {
    let (_tmp, db) = fixture();
    let id = seed(&db, "🌊e\u{301}👩‍💻 yes");
    let mut repo = open(&db).expect("open");
    for bad in [
        draft(id, "e", 2),
        draft(id, "\u{301}", 3),
        draft(id, "👩", 4),
        draft(id, "🌊", 1),
        draft(id, "e", 0),
        draft(id, " ", 9),
        draft(id, &"a".repeat(8193), 0),
        AnnotationDraft {
            note: "a".repeat(16 * 1024 + 1),
            ..draft(id, "🌊", 0)
        },
        AnnotationDraft {
            color: 6,
            ..draft(id, "🌊", 0)
        },
        AnnotationDraft {
            end_utf16: 1,
            ..draft(id, "🌊", 0)
        },
    ] {
        assert!(
            create_annotation(&mut repo, bad.clone()).is_err(),
            "invalid: {bad:?}"
        );
    }
    assert!(list_annotations(&mut repo, id, None, 0, 0).is_err());
    assert!(list_annotations(&mut repo, id, None, 0, 251).is_err());
    let valid = create_annotation(&mut repo, draft(id, "👩‍💻", 4)).expect("complete grapheme");
    assert!(
        create_annotation(
            &mut repo,
            AnnotationDraft {
                note: "overwrite".into(),
                ..draft(id, "👩‍💻", 4)
            }
        )
        .is_err()
    );
    assert_eq!(
        list_annotations(&mut repo, id, None, 0, 20).expect("only valid"),
        [valid]
    );
}

#[test]
fn search_preserves_original_utf16_ranges_and_paginates_available_chapters() {
    let (_tmp, db) = fixture();
    let id = seed(&db, "🌊 TIDE tiDe. [a]* é É e\u{301} 👩‍💻");
    let mut repo = open(&db).expect("open");
    let first = search_book(&mut repo, id, None, "tIde", 0, 0, 1).expect("page one");
    assert_eq!(first.hits.len(), 1);
    let hit = &first.hits[0];
    assert_eq!(
        (
            hit.index,
            hit.title.as_str(),
            hit.start_utf16,
            hit.end_utf16
        ),
        (0, "Opening", 3, 7)
    );
    assert!(hit.excerpt.contains("TIDE"));
    let second = search_book(
        &mut repo,
        id,
        None,
        "tIde",
        first.next_index.expect("next"),
        first.next_utf16,
        2,
    )
    .expect("page two");
    assert_eq!(
        second
            .hits
            .iter()
            .map(|h| (h.index, h.start_utf16, h.end_utf16))
            .collect::<Vec<_>>(),
        [(0, 8, 12), (1, 2, 6)]
    );
    assert_eq!(second.next_index, None);
    let query = |repo: &mut _, chapter, term: &str| {
        search_book(repo, id, Some(chapter), term, 0, 0, 10)
            .expect("query")
            .hits
            .len()
    };
    assert_eq!(query(&mut repo, 1, "tide"), 1);
    assert_eq!(query(&mut repo, 0, "[a]*"), 1);
    assert_eq!(query(&mut repo, 0, "é"), 2);
    assert_eq!(query(&mut repo, 0, "e"), 2);
    assert_eq!(query(&mut repo, 0, "👩"), 0);
    assert_eq!(query(&mut repo, 0, "👩‍💻"), 1);
    for invalid in [" ", "", &"a".repeat(257), "\0"] {
        assert!(search_book(&mut repo, id, None, invalid, 0, 0, 1).is_err());
    }
    assert!(search_book(&mut repo, id, None, "ok", 0, 1, 1).is_err());
    assert!(search_book(&mut repo, id, None, "ok", 0, 0, 0).is_err());
    assert!(search_book(&mut repo, id, None, "ok", 0, 0, 101).is_err());
    let (other, _, url) = linked(&db);
    api::store_download(db.clone(), other, url, "夏の海".into()).expect("save");
    let page = search_book(&mut repo, other, None, "海", 0, 0, 10).expect("available");
    assert_eq!(page.hits.len(), 1);
    assert_eq!(page.hits[0].index, 1);
}

#[test]
fn batch_read_bookmark_and_eviction_are_atomic_and_preserve_independent_state() {
    let (_tmp, db) = fixture();
    let (id, a, b) = linked(&db);
    let mut repo = open(&db).expect("open");
    for url in [&a, &b] {
        api::store_download(db.clone(), id, url.clone(), "A tide.".into()).expect("store");
    }
    api::set_position(db.clone(), id, 1, 0.6).expect("position");
    create_annotation(&mut repo, draft(id, "tide", 2)).expect("mark");
    let chapters = || api::contents(db.clone(), id).expect("chapters");
    assert!(batch_chapters(&mut repo, id, &[0, 1, 5], Some(true), Some(true)).is_err());
    assert!(chapters().iter().all(|c| !c.bookmarked && !c.was_read));
    assert_eq!(
        batch_chapters(&mut repo, id, &[1, 0, 0], Some(true), Some(true)).expect("set"),
        2
    );
    assert_eq!(
        batch_chapters(&mut repo, id, &[1], Some(false), None).expect("clear read"),
        1
    );
    assert!(chapters()[0].was_read);
    assert!(!chapters()[1].was_read);
    assert!(chapters().iter().all(|c| c.bookmarked));
    assert!(batch_chapters(&mut repo, id, &[], None, Some(true)).is_err());
    assert!(batch_chapters(&mut repo, id, &[0], None, None).is_err());
    assert!(batch_chapters(&mut repo, id, &[0; 10001], Some(true), None).is_err());
    assert!(
        evict_chapters(
            &mut repo,
            id,
            &[a.clone(), "https://book.example/missing".into()]
        )
        .is_err()
    );
    assert!(evict_chapters(&mut repo, id, &[a.clone(), "file:///another".into()]).is_err());
    assert!(evict_chapters(&mut repo, id, &[]).is_err());
    assert!(chapters().iter().all(|c| c.available));
    assert_eq!(
        evict_chapters(&mut repo, id, &[a, "https://BOOK.example:443/a".into(), b]).expect("evict"),
        2
    );
    assert!(chapters().iter().all(|c| !c.available && c.bookmarked));
    let marks = list_annotations(&mut repo, id, None, 0, 10).expect("saved");
    assert_eq!(marks[0].quote, "tide");
    assert!(marks[0].status.is_some());
    let summary = api::list_books(db).expect("summary").remove(0);
    assert_eq!(
        (
            summary.chapter,
            summary.progress,
            summary.unread,
            summary.downloaded
        ),
        (1, 0.6, 1, 0)
    );
}

#[test]
fn portable_backup_remaps_book_ids_and_keeps_annotations_even_when_text_is_missing() {
    portable_annotations_round_trip(true);
    portable_annotations_round_trip(false);
}

fn portable_annotations_round_trip(legacy: bool) {
    use nextreader_engine::data::backup::{export, restore};
    let (dir, db) = fixture();
    let target = dir.path().join("target.db").display().to_string();
    let path = dir.path().join("snapshot.nrb").display().to_string();
    let id = seed(&db, "A 🌊 tide.");
    let (remote, one, two) = linked(&db);
    let mut repo = open(&db).expect("repo");
    let local = create_annotation(&mut repo, draft(id, "🌊", 2)).expect("local");
    let local = edit_annotation(&mut repo, local.id, local.revision, "edited", 5).expect("edit");
    for (i, url) in [&one, &two].into_iter().enumerate() {
        api::store_download(db.clone(), remote, url.clone(), "A tide.".into()).expect("store");
        create_annotation(
            &mut repo,
            AnnotationDraft {
                index: i as u32,
                ..draft(remote, "tide", 2)
            },
        )
        .expect("remote");
    }
    api::evict_download(db.clone(), remote, one.clone()).expect("remove download");
    api::store_download(db.clone(), remote, two, "Changed text.".into()).expect("change");
    if legacy {
        rusqlite::Connection::open(&db)
            .expect("test library")
            .execute("UPDATE books SET last_updated=0 WHERE id=?", [remote])
            .expect("simulate a pre-27 source link");
    }
    let bytes = export(&db).expect("snapshot");
    let expected = if legacy {
        b"NextReader\x1a\x03"
    } else {
        b"NextReader\x1a\x0f"
    };
    assert_eq!(&bytes[..12], expected);
    std::fs::write(&path, &bytes).expect("write");
    let preview = restore(&target, &path, false).expect("preview");
    assert_eq!(preview.added, 2);
    assert!(
        preview
            .warnings
            .iter()
            .any(|s| s.kind == RestoreNoticeKind::Annotations && s.count == 3)
    );
    assert!(!std::path::Path::new(&target).exists());
    seed(&target, "Other book.");
    assert_eq!(restore(&target, &path, true).expect("apply").added, 2);
    let mut restored = open(&target).expect("open");
    let restored_id = id + 1;
    let saved = list_annotations(&mut restored, restored_id, None, 0, 10)
        .expect("saved")
        .remove(0);
    assert_eq!(
        saved,
        nextreader_engine::domain::annotations::ReaderAnnotation {
            book_id: restored_id,
            ..local
        }
    );
    edit_annotation(&mut restored, saved.id, saved.revision, "keep me", 1).expect("new note");
    let duplicate = restore(&target, &path, true).expect("repeat");
    assert_eq!(duplicate.duplicates, 2);
    assert_eq!(
        list_annotations(&mut restored, restored_id, None, 0, 10).expect("unchanged")[0].note,
        "keep me"
    );
    let remote_id = remote + 1;
    let marks = list_annotations(&mut restored, remote_id, None, 0, 10).expect("linked");
    assert_eq!(marks.len(), 2);
    assert_eq!(
        marks[0].status.as_deref(),
        Some("This chapter is unavailable offline.")
    );
    assert_eq!(
        marks[1].status.as_deref(),
        Some("The original passage has changed.")
    );
    api::store_download(target, remote_id, one, "Once. A tide.".into()).expect("redownload");
    let moved = list_annotations(&mut restored, remote_id, Some(0), 0, 10)
        .expect("relocate")
        .remove(0);
    assert_eq!(
        (moved.start_utf16, moved.end_utf16, moved.status),
        (8, 12, None)
    );
}

#[test]
fn restoring_unavailable_text_rechecks_the_exact_quote_before_highlighting() {
    let (dir, db) = fixture();
    let target = dir.path().join("replacement.db").display().to_string();
    let path = dir.path().join("unverified.nrb").display().to_string();
    let (book, url, _) = linked(&db);
    api::store_download(db.clone(), book, url.clone(), "A tide.".into()).expect("download");
    api::create_annotation(db.clone(), draft(book, "tide", 2)).expect("create");
    api::evict_download(db.clone(), book, url.clone()).expect("evict");
    // Missing text prevents verification during restore. The original body hash
    // alone must never authorize a forged quote when the user downloads again.
    rusqlite::Connection::open(&db)
        .expect("open")
        .execute("UPDATE annotations SET quote='ship'", [])
        .expect("simulate inconsistent backup");
    std::fs::write(&path, api::backup_library(db).expect("export")).expect("archive");
    api::restore_backup(target.clone(), path, true).expect("restore");
    api::store_download(target.clone(), book, url, "A tide.".into()).expect("download");
    let uncertain = api::list_annotations(target, book, None, 0, 10)
        .expect("list")
        .remove(0);
    assert_eq!(
        uncertain.status.as_deref(),
        Some("The original passage has changed.")
    );
}

#[test]
fn v4_upgrade_retains_link_identity_and_reading_state_and_allows_concurrent_edits() {
    let (_tmp, db) = fixture();
    let conn = rusqlite::Connection::open(&db).expect("v4");
    for migration in [
        include_str!("../src/data/library.sql"),
        include_str!("../src/data/categories.sql"),
        include_str!("../src/data/activity.sql"),
        include_str!("../src/data/linked.sql"),
    ] {
        conn.execute_batch(migration).expect("v4 schema");
    }
    conn.execute_batch(
        "INSERT INTO books(id,digest,title,author,chapter_count,progress,last_read)
        VALUES(9,zeroblob(32),'Sea','A.',1,0.5,42);
        INSERT INTO chapters(book_id,ordinal,title,body,bookmarked,was_read,added_at,visited_at)
        VALUES(9,0,'First','A tide.',1,1,20,42);
        INSERT INTO linked_books VALUES(9,'test','https://book.example/','');
        INSERT INTO linked_chapters VALUES(9,0,'https://book.example/1');",
    )
    .expect("existing book");
    let saved =
        api::create_annotation(db.clone(), draft(9, "tide", 2)).expect("upgrade and create");
    let details = api::linked_book(db.clone(), 9)
        .expect("lookup")
        .expect("linked");
    assert_eq!(details.chapters[0].url, "https://book.example/1");
    let book = api::list_books(db.clone()).expect("books").remove(0);
    assert_eq!(
        (book.progress, book.last_read, book.unread, book.downloaded),
        (0.5, 42.0, 0, 1)
    );
    assert!(api::contents(db.clone(), 9).expect("toc")[0].bookmarked);
    let barrier = std::sync::Arc::new(std::sync::Barrier::new(2));
    let updates = ["One", "Two"].map(|note| {
        let db = db.clone();
        let barrier = barrier.clone();
        std::thread::spawn(move || {
            barrier.wait();
            api::edit_annotation(db, saved.id, saved.revision, note.into(), 1)
        })
    });
    let winners = updates
        .into_iter()
        .filter_map(|t| t.join().expect("editor").ok())
        .collect::<Vec<_>>();
    assert_eq!(winners.len(), 1);
    assert_eq!(
        api::list_annotations(db, 9, None, 0, 10).expect("read"),
        winners
    );
    let state = conn
        .query_row("SELECT added_at,visited_at FROM chapters", [], |r| {
            Ok((r.get::<_, f64>(0)?, r.get::<_, f64>(1)?))
        })
        .expect("dates");
    assert_eq!(state, (20.0, 42.0));
}

#[test]
fn sparse_search_can_continue_after_a_bounded_page_with_no_matches() {
    let (_tmp, db) = fixture();
    let mut chapters = vec![
        Chapter {
            title: "Other".into(),
            text: "Off shore".into()
        };
        256
    ];
    chapters.push(Chapter {
        title: "End".into(),
        text: "دریا".into(),
    });
    let id = api::save_book(db.clone(), "Sea".into(), "".into(), chapters)
        .expect("large book")
        .id;
    let first = api::search_book(db.clone(), id, None, "دریا".into(), 0, 0, 10).expect("bounded");
    assert!(first.hits.is_empty());
    let next = first.next_index.expect("cursor");
    assert_eq!((next, first.next_utf16), (256, 0));
    let last = api::search_book(db, id, None, "دریا".into(), next, first.next_utf16, 10)
        .expect("continue");
    assert_eq!(last.hits.len(), 1);
    assert_eq!((last.hits[0].index, last.hits[0].end_utf16), (256, 4));
    assert!(last.next_index.is_none());
}

#[test]
fn result_previews_bound_large_headings_and_keep_joined_characters_intact() {
    let (_tmp, db) = fixture();
    let text = format!("👩‍💻{}here{}👩‍💻", "a".repeat(31), "b".repeat(31));
    let id = api::save_book(
        db.clone(),
        "Oversized".into(),
        "".into(),
        vec![Chapter {
            title: format!("{}👩‍💻{}", "h".repeat(2044), "x".repeat(8192)),
            text,
        }],
    )
    .expect("book")
    .id;
    let page = api::search_book(db, id, None, "here".into(), 0, 0, 10).expect("find");
    let item = &page.hits[0];
    assert!(item.title.len() <= 2048);
    assert_eq!(item.title, format!("{}…", "h".repeat(2044)));
    assert_eq!(
        item.excerpt,
        format!("{}here{}", "a".repeat(31), "b".repeat(31))
    );
}

#[test]
fn contradictory_context_does_not_move_a_note_to_either_repeat() {
    let (_tmp, db) = fixture();
    let (id, url, _) = linked(&db);
    let mut repo = open(&db).expect("open");
    let save =
        |body: &str| api::store_download(db.clone(), id, url.clone(), body.into()).expect("save");
    save("Left context lamp right context");
    let mark = create_annotation(&mut repo, draft(id, "lamp", 13)).expect("highlight");
    save("Left context lamp went dark. A second lamp right context");
    let row = list_annotations(&mut repo, id, Some(0), 0, 10)
        .expect("notebook")
        .remove(0);
    assert!(row.status.is_some());
    assert_eq!(
        (row.id, row.note, row.quote),
        (mark.id, mark.note, mark.quote)
    );
    let paint = api::chapter_highlights(db, id, 0, 0, 10).expect("highlights");
    assert_eq!(paint.len(), 1);
    assert!(paint[0].quote.is_none());
}

#[test]
fn prepared_highlights_project_the_relocated_range_in_the_current_chapter() {
    use nextreader_engine::{
        data::reading_rules,
        domain::reading_rules::{PreparedHighlight, RuleKind, TermType, TextRule},
    };

    let (_tmp, db) = fixture();
    let (id, url, _) = linked(&db);
    let save =
        |body: &str| api::store_download(db.clone(), id, url.clone(), body.into()).expect("save");
    save("A tide.");
    let mut repo = open(&db).expect("open");
    create_annotation(&mut repo, draft(id, "tide", 2)).expect("highlight");
    save("🌊 A tide.");
    reading_rules::put(
        &db,
        TextRule {
            id: String::new(),
            book_id: Some(id),
            kind: RuleKind::Replacement,
            source: "🌊".into(),
            target: "Ocean".into(),
            enabled: true,
            match_case: true,
            is_regex: false,
            term_type: TermType::Custom,
            note: String::new(),
        },
        reading_rules::revision(&db).expect("rules revision"),
    )
    .expect("save rule");
    let paint = api::chapter_highlights(db.clone(), id, 0, 0, 10).expect("highlights");
    assert_eq!((paint[0].start_utf16, paint[0].end_utf16), (5, 9));
    let prepared = api::read_prepared_chapter(db.clone(), id, 0).expect("open");
    assert_eq!(prepared.display.as_deref(), Some("Ocean A tide."));
    assert_eq!(
        prepared.highlight_offsets,
        Some(vec![PreparedHighlight {
            start_utf16: 5,
            end_utf16: 9,
            prepared_start_utf16: 8,
        }])
    );
    let staged = api::preload_reader_chapter(db.clone(), id, 0)
        .expect("preload")
        .expect("available");
    assert_eq!(staged.reading.highlight_offsets, prepared.highlight_offsets);
    save("🌊 A tide. A tide.");
    assert!(
        api::open_preloaded_chapter(db.clone(), id, 0, staged.identity)
            .expect("revalidate")
            .is_none()
    );
    let ambiguous = api::read_prepared_chapter(db.clone(), id, 0).expect("reopen");
    assert!(ambiguous.highlight_offsets.is_none());
}

#[test]
fn cross_device_annotation_anchors_survive_crlf_reflow_and_neighbor_edits() {
    let (_tmp, db) = fixture();
    let (id, url, _) = linked(&db);
    let mut repo = open(&db).expect("open");
    let save =
        |body: &str| api::store_download(db.clone(), id, url.clone(), body.into()).expect("save");
    let read = |repo: &mut _| {
        list_annotations(repo, id, None, 0, 10)
            .expect("read")
            .remove(0)
    };

    // Original chapter created on Android (\n newlines).
    save("Before sunrise,\nthe quiet lantern glowed brightly\nover the silent harbor.");
    let quote = "the quiet lantern glowed";
    let start = "Before sunrise,\n".encode_utf16().count() as u32;
    create_annotation(&mut repo, draft(id, quote, start)).expect("highlight");

    // Re-downloaded on Windows with CRLF + extra spaces (whitespace reflow).
    save("Before sunrise,\r\n  the quiet  lantern   glowed   brightly\r\nover the silent harbor.");
    let reflowed = read(&mut repo);
    assert!(reflowed.status.is_none());
    let body = api::read_chapter(db.clone(), id, 0).expect("chapter").text;
    let utf16: Vec<u16> = body.encode_utf16().collect();
    let sliced =
        String::from_utf16(&utf16[reflowed.start_utf16 as usize..reflowed.end_utf16 as usize])
            .expect("utf16");
    assert_eq!(sliced, "the quiet  lantern   glowed");
    assert_eq!(reflowed.quote, sliced);
    let paint = api::chapter_highlights(db.clone(), id, 0, 0, 10).expect("highlights");
    assert_eq!(paint[0].quote.as_deref(), Some(sliced.as_str()));
    assert_eq!(paint[0].start_utf16, reflowed.start_utf16);
    assert_eq!(paint[0].end_utf16, reflowed.end_utf16);
    api::evict_download(db.clone(), id, url.clone()).expect("evict");
    assert_eq!(read(&mut repo).quote, quote);

    // Neighboring paragraph after the highlight is edited; prefix anchor still uniquely relocates.
    save("Intro banner.\nBefore sunrise,\nthe quiet lantern glowed — completely revised ending.");
    let prefix_only = read(&mut repo);
    assert!(prefix_only.status.is_none());
}
