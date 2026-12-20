use nextreader_engine::data::legacy::decode;
use nextreader_engine::data::restore::RestoreNoticeKind;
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
        nextreader_engine::data::restore::checked_error(decode(&backup).expect_err("many pages")),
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
    use nextreader_engine::data::restore::restore;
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
    use nextreader_engine::data::restore::PreparedRestore;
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
    use nextreader_engine::{api, data::restore::PreparedRestore};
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
    use nextreader_engine::data::restore::PreparedRestore;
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
