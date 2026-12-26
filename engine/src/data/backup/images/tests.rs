use super::super::*;
use super::*;
use crate::{
    data::{chapter_images, linked, sqlite, wasm_sources::parts::ChapterImage},
    domain::linked::{LinkedChapter, LinkedDetails, link_book},
};
use std::io::Cursor;
use std::sync::Arc;

mod illustrated;

fn library(dir: &tempfile::TempDir, name: &str) -> String {
    dir.path().join(name).display().to_string()
}

fn link(db: &str) -> u32 {
    let id = link_book(
        &mut linked::open(db).expect("open"),
        LinkedDetails {
            genres: None,
            publication_status: None,
            source_id: "org.nextreader.testsource".into(),
            book_url: "https://books.example/story".into(),
            title: "Illustrations".into(),
            author: "".into(),
            synopsis: "".into(),
            chapters: (0..2)
                .map(|i| LinkedChapter {
                    uploaded_at_ms: None,
                    title: format!("Chapter {i}"),
                    url: format!("https://books.example/chapter/{i}"),
                })
                .collect(),
        },
    )
    .expect("link")
    .id;
    // These fixtures exercise v2, v13 and v14 before explicitly adding
    // publication metadata for v15. Older links have no catalog check time.
    Connection::open(db)
        .expect("fixture")
        .execute("UPDATE books SET last_updated=0 WHERE id=?", [id])
        .expect("simulate a pre-27 source link");
    id
}

fn png(value: u8) -> Vec<u8> {
    let source = image::RgbaImage::from_pixel(2, 1, image::Rgba([value, 30, 40, 255]));
    let mut buffer = Cursor::new(Vec::new());
    source
        .write_to(&mut buffer, image::ImageFormat::Png)
        .expect("PNG");
    buffer.into_inner()
}

fn save(db: &str, id: u32, value: u8) {
    let mut library = SqliteLibrary::open(db).expect("open");
    let tx = library.connection().transaction().expect("begin");
    for (index, text) in [(0, "水\n\né"), (1, "")] {
        linked::set_download(
            &tx,
            id,
            0,
            Some(index),
            &format!("https://books.example/chapter/{index}"),
            Some(text),
        )
        .expect("chapter");
        let bytes: Arc<[u8]> = png(value + index as u8).into();
        let pages: [ChapterImage; 2] = [1, 2].map(|sequence| ChapterImage {
            sequence,
            text_offset: if text.is_empty() { 0 } else { 3 },
            width: 2,
            height: 1,
            alt: Some("Panel".into()),
            png: bytes.clone(),
        });
        chapter_images::save(&tx, id, index, text, &pages).expect("save images");
    }
    tx.execute(
        "UPDATE chapters SET bookmarked=1,was_read=1 WHERE book_id=? AND ordinal=1",
        [id],
    )
    .expect("reading state");
    tx.commit().expect("commit");
}

fn file(data: &[u8]) -> File {
    let mut f = tempfile::tempfile().expect("scratch");
    f.write_all(data).expect("write");
    f.rewind().expect("rewind");
    f
}

fn verify(db: &str, value: u8) {
    sqlite::evict_path(db);
    let mut lib = SqliteLibrary::open(db).expect("reopen");
    let tx = lib.connection().transaction().expect("snapshot");
    let id = tx
        .query_row(
            "SELECT book_id FROM linked_books WHERE source_id='org.nextreader.testsource'",
            [],
            |r| r.get::<_, u32>(0),
        )
        .expect("source");
    for (index, text) in [(0, "水\n\né"), (1, "")] {
        let chapter = sqlite::chapter_in(&tx, id, index).expect("offline");
        assert_eq!(chapter.text, text);
        let manifest = chapter_images::manifest_in(&tx, id, index, text)
            .expect("manifest")
            .expect("pages");
        assert_eq!(manifest.images.len(), 2);
        for (i, p) in manifest.images.iter().enumerate() {
            assert_eq!(p.sequence, i as u32 + 1);
            assert_eq!(p.text_offset, if index == 0 { 3 } else { 0 });
            assert_eq!(p.alt.as_deref(), Some("Panel"));
            let bytes = chapter_images::page_in(&tx, id, index, p.sequence, &manifest.revision)
                .expect("offline page");
            assert!(!bytes.windows(15).any(|s| s == b"sample-metadata"));
            let decoded = image::load_from_memory(&bytes)
                .expect("static image")
                .into_rgba8();
            assert_eq!(
                decoded.get_pixel(0, 0).0,
                [value + index as u8, 30, 40, 255]
            );
        }
    }
    assert!(
        tx.query_row(
            "SELECT bookmarked AND was_read FROM chapters WHERE book_id=? AND ordinal=1",
            [id],
            |r| r.get::<_, bool>(0)
        )
        .expect("reading state")
    );
}

// Rewrite only test-owned records, keeping a valid gzip envelope so the
// reader has to validate the chapter/image relationship itself.
fn altered(data: &[u8], edit: impl FnOnce(&mut Vec<Vec<u8>>, usize)) -> Vec<u8> {
    let mut input = GzDecoder::new(&data[MAGIC.len()..]);
    let mut plain = Vec::new();
    input.read_to_end(&mut plain).expect("decompress");
    let mut records = Vec::new();
    let mut bytes = plain.as_slice();
    while !bytes.is_empty() {
        let length = u32::from_le_bytes(bytes[..4].try_into().expect("frame")) as usize;
        records.push(bytes[4..4 + length].to_vec());
        bytes = &bytes[4 + length..];
    }
    let header = BackupHeader::decode(records[0].as_slice()).expect("header");
    let first = 2 + (header.collections + header.pending) as usize;
    edit(&mut records, first);
    let mut gzip = GzEncoder::new(IMAGES_MAGIC.to_vec(), Compression::fast());
    for raw in records {
        gzip.write_all(&(raw.len() as u32).to_le_bytes())
            .expect("length");
        gzip.write_all(&raw).expect("record");
    }
    gzip.finish().expect("gzip")
}

#[test]
fn malformed_images_and_impossible_versions_never_open_the_target() {
    let dir = tempfile::tempdir().expect("scratch");
    let db = library(&dir, "source.db");
    let target = library(&dir, "never-open.db");
    let id = link(&db);
    let mut bad = export(&db).expect("v2");
    bad[..MAGIC.len()].copy_from_slice(IMAGES_MAGIC);
    let reject = |bytes: &[u8]| {
        assert!(inspect_file(file(bytes)).is_err());
        for apply in [false, true] {
            assert!(restore_file(&target, file(bytes), apply).is_err());
            assert!(!std::path::Path::new(&target).exists());
        }
    };
    reject(&bad);
    save(&db, id, 36);
    let data = export(&db).expect("illustrated");
    for version in [LINKED_MAGIC, PENDING_MAGIC, b"NextReader\x1a\x0f"] {
        let mut bad = data.clone();
        bad[..MAGIC.len()].copy_from_slice(version);
        reject(&bad);
    }
    for case in 0..14 {
        let bad = altered(&data, |records, i| {
            let mut chapter = BackupChapter::decode(records[i].as_slice()).expect("chapter");
            let mut image = ImageFrame::decode(records[i + 1].as_slice()).expect("image");
            match case {
                0 => chapter.image_count = u32::MAX,
                1 => chapter.image_count = 0,
                2 => chapter.available = false,
                3 => image.text_offset = 1,
                4 => image.text_offset = u32::MAX,
                5 => image.sequence = 2, // duplicate the next position
                6 => image.sequence = u32::MAX,
                7 => image.alt = Some("x".repeat(4097)),
                8 => image.alt = Some("https://example.invalid/path".into()),
                9 => image.png.truncate(33),
                10 => image.png = b"GIF89a".to_vec(),
                11 => image.png = Vec::new(),
                12 => image.png.extend_from_slice(b"trailing"),
                _ => {
                    records.pop();
                }
            }
            records[i] = chapter.encode_to_vec();
            records[i + 1] = image.encode_to_vec();
        });
        reject(&bad);
    }
}

#[test]
fn occurrence_and_pixel_limits_include_repeated_items() {
    let mut remaining = Budget {
        images: 2,
        pixels: 4,
    };
    remaining.charge(2, 1).expect("first");
    assert_eq!(remaining.charge(3, 1).err().as_deref(), Some(LIMIT));
    remaining.charge(2, 1).expect("last");
    assert_eq!(remaining.charge(1, 1).err().as_deref(), Some(LIMIT));
    assert_eq!((remaining.images, remaining.pixels), (0, 0));
}

#[test]
fn scheduled_snapshots_keep_required_pages_and_leave_the_last_good_copy_recoverable() {
    let dir = tempfile::tempdir().expect("profile");
    let db = library(&dir, "library.sqlite3");
    let destination = library(&dir, "restored.db");
    save(&db, link(&db), 10);
    sqlite::evict_path(&db);
    let scheduled = |covers| scheduled::snapshot(dir.path(), covers, || true);
    let mut archive = scheduled(false).expect("no optional covers");
    let mut bytes = Vec::new();
    archive.read_to_end(&mut bytes).expect("delivery");
    assert_eq!(&bytes[..12], b"NextReader\x1a\x0e");
    let name = "NextReader-20261220T000000.nrb";
    let physical = dir.path().canonicalize().expect("physical folder grant");
    let folder = physical.to_str().expect("test path");
    let saved = dir.path().join(name);
    write_to_folder(folder, name, &bytes).expect("retain archive");
    let review = PreparedRestore::path(&saved)
        .expect("saved")
        .preview(&destination)
        .expect("review");
    assert_eq!((review.report.added, review.report.unavailable), (1, 0));

    let mut checks = 0;
    assert!(
        scheduled::snapshot(dir.path(), true, || {
            checks += 1;
            checks < 2
        })
        .is_err()
    );
    let conn = Connection::open(&db).expect("later changes");
    conn.execute("UPDATE books SET favorite=1-favorite", [])
        .expect("edit");
    let different =
        PreparedRestore::read(scheduled(true).expect("retry"), false).expect("read new snapshot");
    assert_eq!(
        different
            .confirm(&destination, &review.preview_id)
            .err()
            .as_deref(),
        Some("restore.stale")
    );
    assert!(!std::path::Path::new(&destination).exists());

    conn.execute(
        "UPDATE chapter_images SET png=zeroblob(length(png)) WHERE ordinal=1 AND sequence=2",
        [],
    )
    .expect("damaged page");
    for covers in [false, true] {
        assert!(scheduled(covers).is_err());
    }
    assert_eq!(
        write_to_folder(folder, name, b"replacement").expect_err("no overwrite"),
        "backup.exists"
    );
    assert_eq!(std::fs::read(&saved).expect("retained"), bytes);
    PreparedRestore::path(&saved)
        .expect("original")
        .confirm(&destination, &review.preview_id)
        .expect("still current")
        .apply()
        .expect("recover last good copy");
    verify(&destination, 10);
}

#[test]
fn clearing_rechecks_the_book_settings_omitted_from_a_portable_backup() {
    use crate::{api, domain::illustrated::ImageBookLayout};

    let _guard = super::super::organization_tests::CLEAR_REVIEW
        .lock()
        .unwrap_or_else(|e| e.into_inner());
    let dir = tempfile::tempdir().expect("private fixture");
    let db = library(&dir, "books.db");
    let id = link(&db);
    save(&db, id, 23);
    #[cfg(not(target_os = "windows"))]
    {
        use crate::data::credentials::device;
        device::unlock(&db, device::create(&db).expect("key")).expect("unlock");
    }
    let archive = export(&db).expect("full backup");
    let clear = |token: Option<&str>| clear_books(&db, file(&archive), token);

    let review = clear(None).expect("initial review");
    let mut policy = api::book_update_policy(db.clone(), id).expect("policy");
    policy.mode = "paused".into();
    let paused = api::set_book_update_policy(db.clone(), policy).expect("pause updates");
    assert_eq!(
        clear(Some(&review.preview_id)).expect_err("changed update policy"),
        "libraryClear.changed"
    );
    assert_eq!(api::book_update_policy(db.clone(), id), Ok(paused));

    let review = clear(None).expect("review paused book");
    let revision = api::image_book_layout(db.clone(), id, false)
        .expect("layout")
        .revision;
    let layout = ImageBookLayout {
        mode: "rtl".into(),
        fit: "width".into(),
        paired: false,
        cover: true,
        wide: false,
    };
    let saved = api::save_image_book_layout(db.clone(), id, revision, Some(layout), false)
        .expect("save layout");
    assert_eq!(
        clear(Some(&review.preview_id)).expect_err("changed image layout"),
        "libraryClear.changed"
    );
    assert_eq!(api::image_book_layout(db.clone(), id, false), Ok(saved));
    assert_eq!(export(&db).expect("unchanged archive"), archive);
    verify(&db, 23);

    let review = clear(None).expect("review both settings");
    let entries = crate::data::activity::reviewed_updates(
        &Connection::open(&db).expect("read updates"),
        &[(id, 0)],
    )
    .expect("review update");
    api::dismiss_reviewed_updates(db.clone(), entries).expect("dismiss update");
    assert_eq!(export(&db).expect("archive after dismissal"), archive);
    assert_eq!(
        clear(Some(&review.preview_id)).expect_err("changed feed dismissal"),
        "libraryClear.changed"
    );
    let updates = api::library_activity(db.clone(), false, 0, 2).expect("remaining updates");
    assert_eq!(updates.len(), 1);
    assert_eq!((updates[0].book_id, updates[0].index), (id, 1));
    verify(&db, 23);

    let review = clear(None).expect("review settings and dismissal");
    clear(Some(&review.preview_id)).expect("fresh approval");
    let report = restore_file(&db, file(&archive), true).expect("recover");
    assert_eq!(report.added, 1);
    verify(&db, 23);
    let restored = api::library_activity(db, false, 0, 2).expect("restored updates");
    assert_eq!(restored.len(), 2);
}

#[test]
fn required_images_survive_omitted_covers_checked_restore_reopen_and_duplicate_replay() {
    let dir = tempfile::tempdir().expect("scratch");
    let source = library(&dir, "source.db");
    let destination = library(&dir, "restored.db");
    let id = link(&source);
    let older = export(&source).expect("pre-image backup");
    save(&source, id, 10);
    let data =
        export_configured_to(&source, Vec::new(), Some(false)).expect("backup without covers");
    assert_eq!(&data[..12], b"NextReader\x1a\x0e");
    let preview = PreparedRestore::read(file(&data), false)
        .expect("read")
        .preview(&destination)
        .expect("preview");
    assert_eq!((preview.report.added, preview.report.unavailable), (1, 0));
    assert!(!std::path::Path::new(&destination).exists());
    let other = library(&dir, "different.db");
    save(&other, link(&other), 11);
    let changed = export(&other).expect("different images");
    assert!(
        PreparedRestore::read(file(&changed), false)
            .expect("read")
            .confirm(&destination, &preview.preview_id)
            .is_err()
    );
    let applied = PreparedRestore::read(file(&data), false)
        .expect("read")
        .confirm(&destination, &preview.preview_id)
        .expect("confirm")
        .apply()
        .expect("apply");
    assert_eq!((applied.added, applied.unavailable), (1, 0));
    verify(&destination, 10);
    for incoming in [&data, &changed, &older] {
        let duplicate = restore_file(&destination, file(incoming), true).expect("duplicate");
        assert_eq!((duplicate.added, duplicate.duplicates), (0, 1));
        verify(&destination, 10);
    }
}

#[test]
fn ancillary_png_data_is_removed_and_corrupted_copies_never_export_as_complete() {
    let dir = tempfile::tempdir().expect("scratch");
    let source = library(&dir, "images.db");
    let target = library(&dir, "target.db");
    save(&source, link(&source), 40);
    let data = export(&source).expect("complete");
    let tagged = altered(&data, |records, i| {
        let mut frame = ImageFrame::decode(records[i + 1].as_slice()).expect("first image");
        frame.png.splice(
            33..33,
            b"\0\0\0\x16tEXtSource\0sample-metadata\x44\xa2\x6f\xc6"
                .iter()
                .copied(),
        );
        records[i + 1] = frame.encode_to_vec();
    });
    assert_eq!(
        restore_file(&target, file(&tagged), true)
            .expect("normalize")
            .added,
        1
    );
    verify(&target, 40);
    let conn = Connection::open(&source).expect("fixture");
    conn.execute(
        "UPDATE chapter_images SET png=zeroblob(length(png)) WHERE ordinal=0 AND sequence=2",
        [],
    )
    .expect("damaged bytes");
    assert!(export(&source).is_err());
    conn.execute(
        "DELETE FROM chapter_images WHERE ordinal=0 AND sequence=2",
        [],
    )
    .expect("missing page");
    assert!(export(&source).is_err());
}

#[test]
fn late_insert_abort_has_no_partial_book_or_pages_and_retry_works() {
    let dir = tempfile::tempdir().expect("scratch");
    let source = library(&dir, "source.db");
    let target = library(&dir, "destination.db");
    save(&source, link(&source), 20);
    let archive = export(&source).expect("source archive");
    let mut lib = SqliteLibrary::open(&target).expect("open");
    let conn = lib.connection();
    conn.execute_batch("CREATE TRIGGER reject_late_page BEFORE INSERT ON chapter_images WHEN NEW.ordinal=1 AND NEW.sequence=2 BEGIN SELECT RAISE(ABORT,'full'); END;").expect("inject");
    assert!(restore_file(&target, file(&archive), true).is_err());
    assert_eq!(conn.query_row("SELECT (SELECT count(*) FROM books)+(SELECT count(*) FROM chapter_images)+(SELECT count(*) FROM chapter_image_sets)",[],|r|r.get::<_,u32>(0)).expect("rollback"),0);
    conn.execute_batch("DROP TRIGGER reject_late_page")
        .expect("recover");
    drop(lib);
    assert_eq!(
        restore_file(&target, file(&archive), true)
            .expect("retry")
            .added,
        1
    );
    verify(&target, 20);
}

#[test]
fn pending_history_coexists_with_pages_and_image_free_books_keep_their_format() {
    let dir = tempfile::tempdir().expect("scratch");
    let db = library(&dir, "library.sqlite3");
    let target = library(&dir, "target.db");
    let id = link(&db);
    let linked = export(&db).expect("plain");
    assert_eq!(&linked[..12], LINKED_MAGIC);
    let mut lib = SqliteLibrary::open(&db).expect("open");
    let conn = lib.connection();
    conn.execute(
        "INSERT INTO reading_sessions(session_id,book_key,ordinal,day,elapsed_ms,listening,words)
        SELECT 'session-pending-0001',digest,5,19723,60000,0,1 FROM books WHERE id=?",
        [id],
    )
    .expect("numeric visit");
    conn.execute("INSERT INTO reading_pending_chapters(session_id,book_id,identity) VALUES('session-pending-0001',?,zeroblob(32))",[id]).expect("pending");
    let before = export(&db).expect("v13");
    assert_eq!(&before[..12], PENDING_MAGIC);
    save(&db, id, 25);
    let mixed = export(&db).expect("v14");
    assert_eq!(&mixed[..12], IMAGES_MAGIC);
    assert_eq!(
        restore_file(&target, file(&mixed), true)
            .expect("restore")
            .added,
        1
    );
    verify(&target, 25);
    assert_eq!(
        Connection::open(&target)
            .expect("db")
            .query_row("SELECT count(*) FROM reading_pending_chapters", [], |row| {
                row.get::<_, u32>(0)
            })
            .expect("pending"),
        1
    );
    conn.execute(
        "UPDATE books SET publication_status=3,last_updated=123.25",
        [],
    )
    .expect("publication fields");
    let enriched = export(&db).expect("v15");
    assert_eq!(&enriched[..12], b"NextReader\x1a\x0f");
    let mut automatic = Vec::new();
    scheduled::snapshot(dir.path(), false, || true)
        .expect("scheduled")
        .read_to_end(&mut automatic)
        .expect("archive");
    assert_eq!(automatic, enriched);
    let restored = library(&dir, "enriched.db");
    let mut downgraded = enriched.clone();
    downgraded[..12].copy_from_slice(IMAGES_MAGIC);
    assert!(restore_file(&restored, file(&downgraded), false).is_err());
    restore_file(&restored, file(&automatic), true).expect("combined restore");
    verify(&restored, 25);
    assert_eq!(export(&restored).expect("combined re-export"), enriched);
    conn.execute("UPDATE books SET publication_status=0,last_updated=0", [])
        .expect("clear publication fields");
    assert_eq!(export(&db).expect("unchanged v14"), mixed);
    conn.execute(
        "UPDATE chapters SET available=0,body='',bookmarked=0,was_read=0 WHERE book_id=?",
        [id],
    )
    .expect("evict");
    assert_eq!(export(&db).expect("unchanged v13"), before);
    conn.execute("DELETE FROM reading_sessions", [])
        .expect("remove pending");
    assert_eq!(export(&db).expect("unchanged v2"), linked);
}
