use nextreader_engine::{
    api,
    data::migration::open,
    domain::{
        linked::{LinkedChapter, LinkedDetails},
        migration::{
            MigrationDraft, apply_migration, linked_state, migration_origin, preview_migration,
            refresh_linked_book_counted, refresh_targets, undo_migration,
        },
    },
};

fn details(host: &str, rows: &[(&str, &str)]) -> LinkedDetails {
    LinkedDetails {
        genres: None,
        source_id: format!("reader:{host}"),
        book_url: format!("https://{host}.example/book"),
        title: "Sea".into(),
        author: "River".into(),
        synopsis: "Notes".into(),
        publication_status: None,
        chapters: rows
            .iter()
            .map(|(path, title)| LinkedChapter {
                uploaded_at_ms: None,
                url: format!("https://{host}.example/{path}"),
                title: (*title).into(),
            })
            .collect(),
    }
}

fn seed() -> (tempfile::TempDir, String, u32) {
    let tmp = tempfile::tempdir().expect("workspace");
    let db = tmp.path().join("library.db").display().to_string();
    let saved = api::link_source_book(
        db.clone(),
        details(
            "first",
            &[
                ("one", "Opening"),
                ("two", "An interlude"),
                ("end", "Closing"),
            ],
        ),
    )
    .expect("initial link");
    api::store_download(
        db.clone(),
        saved.id,
        "https://first.example/two".into(),
        "Quiet sea.".into(),
    )
    .expect("old chapter");
    api::bookmark(db.clone(), saved.id, 1, true).expect("bookmark");
    api::set_position(db.clone(), saved.id, 1, 0.67).expect("position");
    (tmp, db, saved.id)
}

fn replacement(book_id: u32) -> MigrationDraft {
    MigrationDraft {
        book_id,
        target: details(
            "other",
            &[("c", "Closing"), ("a", " OPENING "), ("extra", "Epilogue")],
        ),
        choices: vec![],
    }
}

fn publication(db: &str, id: u32) -> (u32, f64) {
    rusqlite::Connection::open(db)
        .expect("reopen")
        .query_row(
            "SELECT publication_status,last_updated FROM books WHERE id=?",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .expect("publication")
}

#[test]
fn publication_changes_only_on_acceptance_and_undo_restores_both_values() {
    for (incoming, expected) in [
        (None, 5),
        (Some(0), 5),
        (Some(2), 2),
        (Some(4), 4),
        (Some(6), 6),
    ] {
        let (_tmp, db, id) = seed();
        let conn = rusqlite::Connection::open(&db).expect("database");
        conn.execute(
            "UPDATE books SET publication_status=5,last_updated=42.125 WHERE id=?",
            [id],
        )
        .expect("saved data");
        let mut draft = replacement(id);
        draft.target.publication_status = incoming;
        let review = api::preview_migration(db.clone(), draft.clone()).expect("review");
        assert_eq!(publication(&db, id), (5, 42.125));
        let now = || {
            conn.query_row("SELECT unixepoch('subsec')", [], |row| row.get::<_, f64>(0))
                .expect("clock")
        };
        let before = now();
        api::apply_migration(db.clone(), draft, review.token).expect("replace");
        let (status, checked) = publication(&db, id);
        assert_eq!(status, expected);
        assert!((before..=now()).contains(&checked));
        let active = api::linked_state(db.clone(), id)
            .expect("read")
            .expect("linked");
        assert_eq!(active.details.publication_status, Some(expected));
        api::release_idle_library(db.clone());
        api::undo_migration(db.clone(), id, active.revision).expect("undo");
        assert_eq!(publication(&db, id), (5, 42.125));
    }
}

#[test]
fn publication_review_covers_the_target_and_current_source_metadata() {
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("migration");
    let mut draft = replacement(id);
    draft.target.publication_status = Some(7);
    assert!(preview_migration(&mut repo, draft.clone()).is_err());
    draft.target.publication_status = Some(2);
    let review = preview_migration(&mut repo, draft.clone()).expect("review");
    let mut changed = draft.clone();
    changed.target.publication_status = Some(4);
    assert!(apply_migration(&mut repo, changed, &review.token).is_err());
    let conn = rusqlite::Connection::open(&db).expect("database");
    for update in [
        "UPDATE books SET publication_status=6 WHERE id=?",
        "UPDATE books SET last_updated=123.25 WHERE id=?",
    ] {
        let review = preview_migration(&mut repo, draft.clone()).expect("current review");
        conn.execute(update, [id]).expect("another source check");
        assert!(apply_migration(&mut repo, draft.clone(), &review.token).is_err());
    }
    assert_eq!(publication(&db, id), (6, 123.25));
    assert!(
        !migration_origin(&mut repo, id)
            .expect("origin")
            .expect("linked")
            .can_undo
    );
}

#[test]
fn publication_upgrade_keeps_a_pending_v26_undo() {
    let (_tmp, db, id) = seed();
    let draft = replacement(id);
    let review = api::preview_migration(db.clone(), draft.clone()).expect("preview");
    api::apply_migration(db.clone(), draft, review.token).expect("migrate");
    let active = api::linked_state(db.clone(), id)
        .expect("source")
        .expect("linked");
    api::release_idle_library(db.clone());
    let conn = rusqlite::Connection::open(&db).expect("database");
    conn.execute_batch(
        "ALTER TABLE migration_undo DROP COLUMN publication_status;
         ALTER TABLE migration_undo DROP COLUMN last_updated;
         ALTER TABLE books DROP COLUMN publication_status;
         ALTER TABLE books DROP COLUMN last_updated;
         PRAGMA user_version=26;",
    )
    .expect("v26");
    let mut repo = open(&db).expect("repo");
    assert!(
        migration_origin(&mut repo, id)
            .expect("origin")
            .expect("linked")
            .can_undo
    );
    assert_eq!(
        conn.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("version"),
        26
    );
    undo_migration(&mut repo, id, active.revision).expect("undo after upgrade");
    assert_eq!(publication(&db, id), (0, 0.0));
    let prior = linked_state(&mut repo, id)
        .expect("source")
        .expect("restored");
    assert_eq!(prior.details.source_id, "reader:first");
    assert_eq!(prior.details.publication_status, None);
}

#[test]
fn an_old_reader_cannot_reclaim_progress_after_source_replacement_or_undo() {
    let (_tmp, db, id) = seed();
    let first = api::reader_position(db.clone(), id).expect("position");
    let save = |chapter, revision: &str| {
        api::set_position_checked(db.clone(), id, chapter, 0.1, revision.into())
    };
    assert_eq!(
        save(0, &first.revision).expect_err("not stored"),
        "collection.unavailable"
    );
    assert_eq!(
        api::reader_position(db.clone(), id).expect("unchanged"),
        first
    );
    let draft = replacement(id);
    let plan = api::preview_migration(db.clone(), draft.clone()).expect("review");
    api::apply_migration(db.clone(), draft, plan.token).expect("apply");
    let moved = save(1, &first.revision).expect("conflict");
    assert!(!moved.saved);
    assert_eq!(moved.current.progress, first.progress);
    let active = linked_state(&mut open(&db).expect("open"), id)
        .expect("mapping")
        .expect("linked");
    api::undo_migration(db.clone(), id, active.revision).expect("undo");
    for revision in [&first.revision, &moved.current.revision] {
        let result = save(1, revision).expect("old session");
        assert!(!result.saved);
        assert_eq!(result.current.progress, first.progress);
    }
}

#[test]
fn review_does_not_mutate_and_sparse_replacement_preserves_chapter_ordinals() {
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("migration");
    let old = linked_state(&mut repo, id)
        .expect("lookup")
        .expect("linked");
    let draft = replacement(id);
    let review = preview_migration(&mut repo, draft.clone()).expect("review");
    assert_eq!((review.matched, review.unmatched), (2, 1));
    assert_eq!(review.append, [2]);
    assert_eq!(
        review
            .rows
            .iter()
            .map(|r| (r.index, r.target_index, r.reason.as_str()))
            .collect::<Vec<_>>(),
        [
            (0, Some(1), "title"),
            (1, None, "unmatched"),
            (2, Some(0), "title")
        ]
    );
    assert!(review.rows[1].available && review.rows[1].bookmarked);
    assert_eq!(
        linked_state(&mut repo, id).expect("unmodified").as_ref(),
        Some(&old)
    );

    let result = apply_migration(&mut repo, draft.clone(), &review.token).expect("apply");
    assert_eq!(
        (
            result.id,
            result.chapter_count,
            result.chapter,
            result.progress,
            result.downloaded
        ),
        (id, 4, 1, 0.67, 1)
    );
    let active = linked_state(&mut repo, id)
        .expect("lookup")
        .expect("active");
    assert_eq!(active.ordinals, [0, 2, 3]);
    assert_eq!(active.details.chapters[0].url, "https://other.example/a");
    assert_eq!(active.details.chapters[1].url, "https://other.example/c");
    assert!(active.revision > old.revision);
    assert!(api::contents(db.clone(), id).expect("chapters")[1].bookmarked);
    assert_eq!(
        api::read_chapter(db.clone(), id, 1).expect("cached").text,
        "Quiet sea."
    );
    assert!(apply_migration(&mut repo, draft, &review.token).is_err());
    assert!(
        migration_origin(&mut repo, id)
            .expect("origin")
            .expect("book")
            .can_undo
    );

    let restored = undo_migration(&mut repo, id, active.revision).expect("undo");
    assert_eq!((restored.id, restored.chapter_count), (id, 4));
    let prior = linked_state(&mut repo, id)
        .expect("lookup")
        .expect("previous");
    assert_eq!(prior.details, old.details);
    assert_eq!(prior.ordinals, old.ordinals);
    assert!(prior.revision > active.revision);
    assert!(undo_migration(&mut repo, id, prior.revision).is_err());
}

#[test]
fn refresh_targets_are_bounded_ordered_and_omit_chapter_data_and_local_books() {
    let (dir, db, first) = seed();
    let mut repo = open(&db).expect("repo");
    let other = api::link_source_book(db.clone(), details("other", &[("one", "New")]))
        .expect("second book");
    let path = dir.path().join("local.txt");
    std::fs::write(&path, "Chapter 1\nLocal content.").expect("local text");
    let local = api::import_file(db.clone(), path.display().to_string()).expect("local book");
    let targets =
        refresh_targets(&mut repo, &[other.id, local.id, u32::MAX, first]).expect("targets");
    assert_eq!(
        targets.iter().map(|t| t.book_id).collect::<Vec<_>>(),
        [other.id, first]
    );
    assert_eq!(
        serde_json::to_value(&targets[1]).expect("contract"),
        serde_json::json!({
            "bookId": first, "revision": 0, "sourceId": "reader:first",
            "bookUrl": "https://first.example/book", "title": "Sea", "author": "River"
        }),
    );
    let full: Vec<_> = (1..=128).collect();
    assert_eq!(
        refresh_targets(&mut repo, &full).expect("full page").len(),
        2
    );

    // Reject malformed pages before trying to open or initialize any library.
    let absent = dir.path().join("missing.db");
    let mut missing = open(&absent.display().to_string()).expect("configure");
    for ids in [vec![], vec![0], vec![first, first], (1..=129).collect()] {
        assert_eq!(
            refresh_targets(&mut missing, &ids).expect_err("invalid"),
            "refresh.invalid"
        );
    }
    assert!(refresh_targets(&mut missing, &[first]).is_err());
    assert!(!absent.exists());
}

#[test]
fn counted_refresh_uses_current_source_and_actual_inserts_after_sparse_replacement() {
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("repo");
    let old = linked_state(&mut repo, id).expect("read").expect("linked");
    let draft = replacement(id);
    let review = preview_migration(&mut repo, draft.clone()).expect("preview");
    apply_migration(&mut repo, draft, &review.token).expect("switch");
    let targets = refresh_targets(&mut repo, &[id]).expect("targets");
    let current = &targets[0];
    assert_eq!(current.source_id, "reader:other");
    assert_eq!(current.book_url, "https://other.example/book");
    assert!(current.revision > old.revision);
    let more = details(
        "other",
        &[("d", "Afterword"), ("c", "Retitled"), ("d", "Duplicate")],
    );
    let mut invalid = more.clone();
    invalid.book_url = "https://private@other.example/book".into();
    assert_eq!(
        refresh_linked_book_counted(&mut repo, id, current.revision, invalid)
            .expect_err("invalid identity"),
        "refresh.invalid"
    );
    let mut different_source = more.clone();
    different_source.source_id = "reader:replacement".into();
    let mut different_book = more.clone();
    different_book.book_url = "https://other.example/another".into();
    for (revision, details) in [
        (old.revision, more.clone()),
        (current.revision, old.details),
        (current.revision, different_source),
        (current.revision, different_book),
    ] {
        assert_eq!(
            refresh_linked_book_counted(&mut repo, id, revision, details).expect_err("changed"),
            "refresh.stale"
        );
    }
    for added in [1, 0] {
        let saved = refresh_linked_book_counted(&mut repo, id, current.revision, more.clone())
            .expect("refresh");
        assert_eq!(
            (saved.book.id, saved.book.chapter_count, saved.added),
            (id, 5, added)
        );
    }
    let final_state = linked_state(&mut repo, id).expect("state").expect("linked");
    assert_eq!(final_state.ordinals, [0, 2, 3, 4]);
    assert_eq!(final_state.details.chapters[1].title, "Retitled");
    assert_eq!(final_state.details.chapters[3].title, "Afterword");
    assert_eq!(
        api::read_chapter(db, id, 1).expect("offline").text,
        "Quiet sea."
    );
}

#[test]
fn failed_refresh_rolls_back_metadata_and_concurrent_retries_count_only_once() {
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("repo");
    let before = linked_state(&mut repo, id).expect("state").expect("linked");
    let revision = before.revision;
    let mut more = details("first", &[("one", "Retitled"), ("new", "New")]);
    more.title = "Updated".into();
    let conn = rusqlite::Connection::open(&db).expect("database");
    conn.execute_batch(
        "CREATE TRIGGER reject_refresh BEFORE INSERT ON linked_chapters
         WHEN NEW.ordinal=3 BEGIN SELECT RAISE(ABORT,'private detail'); END;",
    )
    .expect("reject late insert");
    assert_eq!(
        refresh_linked_book_counted(&mut repo, id, revision, more.clone()).expect_err("rollback"),
        "refresh.storage"
    );
    assert_eq!(
        linked_state(&mut repo, id).expect("unchanged"),
        Some(before)
    );
    assert_eq!(api::contents(db.clone(), id).expect("unchanged").len(), 3);
    conn.execute_batch("DROP TRIGGER reject_refresh")
        .expect("retry");

    let sync = std::sync::Arc::new(std::sync::Barrier::new(2));
    let attempts = [0, 1].map(|_| {
        let sync = sync.clone();
        let db = db.clone();
        let more = more.clone();
        std::thread::spawn(move || {
            let mut repo = open(&db).expect("writer");
            sync.wait();
            refresh_linked_book_counted(&mut repo, id, revision, more).expect("refresh")
        })
    });
    let mut counts = attempts.map(|attempt| {
        let saved = attempt.join().expect("writer");
        assert_eq!(saved.book.chapter_count, 4);
        saved.added
    });
    counts.sort_unstable();
    assert_eq!(counts, [0, 1]);
}

#[test]
fn repeated_reader_save_keeps_the_same_sqlite_body_and_rechecks_its_identity() {
    use nextreader_engine::domain::migration::store_linked_download;

    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("open");
    let url = "https://first.example/one";
    store_linked_download(&mut repo, id, 0, 0, url, "A new dawn.").expect("first open");
    api::release_idle_library(db.clone());
    let conn = rusqlite::Connection::open(&db).expect("reopen");
    conn.execute_batch(
        "CREATE TRIGGER observe_duplicate_body BEFORE UPDATE OF body ON chapters
         WHEN OLD.available=1 AND OLD.body=NEW.body
         BEGIN SELECT RAISE(ABORT, 'unexpected duplicate write'); END;",
    )
    .expect("protect existing body");
    drop(conn);
    let mut reopened = open(&db).expect("reopen repository");
    store_linked_download(&mut reopened, id, 0, 0, url, "A new dawn.").expect("duplicate");
    assert!(store_linked_download(&mut reopened, id, 1, 0, url, "A new dawn.").is_err());
    assert!(store_linked_download(&mut reopened, id, 0, 1, url, "Quiet sea.").is_err());
    assert_eq!(
        api::read_chapter(db.clone(), id, 0)
            .expect("local text")
            .text,
        "A new dawn."
    );
    assert_eq!(api::list_books(db).expect("summary")[0].downloaded, 2);
}

#[test]
fn guarded_operations_reject_stale_callbacks_and_refresh_appends_after_all_ordinals() {
    use nextreader_engine::domain::migration::{
        evict_linked_chapters, refresh_linked_book, store_linked_download,
    };
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("repo");
    let old = linked_state(&mut repo, id).expect("before").expect("old");
    let draft = replacement(id);
    let plan = preview_migration(&mut repo, draft.clone()).expect("preview");
    apply_migration(&mut repo, draft, &plan.token).expect("apply");
    let active = linked_state(&mut repo, id).expect("after").expect("new");
    let rev = active.revision;
    let remote = &active.details.chapters[1].url;
    assert!(store_linked_download(&mut repo, id, old.revision, 2, remote, "stale").is_err());
    assert!(store_linked_download(&mut repo, id, rev, 1, remote, "wrong index").is_err());
    assert!(refresh_linked_book(&mut repo, id, old.revision, old.details.clone()).is_err());
    assert!(refresh_linked_book(&mut repo, id, rev, old.details.clone()).is_err());
    assert_eq!(api::list_books(db.clone()).expect("shelf").len(), 1);
    store_linked_download(&mut repo, id, rev, 2, remote, "New text.").expect("fill correct index");
    assert!(
        evict_linked_chapters(&mut repo, id, old.revision, std::slice::from_ref(remote)).is_err()
    );
    assert!(
        evict_linked_chapters(
            &mut repo,
            id,
            rev,
            &[remote.clone(), "https://other.example/missing".into()]
        )
        .is_err()
    );
    let more = details("other", &[("d", "Afterword"), ("c", "Closing again")]);
    let summary = refresh_linked_book(&mut repo, id, rev, more).expect("refresh");
    assert_eq!((summary.chapter_count, summary.downloaded), (5, 2));
    assert_eq!(
        api::read_chapter(db.clone(), id, 2).expect("retained").text,
        "New text."
    );
    assert_eq!(
        linked_state(&mut repo, id)
            .expect("lookup")
            .expect("active")
            .ordinals,
        [0, 2, 3, 4]
    );
    assert_eq!(
        evict_linked_chapters(&mut repo, id, rev, &[remote.clone(), remote.clone()])
            .expect("evict"),
        1
    );
    assert!(api::read_chapter(db.clone(), id, 2).is_err());
    undo_migration(&mut repo, id, rev).expect("undo");
    assert!(
        store_linked_download(
            &mut repo,
            id,
            old.revision,
            1,
            &old.details.chapters[1].url,
            "late old response"
        )
        .is_err()
    );
    assert_eq!(
        api::read_chapter(db, id, 1).expect("original").text,
        "Quiet sea."
    );
}

#[test]
fn stale_or_ambiguous_manual_choices_and_unsafe_targets_never_replace_the_original() {
    use nextreader_engine::domain::migration::MigrationChoice;
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("repo");
    let old = linked_state(&mut repo, id).expect("before");
    let mut draft = replacement(id);
    draft.target.chapters[2].title = "Opening".into();
    let review = preview_migration(&mut repo, draft.clone()).expect("review");
    assert_eq!(review.rows[0].reason, "ambiguous");
    assert_eq!(review.rows[0].target_index, None);
    draft.choices = vec![MigrationChoice {
        index: 0,
        target_index: Some(1),
    }];
    let confirmed = preview_migration(&mut repo, draft.clone()).expect("override");
    assert!(apply_migration(&mut repo, draft.clone(), &review.token).is_err());
    for (index, target_index) in [(0, None), (1, Some(1)), (3, Some(2)), (2, Some(15))] {
        let mut invalid = draft.clone();
        invalid.choices.push(MigrationChoice {
            index,
            target_index,
        });
        assert!(preview_migration(&mut repo, invalid).is_err());
    }
    for url in [
        "https://other.example/a",
        "https://a.example/other",
        "http://other.example/",
        "https://user@other.example/a",
        "https://other.example/c#fragment",
        "https://127.0.0.1/data",
    ] {
        let mut invalid = draft.clone();
        invalid.target.chapters[0].url = url.into();
        assert!(preview_migration(&mut repo, invalid).is_err());
    }
    let mut changed = draft.clone();
    changed.target.chapters[0].title = "Edited".into();
    assert!(apply_migration(&mut repo, changed, &confirmed.token).is_err());
    api::bookmark(db.clone(), id, 0, true).expect("saved since review");
    assert!(apply_migration(&mut repo, draft.clone(), &confirmed.token).is_err());
    api::link_source_book(db, draft.target.clone()).expect("already saved elsewhere");
    assert!(preview_migration(&mut repo, draft).is_err());
    assert_eq!(linked_state(&mut repo, id).expect("unchanged"), old);
}

#[test]
fn failed_inspection_creates_no_file_and_failed_apply_rolls_back_every_mapping() {
    let (dir, db, id) = seed();
    let missing = dir.path().join("absent.db");
    let mut empty = open(&missing.display().to_string()).expect("configure");
    let draft = replacement(id);
    assert!(preview_migration(&mut empty, draft.clone()).is_err());
    assert!(!missing.exists());
    let mut repo = open(&db).expect("repo");
    let old = linked_state(&mut repo, id).expect("before");
    let previous = publication(&db, id);
    let preview = preview_migration(&mut repo, draft.clone()).expect("review");
    let conn = rusqlite::Connection::open(&db).expect("database");
    conn.execute_batch(
        "CREATE TRIGGER fail_mapping BEFORE INSERT ON linked_chapters
        WHEN NEW.ordinal=3 BEGIN SELECT RAISE(ABORT,'late failure'); END;",
    )
    .expect("abort");
    assert!(apply_migration(&mut repo, draft.clone(), &preview.token).is_err());
    assert_eq!(linked_state(&mut repo, id).expect("untouched"), old);
    assert_eq!(publication(&db, id), previous);
    assert_eq!(api::contents(db.clone(), id).expect("toc").len(), 3);
    assert!(
        !migration_origin(&mut repo, id)
            .expect("lookup")
            .expect("source")
            .can_undo
    );
    conn.execute_batch("DROP TRIGGER fail_mapping")
        .expect("release");
    let sync = std::sync::Arc::new(std::sync::Barrier::new(2));
    let attempts = [0, 1].map(|_| {
        let sync = sync.clone();
        let db = db.clone();
        let token = preview.token.clone();
        let draft = draft.clone();
        std::thread::spawn(move || {
            let mut client = open(&db).expect("writer");
            sync.wait();
            apply_migration(&mut client, draft, &token).is_ok()
        })
    });
    assert_eq!(
        attempts
            .into_iter()
            .map(|t| t.join().expect("writer") as u32)
            .sum::<u32>(),
        1
    );
    let active = linked_state(&mut repo, id).expect("after").expect("active");
    api::link_source_book(db, old.expect("linked").details)
        .expect("previous now owned by another book");
    assert!(undo_migration(&mut repo, id, active.revision).is_err());
    assert_eq!(
        linked_state(&mut repo, id).expect("still active"),
        Some(active)
    );
}

#[test]
fn remote_covers_are_limited_to_checked_still_images_on_the_current_source() {
    use image::{DynamicImage, ImageFormat};
    use nextreader_engine::domain::migration::save_linked_cover;
    let (tmp, db, id) = seed();
    let mut repo = open(&db).expect("repo");
    let initial = linked_state(&mut repo, id).expect("link").expect("linked");
    let revision = initial.revision;
    let url = "https://first.example/cover";
    let encode = |image: DynamicImage, format| {
        let mut buffer = std::io::Cursor::new(Vec::new());
        image.write_to(&mut buffer, format).expect("image fixture");
        buffer.into_inner()
    };
    let jpg = encode(DynamicImage::new_rgb8(4, 6), ImageFormat::Jpeg);
    let png = encode(DynamicImage::new_rgba8(4, 6), ImageFormat::Png);
    for bytes in [&jpg, &png] {
        assert!(
            save_linked_cover(&mut repo, id, revision, url, bytes)
                .expect("cover")
                .has_cover
        );
        assert_eq!(
            api::cover(db.clone(), id).expect("stored").as_deref(),
            Some(bytes.as_slice())
        );
    }
    for invalid in [
        "https://not-first.example/cover",
        "http://first.example/cover",
        "https://first.example/cover#hidden",
    ] {
        assert!(save_linked_cover(&mut repo, id, revision, invalid, &jpg).is_err());
    }
    for bytes in [
        b"<svg>bad</svg>".to_vec(),
        jpg[..jpg.len() / 2].to_vec(),
        png[..25].to_vec(),
        vec![0; 4 * 1024 * 1024 + 1],
        encode(DynamicImage::new_rgb8(4097, 1), ImageFormat::Png),
        encode(DynamicImage::new_rgba8(2048, 2049), ImageFormat::Png),
    ] {
        assert!(save_linked_cover(&mut repo, id, revision, url, &bytes).is_err());
    }
    let draft = replacement(id);
    let review = preview_migration(&mut repo, draft.clone()).expect("review");
    apply_migration(&mut repo, draft, &review.token).expect("switch");
    assert!(
        save_linked_cover(&mut repo, id, revision, "https://other.example/cover", &jpg).is_err()
    );
    assert_eq!(
        api::cover(db.clone(), id).expect("still original"),
        Some(png.clone())
    );
    let backup = tmp.path().join("covers.nrb").display().to_string();
    std::fs::write(&backup, api::backup_library(db).expect("backup")).expect("file");
    let target = tmp.path().join("copy.db").display().to_string();
    api::restore_backup(target.clone(), backup, true).expect("restore");
    assert_eq!(api::cover(target, id).expect("restored"), Some(png));
}

#[test]
fn old_calls_cannot_change_reused_urls_and_explicit_add_keeps_the_existing_migrated_book() {
    use nextreader_engine::{
        data::{annotations, linked},
        domain::{
            annotations::evict_chapters,
            linked::{LinkedRepository, evict_download, save_download},
            migration::store_linked_download,
        },
    };
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("repo");
    let draft = replacement(id);
    let review = preview_migration(&mut repo, draft.clone()).expect("review");
    apply_migration(&mut repo, draft.clone(), &review.token).expect("switch");
    let active = linked_state(&mut repo, id).expect("after").expect("active");
    let mut old = linked::open(&db).expect("legacy interface");
    assert!(
        old.linked_details(id).is_err(),
        "sparse mappings require explicit ordinals"
    );
    let saved = api::link_source_book(db.clone(), draft.target).expect("explicit add again");
    assert_eq!((saved.id, saved.chapter_count), (id, 4));
    let links = linked_state(&mut repo, id)
        .expect("after add")
        .expect("active");
    assert_eq!(links.revision, active.revision);
    assert_eq!(links.ordinals, [0, 2, 3]);
    let url = &links.details.chapters[0].url;
    store_linked_download(&mut repo, id, links.revision, 0, url, "Still current.")
        .expect("guarded");
    assert!(save_download(&mut old, id, url, "stale").is_err());
    assert!(evict_download(&mut old, id, url).is_err());
    assert!(
        evict_chapters(
            &mut annotations::open(&db).expect("batch"),
            id,
            std::slice::from_ref(url)
        )
        .is_err()
    );
    assert_eq!(
        api::read_chapter(db.clone(), id, 0).expect("original").text,
        "Still current."
    );
    undo_migration(&mut repo, id, links.revision).expect("undo");
    assert!(
        save_download(
            &mut old,
            id,
            "https://first.example/two",
            "previous callback"
        )
        .is_err()
    );
    assert_eq!(
        api::read_chapter(db, id, 1).expect("preserved").text,
        "Quiet sea."
    );
}

#[test]
fn preview_never_upgrades_a_v5_database_and_apply_preserves_positions() {
    let tmp = tempfile::tempdir().expect("folder");
    let db = tmp.path().join("v5.db").display().to_string();
    let conn = rusqlite::Connection::open(&db).expect("v5");
    for migration in [
        include_str!("../../src/data/library.sql"),
        include_str!("../../src/data/categories.sql"),
        include_str!("../../src/data/activity.sql"),
        include_str!("../../src/data/linked.sql"),
        include_str!("../../src/data/annotations.sql"),
    ] {
        conn.execute_batch(migration).expect("schema");
    }
    conn.execute_batch(
        "INSERT INTO books(id,digest,title,author,chapter_count,progress,last_read)
        VALUES(7,zeroblob(32),'Sea','A.',1,0.25,42);
        INSERT INTO chapters(book_id,ordinal,title,body,bookmarked,was_read,added_at,visited_at)
        VALUES(7,0,'Opening','A tide.',1,1,20,42);
        INSERT INTO linked_books VALUES(7,'test','https://first.example/book','');
        INSERT INTO linked_chapters VALUES(7,0,'https://first.example/one');",
    )
    .expect("book");
    let version = || {
        conn.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("version")
    };
    let draft = replacement(7);
    let review = api::preview_migration(db.clone(), draft.clone()).expect("preview");
    assert_eq!(version(), 5);
    let state = api::linked_state(db.clone(), 7)
        .expect("read")
        .expect("existing");
    assert_eq!(state.revision, 0);
    let mut repo = open(&db).expect("read-only repo");
    let targets = refresh_targets(&mut repo, &[7]).expect("legacy target");
    assert_eq!((targets[0].book_id, targets[0].revision), (7, 0));
    assert_eq!(version(), 5);
    let saved = api::apply_migration(db.clone(), draft, review.token).expect("upgrade");
    assert_eq!(version(), nextreader_engine::data::sqlite::SCHEMA_VERSION);
    assert_eq!((saved.id, saved.progress, saved.last_read), (7, 0.25, 42.0));
    assert_eq!(
        api::read_chapter(db, 7, 0).expect("original").text,
        "A tide."
    );
}

#[test]
fn catalog_link_recognizes_source_and_key_without_saving_or_toggling_favorite() {
    let (_tmp, db, id) = seed();
    api::mark_as_read(db.clone(), id, 0, true).expect("one read chapter");
    let inspect = |source: &str, key: &str, chapter: Option<&str>| {
        api::linked_catalog(
            db.clone(),
            source.into(),
            key.into(),
            chapter.map(str::to_owned),
        )
        .expect("catalog lookup")
    };
    let source = "reader:first";
    let key = "https://first.example/book";
    let before = api::list_books(db.clone()).expect("books");
    // Match canonicalized keys only. Neither display names nor integer ids are inputs.
    let link = inspect(source, "https://FIRST.EXAMPLE:443/./book", None).expect("saved");
    assert_eq!(
        (link.book.id, link.book.chapter_count, link.read),
        (id, 3, 1)
    );
    assert_eq!((link.book.chapter, link.book.progress), (1, 0.67));
    assert!(!link.book.favorite);
    assert_eq!((link.revision, link.ordinal), (0, None));
    assert!(inspect("reader:other", key, None).is_none());
    assert!(inspect(source, "https://first.example/book?other", None).is_none());
    let saved = inspect(source, key, Some("https://first.example:443/two")).expect("link");
    assert_eq!(saved.ordinal, Some(1));
    let remote = inspect(source, key, Some("https://first.example/four")).expect("same book");
    assert_eq!(remote.ordinal, None);
    assert_eq!(
        serde_json::to_value(before).expect("before"),
        serde_json::to_value(api::list_books(db.clone()).expect("books")).expect("after")
    );
    assert!(api::contents(db.clone(), id).expect("rows")[1].bookmarked);
    api::set_favorite(db.clone(), id, true).expect("star");
    assert!(inspect(source, key, None).expect("starred").book.favorite);
    api::remove_book(db.clone(), id).expect("remove");
    assert!(inspect(source, key, None).is_none());
}

#[test]
fn catalog_link_tracks_sparse_ordinals_and_rejects_replaced_snapshots() {
    let (_tmp, db, id) = seed();
    let mut repo = open(&db).expect("migration");
    let draft = replacement(id);
    let review = preview_migration(&mut repo, draft.clone()).expect("review");
    let lookup = |host: &str, path: &str| {
        api::linked_catalog(
            db.clone(),
            format!("reader:{host}"),
            format!("https://{host}.example/book"),
            Some(format!("https://{host}.example/{path}")),
        )
        .expect("lookup")
    };
    let initial = lookup("first", "two").expect("old");
    apply_migration(&mut repo, draft, &review.token).expect("apply");
    assert!(lookup("first", "two").is_none());
    let current = lookup("other", "c").expect("active");
    assert_eq!((current.book.id, current.ordinal), (id, Some(2)));
    assert_eq!(lookup("other", "extra").expect("appended").ordinal, Some(3));
    assert!(lookup("other", "two").expect("unmatched").ordinal.is_none());
    assert_ne!(initial.revision, current.revision);
    undo_migration(&mut repo, id, current.revision).expect("undo");
    let restored = lookup("first", "two").expect("restored");
    assert_eq!((restored.book.id, restored.ordinal), (id, Some(1)));
    assert_ne!(initial.revision, restored.revision);
    assert!(lookup("other", "c").is_none());
}

#[test]
fn catalog_lookup_never_creates_a_library_or_exports_provider_inputs_in_errors() {
    let temp = tempfile::tempdir().expect("workspace");
    let file = temp.path().join("not-created.db");
    let lookup = |source: &str, key: &str, chapter: Option<&str>| {
        api::linked_catalog(
            file.display().to_string(),
            source.into(),
            key.into(),
            chapter.map(str::to_owned),
        )
    };
    let book = "https://first.example/book";
    assert!(lookup("reader:first", book, None).expect("fresh").is_none());
    assert!(!file.exists());
    for id in ["", "invalid source", &"x".repeat(513)] {
        assert_eq!(
            lookup(id, book, None).expect_err("invalid id"),
            "catalog.invalid"
        );
    }
    // A permitted source may use opaque, preview-only keys. They cannot match a saved link.
    assert!(
        lookup("reader:first", "opaque-key", None)
            .expect("preview")
            .is_none()
    );
    assert!(!file.exists());
    std::fs::write(&file, b"broken fixture").expect("fixture");
    let private = "https://first.example/book?private=fixture";
    assert_eq!(
        lookup("reader:first", private, None).expect_err("corrupt"),
        "catalog.library"
    );
    assert_eq!(std::fs::read(&file).expect("inspect"), b"broken fixture");
}

#[test]
fn catalog_add_never_replaces_a_concurrent_insert_or_an_existing_link() {
    let (_tmp, db, id) = seed();
    let mut stale = details("first", &[("two", "Wrong title"), ("four", "Later")]);
    stale.title = "Wrong book".into();
    stale.book_url = "https://FIRST.EXAMPLE:443/./book".into();
    let before = api::linked_book(db.clone(), id).expect("before");
    assert!(
        api::add_source_book(db.clone(), stale)
            .expect("changed link")
            .is_none()
    );
    assert_eq!(
        serde_json::to_value(api::linked_book(db.clone(), id).expect("after")).expect("serialize"),
        serde_json::to_value(before).expect("serialize")
    );
    let current = api::list_books(db.clone()).expect("books");
    assert_eq!(
        (
            current[0].id,
            current[0].chapter_count,
            current[0].chapter,
            current[0].progress
        ),
        (id, 3, 1, 0.67)
    );
    assert!(api::contents(db.clone(), id).expect("old rows")[1].bookmarked);
    let start = std::sync::Arc::new(std::sync::Barrier::new(2));
    let jobs = ["Left", "Right"].map(|title| {
        let db = db.clone();
        let start = start.clone();
        std::thread::spawn(move || {
            let mut input = details("second", &[(title, title)]);
            input.title = title.into();
            start.wait();
            api::add_source_book(db, input).expect("serialized insert")
        })
    });
    let winners = jobs
        .into_iter()
        .filter_map(|job| job.join().expect("thread"))
        .collect::<Vec<_>>();
    assert_eq!(winners.len(), 1);
    let winner = &winners[0];
    let row = api::linked_book(db.clone(), winner.id)
        .expect("link")
        .expect("saved");
    assert_eq!(row.chapters.len(), 1);
    assert_eq!(row.title, winner.title);
    assert_eq!(row.chapters[0].title, winner.title);
    assert_eq!(api::list_books(db).expect("two links").len(), 2);
}
