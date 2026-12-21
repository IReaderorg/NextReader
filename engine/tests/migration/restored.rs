use super::legacy::{book, fixture};
use nextreader_engine::{
    api,
    data::{migration::open, restore::restore},
    domain::{
        annotations::AnnotationDraft,
        linked::{LinkedChapter, LinkedDetails},
        migration::{
            MigrationDraft, apply_migration, linked_state, migration_origin, preview_migration,
            store_linked_download, undo_migration,
        },
    },
};

fn same_source(id: u32) -> MigrationDraft {
    MigrationDraft {
        book_id: id,
        target: LinkedDetails {
            genres: None,
            source_id: "-21".into(),
            book_url: "https://original.example/harbour".into(),
            title: "The Harbour".into(),
            author: "E. Rivers".into(),
            synopsis: "Original location.".into(),
            publication_status: None,
            chapters: [("two", "New title"), ("one", "Opening"), ("three", "Added")]
                .map(|(key, title)| LinkedChapter {
                    uploaded_at_ms: None,
                    url: format!("https://original.example/{key}"),
                    title: title.into(),
                })
                .to_vec(),
        },
        choices: vec![],
    }
}

#[test]
fn restored_source_matches_exact_keys_and_keeps_offline_state_on_reconnect_and_undo() {
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    let categories = api::categories_for_book(db.clone(), id).expect("collections");
    let mark = api::create_annotation(
        db.clone(),
        AnnotationDraft {
            book_id: id,
            index: 1,
            start_utf16: 5,
            end_utf16: 8,
            quote: "the".into(),
            note: "note".into(),
            color: 0,
        },
    )
    .expect("highlight");
    let mut repo = open(&db).expect("open");
    let source = migration_origin(&mut repo, id)
        .expect("lookup")
        .expect("restored");
    assert_eq!(source.legacy_source_id.as_deref(), Some("-21"));
    assert_eq!(source.legacy_book_key.as_deref(), Some("/harbour"));
    assert!(source.source_id.is_none());
    let draft = same_source(id);
    let review = preview_migration(&mut repo, draft.clone()).expect("review");
    assert_eq!(
        review
            .rows
            .iter()
            .map(|r| (r.index, r.target_index, r.reason.as_str(), r.notes))
            .collect::<Vec<_>>(),
        [(0, Some(1), "url", 0), (1, Some(0), "url", 1)]
    );
    let saved = apply_migration(&mut repo, draft, &review.token).expect("reconnect");
    assert_eq!(
        (
            saved.id,
            saved.chapter,
            saved.progress,
            saved.chapter_count,
            saved.downloaded
        ),
        (id, 1, 0.625, 3, 1)
    );
    assert!(saved.favorite);
    let links = linked_state(&mut repo, id).expect("links").expect("active");
    assert_eq!(links.ordinals, [0, 1, 2]);
    store_linked_download(
        &mut repo,
        id,
        links.revision,
        0,
        &links.details.chapters[0].url,
        "Downloaded now.",
    )
    .expect("fill missing");
    assert_eq!(
        api::read_chapter(db.clone(), id, 0).expect("new").text,
        "Downloaded now."
    );
    assert_eq!(
        api::read_chapter(db.clone(), id, 1).expect("original").text,
        "From the sea."
    );
    assert_eq!(
        api::categories_for_book(db.clone(), id).expect("collections"),
        categories
    );
    assert_eq!(
        api::list_annotations(db.clone(), id, None, 0, 10).expect("notes"),
        [mark]
    );
    assert_eq!(
        restore(&db, &path, true)
            .expect("repeat original")
            .duplicates,
        1
    );
    let undo = undo_migration(&mut repo, id, links.revision).expect("undo");
    assert_eq!((undo.downloaded, undo.chapter_count), (2, 3));
    assert!(linked_state(&mut repo, id).expect("inactive").is_none());
    let chapters = api::contents(db.clone(), id).expect("toc");
    assert!(chapters[0].was_read && chapters[1].bookmarked && !chapters[2].available);
    assert!(api::linked_ids(db).expect("unlinked").is_empty());
}

#[test]
fn archives_keep_sparse_links_legacy_provenance_and_duplicate_protection_across_undo() {
    let (tmp, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("import");
    let original = api::backup_library(db.clone()).expect("before");
    let id = api::list_books(db.clone()).expect("book")[0].id;
    let mut draft = same_source(id);
    draft.target.chapters.remove(0);
    let mut repo = open(&db).expect("repo");
    let plan = preview_migration(&mut repo, draft.clone()).expect("review");
    assert_eq!((plan.matched, plan.unmatched), (1, 1));
    apply_migration(&mut repo, draft.clone(), &plan.token).expect("apply");
    let state = linked_state(&mut repo, id)
        .expect("lookup")
        .expect("active");
    assert_eq!(state.ordinals, [0, 2]);
    store_linked_download(
        &mut repo,
        id,
        state.revision,
        2,
        &state.details.chapters[1].url,
        "A new ending.",
    )
    .expect("added chapter");
    let backup = tmp.path().join("portable.nrb").display().to_string();
    let bytes = api::backup_library(db.clone()).expect("after migration");
    // The successful source check supplies a publication timestamp.
    assert_eq!(&bytes[..12], b"NextReader\x1a\x0f");
    std::fs::write(&backup, &bytes).expect("archive");
    let target = tmp.path().join("target.db").display().to_string();
    assert_eq!(
        api::restore_backup(target.clone(), backup.clone(), false)
            .expect("preview")
            .added,
        1
    );
    assert!(!std::path::Path::new(&target).exists());
    assert_eq!(
        api::restore_backup(target.clone(), backup.clone(), true)
            .expect("restore")
            .added,
        1
    );
    let mut copy = open(&target).expect("copy");
    let mapped = linked_state(&mut copy, id)
        .expect("lookup")
        .expect("active");
    assert_eq!(
        (mapped.ordinals, mapped.details),
        (state.ordinals, state.details)
    );
    let source = migration_origin(&mut copy, id)
        .expect("origin")
        .expect("restored");
    assert_eq!(source.legacy_book_key.as_deref(), Some("/harbour"));
    assert!(!source.can_undo);
    assert_eq!(
        restore(&target, &path, true)
            .expect("original import")
            .duplicates,
        1
    );
    let legacy_copy = tmp.path().join("legacy.nrb").display().to_string();
    std::fs::write(&legacy_copy, original).expect("legacy copy");
    assert_eq!(
        api::restore_backup(target.clone(), legacy_copy, true)
            .expect("legacy portable")
            .duplicates,
        1
    );
    let prior = tmp.path().join("prior.db").display().to_string();
    restore(&prior, &path, true).expect("preexisting import");
    assert_eq!(
        api::restore_backup(prior, backup.clone(), true)
            .expect("preserve legacy copy")
            .duplicates,
        1
    );
    undo_migration(&mut repo, id, state.revision).expect("undo");
    std::fs::write(&backup, api::backup_library(db).expect("after undo")).expect("save");
    let detached = tmp.path().join("detached.db").display().to_string();
    assert_eq!(
        api::restore_backup(detached.clone(), backup, true)
            .expect("restored after undo")
            .added,
        1
    );
    assert!(api::linked_ids(detached.clone()).expect("none").is_empty());
    assert_eq!(
        api::read_chapter(detached, id, 2)
            .expect("saved ending")
            .text,
        "A new ending."
    );
}

#[test]
fn restored_sessions_match_the_original_chapter_after_reconnect_and_undo() {
    use nextreader_engine::domain::statistics::ReadingSession;
    let mut reversed = book("/harbour");
    reversed.chapters.swap(0, 1);
    let (tmp, db, path) = fixture(vec![reversed]);
    let (_local, dst, original) = fixture(vec![book("/harbour")]);
    let visit = |library: &str, input: &str, index| {
        restore(library, input, true).expect("import");
        let id = api::list_books(library.into()).expect("shelf")[0].id;
        let session = ReadingSession {
            local_hour: None,
            session_id: format!("legacy-chapter-session-{index}"),
            book_id: id,
            index,
            day: 20_123,
            elapsed_ms: 60_000,
            progress: 1.0,
            listening: false,
        };
        api::record_reading(library.into(), session).expect("read");
        id
    };
    let id = visit(&db, &path, 0);
    let local_id = visit(&dst, &original, 1);
    let draft = same_source(id);
    let plan = api::preview_migration(db.clone(), draft.clone()).expect("review");
    api::apply_migration(db.clone(), draft, plan.token).expect("reconnect");
    let links = api::linked_state(db.clone(), id)
        .expect("lookup")
        .expect("linked");
    for undo in [false, true] {
        if undo {
            api::undo_migration(db.clone(), id, links.revision).expect("undo");
        }
        let archive = tmp.path().join(format!("reading-{undo}.nrb"));
        std::fs::write(&archive, api::backup_library(db.clone()).expect("archive")).expect("save");
        let file = archive.display().to_string();
        let preview = api::restore_backup_preview(dst.clone(), file.clone()).expect("preview");
        let result =
            api::restore_backup_checked(dst.clone(), file, preview.preview_id).expect("apply");
        assert_eq!((result.added, result.duplicates), (0, 1));
        let stats = api::reading_statistics(dst.clone(), 20_123).expect("summary");
        assert_eq!((stats.sessions, stats.total_seconds), (2, 120));
        assert_eq!((stats.chapters, stats.words), (1, 3));
        assert!(api::contents(dst.clone(), local_id).expect("index")[1].bookmarked);
        assert_eq!(
            api::list_books(dst.clone()).expect("shelf")[0].progress,
            0.625
        );
    }
}

#[test]
fn detached_history_follows_the_original_legacy_key_through_reconnect_and_undo() {
    use nextreader_engine::domain::statistics::ReadingSession;
    let (tmp, src, original) = fixture(vec![book("/harbour")]);
    let mut other = book("/harbour");
    other.chapters[1].key = "/different".into();
    let (_local, dst, different) = fixture(vec![other]);
    let mut reordered = book("/harbour");
    reordered.chapters.swap(0, 1);
    let (_target, target, moved) = fixture(vec![reordered]);
    let load = |db: &str, path: &str| {
        restore(db, path, true).expect("legacy");
        api::list_books(db.into()).expect("shelf")[0].id
    };
    let id = load(&src, &original);
    let local_id = load(&dst, &different);
    let moved_id = load(&target, &moved);
    let read = |db: &str, book_id, index, visit, elapsed_ms| {
        api::record_reading(
            db.into(),
            ReadingSession {
                local_hour: None,
                session_id: format!("legacy-detached-session-{visit}"),
                book_id,
                index,
                day: 20_123,
                elapsed_ms,
                progress: 1.0,
                listening: false,
            },
        )
        .expect("same chapter");
    };
    let transfer = |from: &str, to: &str, name: &str| {
        let archive = tmp.path().join(name);
        std::fs::write(&archive, api::backup_library(from.into()).expect("archive")).expect("save");
        let file = archive.display().to_string();
        let plan = api::restore_backup_preview(to.into(), file.clone()).expect("review");
        let report = api::restore_backup_checked(to.into(), file, plan.preview_id).expect("apply");
        assert_eq!((report.added, report.duplicates), (0, 1));
        assert_eq!(report.warnings, plan.report.warnings);
    };
    // Both chapters have exactly the same title, text, book and position.
    read(&dst, local_id, 1, 1, 60_000);
    read(&src, id, 1, 2, 60_000);
    let draft = same_source(id);
    let plan = api::preview_migration(src.clone(), draft.clone()).expect("review");
    api::apply_migration(src.clone(), draft, plan.token).expect("reconnect");
    transfer(&src, &dst, "paired.nrb");
    let revision = api::linked_state(src.clone(), id)
        .expect("lookup")
        .expect("linked")
        .revision;
    api::undo_migration(src.clone(), id, revision).expect("undo");
    read(&src, id, 1, 2, 90_000);
    transfer(&src, &dst, "original.nrb");
    transfer(&src, &dst, "replay.nrb");
    let stats = api::reading_statistics(dst.clone(), 20_123).expect("merged");
    assert_eq!((stats.sessions, stats.total_seconds), (2, 150));
    assert_eq!((stats.chapters, stats.words), (2, 6));
    assert!(api::contents(dst.clone(), local_id).expect("index")[1].bookmarked);
    // The local duplicate never acquired /two. A later target has /two at 0.
    transfer(&dst, &target, "detached.nrb");
    read(&target, moved_id, 0, 2, 120_000);
    transfer(&src, &target, "older.nrb");
    let after = api::reading_statistics(target, 20_123).expect("continued");
    assert_eq!((after.sessions, after.total_seconds), (2, 180));
    assert_eq!((after.chapters, after.words), (2, 6));
}

#[test]
fn detached_history_uses_the_linked_key_when_only_the_active_book_matches() {
    use nextreader_engine::domain::statistics::ReadingSession;
    let (tmp, src, path) = fixture(vec![book("/harbour")]);
    restore(&src, &path, true).expect("legacy");
    let id = api::list_books(src.clone()).expect("shelf")[0].id;
    let mut visit = ReadingSession {
        local_hour: None,
        session_id: "paired-provider-session".into(),
        book_id: id,
        index: 1,
        day: 20_123,
        elapsed_ms: 60_000,
        progress: 1.0,
        listening: false,
    };
    api::record_reading(src.clone(), visit.clone()).expect("original");
    let draft = same_source(id);
    let full = draft.target.clone();
    let mut earlier = full.clone();
    let two = earlier.chapters.remove(0);
    let plan = api::preview_migration(src.clone(), draft.clone()).expect("review");
    api::apply_migration(src.clone(), draft, plan.token).expect("pair");
    let archive = tmp.path().join("paired.nrb");
    std::fs::write(&archive, api::backup_library(src).expect("archive")).expect("save");
    let dst = tmp.path().join("linked.db").display().to_string();
    visit.book_id = api::link_source_book(dst.clone(), earlier)
        .expect("provider only")
        .id;
    let file = archive.display().to_string();
    let review = api::restore_backup_preview(dst.clone(), file.clone()).expect("preview");
    let saved =
        api::restore_backup_checked(dst.clone(), file.clone(), review.preview_id).expect("apply");
    assert_eq!((saved.added, saved.duplicates), (0, 1));
    assert_eq!(
        api::link_source_book(dst.clone(), full)
            .expect("refresh")
            .id,
        visit.book_id
    );
    api::store_download(dst.clone(), visit.book_id, two.url, "From the sea.".into())
        .expect("available");
    visit.index = 2;
    visit.elapsed_ms = 120_000;
    api::record_reading(dst.clone(), visit).expect("continue /two at its actual position");
    api::restore_backup(dst.clone(), file, true).expect("older replay");
    let totals = api::reading_statistics(dst, 20_123).expect("one visit");
    assert_eq!(
        (totals.sessions, totals.total_seconds, totals.chapters),
        (1, 120, 1)
    );
}

#[test]
fn detached_history_replaying_an_unchanged_added_chapter_after_undo_is_a_no_op() {
    use nextreader_engine::domain::statistics::ReadingSession;
    let (tmp, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    let draft = same_source(id);
    let plan = api::preview_migration(db.clone(), draft.clone()).expect("review");
    api::apply_migration(db.clone(), draft, plan.token).expect("reconnect");
    let state = api::linked_state(db.clone(), id)
        .expect("lookup")
        .expect("linked");
    let mut repo = open(&db).expect("repo");
    store_linked_download(
        &mut repo,
        id,
        state.revision,
        2,
        &state.details.chapters[2].url,
        "A new ending.",
    )
    .expect("added chapter");
    let mut session = ReadingSession {
        local_hour: None,
        session_id: "legacy-added-chapter-visit".into(),
        book_id: id,
        index: 2,
        day: 20_123,
        elapsed_ms: 60_000,
        progress: 1.0,
        listening: false,
    };
    api::record_reading(db.clone(), session.clone()).expect("added chapter");
    api::undo_migration(db.clone(), id, state.revision).expect("undo");
    assert!(api::linked_ids(db.clone()).expect("unlinked").is_empty());
    // This appended chapter has no original IReader key and no longer has a link.
    let archive = tmp.path().join("undo.nrb");
    std::fs::write(&archive, api::backup_library(db.clone()).expect("archive")).expect("save");
    let file = archive.display().to_string();
    let plan = api::restore_backup_preview(db.clone(), file.clone()).expect("review unchanged");
    let peer = tmp.path().join("peer.db").display().to_string();
    nextreader_engine::data::backup::restore(&peer, &file, true).expect("copy before continuing");
    let saved = api::restore_backup_checked(db.clone(), file, plan.preview_id).expect("replay");
    assert_eq!((saved.added, saved.duplicates), (0, 1));
    assert_eq!(saved.warnings, plan.report.warnings);
    session.elapsed_ms = 90_000;
    api::record_reading(db.clone(), session).expect("still attached");
    std::fs::write(&archive, api::backup_library(db.clone()).expect("updated")).expect("save");
    for apply in [false, true] {
        assert!(
            nextreader_engine::data::backup::restore(&peer, &archive.display().to_string(), apply)
                .expect_err("no key to authorize an extension")
                .contains("session identifier")
        );
        assert_eq!(
            api::reading_statistics(peer.clone(), 20_123)
                .expect("unchanged")
                .total_seconds,
            60
        );
    }
    let stats = api::reading_statistics(db, 20_123).expect("one visit");
    assert_eq!(
        (stats.sessions, stats.total_seconds, stats.chapters),
        (1, 90, 1)
    );
}

#[test]
fn ambiguous_old_urls_require_manual_matches_even_when_one_title_looks_right() {
    use nextreader_engine::domain::migration::MigrationChoice;
    let mut source = book("/harbour");
    source.source_id = i64::MIN;
    source.chapters[1].key = "https://ORIGINAL.example:443/one".into();
    let (_tmp, db, path) = fixture(vec![source]);
    restore(&db, &path, true).expect("import");
    let id = api::list_books(db.clone()).expect("book")[0].id;
    let mut draft = same_source(id);
    draft.target.source_id = i64::MIN.to_string();
    draft.target.chapters[1].title = "One".into();
    let mut repo = open(&db).expect("repo");
    let source = migration_origin(&mut repo, id)
        .expect("origin")
        .expect("legacy");
    assert_eq!(
        source.legacy_source_id.as_deref(),
        Some("-9223372036854775808")
    );
    let ambiguous = preview_migration(&mut repo, draft.clone()).expect("preview");
    assert!(
        ambiguous
            .rows
            .iter()
            .all(|r| r.reason == "ambiguous" && r.target_index.is_none())
    );
    assert!(apply_migration(&mut repo, draft.clone(), &ambiguous.token).is_err());
    draft.choices = vec![
        MigrationChoice {
            index: 0,
            target_index: Some(1),
        },
        MigrationChoice {
            index: 1,
            target_index: None,
        },
    ];
    let revised = preview_migration(&mut repo, draft.clone()).expect("manual");
    assert_eq!(
        (
            revised.rows[0].reason.as_str(),
            revised.rows[1].reason.as_str()
        ),
        ("manual", "skipped")
    );
    assert!(apply_migration(&mut repo, draft.clone(), &ambiguous.token).is_err());
    apply_migration(&mut repo, draft, &revised.token).expect("confirmed");
}

#[test]
fn unrelated_origins_cannot_claim_a_legacy_relative_key() {
    let (_tmp, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("import");
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    let mut repo = open(&db).expect("repo");
    let mut wrong_id = same_source(id);
    wrong_id.target.source_id = "different".into();
    let mut wrong_book = same_source(id);
    wrong_book.target.book_url = "https://original.example/other".into();
    for target in [wrong_id, wrong_book] {
        let plan = preview_migration(&mut repo, target).expect("review");
        assert_eq!(plan.matched, 0);
    }
}

#[test]
fn connecting_a_legacy_chapter_without_a_heading_keeps_the_library_exportable() {
    let mut old = book("/harbour");
    old.chapters[0].title.clear();
    old.chapters[1].title = "Long".repeat(600);
    old.title = "Very long".repeat(600);
    let (_tmp, db, path) = fixture(vec![old]);
    restore(&db, &path, true).expect("import");
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    let draft = same_source(id);
    let review = api::preview_migration(db.clone(), draft.clone()).expect("review");
    let saved = api::apply_migration(db.clone(), draft, review.token).expect("apply");
    assert_eq!(saved.title, "The Harbour");
    let toc = api::contents(db.clone(), id).expect("chapters");
    assert_eq!(toc[0].title, "Opening");
    assert_eq!(toc[1].title, "New title");
    api::backup_library(db).expect("portable after reconnection");
}
