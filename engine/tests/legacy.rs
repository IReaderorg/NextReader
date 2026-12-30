use omnira_engine::data::legacy::decode;
use omnira_engine::data::restore::RestoreNoticeKind;
use prost::encoding::{WireType, encode_key, encode_varint};

// Independent wire fixtures mirror the Kotlin @ProtoNumber declarations.
// Omitted scalar defaults match kotlinx.serialization's encoder.
fn number(tag: u32, value: i64) -> Vec<u8> {
    let mut out = Vec::new();
    encode_key(tag, WireType::Varint, &mut out);
    encode_varint(value as u64, &mut out);
    out
}

fn field(tag: u32, bytes: impl AsRef<[u8]>) -> Vec<u8> {
    let bytes = bytes.as_ref();
    let mut out = Vec::new();
    encode_key(tag, WireType::LengthDelimited, &mut out);
    encode_varint(bytes.len() as u64, &mut out);
    out.extend_from_slice(bytes);
    out
}

fn book(chapter: Vec<u8>) -> Vec<u8> {
    [
        number(1, -42),
        field(2, "/book"),
        field(3, "Sky"),
        field(4, "M. River"),
        field(15, chapter),
        number(16, 12),
    ]
    .concat()
}

#[test]
fn repeated_fields_share_the_same_page_limit() {
    let entries = "Text##$@@a##$%%@@".repeat(49_999);
    let backup = field(
        1,
        book(
            [
                field(1, "/ch/1"),
                field(10, entries),
                field(
                    10,
                    r#"[{"type":"Text","text":"one"},{"type":"Text","text":"two"}]"#,
                ),
            ]
            .concat(),
        ),
    );
    assert_eq!(
        omnira_engine::data::restore::checked_error(decode(&backup).expect_err("many pages")),
        "restore.limit"
    );
}

#[test]
fn stable_library_retains_metadata_without_inventing_missing_text() {
    let chapter = [
        field(1, "/ch/1"),
        field(2, "Opening"),
        number(4, 1),
        number(5, 1),
        number(12, 9),
    ]
    .concat();
    let category = [field(1, "Travel"), number(2, 12)].concat();
    let backup = [field(1, book(chapter)), field(2, category)].concat();
    let decoded = decode(&backup).expect("stable export");
    assert_eq!(decoded.books.len(), 1);
    let entry = &decoded.books[0];
    assert_eq!(entry.source_id, -42);
    assert_eq!(entry.key, "/book");
    assert_eq!(entry.title, "Sky");
    assert_eq!(entry.author, "M. River");
    assert_eq!(entry.categories, ["Travel"]);
    assert_eq!(entry.chapters.len(), 1);
    let chapter = &entry.chapters[0];
    assert!(chapter.read && chapter.bookmark);
    assert_eq!(chapter.last_page_read, 9);
    assert_eq!(chapter.text, None);
    assert!(
        decoded
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::MissingOfflineText && w.count == 1)
    );
}

fn gzip(data: &[u8]) -> Vec<u8> {
    use std::io::Write;
    let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
    encoder.write_all(data).expect("gzip");
    encoder.finish().expect("finish")
}

fn history(progress: f32, when: i64) -> Vec<u8> {
    let mut data = [
        field(1, "/book"),
        number(2, -42),
        field(3, "/ch/1"),
        number(4, when),
    ]
    .concat();
    encode_key(6, WireType::ThirtyTwoBit, &mut data);
    data.extend_from_slice(&progress.to_le_bytes());
    field(6, data)
}

fn v4() -> Vec<u8> {
    let chapter = [
        field(1, "/ch/1"),
        field(2, "Opening"),
        number(5, 1),
        number(9, 7),
    ]
    .concat();
    let category = [field(1, "Travel"), number(2, 12)].concat();
    // BackupPayload.version defaults to CURRENT_VERSION and can be omitted.
    [
        field(3, book(chapter)),
        field(4, category),
        field(5, number(4, 1)),
        history(0.625, 98765),
        history(0.1, 1234),
    ]
    .concat()
}

#[test]
fn metadata_reads_double_gzip_and_selects_latest_history_by_compound_key() {
    let backup = decode(&gzip(&gzip(&v4()))).expect("platform gzip");
    let entry = &backup.books[0];
    assert_eq!(entry.categories, ["Travel"]);
    let chapter = &entry.chapters[0];
    assert_eq!(chapter.progress, 0.625);
    assert_eq!(chapter.last_read, 98765);
    assert_eq!(chapter.source_order, 7);
    assert!(chapter.bookmark);
    assert!(chapter.text.is_none());
}

fn zip(entries: &[(&str, Vec<u8>)]) -> Vec<u8> {
    use std::io::{Cursor, Write};
    let mut archive = zip::ZipWriter::new(Cursor::new(Vec::new()));
    for (name, bytes) in entries {
        archive
            .start_file(*name, zip::write::SimpleFileOptions::default())
            .expect("entry");
        archive.write_all(bytes).expect("contents");
    }
    archive.finish().expect("finish zip").into_inner()
}

fn content(source_id: i64, key: &str, content: &str) -> Vec<u8> {
    let chapter = [field(1, key), field(2, "Offline title"), field(10, content)].concat();
    [field(1, "/book"), number(2, source_id), field(3, chapter)].concat()
}

#[test]
fn publication_tags_only_warn_about_discarded_values() {
    let category = field(2, [field(1, "Travel"), number(2, 12)].concat());
    let archive = |status, updated, fetched| {
        let chapter = [field(1, "/ch/1"), number(6, fetched)].concat();
        let entry = [book(chapter), number(7, status), number(10, updated)].concat();
        [field(1, entry), category.clone()].concat()
    };
    let unsupported = |bytes: Vec<u8>| {
        decode(&bytes)
            .expect("permissive metadata")
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::UnsupportedFields)
    };
    for status in 0..=6 {
        assert!(!unsupported(archive(status, 1234, 5678)));
    }
    assert!(!unsupported(archive(0, 0, 0)));
    for status in [-1, 7, (1 << 32) + 2] {
        assert!(unsupported(archive(status, 0, 0)));
    }
    assert!(unsupported(archive(2, -1, 0)));
    assert!(unsupported(archive(2, 0, -1)));
    assert!(unsupported([archive(2, 1, 1), number(99, 1)].concat()));
}

#[test]
fn publication_first_seen_uses_the_earliest_known_zip_date_by_key() {
    use omnira_engine::data::restore::restore;
    for (metadata, content, expected) in [
        (0, 0, 0.0),
        (0, 1250, 1.25),
        (1250, 0, 1.25),
        (2450, 1250, 1.25),
        (1250, 2450, 1.25),
    ] {
        let chapter = |date| [field(1, "/ch/1"), number(6, date)].concat();
        let records = [
            field(1, "/book"),
            number(2, -42),
            field(
                3,
                [
                    chapter(content),
                    field(10, r#"[{"type":"Text","text":"Here."}]"#),
                ]
                .concat(),
            ),
        ]
        .concat();
        let bytes = zip(&[
            ("chapters/0.pb", records),
            ("metadata.pb", gzip(&field(3, book(chapter(metadata))))),
        ]);
        let dir = tempfile::tempdir().expect("profile");
        let archive = dir.path().join("backup.zip");
        let db = dir.path().join("reader.db");
        std::fs::write(&archive, bytes).expect("fixture");
        restore(
            &db.display().to_string(),
            &archive.display().to_string(),
            true,
        )
        .expect("ZIP");
        let actual: (f64, String) = rusqlite::Connection::open(db)
            .expect("reopen")
            .query_row("SELECT added_at,body FROM chapters", [], |row| {
                Ok((row.get(0)?, row.get(1)?))
            })
            .expect("date");
        assert_eq!(actual, (expected, "Here.".into()));
    }
}

#[test]
fn legacy_text_pages_require_objects_even_if_an_array_has_two_strings() {
    let bad = field(
        3,
        book(
            [
                field(1, "/ch/1"),
                field(10, r#"[["Text","not a page object"]]"#),
            ]
            .concat(),
        ),
    );
    assert!(decode(&bad).is_err());
}

#[test]
fn recovery_never_treats_an_unrecognized_serialized_page_as_a_plain_string() {
    use omnira_engine::data::restore::PreparedRestore;
    use std::io::Write;
    let pages = field(
        1,
        book([field(1, "/ch/1"), field(10, "ImageUrl##$$@@asset")].concat()),
    );
    let mut file = tempfile::tempfile().expect("legacy string fixture");
    file.write_all(&pages).expect("write fixture");
    let tmp = tempfile::tempdir().expect("fixture");
    let db = tmp.path().join("unopened.db");
    assert_eq!(
        PreparedRestore::read(file, true)
            .expect("metadata")
            .preview_missing(&db.display().to_string())
            .expect_err("not plain text"),
        "restore.invalid"
    );
    assert!(!db.exists());
}

#[test]
fn recovery_accepts_text_from_zip_and_older_gzipped_string_lists() {
    use omnira_engine::{api, data::restore::PreparedRestore};
    use std::io::Write;
    let old = field(
        1,
        book([field(1, "/ch/1"), field(10, "One."), field(10, "دو")].concat()),
    );
    let zipped = zip(&[
        ("metadata.proto.gz", gzip(&v4())),
        (
            "chapters/-42_0.pb",
            content(
                -42,
                "/ch/1",
                r#"[{"type":"Text","text":"One."},{"type":"Text","text":"دو"}]"#,
            ),
        ),
    ]);
    let read = |bytes: &[u8]| {
        let mut file = tempfile::tempfile().expect("synthetic archive");
        file.write_all(bytes).expect("fixture");
        PreparedRestore::read(file, true).expect("legacy reader")
    };
    for bytes in [zipped, gzip(&gzip(&old))] {
        let temp = tempfile::tempdir().expect("library");
        let db = temp.path().join("library.db").display().to_string();
        read(&v4()).merge(&db, true).expect("metadata");
        let mut clipped = tempfile::tempfile().expect("clipped fixture");
        clipped
            .write_all(&bytes[..bytes.len() - 1])
            .expect("short write");
        assert!(PreparedRestore::read(clipped, true).is_err());
        assert_eq!(
            api::list_books(db.clone()).expect("no partial recovery")[0].downloaded,
            0
        );
        let review = read(&bytes).preview_missing(&db).expect("review");
        assert_eq!((review.books, review.chapters), (1, 1));
        let receipt = read(&bytes)
            .confirm_missing(&db, &review.preview_id)
            .expect("approve")
            .apply()
            .expect("recover");
        assert_eq!(receipt, review);
        let id = api::list_books(db.clone()).expect("shelf")[0].id;
        assert_eq!(
            api::read_chapter(db.clone(), id, 0).expect("read").text,
            "One.\n\nدو"
        );
        api::release_idle_library(db);
    }
}

#[test]
fn zip_joins_metadata_and_page_json_by_source_book_and_chapter_identity() {
    let json = r#"[{"type":"ireader.core.source.model.Text","text":"Opening line."},{"type":"ireader.core.source.model.ImageUrl","url":"https://never-fetched.example"},{"type":"ireader.core.source.model.Text","text":"آخرین جمله"}]"#;
    let backup = zip(&[
        ("chapters/-42_0.pb", content(-42, "/ch/1", json)),
        ("metadata.pb", gzip(&v4())),
    ]);
    let restored = decode(&backup).expect("actual ZIP structure");
    let first = &restored.books[0].chapters[0];
    assert_eq!(first.text.as_deref(), Some("Opening line.\n\nآخرین جمله"));
    assert_eq!(first.progress, 0.625);
    assert_eq!(first.title, "Opening");
    assert!(
        restored
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::SkippedPages)
    );
    assert!(
        !restored
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::MissingOfflineText)
    );
}

#[test]
fn old_string_list_content_keeps_page_order_and_reports_unmatched_numeric_history() {
    let chapter = [
        field(1, "/a"),
        field(2, "First"),
        field(10, "One."),
        field(10, "Two."),
    ]
    .concat();
    let history = [
        number(1, 18),
        number(2, 45),
        number(3, 1122),
        number(4, 871),
    ]
    .concat();
    let stable = field(1, [book(chapter), field(18, history)].concat());
    let restored = decode(&stable).expect("legacy text page list");
    let entry = &restored.books[0].chapters[0];
    assert_eq!(entry.text.as_deref(), Some("One.\n\nTwo."));
    assert_eq!(entry.last_read, 0);
    assert!(
        restored
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::NumericHistory)
    );
}

#[test]
fn a_reused_legacy_file_handle_cannot_silently_drop_leading_books() {
    use omnira_engine::data::restore::PreparedRestore;
    use std::io::{Seek, SeekFrom, Write};
    let chapter = field(1, "/one");
    let first = field(1, book(chapter));
    let second = field(
        1,
        [
            number(1, -42),
            field(2, "/second"),
            field(3, "Second"),
            field(15, field(1, "/two")),
        ]
        .concat(),
    );
    let mut file = tempfile::tempfile().expect("input");
    file.write_all(&first).expect("first");
    file.write_all(&second).expect("second");
    file.seek(SeekFrom::Start(first.len() as u64))
        .expect("other reader");
    let preview = PreparedRestore::read(file, true)
        .expect("legacy")
        .preview(":memory:")
        .expect("preview");
    assert_eq!(preview.report.added, 2);
}

#[test]
fn lnreader_zip_restores_novels_categories_download_zip_and_recovers_missing_text() {
    use omnira_engine::{api, data::restore::PreparedRestore};
    use std::io::Write;

    let version_json = br#"{"version":"2.0.3"}"#.to_vec();
    let category_json = br#"[
        {"id":1,"name":"Default","sort":1,"novelIds":[1,2]},
        {"id":2,"name":"Fantasy","sort":2,"novelIds":[1,999]},
        {"id":3,"name":"Completed","sort":3,"novelIds":[1]}
    ]"#
    .to_vec();
    let setting_json = br#"{"THEME":"dark","FONT_SIZE":"16"}"#.to_vec();
    let novel1 = br#"{
        "id": 1,
        "path": "fiction/27781",
        "pluginId": "royalroad",
        "name": "Horizon",
        "cover": "https://example.invalid/cover.jpg",
        "summary": "A journey across the sky.",
        "author": "Avery Light",
        "status": "Completed",
        "genres": "Reincarnation, Action, Fantasy",
        "inLibrary": 1,
        "isLocal": 0,
        "chapters": [
            {
                "id": 101,
                "novelId": 1,
                "path": "fiction/27781/chapter/1",
                "name": "Chapter 1 - In Deep",
                "releaseTime": "2019-10-20T13:14:13Z",
                "readTime": "2024-01-15T10:00:00Z",
                "bookmark": 1,
                "unread": 0,
                "isDownloaded": 1,
                "chapterNumber": 1.0,
                "position": 0,
                "progress": 62.5
            },
            {
                "id": 102,
                "novelId": 1,
                "path": "fiction/27781/chapter/2",
                "name": "Chapter 2 - Rising",
                "releaseTime": "2 days ago",
                "bookmark": 0,
                "unread": 1,
                "isDownloaded": 0,
                "chapterNumber": 2.0,
                "position": 1,
                "progress": 0
            }
        ]
    }"#
    .to_vec();
    let novel2 = br#"{
        "id": 2,
        "path": "fiction/27781",
        "pluginId": "scribblehub",
        "name": "Same Path Different Plugin",
        "cover": "/Novels/scribblehub/2/cover.png",
        "status": "On Hiatus",
        "genres": ["Sci-Fi", "Adventure"],
        "inLibrary": true,
        "chapters": [
            {
                "id": 201,
                "novelId": 2,
                "path": "ch/1",
                "name": "Opening",
                "bookmark": false,
                "unread": true,
                "position": 0
            }
        ]
    }"#
    .to_vec();

    // Metadata-only LNReader backup (no download.zip yet).
    let meta_only = zip(&[
        ("Version.json", version_json.clone()),
        ("Category.json", category_json.clone()),
        ("Setting.json", setting_json.clone()),
        ("NovelAndChapters/1.json", novel1.clone()),
        ("NovelAndChapters/2.json", novel2.clone()),
    ]);
    let decoded_meta = decode(&meta_only).expect("decode metadata-only LNReader backup");
    assert_eq!(decoded_meta.books.len(), 2);
    assert_ne!(
        decoded_meta.books[0].source_id,
        decoded_meta.books[1].source_id
    );
    assert_eq!(decoded_meta.books[0].title, "Horizon");
    assert_eq!(decoded_meta.books[0].author, "Avery Light");
    assert_eq!(decoded_meta.books[0].publication_status, 2);
    assert_eq!(decoded_meta.books[0].categories, ["Fantasy", "Completed"]);
    assert_eq!(
        decoded_meta.books[0].genres,
        ["Reincarnation", "Action", "Fantasy"]
    );
    assert_eq!(decoded_meta.books[1].publication_status, 6);
    assert!(decoded_meta.books[1].cover.is_empty());
    assert!(decoded_meta.books[1].categories.is_empty());
    assert!(
        decoded_meta
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::MissingOfflineText && w.count == 3)
    );
    assert!(
        decoded_meta
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::ExcludedSettings && w.count == 2)
    );

    let ch1 = &decoded_meta.books[0].chapters[0];
    assert!(ch1.read && ch1.bookmark);
    assert_eq!(ch1.progress, 0.625);
    assert_eq!(ch1.uploaded_at_ms, Some(1_571_577_253_000));
    assert_eq!(ch1.last_read, 1_705_312_800_000);
    assert_eq!(ch1.text, None);
    assert_eq!(decoded_meta.books[0].chapters[1].uploaded_at_ms, None);

    // Full LNReader backup with nested download.zip HTML content.
    let download_zip = zip(&[
        (
            "Novels/royalroad/1/101/index.html",
            b"<html><head><style>.x{display:none}</style></head><body><script>bad()</script><p>First <em>paragraph</em>.</p><p>Second<br>line.</p><p hidden>secret</p></body></html>".to_vec(),
        ),
        (
            "Novels/scribblehub/2/201/index.html",
            b"<div class=\"chapter\"><p>Hello from ScribbleHub.</p></div>".to_vec(),
        ),
    ]);
    let full_backup = zip(&[
        ("Version.json", version_json),
        ("Category.json", category_json),
        ("Setting.json", setting_json),
        ("NovelAndChapters/1.json", novel1),
        ("NovelAndChapters/2.json", novel2),
        ("download.zip", download_zip),
    ]);

    let temp = tempfile::tempdir().expect("library");
    let db = temp.path().join("library.db").display().to_string();
    let to_file = |bytes: &[u8]| {
        let mut f = tempfile::tempfile().expect("tmp archive");
        f.write_all(bytes).expect("write");
        f
    };

    // Preview & restore metadata-only backup first.
    let preview = PreparedRestore::read(to_file(&meta_only), true)
        .expect("prepare meta")
        .preview(&db)
        .expect("preview meta");
    assert_eq!((preview.report.added, preview.report.unavailable), (2, 3));
    let applied = PreparedRestore::read(to_file(&meta_only), true)
        .expect("prepare meta apply")
        .confirm(&db, &preview.preview_id)
        .expect("confirm meta")
        .apply()
        .expect("apply meta");
    assert_eq!((applied.added, applied.duplicates), (2, 0));

    // Re-importing full backup skips both duplicates without touching shelf.
    let dup = PreparedRestore::read(to_file(&full_backup), true)
        .expect("prepare full")
        .merge(&db, true)
        .expect("merge dup");
    assert_eq!((dup.added, dup.duplicates), (0, 2));

    // Recover missing text from the full LNReader backup with download.zip!
    let recovery = PreparedRestore::read(to_file(&full_backup), true)
        .expect("prepare recover")
        .preview_missing(&db)
        .expect("preview recover");
    assert_eq!((recovery.books, recovery.chapters), (2, 2));
    let done = PreparedRestore::read(to_file(&full_backup), true)
        .expect("prepare recover apply")
        .confirm_missing(&db, &recovery.preview_id)
        .expect("confirm recover")
        .apply()
        .expect("apply recover");
    assert_eq!(done, recovery);

    let books = api::list_books(db.clone()).expect("shelf");
    let horizon = books
        .iter()
        .find(|b| b.title == "Horizon")
        .expect("Horizon");
    assert_eq!(horizon.progress, 0.625);
    assert_eq!(
        api::read_chapter(db.clone(), horizon.id, 0)
            .expect("read ch1")
            .text,
        "First paragraph.\n\nSecond\nline."
    );
    let second = books
        .iter()
        .find(|b| b.title == "Same Path Different Plugin")
        .expect("second");
    assert_eq!(
        api::read_chapter(db.clone(), second.id, 0)
            .expect("read second")
            .text,
        "Hello from ScribbleHub."
    );
    api::release_idle_library(db);
}

#[test]
fn lnreader_rejects_empty_and_corrupt_archives() {
    let empty_ln = zip(&[
        ("Version.json", br#"{"version":"2.0.3"}"#.to_vec()),
        ("Category.json", b"[]".to_vec()),
    ]);
    assert!(decode(&empty_ln).is_err());

    let bad_novel = zip(&[
        ("Version.json", br#"{"version":"2.0.3"}"#.to_vec()),
        ("NovelAndChapters/1.json", b"{not json".to_vec()),
    ]);
    assert!(decode(&bad_novel).is_err());

    let bad_download = zip(&[
        ("Version.json", br#"{"version":"2.0.3"}"#.to_vec()),
        (
            "NovelAndChapters/1.json",
            br#"{"id":1,"path":"a","pluginId":"p","name":"N","chapters":[]}"#.to_vec(),
        ),
        ("download.zip", b"not-a-zip".to_vec()),
    ]);
    assert!(decode(&bad_download).is_err());
}

#[test]
fn large_legacy_file_previews_without_storing_the_chapter_bodies_in_memory()
-> Result<(), Box<dyn std::error::Error>> {
    use omnira_engine::data::restore::PreparedRestore;
    use std::io::Write;
    let mut archive = tempfile::tempfile()?;
    archive.write_all(br#"{"books":[{"sourceId":5,"key":"book","title":"Book","chapters":["#)?;
    let block = vec![b'x'; 1024 * 1024];
    for index in 0..33 {
        if index > 0 {
            archive.write_all(b",")?;
        }
        write!(archive, r#"{{"key":"{index}","content":[""#)?;
        for _ in 0..4 {
            archive.write_all(&block)?;
        }
        archive.write_all(br#""]}"#)?;
    }
    archive.write_all(br#"]}]}"#)?;
    let preview = PreparedRestore::read(archive, true)
        .expect("stream large legacy chapter bodies")
        .preview(":memory:")?;
    assert_eq!((preview.report.added, preview.report.unavailable), (1, 0));
    Ok(())
}

#[test]
fn lnreader_nested_archive_over_128_mib_restores_and_reopens_offline()
-> Result<(), Box<dyn std::error::Error>> {
    use omnira_engine::api;
    use std::io::{Seek, Write};
    let temp = tempfile::tempdir()?;
    let path = temp.path().join("picked.zip");
    let db = temp.path().join("shelf.db").to_string_lossy().into_owned();
    let options =
        zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Stored);
    let mut inner = zip::ZipWriter::new(tempfile::tempfile()?);
    // LNReader includes unrelated offline assets. Neither the entire ZIP
    // nor skipped images should become retained Rust chapter strings.
    inner.start_file("Novels/source/1/1/images.bin", options)?;
    let padding = vec![b'x'; 1024 * 1024];
    for _ in 0..129 {
        inner.write_all(&padding)?;
    }
    let mut chapters = Vec::new();
    for n in 1..=25 {
        chapters.push(serde_json::json!({"id": n, "path": format!("ch/{n}"), "name": "Chapter"}));
        inner.start_file(format!("Novels/source/1/{n}/index.html"), options)?;
        write!(inner, "<p>Text {n}</p>")?;
    }
    let mut nested = inner.finish()?;
    nested.rewind()?;
    let mut outer = zip::ZipWriter::new(std::fs::File::create(&path)?);
    let novel = serde_json::json!({"id":1,"name":"Test","path":"book","chapters":chapters});
    outer.start_file("NovelAndChapters/1.json", options)?;
    outer.write_all(novel.to_string().as_bytes())?;
    outer.start_file("download.zip", options)?;
    std::io::copy(&mut nested, &mut outer)?;
    drop(nested);
    drop(outer.finish()?);
    assert!(path.metadata()?.len() > 128 * 1024 * 1024);
    let name = path.to_string_lossy().into_owned();
    let run = |id| api::restore_backup_job(db.clone(), name.clone(), "a".repeat(32), id);
    let preview = run(None)?;
    assert_eq!((preview.report.added, preview.report.unavailable), (1, 0));
    assert!(!std::path::Path::new(&db).exists());
    assert_eq!(run(Some(preview.preview_id))?.report.added, 1);
    let books = api::list_books(db.clone())?;
    assert_eq!(books.len(), 1);
    assert_eq!(
        api::read_chapter(db.clone(), books[0].id, 24)?.text,
        "Text 25"
    );
    assert_eq!(run(None)?.report.duplicates, 1);
    Ok(())
}

#[test]
fn ireader_json_library_and_drive_backups_decode_and_restore() {
    use omnira_engine::{api, data::restore::PreparedRestore};
    use std::io::Write;

    let library_json = br#"{
        "version": 2,
        "books": [
            {
                "id": 1,
                "sourceId": 77,
                "title": "Iron Sky",
                "key": "/novels/iron-sky",
                "author": "R. Vale",
                "description": "An old legend.",
                "genres": ["Fantasy", "Drama"],
                "status": 1,
                "cover": "https://example.invalid/iron.jpg",
                "lastUpdate": 1700000000000,
                "categories": [5],
                "tracking": [{"siteId": 1, "entryId": 99}],
                "chapters": [
                    {
                        "id": 10,
                        "bookId": 1,
                        "key": "/novels/iron-sky/1",
                        "name": "Prologue",
                        "read": true,
                        "bookmark": true,
                        "lastPageRead": 3,
                        "chapterNumber": 1.0,
                        "sourceOrder": 0,
                        "dateFetch": 1700000000000,
                        "dateUpload": 1699900000000,
                        "content": [{"type": "Text", "text": "Wind over steel."}]
                    }
                ]
            }
        ],
        "categories": [{"id": 5, "name": "Favorites", "order": 1}],
        "preferences": {"librarySort": "title"},
        "statistics": {"chaptersRead": 10}
    }"#;

    // Supports both raw and gzipped IReader JSON backups.
    let decoded = decode(&gzip(library_json)).expect("gzipped LibraryBackup JSON");
    assert_eq!(decoded.books.len(), 1);
    assert_eq!(decoded.books[0].title, "Iron Sky");
    assert_eq!(decoded.books[0].categories, ["Favorites"]);
    assert_eq!(decoded.books[0].genres, ["Fantasy", "Drama"]);
    assert_eq!(
        decoded.books[0].chapters[0].text.as_deref(),
        Some("Wind over steel.")
    );
    assert!(
        decoded
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::ExcludedTrackers && w.count == 1)
    );
    assert!(
        decoded
            .warnings
            .iter()
            .any(|w| w.kind == RestoreNoticeKind::ExcludedSettings && w.count == 1)
    );

    let drive_json = br#"{
        "version": 1,
        "novels": [
            {
                "id": 4,
                "sourceId": 88,
                "key": "/drive/story",
                "title": "Cloud Tale",
                "author": "S. Cloud"
            }
        ],
        "chapters": [
            {
                "id": 40,
                "bookId": 4,
                "key": "/drive/story/ch1",
                "name": "Chapter 1",
                "sourceOrder": 0,
                "content": "Text##$@@From cloud."
            }
        ],
        "readingProgress": [
            {"bookId": 4, "chapterId": 40, "lastPageRead": 7, "lastReadTime": 1700001000000}
        ],
        "settings": {"font": "serif"}
    }"#;

    let temp = tempfile::tempdir().expect("library");
    let db = temp.path().join("library.db").display().to_string();
    let mut file = tempfile::tempfile().expect("tmp");
    file.write_all(drive_json).expect("write");
    let report = PreparedRestore::read(file, true)
        .expect("prepare drive json")
        .merge(&db, true)
        .expect("apply drive json");
    assert_eq!((report.added, report.unavailable), (1, 0));
    let books = api::list_books(db.clone()).expect("shelf");
    assert_eq!(books[0].title, "Cloud Tale");
    assert_eq!(books[0].last_read, 1_700_001_000.0);
    assert_eq!(
        api::read_chapter(db.clone(), books[0].id, 0)
            .expect("chapter")
            .text,
        "From cloud."
    );
    api::release_idle_library(db);
}
