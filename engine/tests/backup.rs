use nextreader_engine::{
    api,
    data::backup::{export, restore},
    data::restore::RestoreNoticeKind,
    domain::{Chapter, translations::TranslationRecord},
};
use rusqlite::Connection;

#[path = "backup/category_rules.rs"]
mod category_rules;
#[path = "backup/folder.rs"]
mod folder;
#[path = "support/legacy.rs"]
mod legacy;
#[path = "backup/quotes.rs"]
mod quotes;
#[path = "backup/reviews.rs"]
mod reviews;

fn seed(db: &str, body: &str) -> u32 {
    api::save_book(
        db.into(),
        "Sea".into(),
        "E. Rivers".into(),
        vec![
            Chapter {
                title: "Sunrise".into(),
                text: "A pale sun".into(),
            },
            Chapter {
                title: "Sunset".into(),
                text: body.into(),
            },
        ],
    )
    .expect("seed book")
    .id
}

fn fixture() -> (tempfile::TempDir, String, String, String) {
    let tmp = tempfile::tempdir().expect("temporary folder");
    let path = |name: &str| tmp.path().join(name).display().to_string();
    let (db, backup, target) = (path("library.db"), path("library.nrb"), path("restored.db"));
    (tmp, db, backup, target)
}

#[test]
fn roundtrip_restores_a_checked_snapshot_and_preview_never_creates_a_library() {
    let (_tmp, db, path, target) = fixture();
    let id = seed(&db, "The tide returns. 海");
    api::set_position(db.clone(), id, 1, 0.375).expect("position");
    api::set_favorite(db.clone(), id, true).expect("favorite");
    api::bookmark(db.clone(), id, 1, true).expect("bookmark");
    let conn = Connection::open(&db).expect("open");
    conn.execute_batch(
        "UPDATE books SET cover=X'ffd8ff0041ffd9'; UPDATE chapters SET was_read=1 WHERE ordinal=0",
    )
    .expect("set cover and flags");
    let bytes = export(&db).expect("export");
    std::fs::write(&path, &bytes).expect("write backup");
    let before = api::list_books(db.clone()).expect("shelf").remove(0);
    api::remove_book(db, before.id).expect("source no longer needed");
    let review = restore(&target, &path, false).expect("review");
    assert_eq!(
        (review.added, review.duplicates, review.unavailable),
        (1, 0, 0)
    );
    assert!(!std::path::Path::new(&target).exists());
    let applied = restore(&target, &path, true).expect("merge");
    assert_eq!((applied.added, applied.duplicates), (1, 0));
    let books = api::list_books(target.clone()).expect("restart");
    assert_eq!(books.len(), 1);
    let book = &books[0];
    assert_eq!((&book.title, &book.author), (&before.title, &before.author));
    assert_eq!(
        (book.chapter, book.progress, book.last_read),
        (1, 0.375, before.last_read)
    );
    assert!(book.favorite && book.has_cover);
    assert_eq!(
        api::cover(target.clone(), book.id)
            .expect("cover")
            .as_deref(),
        Some(&[0xff, 0xd8, 0xff, 0, 0x41, 0xff, 0xd9][..])
    );
    let chapters = api::contents(target.clone(), book.id).expect("chapter list");
    assert!(chapters[0].available && chapters[0].was_read && chapters[1].bookmarked);
    assert_eq!(
        api::read_chapter(target, book.id, 1).expect("read").text,
        "The tide returns. 海"
    );
}

#[test]
fn stored_cover_choice_applies_to_save_as_and_folder_without_editing_the_library() {
    use nextreader_engine::{data::sync_config, domain::sync_config::SyncSettingsPatch};
    let (tmp, db, path, target) = fixture();
    let id = seed(&db, "Private ending.");
    api::bookmark(db.clone(), id, 1, true).expect("bookmark");
    let conn = Connection::open(&db).expect("source");
    conn.execute("UPDATE books SET cover=X'ffd8ff0041ffd9'", [])
        .expect("stored cover");
    let previous = sync_config::load(&db, None).expect("preferences");
    assert!(previous.include_covers);
    let full = api::backup_library(db.clone()).expect("default");
    let set = |revision, include_covers| {
        sync_config::update(
            &db,
            revision,
            SyncSettingsPatch {
                include_covers: Some(include_covers),
                ..Default::default()
            },
        )
        .expect("cover preference")
    };
    let compact = set(previous.revision, false);
    let bytes = api::backup_library(db.clone()).expect("save as");
    let folder = tmp.path().canonicalize().expect("folder");
    let name = "NextReader-2026-12-19T040512.nrb";
    let directory = folder.display().to_string();
    assert_eq!(
        api::backup_library_to_folder(db.clone(), directory, name.into(), false),
        Ok(None)
    );
    assert_eq!(std::fs::read(folder.join(name)).expect("archive"), bytes);
    std::fs::write(&path, bytes).expect("write compact archive");
    restore(&target, &path, true).expect("restore");
    let book = api::list_books(target.clone()).expect("shelf").remove(0);
    assert!(!book.has_cover);
    assert!(api::contents(target.clone(), book.id).expect("flags")[1].bookmarked);
    assert_eq!(
        api::read_chapter(target, book.id, 1).expect("body").text,
        "Private ending."
    );
    assert!(api::cover(db.clone(), id).expect("source cover").is_some());
    set(compact.revision, true);
    assert_eq!(export(&db).expect("original format"), full);
}

#[test]
fn merge_matches_by_digest_keeps_local_state_and_restores_empty_and_shared_collections() {
    let (_tmp, db, path, target) = fixture();
    let copied = seed(&db, "Other ending.");
    let old = seed(&db, "Same title but a different story.");
    let shared = api::create_category(db.clone(), "Shared".into(), None).expect("collection");
    api::create_category(db.clone(), "Empty".into(), None).expect("empty");
    for id in [old, copied] {
        api::set_membership(db.clone(), shared, id, true).expect("link");
    }
    std::fs::write(&path, export(&db).expect("snapshot")).expect("write");
    let existing = seed(&target, "Same title but a different story.");
    api::set_position(target.clone(), existing, 0, 0.75).expect("read");
    api::set_favorite(target.clone(), existing, true).expect("keep favorite");
    api::create_category(target.clone(), "Private".into(), None).expect("private");
    let shared = api::create_category(target.clone(), "Shared".into(), None).expect("shared");
    for apply in [false, true] {
        let report = restore(&target, &path, apply).expect("merge");
        assert_eq!((report.added, report.duplicates), (1, 1));
        let names: Vec<_> = api::categories(target.clone())
            .expect("collections")
            .into_iter()
            .map(|c| c.name)
            .collect();
        if apply {
            assert_eq!(names, ["Empty", "Private", "Shared"]);
        } else {
            assert_eq!(names, ["Private", "Shared"]);
        }
    }
    let report = restore(&target, &path, true).expect("repeat");
    assert_eq!((report.added, report.duplicates), (0, 2));
    let shelf = api::list_books(target.clone()).expect("shelf");
    assert_eq!(shelf.len(), 2);
    assert!(
        shelf
            .iter()
            .any(|b| b.id == existing && b.favorite && b.progress == 0.75)
    );
    let new_id = shelf
        .iter()
        .find(|b| b.id != existing)
        .expect("other book")
        .id;
    assert_eq!(
        api::category_books(target, shared).expect("members"),
        [new_id]
    );
}

#[test]
fn retains_unavailable_chapters_original_keys_and_pending_ireader_records() {
    #[derive(prost::Message)]
    struct Metadata {
        #[prost(message, repeated, tag = "3")]
        books: Vec<Imported>,
        #[prost(message, repeated, tag = "4")]
        categories: Vec<Group>,
    }
    #[derive(prost::Message)]
    struct Group {
        #[prost(string, tag = "1")]
        name: String,
        #[prost(int64, tag = "2")]
        order: i64,
    }
    #[derive(prost::Message)]
    struct Imported {
        #[prost(int64, tag = "1")]
        source: i64,
        #[prost(string, tag = "2")]
        key: String,
        #[prost(string, tag = "3")]
        title: String,
        #[prost(string, repeated, tag = "6")]
        genres: Vec<String>,
        #[prost(int64, tag = "7")]
        status: i64,
        #[prost(string, tag = "8")]
        cover: String,
        #[prost(int64, tag = "10")]
        last_updated: i64,
        #[prost(message, repeated, tag = "15")]
        chapters: Vec<Page>,
        #[prost(int64, repeated, packed = "false", tag = "16")]
        categories: Vec<i64>,
    }
    #[derive(prost::Message)]
    struct Page {
        #[prost(string, tag = "1")]
        key: String,
        #[prost(string, tag = "2")]
        title: String,
        #[prost(bool, tag = "4")]
        read: bool,
        #[prost(bool, tag = "5")]
        bookmark: bool,
        #[prost(int64, tag = "6")]
        fetched: i64,
        #[prost(int64, tag = "7")]
        uploaded: i64,
        #[prost(int64, tag = "12")]
        page: i64,
    }
    let (tmp, db, path, target) = fixture();
    let original = tmp.path().join("metadata.pb").display().to_string();
    let existing =
        api::create_category(db.clone(), "Ocean".into(), None).expect("user created category");
    let mut metadata = Metadata {
        categories: vec![Group {
            name: "  Ocean  ".into(),
            order: 11,
        }],
        books: vec![
            Imported {
                source: -12,
                key: "/sea".into(),
                title: "Sea".into(),
                genres: vec![" Maritime ".into(), "Drama".into()],
                status: 2,
                last_updated: 12_500,
                cover: "https://example.invalid/cover.png".into(),
                categories: vec![11],
                chapters: vec![Page {
                    key: "/one".into(),
                    title: "One".into(),
                    read: true,
                    bookmark: true,
                    fetched: 13_250,
                    uploaded: 11_777,
                    page: 9,
                }],
            },
            Imported {
                source: -12,
                key: "/lake".into(),
                title: "Lake".into(),
                genres: vec!["Memoir".into()],
                status: 5,
                last_updated: 16_750,
                ..Default::default()
            },
        ],
    };
    std::fs::write(&original, prost::Message::encode_to_vec(&metadata))
        .expect("write synthetic metadata");
    api::restore_backup(db.clone(), original.clone(), true).expect("initial import");
    assert_eq!(
        api::categories(db.clone()).expect("category reuse").len(),
        1
    );
    let imported = api::list_books(db.clone())
        .expect("imported shelf")
        .remove(0);
    assert_eq!(
        api::category_books(db.clone(), existing).expect("existing membership"),
        [imported.id]
    );
    Connection::open(&db)
        .expect("source")
        .execute_batch(
            "UPDATE books SET cover=X'ffd8ff0041ffd9';
             UPDATE sync_configuration SET include_covers=0",
        )
        .expect("omit embedded covers, retain source links");
    let bytes = export(&db).expect("snapshot");
    assert!(bytes.starts_with(b"NextReader\x1a\x13"));
    std::fs::write(&path, bytes).expect("write");
    for apply in [false, true] {
        let report = restore(&target, &path, apply).expect("merge");
        assert_eq!(
            (report.added, report.duplicates, report.unavailable),
            (1, 0, 1)
        );
        assert!(
            report
                .warnings
                .iter()
                .any(|w| w.kind == RestoreNoticeKind::PendingBooks && w.count == 1)
        );
    }
    let book = api::list_books(target.clone()).expect("shelf").remove(0);
    let names = api::categories(target.clone()).expect("legacy collections");
    assert!(!book.has_cover);
    assert_eq!(names.len(), 1);
    assert_eq!(names[0].name, "Ocean");
    assert_eq!(
        api::category_books(target.clone(), names[0].id).expect("portable membership"),
        [book.id]
    );
    let details = api::imported_book_details(target.clone(), book.id)
        .expect("book details")
        .expect("legacy genres");
    assert_eq!(details.genres, ["Maritime", "Drama"]);
    let chapters = api::contents(target.clone(), book.id).expect("chapters");
    assert_eq!(chapters[0].added_at, Some(13.25));
    assert_eq!(chapters[0].uploaded_at_ms, Some(11_777));
    assert!(chapters[0].bookmarked && chapters[0].was_read && !chapters[0].available);
    assert!(api::read_chapter(target.clone(), book.id, 0).is_err());
    let matches: bool = Connection::open(&target)
        .expect("open")
        .query_row(
            r#"SELECT EXISTS(SELECT 1 FROM legacy_books l JOIN legacy_chapters USING(book_id)
                 JOIN books b ON b.id=l.book_id
                 WHERE l.source_id=-12 AND l.book_key='/sea' AND chapter_key='/one' AND last_page_read=9
                 AND l.cover_url='https://example.invalid/cover.png'
                 AND b.publication_status=2 AND b.last_updated=12.5)
               AND EXISTS(SELECT 1 FROM legacy_books WHERE source_id=-12 AND book_key='/lake'
                 AND book_id IS NULL AND legacy_genres='["Memoir"]'
                 AND publication_status=5 AND last_updated=16.75)"#,
            [],
            |r| r.get(0),
        )
        .expect("inspect sources");
    assert!(matches);
    assert_eq!(
        api::restore_backup(target.clone(), original.clone(), true)
            .expect("repeated metadata")
            .duplicates,
        2
    );

    // A newer portable copy must not overwrite either record or a local edit.
    api::bookmark(target.clone(), book.id, 0, false).expect("remove bookmark");
    let local = export(&target).expect("local snapshot");
    metadata.books[0].chapters[0].uploaded = 14_999;
    for entry in &mut metadata.books {
        entry.status = 4;
        entry.genres = vec!["History".into()];
    }
    let newer = tmp.path().join("newer.db").display().to_string();
    std::fs::write(&original, prost::Message::encode_to_vec(&metadata)).expect("new metadata");
    api::restore_backup(newer.clone(), original, true).expect("import newer copy");
    std::fs::write(&path, export(&newer).expect("newer snapshot")).expect("write newer copy");
    for apply in [false, true] {
        let report = restore(&target, &path, apply).expect("duplicate portable records");
        assert_eq!((report.added, report.duplicates), (0, 2));
        assert_eq!(export(&target).expect("local data preserved"), local);
    }
}

const MAGIC: &[u8] = b"NextReader\x1a\x01";
fn encode_frames(raw: &[u8]) -> Vec<u8> {
    use std::io::Write;
    let mut zip = flate2::write::GzEncoder::new(MAGIC.to_vec(), flate2::Compression::fast());
    zip.write_all(raw).expect("compress");
    zip.finish().expect("compressed")
}

fn frames(bytes: &[u8]) -> Vec<u8> {
    use std::io::Read;
    let mut raw = Vec::new();
    flate2::bufread::GzDecoder::new(&bytes[MAGIC.len()..])
        .read_to_end(&mut raw)
        .expect("decode test archive");
    raw
}

#[test]
fn publication_fields_roundtrip_without_overwriting_local_duplicates() {
    for status in 0..=6_i64 {
        let (_dir, db, path, target) = fixture();
        seed(&db, "One book");
        let conn = Connection::open(&db).expect("source");
        let old = export(&db).expect("v1");
        assert!(old.starts_with(MAGIC));
        let updated = if status == 1 { 0.0 } else { 1_731_045_312.375 };
        conn.execute(
            "UPDATE books SET publication_status=?,last_updated=?",
            (status, updated),
        )
        .expect("metadata");
        let bytes = export(&db).expect("v15");
        assert!(bytes.starts_with(b"NextReader\x1a\x0f"));
        std::fs::write(&path, &bytes).expect("backup");
        assert_eq!(restore(&target, &path, false).expect("preview").added, 1);
        assert!(!std::path::Path::new(&target).exists());
        assert_eq!(restore(&target, &path, true).expect("restore").added, 1);
        let reopened = Connection::open(&target).expect("reopen");
        let read = || {
            reopened
                .query_row(
                    "SELECT publication_status,last_updated FROM books",
                    [],
                    |row| Ok((row.get::<_, i64>(0)?, row.get::<_, f64>(1)?)),
                )
                .expect("fields")
        };
        assert_eq!(read(), (status, updated));
        assert_eq!(export(&target).expect("re-export"), bytes);
        reopened
            .execute("UPDATE books SET publication_status=0,last_updated=0", [])
            .expect("local edit");
        for apply in [false, true] {
            assert_eq!(
                restore(&target, &path, apply)
                    .expect("duplicate")
                    .duplicates,
                1
            );
            assert_eq!(read(), (0, 0.0));
        }
        assert_eq!(export(&target).expect("legacy compatible"), old);
    }
}

#[test]
fn pending_publication_roundtrips_and_only_fills_missing_fields_on_promotion() {
    let mut pending = legacy::book("/harbour");
    pending.chapters.clear();
    let (dir, db, path) = legacy::fixture(vec![pending]);
    api::restore_backup(db.clone(), path.clone(), true).expect("pending IReader entry");
    let conn = Connection::open(&db).expect("source");
    conn.execute(
        "UPDATE legacy_books SET publication_status=6,last_updated=83.125 WHERE book_id IS NULL",
        [],
    )
    .expect("pending fields");
    let staged = export(&db).expect("pending-only v15");
    assert!(staged.starts_with(b"NextReader\x1a\x0f"));
    let mut invalid = frames(&staged);
    // SourceBook tags 8 (status) and 9 (fixed-width timestamp) in the pending frame.
    let index = invalid
        .windows(3)
        .position(|w| w == [0x40, 6, 0x49])
        .expect("pending status");
    invalid[index + 1] = 7;
    let mut bad = encode_frames(&invalid);
    bad[..MAGIC.len()].copy_from_slice(&staged[..MAGIC.len()]);
    std::fs::write(&path, bad).expect("invalid pending status");
    for apply in [false, true] {
        assert!(restore(&db, &path, apply).is_err());
    }
    std::fs::write(&path, &staged).expect("portable copy");

    // A read-only preview can still match a pending key on a pre-v27 profile.
    api::release_idle_library(db.clone());
    conn.execute_batch(
        "ALTER TABLE legacy_books DROP COLUMN publication_status;
         ALTER TABLE legacy_books DROP COLUMN last_updated;
         PRAGMA user_version=26;",
    )
    .expect("legacy layout");
    assert_eq!(
        restore(&db, &path, false).expect("old preview").duplicates,
        1
    );
    assert_eq!(
        conn.query_row("PRAGMA user_version", [], |row| row.get::<_, u32>(0))
            .expect("unchanged"),
        26
    );

    let (_other, full, original) = legacy::fixture(vec![legacy::book("/harbour")]);
    api::restore_backup(full.clone(), original.clone(), true).expect("IReader chapters");
    let complete = Connection::open(&full).expect("complete source");
    for (status, updated, expected) in [
        (0, 0.0, (6, 83.125)),
        (1, 0.0, (1, 83.125)),
        (0, 51.25, (6, 51.25)),
    ] {
        let target = dir
            .path()
            .join(format!("{status}-{updated}.db"))
            .display()
            .to_string();
        assert_eq!(restore(&target, &path, true).expect("pending").added, 0);
        assert_eq!(
            restore(&target, &path, true)
                .expect("same pending")
                .duplicates,
            1
        );
        assert_eq!(export(&target).expect("re-export"), staged);
        complete
            .execute(
                "UPDATE books SET publication_status=?,last_updated=?",
                (status, updated),
            )
            .expect("incoming");
        std::fs::write(&original, export(&full).expect("complete book")).expect("save");
        for apply in [false, true] {
            assert_eq!(
                restore(&target, &original, apply).expect("promote").added,
                1
            );
        }
        let fields = Connection::open(&target)
            .expect("reopen")
            .query_row(
                "SELECT b.publication_status,b.last_updated FROM books b
                 JOIN legacy_books l ON b.id=l.book_id
                 WHERE l.publication_status=0 AND l.last_updated=0",
                [],
                |row| Ok((row.get::<_, i64>(0)?, row.get::<_, f64>(1)?)),
            )
            .expect("one owner");
        assert_eq!(fields, expected);
    }
}

#[test]
fn malformed_publication_metadata_or_mismatched_magic_never_open_the_target() {
    use prost::Message;
    #[derive(Message)]
    struct Fields {
        #[prost(int64, tag = "17")]
        status: i64,
        #[prost(double, tag = "18")]
        updated: f64,
    }
    let (_dir, db, path, target) = fixture();
    seed(&db, "One book");
    let plain = frames(&export(&db).expect("legacy backup"));
    // The test archive has just a header, one book and its chapters.
    let length = |offset| u32::from_le_bytes(plain[offset..offset + 4].try_into().expect("frame"));
    let first = 4 + length(0) as usize;
    let size = length(first);
    let end = first + 4 + size as usize;
    for (version, status, updated) in [
        (1, 1, 0.0),
        (1, 0, 0.125),
        (15, 0, 0.0),
        (15, -1, 0.0),
        (15, 7, 0.0),
        (15, 0x1_0000_0001, 0.0),
        (15, 1, -0.5),
        (15, 1, f64::NAN),
        (15, 1, f64::INFINITY),
    ] {
        let extra = Fields { status, updated }.encode_to_vec();
        let mut raw = plain.clone();
        raw[first..first + 4].copy_from_slice(&(size + extra.len() as u32).to_le_bytes());
        raw.splice(end..end, extra);
        let mut forged = encode_frames(&raw);
        forged[MAGIC.len() - 1] = version;
        std::fs::write(&path, forged).expect("save");
        for apply in [false, true] {
            assert!(restore(&target, &path, apply).is_err());
            assert!(!std::path::Path::new(&target).exists());
        }
    }
}

fn translate(db: &str, id: u32, index: u32, text: &str, updated_at_ms: i64) {
    let chapter = api::read_chapter(db.into(), id, index).expect("original");
    api::translation_save(
        db.into(),
        TranslationRecord {
            book_id: id,
            chapter_index: index,
            title: chapter.title,
            source_lang: "en".into(),
            target_lang: "fr".into(),
            source_hash: String::new(),
            text: text.into(),
            updated_at_ms,
        },
        Some(chapter.text),
    )
    .expect("save translation");
}

fn translated_text(db: &str, id: u32, index: u32) -> Option<String> {
    api::translation_get(db.into(), id, index, false)
        .expect("translation query")
        .map(|saved| saved.text)
}

fn stage_translation(home: &std::path::Path) -> (String, u32) {
    std::fs::create_dir(home).expect("device directory");
    let db = home.join("library.sqlite3").display().to_string();
    let id = seed(&db, "The tide returns.");
    stage_legacy_file(home, id);
    (db, id)
}

fn stage_legacy_file(home: &std::path::Path, id: u32) {
    let dir = home.join("translations").join(id.to_string());
    std::fs::create_dir_all(&dir).expect("legacy translations");
    let record = serde_json::json!({
        "bookId":id, "chapterIndex":1, "title":"Sunset",
        "sourceLang":"en", "targetLang":"fr", "sourceHash":"",
        "text":"La marée revient. 🌊", "updatedAtMs":1234
    });
    std::fs::write(dir.join("1.json"), record.to_string()).expect("legacy file");
}

#[test]
fn translation_backup_includes_legacy_files_before_first_list_and_remaps_book_ids() {
    let (tmp, _, path, target) = fixture();
    let (db, id) = stage_translation(&tmp.path().join("old-device"));
    api::kv_set(
        db.clone(),
        "flutter.test".into(),
        "String".into(),
        r#""private-settings-marker""#.into(),
    )
    .expect("setting");
    let bytes = export(&db).expect("include saved translations");
    assert_eq!(bytes[MAGIC.len() - 1], 6);
    assert!(
        !frames(&bytes)
            .windows(b"private-settings-marker".len())
            .any(|part| part == b"private-settings-marker")
    );
    std::fs::write(&path, bytes).expect("archive");
    let preview = restore(&target, &path, false).expect("preview");
    assert_eq!(preview.translations, 1);
    assert!(!std::path::Path::new(&target).exists());
    let local = seed(&target, "An unrelated story.");
    assert_eq!(local, id);
    let restored = restore(&target, &path, true).expect("restore");
    assert_eq!(restored.added, 1);
    let summaries = api::translation_list(target.clone(), None).expect("summaries");
    assert_eq!(summaries.len(), 1);
    let row = &summaries[0];
    assert_ne!(row.book_id, local);
    let body = "La marée revient. 🌊";
    assert_eq!(
        (
            row.chapter_index,
            row.updated_at_ms,
            row.char_count as usize
        ),
        (1, 1234, body.encode_utf16().count())
    );
    assert_eq!(
        translated_text(&target, row.book_id, 1).as_deref(),
        Some(body)
    );
    assert_eq!(
        api::read_chapter(target, row.book_id, 1)
            .expect("source")
            .text,
        "The tide returns."
    );
    api::translation_delete(db.clone(), id, None).expect("delete translation");
    assert_eq!(
        export(&db).expect("legacy-compatible archive")[MAGIC.len() - 1],
        1
    );
}

#[test]
fn translation_backup_does_not_attach_orphans_to_ids_created_by_older_archives() {
    let (tmp, db, path, target) = fixture();
    let id = seed(&db, "A different story with the same chapter title.");
    let bytes = export(&db).expect("archive without translations");
    assert_eq!(bytes[MAGIC.len() - 1], 1);
    std::fs::write(&path, bytes).expect("archive");
    stage_legacy_file(tmp.path(), id);
    restore(&target, &path, true).expect("restore");
    assert!(
        api::translation_list(target, None)
            .expect("translations")
            .is_empty()
    );
    assert!(
        tmp.path()
            .join("translations")
            .join(id.to_string())
            .join("1.json")
            .exists()
    );
}

#[test]
fn translation_backup_only_migrates_the_destination_after_approval_and_validation() {
    let (tmp, db, path, _) = fixture();
    let id = seed(&db, "The tide returns.");
    translate(&db, id, 1, "Older translation", 4);
    let bytes = export(&db).expect("archive");
    let (target, local) = stage_translation(&tmp.path().join("destination"));
    let conn = Connection::open(&target).expect("destination");
    let current = || {
        conn.query_row(
            "SELECT text FROM saved_translations WHERE book_id=? AND ordinal=1",
            [local],
            |row| row.get::<_, String>(0),
        )
    };
    std::fs::write(&path, &bytes[..bytes.len() - 1]).expect("truncated archive");
    assert!(restore(&target, &path, true).is_err());
    assert!(matches!(
        current(),
        Err(rusqlite::Error::QueryReturnedNoRows)
    ));
    std::fs::write(&path, bytes).expect("archive");
    assert_eq!(
        restore(&target, &path, false).expect("preview").duplicates,
        1
    );
    assert!(matches!(
        current(),
        Err(rusqlite::Error::QueryReturnedNoRows)
    ));
    assert_eq!(restore(&target, &path, true).expect("merge").duplicates, 1);
    assert_eq!(current().expect("newer local copy"), "La marée revient. 🌊");
}

#[test]
fn translation_backup_merges_only_newer_records_and_rolls_back_failed_writes() {
    let (_tmp, db, path, target) = fixture();
    let source = seed(&db, "High tide.");
    let local = seed(&target, "High tide.");
    translate(&db, source, 0, "Matin", 200);
    translate(&db, source, 1, "Soir", 200);
    translate(&target, local, 0, "Ancien", 100);
    translate(&target, local, 1, "Récent", 300);
    let other = seed(&db, "Low tide.");
    translate(&db, other, 0, "Aube", 50);
    std::fs::write(&path, export(&db).expect("export")).expect("archive");
    let report = restore(&target, &path, false).expect("preview");
    assert_eq!((report.added, report.duplicates), (1, 1));
    assert_eq!(
        translated_text(&target, local, 0).as_deref(),
        Some("Ancien")
    );
    let conn = Connection::open(&target).expect("target");
    conn.execute_batch(
        "CREATE TRIGGER interrupt_translation BEFORE INSERT ON saved_translations
         WHEN NEW.text='Aube' BEGIN SELECT RAISE(ABORT,'interrupted'); END;",
    )
    .expect("interrupt later translation");
    assert!(restore(&target, &path, true).is_err());
    assert_eq!(api::list_books(target.clone()).expect("shelf").len(), 1);
    assert_eq!(
        translated_text(&target, local, 0).as_deref(),
        Some("Ancien")
    );
    conn.execute_batch("DROP TRIGGER interrupt_translation")
        .expect("repair");
    for added in [1, 0] {
        let result = restore(&target, &path, true).expect("restore");
        assert_eq!((result.added, result.duplicates), (added, 2 - added));
        assert_eq!(translated_text(&target, local, 0).as_deref(), Some("Matin"));
        assert_eq!(
            translated_text(&target, local, 1).as_deref(),
            Some("Récent")
        );
        assert_eq!(
            api::translation_list(target.clone(), None)
                .expect("summaries")
                .len(),
            3
        );
    }
    translate(&target, local, 0, "Local", 200);
    restore(&target, &path, true).expect("equal timestamps");
    assert_eq!(translated_text(&target, local, 0).as_deref(), Some("Local"));
}

fn linked_book() -> nextreader_engine::domain::linked::LinkedDetails {
    use nextreader_engine::domain::linked::{LinkedChapter, LinkedDetails};
    LinkedDetails {
        genres: None,
        publication_status: None,
        title: "Seasons".into(),
        author: "Iris".into(),
        synopsis: String::new(),
        source_id: "source-test".into(),
        book_url: "https://fiction.example/river".into(),
        chapters: ["Sunrise", "Sunset"]
            .map(|title| LinkedChapter {
                uploaded_at_ms: None,
                title: title.into(),
                url: format!("https://fiction.example/river/{title}"),
            })
            .to_vec(),
    }
}

#[test]
fn translation_backup_matches_linked_chapters_by_url_and_original_text() {
    let (tmp, db, path, target) = fixture();
    let mut book = linked_book();
    let id = api::link_source_book(db.clone(), book.clone())
        .expect("source")
        .id;
    let url = book.chapters[1].url.clone();
    api::store_download(db.clone(), id, url.clone(), "Low tide".into()).expect("download");
    translate(&db, id, 1, "Marée basse", 200);
    api::evict_download(db.clone(), id, url.clone()).expect("evict original");
    std::fs::write(&path, export(&db).expect("export")).expect("archive");
    let other = tmp.path().join("empty.db").display().to_string();
    let initial = restore(&other, &path, true).expect("restore unavailable translation");
    assert_eq!(initial.unavailable, 2);
    let restored = api::linked_ids(other.clone()).expect("linked book")[0];
    assert_eq!(
        translated_text(&other, restored, 1).as_deref(),
        Some("Marée basse")
    );

    book.chapters.reverse();
    let local = api::link_source_book(target.clone(), book)
        .expect("destination")
        .id;
    api::store_download(target.clone(), local, url.clone(), "Edited tide".into())
        .expect("changed text");
    restore(&target, &path, true).expect("skip changed chapter");
    assert!(
        api::translation_list(target.clone(), None)
            .expect("no stale translation")
            .is_empty()
    );
    api::store_download(target.clone(), local, url, "Low tide".into()).expect("matching text");
    restore(&target, &path, true).expect("matching chapter");
    assert_eq!(
        translated_text(&target, local, 0).as_deref(),
        Some("Marée basse")
    );
    assert!(translated_text(&target, local, 1).is_none());
}

#[test]
fn translation_backup_protects_evicted_duplicates_until_originals_match() {
    let (_tmp, db, path, target) = fixture();
    let mut book = linked_book();
    let url = book.chapters[1].url.clone();
    let source = api::link_source_book(db.clone(), book.clone())
        .expect("source")
        .id;
    api::store_download(db.clone(), source, url.clone(), "Low tide".into()).expect("download");
    translate(&db, source, 1, "Incoming", 200);
    api::evict_download(db.clone(), source, url.clone()).expect("evict source");
    std::fs::write(&path, export(&db).expect("export")).expect("archive");

    book.chapters.reverse();
    let local = api::link_source_book(target.clone(), book)
        .expect("destination")
        .id;
    for (original, expected) in [("Edited tide", "Local"), ("Low tide", "Incoming")] {
        api::store_download(target.clone(), local, url.clone(), original.into()).expect("download");
        translate(&target, local, 0, "Local", 100);
        api::evict_download(target.clone(), local, url.clone()).expect("evict local");
        restore(&target, &path, true).expect("restore duplicate");
        assert_eq!(
            translated_text(&target, local, 0).as_deref(),
            Some(expected)
        );
        assert!(translated_text(&target, local, 1).is_none());
    }
}

#[test]
fn translation_backup_only_fills_empty_slots_for_unproven_evicted_sources() {
    let (_tmp, db, path, target) = fixture();
    let book = linked_book();
    let source = api::link_source_book(db.clone(), book.clone())
        .expect("source")
        .id;
    let local = api::link_source_book(target.clone(), book)
        .expect("destination")
        .id;
    for (index, hash) in [(0, ""), (1, "opaque")] {
        let incoming = TranslationRecord {
            book_id: source,
            chapter_index: index,
            title: "Chapter".into(),
            source_lang: "en".into(),
            target_lang: "fr".into(),
            source_hash: hash.into(),
            text: "Local".into(),
            updated_at_ms: 100,
        };
        api::translation_save(db.clone(), incoming, None).expect("save legacy translation");
    }
    std::fs::write(&path, export(&db).expect("export")).expect("archive");
    restore(&target, &path, true).expect("fill empty slots");
    for index in 0..2 {
        assert_eq!(
            translated_text(&target, local, index).as_deref(),
            Some("Local")
        );
        let mut newer = api::translation_get(db.clone(), source, index, false)
            .expect("source translation")
            .expect("saved record");
        newer.text = "Incoming".into();
        newer.updated_at_ms = 200;
        api::translation_save(db.clone(), newer, None).expect("newer translation");
    }
    std::fs::write(&path, export(&db).expect("newer export")).expect("replace archive");
    restore(&target, &path, true).expect("preserve local translations");
    for index in 0..2 {
        assert_eq!(
            translated_text(&target, local, index).as_deref(),
            Some("Local")
        );
    }
}

#[test]
fn translation_backup_rejects_invalid_frames_before_opening_destination() {
    let (_tmp, db, path, target) = fixture();
    let id = seed(&db, "High tide.");
    translate(&db, id, 0, "Matin", 10);
    translate(&db, id, 1, "Soir", 20);
    let valid = export(&db).expect("export");
    let raw = frames(&valid);
    let mut last = 0;
    // Header, book, two chapter frames and the first translation precede it.
    for _ in 0..5 {
        let length = u32::from_le_bytes(raw[last..last + 4].try_into().expect("frame length"));
        last += 4 + length as usize;
    }
    assert_eq!(&raw[last + 4..last + 6], &[8, 1]);
    let mut duplicate = raw.clone();
    duplicate[last + 5] = 0;
    let mut invalid_ordinal = raw.clone();
    invalid_ordinal[last + 5] = 2;
    let mut oversized = raw.clone();
    oversized[last..last + 4].copy_from_slice(&(2 * 1024 * 1024 + 16 * 1024 + 1u32).to_le_bytes());
    let mut blank = raw.clone();
    let marker = blank
        .windows(4)
        .position(|row| row == b"Soir")
        .expect("translated text");
    blank[marker..marker + 4].fill(b' ');
    for (reason, version, forged) in [
        ("wrong version", 1, raw),
        ("duplicate translation", 6, duplicate),
        ("absent chapter", 6, invalid_ordinal),
        ("oversized frame", 6, oversized),
        ("blank translation", 6, blank),
    ] {
        let mut bytes = encode_frames(&forged);
        bytes[MAGIC.len() - 1] = version;
        std::fs::write(&path, bytes).expect("archive");
        for apply in [false, true] {
            let error = restore(&target, &path, apply).expect_err(reason);
            if reason == "oversized frame" {
                assert!(error.contains("limits"));
            }
            assert!(!std::path::Path::new(&target).exists());
        }
    }
}

#[test]
fn rejects_corruption_future_versions_invalid_identity_and_oversized_records_before_writes() {
    let (_tmp, db, path, target) = fixture();
    seed(&db, "The tide returns.");
    let valid = export(&db).expect("export");
    let mut checksum = valid.clone();
    let trailer = checksum.len() - 8;
    checksum[trailer] ^= 1;
    let mut mismatched = valid.clone();
    mismatched[MAGIC.len() - 1] = 2;
    let mut unsupported = valid.clone();
    unsupported[MAGIC.len() - 1] = 20;
    let mut forged = frames(&valid);
    let offset = forged
        .windows(4)
        .position(|part| part == b"tide")
        .expect("text");
    forged[offset] = b'w';
    let mut header = 2051u32.to_le_bytes().to_vec();
    header.extend_from_slice(&[0x7a, 0x80, 0x10]);
    header.resize(2055, 0);
    for (reason, bad) in [
        ("not an interchange file", b"SQLite format 3\0".to_vec()),
        ("v2 without a linked book", mismatched),
        ("future version", unsupported),
        ("truncated", valid[..trailer].to_vec()),
        ("bad CRC", checksum),
        ("extra byte", [&valid[..], &[1]].concat()),
        (
            "concatenated stream",
            [&valid[..], &valid[MAGIC.len()..]].concat(),
        ),
        ("forged book identity", encode_frames(&forged)),
        (
            "oversize declared length",
            encode_frames(&u32::MAX.to_le_bytes()),
        ),
        ("10,001 books", encode_frames(&[3, 0, 0, 0, 8, 0x91, 0x4e])),
        ("oversized header", encode_frames(&header)),
    ] {
        std::fs::write(&path, bad).expect("invalid backup");
        for apply in [false, true] {
            let error = restore(&target, &path, apply).expect_err(reason);
            if reason == "future version" {
                assert!(error.contains("supported"), "{error}");
            }
        }
        assert!(!std::path::Path::new(&target).exists());
    }
    let oversized = std::fs::File::create(&path).expect("test file");
    oversized
        .set_len(128 * 1024 * 1024 + 1)
        .expect("sparse oversized backup");
    assert!(
        restore(&target, &path, true)
            .expect_err("file too large")
            .contains("limits")
    );
    assert!(!std::path::Path::new(&target).exists());
}

#[test]
fn repeated_records_inside_one_archive_have_identical_preview_and_commit_counts() {
    let (_tmp, db, path, target) = fixture();
    seed(&db, "The tide returns.");
    let raw = frames(&export(&db).expect("export"));
    assert_eq!(&raw[..6], &[2, 0, 0, 0, 8, 1]);
    let mut repeated = raw.clone();
    repeated[5] = 2;
    repeated.extend_from_slice(&raw[6..]);
    std::fs::write(&path, encode_frames(&repeated)).expect("duplicate");
    for apply in [false, true] {
        let result = restore(&target, &path, apply).expect("handle duplicate");
        assert_eq!((result.added, result.duplicates), (1, 1));
    }
    assert_eq!(api::list_books(target).expect("shelf").len(), 1);
}

#[test]
fn rollback_of_a_late_book_preserves_local_state_and_retry_is_clean() {
    let (_tmp, db, path, target) = fixture();
    seed(&db, "First");
    seed(&db, "Abort here");
    api::create_category(db.clone(), "Shared".into(), None).expect("category");
    std::fs::write(&path, export(&db).expect("export")).expect("write");
    let original = seed(&target, "Existing");
    let conn = Connection::open(&target).expect("open");
    conn.execute_batch(
        "CREATE TRIGGER interrupt BEFORE INSERT ON chapters
        WHEN NEW.body='Abort here' BEGIN SELECT RAISE(ABORT,'injected'); END;",
    )
    .expect("interrupt");
    let error = restore(&target, &path, true).expect_err("rollback");
    assert!(error.contains("injected"));
    let books = api::list_books(target.clone()).expect("old shelf");
    assert_eq!(books.len(), 1);
    assert_eq!(books[0].id, original);
    assert!(
        api::categories(target.clone())
            .expect("categories")
            .is_empty()
    );
    conn.execute_batch("DROP TRIGGER interrupt").expect("retry");
    assert_eq!(restore(&target, &path, true).expect("apply").added, 2);
}

#[test]
fn concurrent_restores_recheck_duplicates_after_the_write_lock() {
    for opened in [false, true] {
        let (_tmp, db, path, target) = fixture();
        seed(&db, "First");
        std::fs::write(&path, export(&db).expect("export")).expect("write");
        if opened {
            api::list_books(target.clone()).expect("open");
        }
        let barrier = std::sync::Barrier::new(2);
        let (first, second) = std::thread::scope(|scope| {
            let run = || {
                barrier.wait();
                restore(&target, &path, true).expect("merge")
            };
            let one = scope.spawn(run);
            let two = scope.spawn(run);
            (one.join().expect("worker A"), two.join().expect("worker B"))
        });
        assert_eq!(
            (
                first.added + second.added,
                first.duplicates + second.duplicates
            ),
            (1, 1)
        );
        assert_eq!(api::list_books(target).expect("shelf").len(), 1);
    }
}

#[test]
#[ignore = "bounded synthetic restore and reading stress, run alone with --ignored --exact"]
fn repeated_restores_preserve_concurrent_reading_across_reopens() {
    use nextreader_engine::{
        data::diagnostics::library_diagnostics, domain::diagnostics::LibraryHealth,
    };
    use std::{sync::Barrier, time::Instant};

    let (dir, db, path, _) = fixture();
    let target = dir.path().join("library.sqlite3").display().to_string();
    seed(&db, "Retained chapter");
    seed(&db, "Imported chapter");
    std::fs::write(&path, export(&db).expect("snapshot")).expect("fixture");
    api::release_idle_library(db);
    let id = seed(&target, "Retained chapter");
    api::set_favorite(target.clone(), id, true).expect("favorite");
    let started = Instant::now();
    for round in 0..10u32 {
        api::release_idle_library(target.clone());
        let gate = Barrier::new(3);
        let added = std::thread::scope(|scope| {
            let merge = || {
                gate.wait();
                let mut added = 0;
                for _ in 0..6 {
                    let report = restore(&target, &path, true).expect("restore");
                    assert_eq!(report.added + report.duplicates, 2);
                    added += report.added;
                }
                added
            };
            let first = scope.spawn(merge);
            let second = scope.spawn(merge);
            gate.wait();
            for step in 1..=24 {
                let progress = f64::from(round * 24 + step) / 256.0;
                api::set_position(target.clone(), id, 1, progress).expect("reading position");
                api::bookmark(target.clone(), id, 1, (step + round).is_multiple_of(2))
                    .expect("bookmark");
                assert_eq!(
                    api::read_chapter(target.clone(), id, 1)
                        .expect("offline")
                        .text,
                    "Retained chapter"
                );
                if step.is_multiple_of(4) {
                    assert_eq!(seed(&target, "Retained chapter"), id);
                }
            }
            first.join().expect("restore A") + second.join().expect("restore B")
        });
        assert_eq!(added, u32::from(round == 0));
        api::release_idle_library(target.clone());
        let health = library_diagnostics(&target, true).expect("integrity");
        assert_eq!(health.status, LibraryHealth::Healthy);
        let counts = health.counts.expect("counts");
        assert_eq!(
            (counts.books, counts.chapters, counts.downloaded_chapters),
            (2, 4, 4)
        );
        let shelf = api::list_books(target.clone()).expect("cold shelf");
        let retained = shelf.iter().find(|book| book.id == id).expect("saved id");
        assert!(retained.favorite);
        assert_eq!(retained.chapter, 1);
        assert_eq!(retained.progress, f64::from((round + 1) * 24) / 256.0);
        assert_eq!(
            api::contents(target.clone(), id).expect("read marks")[1].bookmarked,
            round.is_multiple_of(2)
        );
        let other = shelf.iter().find(|book| book.id != id).expect("import");
        assert_eq!(
            api::read_chapter(target.clone(), other.id, 1)
                .expect("imported")
                .text,
            "Imported chapter"
        );
        eprintln!(
            "round={} integrity=healthy restores={} reads={} elapsed_ms={}",
            round + 1,
            (round + 1) * 12,
            (round + 1) * 24,
            started.elapsed().as_millis()
        );
    }
    api::release_idle_library(target);
}

#[test]
fn export_during_a_write_only_sees_committed_data() {
    let (_tmp, db, path, target) = fixture();
    seed(&db, "Original");
    let mut writer = Connection::open(&db).expect("open");
    let changes = writer.transaction().expect("start");
    changes
        .execute_batch("UPDATE books SET favorite=1; UPDATE chapters SET bookmarked=1;")
        .expect("in flight");
    std::fs::write(&path, export(&db).expect("read while writing")).expect("write file");
    changes.commit().expect("finish update");
    restore(&target, &path, true).expect("restore snapshot");
    let book = api::list_books(target.clone()).expect("snapshot").remove(0);
    assert!(!book.favorite);
    assert!(
        api::contents(target, book.id)
            .expect("snapshot chapters")
            .iter()
            .all(|c| !c.bookmarked)
    );
    assert!(api::list_books(db).expect("committed").remove(0).favorite);
}

#[test]
fn history_roundtrip_keeps_individual_timestamps_and_never_recreates_cleared_visits() {
    let (_tmp, db, path, target) = fixture();
    let cleared = seed(&db, "Cleared");
    let saved = seed(&db, "Saved");
    api::set_position(db.clone(), cleared, 1, 0.5).expect("remember position");
    api::clear_history(db.clone(), Some(cleared)).expect("clear only the history");
    api::set_position(db.clone(), saved, 0, 0.25).expect("first");
    api::set_position(db.clone(), saved, 1, 0.75).expect("second");
    let conn = Connection::open(&db).expect("open");
    // Pre-v3 imports have no known date of addition, even if read later.
    conn.execute("UPDATE chapters SET added_at=0 WHERE book_id=?", [cleared])
        .expect("legacy date");
    conn.execute(
        "UPDATE chapters SET added_at=1200+ordinal, visited_at=2100+ordinal WHERE book_id=?",
        [saved],
    )
    .expect("dates");
    std::fs::write(&path, api::backup_library(db).expect("snapshot")).expect("save");
    api::restore_backup(target.clone(), path, true).expect("restore .nrb");
    let visits = api::library_activity(target.clone(), true, 0, 25).expect("visits");
    let additions = api::library_activity(target.clone(), false, 0, 25).expect("additions");
    let times = |entries: Vec<nextreader_engine::domain::activity::Activity>| {
        entries
            .into_iter()
            .map(|v| (v.index, v.time))
            .collect::<Vec<_>>()
    };
    assert_eq!(times(visits), [(1, 2101.0), (0, 2100.0)]);
    assert_eq!(times(additions), [(1, 1201.0), (0, 1200.0)]);
    assert!(
        api::list_books(target)
            .expect("shelf")
            .iter()
            .any(|b| b.chapter == 1 && b.progress == 0.5)
    );
}

#[test]
fn v1_library_upgrade_and_export_retain_known_history_without_inventing_addition_dates() {
    let (tmp, reference, path, target) = fixture();
    seed(&reference, "Original");
    let digest: Vec<u8> = Connection::open(reference)
        .expect("reference")
        .query_row("SELECT digest FROM books", [], |row| row.get(0))
        .expect("canonical identity");
    let old = tmp.path().join("version1.db").display().to_string();
    {
        let db = Connection::open(&old).expect("v1 database");
        db.execute_batch(include_str!("../src/data/library.sql"))
            .expect("v1 schema");
        let version: u32 = db
            .query_row("PRAGMA user_version", [], |r| r.get(0))
            .expect("version");
        assert_eq!(version, 1);
        db.execute("INSERT INTO books(id,digest,title,author,chapter_count,chapter,progress,last_read,favorite)
            VALUES (9,?,'Sea','E. Rivers',2,1,0.25,1234.5,1)",[digest]).expect("old book");
        db.execute_batch(
            "INSERT INTO chapters(book_id,ordinal,title,body,bookmarked) VALUES
            (9,0,'Sunrise','A pale sun',1),(9,1,'Sunset','Original',0)",
        )
        .expect("old chapters");
    }
    std::fs::write(
        &path,
        api::backup_library(old.clone()).expect("migrate and export"),
    )
    .expect("file");
    api::restore_backup(target.clone(), path, true).expect("merge");
    for library in [old, target] {
        let book = api::list_books(library.clone()).expect("reopen").remove(0);
        assert!(book.favorite);
        assert_eq!(
            (book.chapter, book.progress, book.unread, book.downloaded),
            (1, 0.25, 2, 2)
        );
        assert!(api::contents(library.clone(), book.id).expect("chapters")[0].bookmarked);
        let visits = api::library_activity(library.clone(), true, 0, 25).expect("history");
        assert_eq!(visits.len(), 1);
        assert_eq!((visits[0].index, visits[0].time), (1, 1234.5));
        assert!(
            api::library_activity(library.clone(), false, 0, 25)
                .expect("updates")
                .is_empty()
        );
        assert!(api::categories(library).expect("collections").is_empty());
    }
}

// A new link records its first catalog check. Exercise both the current
// archive and the same book as it would have been saved before schema 27.
fn linked_archives(db: &str, old_version: u8) -> [(u8, Vec<u8>); 2] {
    let current = export(db).expect("linked archive");
    let cleared = Connection::open(db)
        .expect("fixture")
        .execute("UPDATE books SET last_updated=0 WHERE last_updated>0", [])
        .expect("simulate a link with no known catalog check");
    assert_eq!(cleared, 1);
    [
        (15, current),
        (old_version, export(db).expect("older archive")),
    ]
}

#[test]
fn importing_a_linked_backup_rechecks_url_origin_uniqueness_and_source_identity() {
    use nextreader_engine::{
        data::linked::open,
        domain::linked::{LinkedChapter, LinkedDetails, link_book},
    };
    let (_tmp, db, path, target) = fixture();
    let book = LinkedDetails {
        genres: None,
        publication_status: None,
        title: "Remote".into(),
        author: "Reader".into(),
        synopsis: "Metadata only".into(),
        source_id: "source-old".into(),
        book_url: "https://books.example/novel".into(),
        chapters: [1, 2]
            .map(|n| LinkedChapter {
                uploaded_at_ms: None,
                title: format!("Part {n}"),
                url: format!("https://books.example/{n}"),
            })
            .to_vec(),
    };
    link_book(&mut open(&db).expect("open"), book).expect("link");
    seed(&db, "Local story.");
    for (version, valid) in linked_archives(&db, 2) {
        assert_eq!(valid[MAGIC.len() - 1], version);
        std::fs::write(&path, &valid).expect("original");
        let preview = restore(&target, &path, false).expect("review");
        assert_eq!((preview.added, preview.unavailable), (2, 2));
        let raw = frames(&valid);
        for (before, after) in [
            ("https://books.example/2", "https://other.example/2"),
            ("https://books.example/2", "https://books.example/1"),
            ("https://books.example/2", "https://books.example/#"),
            ("source-old", "source-new"),
        ] {
            let mut forged = raw.clone();
            let offset = raw
                .windows(before.len())
                .position(|chunk| chunk == before.as_bytes())
                .expect("test data");
            forged[offset..offset + before.len()].copy_from_slice(after.as_bytes());
            // Recompute the gzip checksum so these must fail domain-level checks.
            let mut changed = encode_frames(&forged);
            changed[MAGIC.len() - 1] = version;
            std::fs::write(&path, changed).expect("tampered file");
            for apply in [false, true] {
                assert!(restore(&target, &path, apply).is_err());
                assert!(!std::path::Path::new(&target).exists());
            }
        }
        std::fs::write(&path, encode_frames(&raw)).expect("linked content disguised as v1");
        assert!(restore(&target, &path, true).is_err());
        assert!(!std::path::Path::new(&target).exists());
    }
}

#[test]
fn a_valid_gzip_checksum_cannot_authorize_mismatched_annotation_data() {
    use nextreader_engine::domain::annotations::AnnotationDraft;
    let (_tmp, db, path, target) = fixture();
    let book_id = seed(&db, "A tide. Sea");
    api::create_annotation(
        db.clone(),
        AnnotationDraft {
            book_id,
            index: 1,
            start_utf16: 2,
            end_utf16: 6,
            quote: "tide".into(),
            note: "about the ocean".into(),
            color: 2,
        },
    )
    .expect("add highlight");
    let valid = export(&db).expect("backup");
    assert_eq!(valid[MAGIC.len() - 1], 3);
    let raw = frames(&valid);
    let reencode = |raw: &[u8]| {
        let mut data = encode_frames(raw);
        data[MAGIC.len() - 1] = 3;
        data
    };
    let mut corrupt = vec![encode_frames(&raw)];
    for (old, new) in [("tide", "ship"), (". Sea", ". Bay")] {
        let mut forged = raw.clone();
        let i = forged
            .windows(old.len())
            .rposition(|part| part == old.as_bytes())
            .expect("stored quote or context");
        forged[i..i + new.len()].copy_from_slice(new.as_bytes());
        corrupt.push(reencode(&forged));
    }
    // Skip the header, book and two chapter frames to reach the annotation.
    let mut i = 0;
    for _ in 0..4 {
        i += 4 + u32::from_le_bytes(raw[i..i + 4].try_into().expect("length")) as usize;
    }
    let mut too_large = raw.clone();
    too_large[i..i + 4].copy_from_slice(&(25 * 1024 + 1u32).to_le_bytes());
    corrupt.push(reencode(&too_large));
    let mut bad_color = raw.clone();
    let color = bad_color[i + 4..]
        .windows(2)
        .position(|w| w == [0x30, 2])
        .expect("color tag");
    bad_color[i + 4 + color + 1] = 6;
    corrupt.push(reencode(&bad_color));
    for invalid in corrupt {
        std::fs::write(&path, invalid).expect("fixture");
        for apply in [false, true] {
            assert!(restore(&target, &path, apply).is_err());
            assert!(!std::path::Path::new(&target).exists());
        }
    }

    std::fs::write(&path, valid).expect("original");
    let existing = seed(&target, "Other ending");
    let conn = Connection::open(&target).expect("open");
    conn.execute_batch(
        "CREATE TRIGGER fail_mark BEFORE INSERT ON annotations
        BEGIN SELECT RAISE(ABORT,'late failure'); END;",
    )
    .expect("trigger");
    assert!(restore(&target, &path, true).is_err());
    let books = api::list_books(target.clone()).expect("original state");
    assert_eq!(books.len(), 1);
    assert_eq!(books[0].id, existing);
    conn.execute_batch("DROP TRIGGER fail_mark")
        .expect("release");
    assert_eq!(restore(&target, &path, true).expect("retry").added, 1);
}

#[test]
fn interrupted_backup_writer_never_yields_an_accepted_restore_and_can_retry() {
    use nextreader_engine::data::backup::export_to;
    use std::io::{self, Write};
    #[derive(Debug)]
    struct Interrupted(Vec<u8>);
    impl Write for Interrupted {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            if self.0.len() >= 32 {
                return Err(io::Error::other("private output"));
            }
            let count = bytes.len().min(32 - self.0.len());
            self.0.extend_from_slice(&bytes[..count]);
            Ok(count)
        }
        fn flush(&mut self) -> io::Result<()> {
            Ok(())
        }
    }
    let (_tmp, db, path, target) = fixture();
    let id = seed(&db, "Keep this chapter.");
    let mut sink = Interrupted(Vec::new());
    let error = export_to(&db, &mut sink).expect_err("interrupted");
    assert!(!error.contains("private output"));
    assert_eq!(sink.0.len(), 32);
    std::fs::write(&path, sink.0).expect("partial bytes");
    for apply in [false, true] {
        assert!(restore(&target, &path, apply).is_err());
        assert!(!std::path::Path::new(&target).exists());
    }
    assert_eq!(
        api::read_chapter(db.clone(), id, 1)
            .expect("recoverable")
            .text,
        "Keep this chapter."
    );
    std::fs::write(&path, export(&db).expect("retry")).expect("save");
    assert_eq!(restore(&target, &path, true).expect("success").added, 1);
    api::release_idle_library(db);
    api::release_idle_library(target);
}
