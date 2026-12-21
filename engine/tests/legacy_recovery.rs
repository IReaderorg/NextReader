//! An explicit recovery can fill missing legacy text. Duplicate restore stays additive.
use nextreader_engine::{
    api,
    data::restore::{PreparedRestore, checked_error, restore},
    domain::{
        annotations::AnnotationDraft,
        linked::{LinkedChapter, LinkedDetails},
        migration::MigrationDraft,
    },
};
use rusqlite::Connection;
use std::path::Path;

#[path = "support/legacy.rs"]
mod legacy;
use legacy::{book, fixture};

fn richer(key: &str) -> legacy::Book {
    let mut copy = book(key);
    copy.title = "Archive title".into();
    copy.chapters[0].title = "An incoming edit".into();
    copy.chapters[0].content = r#"[{"type":"Text","text":"The first morning."}]"#.into();
    copy.chapters[1].content =
        r#"[{"type":"Text","text":"Never overwrite available text."}]"#.into();
    let mut extra = book(key).chapters.remove(1);
    extra.key = "/extra".into();
    copy.chapters.push(extra);
    copy.chapters.reverse();
    copy
}

fn input(path: &str) -> PreparedRestore {
    PreparedRestore::path(Path::new(path)).expect("read synthetic legacy archive")
}

#[test]
fn publication_and_discovery_survive_metadata_only_restore_duplicates_and_recovery() {
    let mut metadata = book("/harbour");
    metadata.status = 2;
    metadata.last_update = 1_702_000_000_125;
    metadata.chapters[1].date_fetch = 1_600_000_000_250;
    metadata.chapters[1].content.clear();
    let (_old, db, path) = fixture(vec![metadata]);
    let report = restore(&db, &path, true).expect("metadata");
    assert_eq!(report.unavailable, 2);
    let mut newer = richer("/harbour");
    newer.status = 5;
    newer.last_update = 1_800_000_000_000;
    for chapter in &mut newer.chapters {
        chapter.date_fetch = 5000;
    }
    let (_new, _, copy) = fixture(vec![newer]);
    assert_eq!(restore(&db, &copy, true).expect("duplicate").duplicates, 1);
    let review = input(&copy).preview_missing(&db).expect("review");
    assert_eq!(review.chapters, 2);
    input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("approve")
        .apply()
        .expect("recover");
    let conn = Connection::open(&db).expect("reopen");
    let dates: (i64, f64, f64, f64, f64) = conn
        .query_row(
            "SELECT b.publication_status,b.last_updated,c.added_at,c.visited_at,
                    (SELECT added_at FROM chapters WHERE ordinal=0)
             FROM books b JOIN chapters c ON b.id=c.book_id WHERE c.ordinal=1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
        )
        .expect("activity");
    assert_eq!(
        dates,
        (2, 1_702_000_000.125, 1_600_000_000.25, 1_700_000_000.0, 0.0)
    );
}

#[test]
fn publication_promotes_missing_fields_once_without_replacing_known_values() {
    for (status, updated, expected) in [
        (0, 0, (4, 12.5)),
        (1, 0, (1, 12.5)),
        (0, 23_000, (4, 23.0)),
        (7, -1, (4, 12.5)),
    ] {
        let mut pending = book("/harbour");
        pending.chapters.clear();
        pending.status = 4;
        pending.last_update = 12_500;
        let (_old, db, path) = fixture(vec![pending]);
        assert_eq!(restore(&db, &path, true).expect("pending").added, 0);
        let mut full = book("/harbour");
        full.status = status;
        full.last_update = updated;
        let (_new, _, copy) = fixture(vec![full]);
        let review = input(&copy).preview(&db).expect("review");
        assert_eq!(review.report.added, 1);
        input(&copy)
            .confirm(&db, &review.preview_id)
            .expect("approve")
            .apply()
            .expect("promote");
        let conn = Connection::open(&db).expect("reopen");
        let publication: (i64, f64, i64, f64) = conn
            .query_row(
                "SELECT b.publication_status,b.last_updated,l.publication_status,l.last_updated
                 FROM books b JOIN legacy_books l ON b.id=l.book_id",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .expect("promoted");
        assert_eq!(publication, (expected.0, expected.1, 0, 0.0));
    }
}

#[test]
fn legacy_preview_distinguishes_an_oversized_file_from_invalid_input() {
    let dir = tempfile::tempdir().expect("private fixture");
    let file = dir.path().join("input.pb");
    let db = dir.path().join("unopened.sqlite3");
    let preview = || {
        PreparedRestore::path(&file)
            .and_then(|input| input.preview_missing(&db.display().to_string()))
            .map_err(checked_error)
            .expect_err("no review")
    };
    std::fs::File::create(&file)
        .expect("fixture")
        .set_len(nextreader_engine::data::legacy::MAX_FILE_BYTES as u64 + 1)
        .expect("over the file bound");
    assert_eq!(preview(), "restore.limit");
    std::fs::write(&file, [0xff]).expect("malformed fixture");
    assert_eq!(preview(), "restore.invalid");
    assert!(!db.exists());
}

#[test]
fn legacy_limits_and_nested_compression_are_distinct_in_both_reviews() {
    use flate2::{Compression, write::GzEncoder};
    use std::io::Write;
    fn check(db: &str, path: &str, code: &str) {
        assert_eq!(
            PreparedRestore::path(Path::new(path))
                .and_then(|input| input.preview_missing(db))
                .map_err(checked_error)
                .expect_err("no review"),
            code
        );
        assert_eq!(
            api::restore_backup_preview(db.to_owned(), path.to_owned()).expect_err("no restore"),
            code
        );
        assert!(!Path::new(db).exists());
    }
    let mut huge = book("/harbour");
    huge.chapters[0].content = "a".repeat(8 * 1024 * 1024 + 1);
    let (_old, db, path) = fixture(vec![huge]);
    check(&db, &path, "restore.limit");
    let mut long_title = book("/harbour");
    long_title.title = "x".repeat(65537);
    let (_title, db, path) = fixture(vec![long_title]);
    check(&db, &path, "restore.limit");
    let (_compressed, db, path) = fixture(vec![book("/harbour")]);
    let mut bytes = std::fs::read(&path).expect("fixture");
    for _ in 0..3 {
        let mut gzip = GzEncoder::new(Vec::new(), Compression::fast());
        gzip.write_all(&bytes).expect("nested");
        bytes = gzip.finish().expect("compress");
    }
    std::fs::write(&path, bytes).expect("fixture");
    check(&db, &path, "restore.invalid");
}

#[test]
fn an_image_manifest_blocks_plain_text_even_if_the_chapter_claims_to_be_empty() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    restore(&db, &path, true).expect("initial legacy import");
    let review = input(&copy).preview_missing(&db).expect("review");
    assert_eq!(review.chapters, 1);
    let approved = input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("approve");
    // A surviving manifest can signal damaged or interrupted image storage.
    // Neither preview nor delayed approval may claim the chapter for text.
    sql(
        &db,
        "INSERT INTO chapter_image_sets(book_id,ordinal,revision,image_count)
              SELECT id,0,zeroblob(32),1 FROM books",
    );
    let updated = input(&copy).preview_missing(&db).expect("recheck");
    assert_eq!((updated.books, updated.chapters), (0, 0));
    assert_eq!(
        approved.apply().expect_err("changed selection"),
        "restore.stale"
    );
    assert_eq!(
        restore(&db, &copy, true)
            .expect("ordinary duplicate")
            .duplicates,
        1
    );
    let conn = Connection::open(&db).expect("inspect");
    let rows = conn
        .query_row(
            "SELECT count(*) FROM chapter_image_sets JOIN chapters USING(book_id,ordinal)
         WHERE available=0 AND body=''",
            [],
            |row| row.get::<_, u32>(0),
        )
        .expect("protected");
    assert_eq!(rows, 1);
    api::release_idle_library(db);
}

#[test]
fn ambiguous_page_labels_cannot_turn_images_into_recovered_prose() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("metadata");
    for data in [
        "ImageWithText##$@@asset",
        "Context##$@@unknown",
        "Text##$@@first##$$%%@@Image##$$@@asset",
        r#"[{"type":"Text","text":"hidden\u0000suffix"}]"#,
        r#"[{"type":"Text","text":"partial","image":"asset"}]"#,
        r#"[{"type":"Image","type":"Text","text":"ambiguous"}]"#,
        r#"[{"type":"Text","text":"first","text":"second"}]"#,
    ] {
        let mut next = richer("/harbour");
        next.chapters[2].content = data.into();
        let (_new, _, copy) = fixture(vec![next]);
        let duplicate = restore(&db, &copy, true).expect("preserve ordinary duplicate policy");
        assert_eq!((duplicate.added, duplicate.duplicates), (0, 1));
        assert_eq!(
            input(&copy)
                .preview_missing(&db)
                .expect_err("ambiguous text"),
            "restore.invalid"
        );
    }
    assert_eq!(
        api::list_books(db.clone()).expect("unchanged")[0].downloaded,
        1
    );
    api::release_idle_library(db);
}

#[test]
fn the_page_limit_also_applies_to_delimited_chapters() {
    let mut text = "Text##$@@a##$%%@@".repeat(50_000);
    let mut at_limit = book("/harbour");
    at_limit.chapters[0].content = text.clone();
    let (_old, db, path) = fixture(vec![at_limit]);
    api::restore_backup_preview(db.clone(), path).expect("inclusive limit");
    let mut next = book("/harbour");
    text.push_str("Text##$@@b");
    next.chapters[0].content = text;
    let (_new, _, copy) = fixture(vec![next]);
    assert_eq!(
        api::restore_backup_preview(db.clone(), copy.clone()).expect_err("page count"),
        "restore.limit"
    );
    assert_eq!(
        api::recover_legacy_preview(db.clone(), copy).expect_err("page count"),
        "restore.limit"
    );
    assert!(!Path::new(&db).exists());
}

#[test]
fn explicit_text_delimiters_still_allow_complete_recovery() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("metadata");
    let mut next = richer("/harbour");
    next.chapters[2].content = "Text##$@@one##$%%@@ireader.core.source.model.Text##$@@two".into();
    let (_new, _, copy) = fixture(vec![next]);
    let review = input(&copy).preview_missing(&db).expect("clear text");
    assert_eq!((review.books, review.chapters), (1, 1));
    input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("approved")
        .apply()
        .expect("recovered");
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    assert_eq!(
        api::read_chapter(db.clone(), id, 0)
            .expect("recovered")
            .text,
        "one\n\ntwo"
    );
    api::release_idle_library(db);
}

#[test]
fn a_later_copy_only_fills_unavailable_chapters_after_separate_review() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    restore(&db, &path, true).expect("initial legacy import");
    let unchanged = input(&path).preview_missing(&db).expect("still no text");
    assert_eq!((unchanged.books, unchanged.chapters), (0, 0));
    let id = api::list_books(db.clone()).expect("imported book")[0].id;
    let standard = input(&copy).preview(&db).expect("duplicate preview");
    assert_eq!((standard.report.added, standard.report.duplicates), (0, 1));
    let duplicate = restore(&db, &copy, true).expect("normal duplicate");
    assert_eq!(duplicate.duplicates, 1);
    assert!(api::read_chapter(db.clone(), id, 0).is_err());
    let review = input(&copy).preview_missing(&db).expect("text preview");
    assert_eq!((review.books, review.chapters), (1, 1));
    assert!(api::read_chapter(db.clone(), id, 0).is_err());
    let result = input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("reviewed")
        .apply()
        .expect("restore offline text");
    assert_eq!(result, review);
    api::release_idle_library(db.clone());
    let first = api::read_chapter(db.clone(), id, 0).expect("reopen");
    assert_eq!(first.text, "The first morning.");
    assert_eq!(first.title, "One");
    let old_text = api::read_chapter(db.clone(), id, 1).expect("existing chapter");
    assert_eq!(old_text.text, "From the sea.");
    assert_eq!(api::contents(db.clone(), id).expect("no extras").len(), 2);
    let repeat = input(&copy).preview_missing(&db).expect("repeat");
    assert_eq!((repeat.books, repeat.chapters), (0, 0));
    api::release_idle_library(db);
}

fn sql(db: &str, query: &str) {
    Connection::open(db)
        .expect("synthetic database")
        .execute_batch(query)
        .expect("test change");
}

#[test]
fn reading_and_annotation_edits_between_preview_and_apply_survive_recovery() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    let groups = api::categories_for_book(db.clone(), id).expect("groups");
    let review = input(&copy).preview_missing(&db).expect("preview");
    api::bookmark(db.clone(), id, 0, true).expect("bookmark missing chapter");
    api::bookmark(db.clone(), id, 1, false).expect("remove original bookmark");
    api::mark_as_read(db.clone(), id, 0, false).expect("unread");
    api::set_favorite(db.clone(), id, false).expect("favorite");
    sql(
        &db,
        "UPDATE books SET title='User title'; UPDATE chapters SET title='Edited' WHERE ordinal=0",
    );
    let approved = input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("approve");
    api::set_position(db.clone(), id, 1, 0.875).expect("keep reading");
    let here = api::reader_position(db.clone(), id).expect("exact revision");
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
    .expect("note");
    assert_eq!(approved.apply().expect("recover"), review);
    api::release_idle_library(db.clone());
    let books = api::list_books(db.clone()).expect("reopen");
    assert_eq!(books[0].title, "User title");
    assert!(!books[0].favorite);
    assert_eq!(books[0].downloaded, 2);
    let rows = api::contents(db.clone(), id).expect("chapter state");
    assert_eq!(rows[0].title, "Edited");
    assert!(rows[0].available && rows[0].bookmarked && !rows[0].was_read);
    assert!(!rows[1].bookmarked);
    assert_eq!(
        api::reader_position(db.clone(), id).expect("position"),
        here
    );
    assert_eq!(
        api::categories_for_book(db.clone(), id).expect("groups"),
        groups
    );
    assert_eq!(
        api::list_annotations(db.clone(), id, None, 0, 10).expect("notes"),
        [mark]
    );
    api::release_idle_library(db);
}

#[test]
fn a_review_only_matches_its_operation_destination_and_exact_archive() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    let (_other, other_db, _) = fixture(vec![]);
    restore(&db, &path, true).expect("legacy");
    restore(&other_db, &path, true).expect("same identities, different library");
    let ordinary = input(&copy).preview(&db).expect("ordinary");
    let review = input(&copy).preview_missing(&db).expect("recovery");
    let receipt = serde_json::to_value(&review).expect("portable report");
    assert_eq!(
        receipt,
        serde_json::json!({"books":1,"chapters":1,"previewId":review.preview_id})
    );
    assert_eq!(
        input(&copy)
            .confirm(&db, &review.preview_id)
            .err()
            .as_deref(),
        Some("restore.stale")
    );
    assert_eq!(
        input(&copy)
            .confirm_missing(&db, &ordinary.preview_id)
            .err()
            .as_deref(),
        Some("restore.stale")
    );
    assert_eq!(
        input(&copy)
            .confirm_missing(&other_db, &review.preview_id)
            .err()
            .as_deref(),
        Some("restore.stale")
    );
    assert_eq!(
        input(&copy).confirm_missing(&db, "bad").err().as_deref(),
        Some("restore.invalid")
    );
    let mut changed = richer("/harbour");
    changed.chapters[2].content = r#"[{"type":"Text","text":"A different morning."}]"#.into();
    let (_tmp, _, replacement) = fixture(vec![changed]);
    assert_eq!(
        input(&replacement)
            .confirm_missing(&db, &review.preview_id)
            .err()
            .as_deref(),
        Some("restore.stale")
    );
    let approved = input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("approved");
    std::fs::copy(replacement, &copy).expect("replace path after preflight");
    assert_eq!(approved.apply().expect("prepared, reviewed bytes"), review);
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    assert_eq!(
        api::read_chapter(db.clone(), id, 0)
            .expect("owned snapshot")
            .text,
        "The first morning."
    );
    api::release_idle_library(db);
    api::release_idle_library(other_db);
}

#[test]
fn no_existing_match_never_creates_a_library_or_promotes_pending_metadata() {
    let (_tmp, db, copy) = fixture(vec![richer("/harbour")]);
    let empty = || {
        let review = input(&copy).preview_missing(&db).expect("empty");
        assert_eq!((review.books, review.chapters), (0, 0));
        assert_eq!(
            input(&copy)
                .confirm_missing(&db, &review.preview_id)
                .expect("confirm")
                .apply()
                .expect("empty review"),
            review
        );
    };
    empty();
    assert!(!Path::new(&db).exists());
    let fresh = input(&copy).preview_missing(&db).expect("before change");
    let empty_approval = input(&copy)
        .confirm_missing(&db, &fresh.preview_id)
        .expect("empty preflight");
    assert!(api::list_books(db.clone()).expect("initialize").is_empty());
    empty();
    let mut pending = book("/harbour");
    pending.chapters.clear();
    let (_other, _, path) = fixture(vec![pending]);
    restore(&db, &path, true).expect("pending");
    empty();
    assert!(
        api::list_books(db.clone())
            .expect("no promotions")
            .is_empty()
    );
    assert_eq!(
        restore(&db, &copy, true).expect("ordinary promotion").added,
        1
    );
    assert_eq!(
        empty_approval.apply().expect("all text already available"),
        fresh
    );
    api::release_idle_library(db);
}

#[test]
fn empty_approval_never_becomes_permission_to_fill_a_later_import() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    let empty = input(&copy).preview_missing(&db).expect("no library yet");
    let approved = input(&copy)
        .confirm_missing(&db, &empty.preview_id)
        .expect("reviewed");
    restore(&db, &path, true).expect("new import");
    assert_eq!(
        approved.apply().expect_err("newly eligible"),
        "restore.stale"
    );
    assert_eq!(
        api::list_books(db.clone()).expect("untouched")[0].downloaded,
        1
    );
    api::release_idle_library(db);
}

#[test]
fn missing_or_incomplete_storage_does_not_get_rebuilt_on_a_delayed_apply() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let review = input(&copy).preview_missing(&db).expect("review");
    let approved = input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("approve");
    api::release_idle_library(db.clone());
    let moved = Path::new(&db).with_extension("preserved");
    std::fs::rename(&db, &moved).expect("temporarily detached");
    assert!(approved.apply().is_err());
    assert!(!Path::new(&db).exists());
    std::fs::rename(moved, &db).expect("return synthetic library");
    sql(&db, "DROP TABLE legacy_chapters");
    assert_eq!(
        input(&copy)
            .preview_missing(&db)
            .expect_err("incomplete legacy store"),
        "profile.damaged"
    );
    assert_eq!(
        api::list_books(db.clone()).expect("retained")[0].downloaded,
        1
    );
    api::release_idle_library(db);
}

#[test]
fn rejected_ambiguous_malformed_and_portable_archives_leave_original_in_place() {
    let (tmp, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let mut partial = richer("/harbour");
    partial.chapters[2].content = r#"[{"type":"Text","text":"Incomplete."},{"type":"Image","url":"https://example.invalid/ignore"}]"#.into();
    let (_other, _, mixed) = fixture(vec![partial]);
    assert_eq!(
        input(&mixed)
            .preview_missing(&db)
            .expect_err("skipped page"),
        "restore.invalid"
    );
    assert_eq!(
        restore(&db, &mixed, false)
            .expect("ordinary preview retains warning")
            .duplicates,
        1
    );
    let mut repeated = richer("/harbour");
    repeated.chapters[0].key = "/one".into();
    let (_tmp, _, repeated) = fixture(vec![repeated]);
    let invalid = || {
        PreparedRestore::path(Path::new(&repeated))
            .map_err(checked_error)
            .err()
    };
    assert_eq!(invalid().as_deref(), Some("restore.invalid"));
    std::fs::write(&repeated, b"broken").expect("malformed fixture");
    assert_eq!(invalid().as_deref(), Some("restore.invalid"));
    let export = tmp.path().join("portable.nrb");
    std::fs::write(&export, api::backup_library(db.clone()).expect("export"))
        .expect("write fixture");
    let portable = PreparedRestore::path(&export).expect("portable archive");
    assert_eq!(
        portable.preview_missing(&db).expect_err("legacy only"),
        "restore.invalid"
    );
    let destination = tmp.path().join("full.db").display().to_string();
    let standard = PreparedRestore::path(&export).expect("portable recovery");
    let report = standard
        .merge(&destination, true)
        .expect("regular full backup restore");
    assert_eq!((report.added, report.unavailable), (1, 1));
    let id = api::list_books(destination.clone()).expect("portable library")[0].id;
    assert_eq!(
        api::read_chapter(destination.clone(), id, 1)
            .expect("included text")
            .text,
        "From the sea."
    );
    assert!(api::read_chapter(destination.clone(), id, 0).is_err());
    api::release_idle_library(destination);
    assert_eq!(
        api::list_books(db.clone()).expect("preserved")[0].downloaded,
        1
    );
    api::release_idle_library(db);
}

#[test]
fn keys_are_exact_and_unverified_mappings_and_nonempty_bodies_stay_protected() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let mut source = richer("/harbour");
    source.source_id = 21;
    let mut chapter = richer("/harbour");
    chapter.chapters[2].key = "/One".into();
    let (_other, _, wrong) = fixture(vec![source, richer("/Harbour"), chapter]);
    assert_eq!(
        input(&wrong)
            .preview_missing(&db)
            .expect("unmatched keys")
            .chapters,
        0
    );
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    let check = || {
        input(&copy)
            .preview_missing(&db)
            .expect("eligible")
            .chapters
    };
    assert_eq!(check(), 1);
    sql(&db, "UPDATE chapters SET body='Durable' WHERE ordinal=0");
    assert_eq!(check(), 0);
    sql(
        &db,
        "UPDATE chapters SET body='',available=1 WHERE ordinal=0",
    );
    assert_eq!(check(), 0);
    sql(
        &db,
        "UPDATE chapters SET available=0 WHERE ordinal=0; UPDATE books SET digest=zeroblob(32)",
    );
    assert_eq!(check(), 0);
    api::release_idle_library(db);
}

#[test]
fn a_simultaneous_download_and_undo_both_invalidate_original_approval() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    let preview = || input(&copy).preview_missing(&db).expect("preview");
    let reviewed = preview();
    let approved = input(&copy)
        .confirm_missing(&db, &reviewed.preview_id)
        .expect("preflight");
    let draft = MigrationDraft {
        book_id: id,
        choices: vec![],
        target: LinkedDetails {
            genres: None,
            publication_status: None,
            source_id: "-21".into(),
            book_url: "https://original.example/harbour".into(),
            title: "The Harbour".into(),
            author: "E. Rivers".into(),
            synopsis: String::new(),
            chapters: [("one", "One"), ("two", "Two")]
                .map(|(key, title)| LinkedChapter {
                    uploaded_at_ms: None,
                    url: format!("https://original.example/{key}"),
                    title: title.into(),
                })
                .to_vec(),
        },
    };
    let plan = api::preview_migration(db.clone(), draft.clone()).expect("migration review");
    api::apply_migration(db.clone(), draft, plan.token).expect("reconnect");
    api::downloads_add(db.clone(), id, vec![0]).expect("reserve first chapter");
    assert_eq!(preview().chapters, 0);
    assert_eq!(
        approved.apply().expect_err("concurrent job"),
        "restore.stale"
    );
    assert_eq!(
        api::downloads_load(db.clone())
            .expect("unchanged queue")
            .jobs
            .len(),
        1
    );
    api::downloads_control(
        db.clone(),
        nextreader_engine::domain::downloads::DownloadAction::Cancel,
        Some(id),
    )
    .expect("cancel");
    api::undo_migration(db.clone(), id, 1).expect("undo");
    assert_eq!(preview().chapters, 0);
    assert_eq!(
        input(&copy)
            .confirm_missing(&db, &reviewed.preview_id)
            .err()
            .as_deref(),
        Some("restore.stale")
    );
    assert!(api::read_chapter(db.clone(), id, 0).is_err());
    api::release_idle_library(db);
}

#[test]
fn same_count_change_after_preflight_does_not_redirect_a_write() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let review = input(&copy).preview_missing(&db).expect("preview");
    let approved = input(&copy)
        .confirm_missing(&db, &review.preview_id)
        .expect("preflight");
    // Both keys are present in the incoming archive. Only one can be filled.
    sql(
        &db,
        "UPDATE legacy_chapters SET chapter_key='/extra' WHERE ordinal=0",
    );
    let changed = input(&copy).preview_missing(&db).expect("review");
    assert_eq!((changed.books, changed.chapters), (1, 1));
    assert_ne!(changed.preview_id, review.preview_id);
    assert_eq!(
        approved.apply().expect_err("different incoming chapter"),
        "restore.stale"
    );
    let id = api::list_books(db.clone()).expect("shelf")[0].id;
    assert!(api::read_chapter(db.clone(), id, 0).is_err());
    api::release_idle_library(db);
}

#[test]
fn two_prepared_recoveries_cannot_both_commit() {
    let (_old, db, path) = fixture(vec![book("/harbour")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour")]);
    restore(&db, &path, true).expect("legacy");
    let review = input(&copy).preview_missing(&db).expect("preview");
    let prepare = || {
        input(&copy)
            .confirm_missing(&db, &review.preview_id)
            .expect("preflight")
    };
    let first = prepare();
    let second = prepare();
    assert_eq!(second.apply().expect("winning writer"), review);
    assert_eq!(first.apply().expect_err("replay"), "restore.stale");
    api::release_idle_library(db);
}

#[test]
fn interrupted_or_ignored_update_rolls_back_every_book_and_can_be_retried() {
    let (_old, db, path) = fixture(vec![book("/harbour"), book("/river")]);
    let (_new, _, copy) = fixture(vec![richer("/harbour"), richer("/river")]);
    restore(&db, &path, true).expect("legacy");
    let review = input(&copy).preview_missing(&db).expect("preview");
    assert_eq!((review.books, review.chapters), (2, 2));
    let approve = || {
        input(&copy)
            .confirm_missing(&db, &review.preview_id)
            .expect("approve")
    };
    for rejection in ["ABORT,'interrupted'", "IGNORE"] {
        sql(
            &db,
            &format!(
                "CREATE TRIGGER interrupt_recovery BEFORE UPDATE OF body ON chapters
            WHEN NEW.book_id=(SELECT max(id) FROM books) BEGIN SELECT RAISE({rejection}); END;"
            ),
        );
        assert_eq!(
            approve()
                .apply()
                .map_err(checked_error)
                .expect_err("rollback"),
            "profile.storage"
        );
        sql(&db, "DROP TRIGGER interrupt_recovery");
        api::release_idle_library(db.clone());
        assert!(
            api::list_books(db.clone())
                .expect("reopen")
                .iter()
                .all(|b| b.downloaded == 1)
        );
        assert_eq!(
            input(&copy).preview_missing(&db).expect("unchanged review"),
            review
        );
    }
    assert_eq!(approve().apply().expect("retry"), review);
    api::release_idle_library(db.clone());
    assert!(
        api::list_books(db.clone())
            .expect("reopen")
            .iter()
            .all(|b| b.downloaded == 2)
    );
    api::release_idle_library(db);
}
