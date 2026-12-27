//! Checked restores authorize a specific input and current library state.
use nextreader_engine::{
    api,
    data::restore::{PreparedRestore, restore},
};
use rusqlite::Connection;
use std::{fs, path::Path};

#[path = "support/legacy.rs"]
mod legacy;
use legacy::{book, fixture};

fn save(db: &str, text: &str, updated: i64) {
    // Keep the same stable ID in separately created synthetic libraries.
    api::quote_count(db.into()).expect("initialize");
    Connection::open(db).expect("fixture").execute(
        "INSERT INTO saved_quotes(id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms)
         VALUES('shared',?1,'Synthetic','','','paper',1,?2)", rusqlite::params![text,updated]
    ).expect("quote");
}

fn snapshot(db: &str, path: &str) {
    fs::write(path, api::backup_library(db.into()).expect("archive")).expect("write fixture");
}

#[test]
fn unchanged_counts_do_not_authorize_reintroducing_a_deleted_quote_or_replacing_new_text() {
    let (source, original, old) = fixture(vec![book("/port")]);
    restore(&original, &old, true).expect("source");
    save(&original, "Incoming", 30);
    let path = source.path().join("archive.nrb").display().to_string();
    snapshot(&original, &path);
    let (_target, db, _) = fixture(vec![]);
    save(&db, "Retained", 20);

    let preview = || api::restore_backup_preview(db.clone(), path.clone()).expect("preview");
    let apply = |id| api::restore_backup_checked(db.clone(), path.clone(), id);
    let before = preview();
    assert_eq!(before.report.quotes, 1);
    api::quote_delete(db.clone(), "shared".into(), 20).expect("remove");
    let deleted = preview();
    assert_eq!(deleted.report.quotes, before.report.quotes);
    assert_eq!(
        apply(before.preview_id).expect_err("deleted"),
        "restore.stale"
    );
    assert_eq!(api::quote_count(db.clone()).expect("count"), 0);

    save(&db, "Inserted", 20);
    assert_eq!(
        apply(deleted.preview_id).expect_err("absent at preview"),
        "restore.stale"
    );
    let edited = preview();
    Connection::open(&db)
        .expect("writer")
        .execute(
            "UPDATE saved_quotes SET text='User edit' WHERE id='shared'",
            [],
        )
        .expect("same timestamp");
    assert_eq!(
        apply(edited.preview_id).expect_err("edited"),
        "restore.stale"
    );
    assert!(api::list_books(db.clone()).expect("atomic").is_empty());
    assert_eq!(
        api::quote_list(db.clone(), None).expect("protected")[0].text,
        "User edit"
    );

    let refreshed = preview();
    let applied = apply(refreshed.preview_id).expect("new approval");
    assert_eq!(
        serde_json::to_value(applied).expect("applied report"),
        serde_json::to_value(refreshed.report).expect("preview report")
    );
    assert_eq!(
        api::quote_list(db.clone(), None).expect("approved")[0].text,
        "Incoming"
    );
    api::release_idle_library(db);
    api::release_idle_library(original);
}

#[test]
fn malformed_ids_target_changes_and_valid_archive_replacements_never_initialize_a_profile() {
    let (source, original, old) = fixture(vec![book("/port")]);
    restore(&original, &old, true).expect("source");
    let path = source.path().join("archive.nrb").display().to_string();
    snapshot(&original, &path);
    let (_target, db, _) = fixture(vec![]);
    let (_other, other, _) = fixture(vec![]);
    let preview = api::restore_backup_preview(db.clone(), path.clone()).expect("portable");
    let id = preview.preview_id;
    assert_eq!(id.len(), 64);
    assert!(
        id.bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
    );
    for invalid in [String::new(), "A".repeat(64), "0".repeat(65)] {
        assert_eq!(
            api::restore_backup_checked(db.clone(), path.clone(), invalid).expect_err("invalid"),
            "restore.invalid"
        );
    }
    assert_eq!(
        api::restore_backup_checked(other.clone(), path.clone(), id.clone())
            .expect_err("other target"),
        "restore.stale"
    );
    // A changed gzip timestamp is valid and leaves the decoded records identical.
    let mut bytes = fs::read(&path).expect("fixture");
    let offset = bytes
        .windows(3)
        .position(|w| w == [0x1f, 0x8b, 8])
        .expect("gzip");
    bytes[offset + 4] ^= 1;
    fs::write(&path, bytes).expect("replace");
    let next = api::restore_backup_preview(db.clone(), path.clone()).expect("still valid");
    assert_eq!(preview.report.added, next.report.added);
    assert_eq!(
        api::restore_backup_checked(db.clone(), path.clone(), id).expect_err("changed bytes"),
        "restore.stale"
    );
    assert!(!Path::new(&db).exists() && !Path::new(&other).exists());
    let committed = api::restore_backup_checked(db.clone(), path, next.preview_id).expect("fresh");
    assert_eq!(committed.added, 1);
    api::release_idle_library(db);
    api::release_idle_library(original);
}

#[test]
fn restoring_layout_cannot_undo_showing_empty_categories_after_preview() {
    let (source, original, old) = fixture(vec![book("/port")]);
    restore(&original, &old, true).expect("source");
    let (_target, db, _) = fixture(vec![]);
    for library in [&original, &db] {
        let order = api::category_order(library.clone()).expect("order");
        let ids = order.ids.clone();
        api::category_reorder(library.clone(), order, ids, false).expect("hide empty");
    }
    let path = source.path().join("archive.nrb").display().to_string();
    snapshot(&original, &path);
    let preview = api::restore_backup_preview(db.clone(), path.clone()).expect("preview");
    let order = api::category_order(db.clone()).expect("target");
    assert!(order.ids.is_empty());
    api::category_reorder(db.clone(), order, vec![], true).expect("show empty");
    assert_eq!(
        api::restore_backup_checked(db.clone(), path, preview.preview_id).expect_err("changed"),
        "restore.stale"
    );
    assert!(
        api::category_order(db.clone())
            .expect("retained")
            .show_empty
    );
    assert!(api::list_books(db.clone()).expect("atomic").is_empty());
    api::release_idle_library(db);
    api::release_idle_library(original);
}

#[test]
fn both_formats_recheck_under_the_writer_reservation_after_preflight() {
    let (source, original, old) = fixture(vec![book("/port")]);
    restore(&original, &old, true).expect("source");
    let path = source.path().join("archive.nrb").display().to_string();
    snapshot(&original, &path);
    for (input, legacy) in [(&old, true), (&path, false)] {
        let (_target, db, _) = fixture(vec![]);
        let read =
            || PreparedRestore::read(fs::File::open(input).expect("input"), legacy).expect("read");
        let preview = read().preview(&db).expect("plan");
        let approved = read().confirm(&db, &preview.preview_id).expect("preflight");
        assert!(!Path::new(&db).exists());
        let intervening =
            api::restore_backup_checked(db.clone(), input.clone(), preview.preview_id)
                .expect("other writer");
        assert_eq!(intervening.added, 1);
        assert_eq!(approved.apply().expect_err("late change"), "restore.stale");
        assert_eq!(api::list_books(db.clone()).expect("shelf").len(), 1);
        let fresh = read().preview(&db).expect("review");
        let report = read()
            .confirm(&db, &fresh.preview_id)
            .expect("approve")
            .apply()
            .expect("apply");
        assert_eq!((report.added, report.duplicates), (0, 1));
        api::release_idle_library(db);
    }
    api::release_idle_library(original);
}

#[test]
fn both_formats_reject_a_gap_even_after_preflight_and_allow_a_repaired_library() {
    use nextreader_engine::domain::Chapter;
    let (source, original, legacy) = fixture(vec![book("/port")]);
    restore(&original, &legacy, true).expect("unrelated source");
    let portable = source.path().join("archive.nrb").display().to_string();
    snapshot(&original, &portable);
    for (path, old) in [(&legacy, true), (&portable, false)] {
        let home = tempfile::tempdir().expect("profile");
        let db = home.path().join("library.sqlite3").display().to_string();
        let local = api::save_book(
            db.clone(),
            "Keep".into(),
            "Local".into(),
            (0..3)
                .map(|i| Chapter {
                    title: format!("Part {i}"),
                    text: format!("Retained {i}"),
                })
                .collect(),
        )
        .expect("book");
        let preview = || api::restore_backup_preview(db.clone(), path.clone());
        let plan = preview().expect("plan");
        assert_eq!(plan.report.added, 1);
        let approved = PreparedRestore::read(fs::File::open(path).expect("archive"), old)
            .expect("decode")
            .confirm(&db, &plan.preview_id)
            .expect("approve");
        // The catalog digest, book count and declared chapter_count do not change.
        let writer = Connection::open(&db).expect("other writer");
        writer
            .execute(
                "DELETE FROM chapters WHERE book_id=? AND ordinal=1",
                [local.id],
            )
            .expect("gap");
        assert_eq!(
            approved.apply().expect_err("writer guard"),
            "profile.damaged"
        );
        assert_eq!(preview().expect_err("broken preview"), "profile.damaged");
        assert_eq!(
            api::restore_backup_checked(db.clone(), path.clone(), plan.preview_id)
                .expect_err("checked restore"),
            "profile.damaged"
        );
        for apply in [false, true] {
            assert_eq!(
                api::restore_backup(db.clone(), path.clone(), apply).expect_err("legacy API"),
                "profile.damaged"
            );
        }
        assert_eq!(api::list_books(db.clone()).expect("unchanged").len(), 1);
        assert_eq!(
            api::read_chapter(db.clone(), local.id, 2)
                .expect("retained")
                .text,
            "Retained 2"
        );
        writer.execute(
            "INSERT INTO chapters(book_id,ordinal,title,body) VALUES(?1,1,'Part 1','Retained 1')",
            [local.id],
        ).expect("repair fixture");
        let refreshed = preview().expect("new review");
        let restored = api::restore_backup_checked(db.clone(), path.clone(), refreshed.preview_id)
            .expect("retry");
        assert_eq!(restored.added, 1);
        assert_eq!(api::list_books(db.clone()).expect("both").len(), 2);
        api::release_idle_library(db);
    }
    api::release_idle_library(original);
}

#[test]
fn approval_preserves_unrelated_progress_but_checks_the_exact_translation_original() {
    use nextreader_engine::domain::{Chapter, translations::TranslationRecord};
    let (root, db, _) = fixture(vec![]);
    let book = api::save_book(
        db.clone(),
        "Story".into(),
        "Synthetic".into(),
        vec![Chapter {
            title: "Chapter".into(),
            text: "Original".into(),
        }],
    )
    .expect("book");
    let entry = TranslationRecord {
        book_id: book.id,
        chapter_index: 0,
        title: "Chapter".into(),
        source_lang: "en".into(),
        target_lang: "es".into(),
        source_hash: String::new(),
        text: "Texto".into(),
        updated_at_ms: 11,
    };
    api::translation_save(db.clone(), entry.clone(), Some("Original".into())).expect("translation");
    let path = root.path().join("translated.nrb").display().to_string();
    snapshot(&db, &path);
    let review = || {
        api::translation_delete(db.clone(), book.id, Some(0)).expect("delete");
        let preview = api::restore_backup_preview(db.clone(), path.clone()).expect("preview");
        assert_eq!(preview.report.translations, 1);
        preview.preview_id
    };
    let approved = review();
    api::set_position(db.clone(), book.id, 0, 0.5).expect("different progress");
    api::restore_backup_checked(db.clone(), path.clone(), approved).expect("safe merge");
    assert_eq!(api::list_books(db.clone()).expect("shelf")[0].progress, 0.5);
    assert_eq!(
        api::translation_get(db.clone(), book.id, 0, true)
            .expect("stored")
            .expect("present")
            .text,
        entry.text
    );
    let approved = review();
    Connection::open(&db)
        .expect("writer")
        .execute(
            "UPDATE chapters SET body='Replaced' WHERE book_id=?1 AND ordinal=0",
            [book.id],
        )
        .expect("same-length change");
    assert_eq!(
        api::restore_backup_checked(db.clone(), path, approved).expect_err("stale original"),
        "restore.stale"
    );
    assert!(
        api::translation_get(db.clone(), book.id, 0, false)
            .expect("protected")
            .is_none()
    );
    api::release_idle_library(db);
}
