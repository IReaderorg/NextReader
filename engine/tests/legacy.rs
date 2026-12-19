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
