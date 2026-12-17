use nextreader_engine::{
    api,
    data::backup::{export, restore},
    domain::Chapter,
};
use rusqlite::Connection;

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
        #[prost(string, tag = "8")]
        cover: String,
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
        #[prost(int64, tag = "12")]
        page: i64,
    }
    let (tmp, db, path, target) = fixture();
    let original = tmp.path().join("metadata.pb").display().to_string();
    let existing =
        api::create_category(db.clone(), "Ocean".into(), None).expect("user created category");
    let metadata = Metadata {
        categories: vec![Group {
            name: "  Ocean  ".into(),
            order: 11,
        }],
        books: vec![
            Imported {
                source: -12,
                key: "/sea".into(),
                title: "Sea".into(),
                cover: "https://example.invalid/cover.png".into(),
                categories: vec![11],
                chapters: vec![Page {
                    key: "/one".into(),
                    title: "One".into(),
                    read: true,
                    bookmark: true,
                    page: 9,
                }],
            },
            Imported {
                source: -12,
                key: "/lake".into(),
                title: "Lake".into(),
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
    std::fs::write(&path, export(&db).expect("snapshot")).expect("write");
    for apply in [false, true] {
        let report = restore(&target, &path, apply).expect("merge");
        assert_eq!(
            (report.added, report.duplicates, report.unavailable),
            (1, 0, 1)
        );
        assert!(report.warnings.iter().any(|w| w.contains("metadata")));
    }
    let book = api::list_books(target.clone()).expect("shelf").remove(0);
    let names = api::categories(target.clone()).expect("legacy collections");
    assert_eq!(names.len(), 1);
    assert_eq!(names[0].name, "Ocean");
    assert_eq!(
        api::category_books(target.clone(), names[0].id).expect("portable membership"),
        [book.id]
    );
    let chapters = api::contents(target.clone(), book.id).expect("chapters");
    assert!(chapters[0].bookmarked && chapters[0].was_read && !chapters[0].available);
    assert!(api::read_chapter(target.clone(), book.id, 0).is_err());
    let matches: bool = Connection::open(&target)
        .expect("open")
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM legacy_books JOIN legacy_chapters USING(book_id)
        WHERE source_id=-12 AND book_key='/sea' AND chapter_key='/one' AND last_page_read=9
        AND cover_url='https://example.invalid/cover.png')",
            [],
            |r| r.get(0),
        )
        .expect("inspect sources");
    assert!(matches);
    assert_eq!(
        api::restore_backup(target, original, true)
            .expect("repeated metadata")
            .duplicates,
        2
    );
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
fn rejects_corruption_future_versions_invalid_identity_and_oversized_records_before_writes() {
    let (_tmp, db, path, target) = fixture();
    seed(&db, "The tide returns.");
    let valid = export(&db).expect("export");
    let mut checksum = valid.clone();
    let trailer = checksum.len() - 8;
    checksum[trailer] ^= 1;
    let mut unsupported = valid.clone();
    unsupported[MAGIC.len() - 1] = 2;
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
            assert!(restore(&target, &path, apply).is_err(), "accepted {reason}");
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

#[test]
fn importing_a_linked_backup_rechecks_url_origin_uniqueness_and_source_identity() {
    use nextreader_engine::{
        data::linked::open,
        domain::linked::{LinkedChapter, LinkedDetails, link_book},
    };
    let (_tmp, db, path, target) = fixture();
    let book = LinkedDetails {
        title: "Remote".into(),
        author: "Reader".into(),
        synopsis: "Metadata only".into(),
        source_id: "source-old".into(),
        book_url: "https://books.example/novel".into(),
        chapters: [1, 2]
            .map(|n| LinkedChapter {
                title: format!("Part {n}"),
                url: format!("https://books.example/{n}"),
            })
            .to_vec(),
    };
    link_book(&mut open(&db).expect("open"), book).expect("link");
    seed(&db, "Local story.");
    let valid = export(&db).expect("mixed local and remote");
    assert_eq!(valid[MAGIC.len() - 1], 2);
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
        changed[MAGIC.len() - 1] = 2;
        std::fs::write(&path, changed).expect("tampered file");
        for apply in [false, true] {
            assert!(restore(&target, &path, apply).is_err());
            assert!(!std::path::Path::new(&target).exists());
        }
    }
    std::fs::write(&path, encode_frames(&raw)).expect("v2 content disguised as v1");
    assert!(restore(&target, &path, true).is_err());
    assert!(!std::path::Path::new(&target).exists());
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
