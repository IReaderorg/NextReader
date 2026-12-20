use super::*;
use crate::{
    data::local,
    domain::{Chapter, LibraryRepository, Manuscript, hex_digest},
};
use std::path::Path;
use zip::{ZipWriter, write::SimpleFileOptions};

#[test]
fn identity_uses_unpremultiplied_rgba_and_geometry_not_png_color_type() {
    let pixels = |bytes: &[u8]| {
        parts::Asset::decode_local(bytes, MAX_STORED, MAX_PIXELS)
            .expect("static image")
            .1
    };
    let rgb = image::RgbImage::from_pixel(2, 1, image::Rgb([4, 30, 40]));
    let mut buffer = Cursor::new(Vec::new());
    rgb.write_to(&mut buffer, image::ImageFormat::Png)
        .expect("rgb");
    let rgba = |w, h, value, alpha| {
        let picture = image::RgbaImage::from_pixel(w, h, image::Rgba([value, 30, 40, alpha]));
        let mut output = Cursor::new(Vec::new());
        picture
            .write_to(&mut output, image::ImageFormat::Png)
            .expect("rgba");
        pixels(output.get_ref())
    };
    assert_eq!(pixels(buffer.get_ref()), pixels(&png(4)));
    assert_ne!(rgba(1, 2, 4, 255), pixels(&png(4)));
    assert_ne!(rgba(2, 1, 4, 0), rgba(2, 1, 5, 0));
    assert_ne!(rgba(2, 1, 4, 1), rgba(2, 1, 5, 1));
}

fn illustrated(picture: &[u8]) -> Vec<u8> {
    let mut zip = ZipWriter::new(Cursor::new(Vec::new()));
    let mut add = |name: &str, bytes: &[u8]| {
        zip.start_file(name, SimpleFileOptions::default())
            .expect("entry");
        zip.write_all(bytes).expect("data");
    };
    add("mimetype", b"application/epub+zip");
    add(
        "META-INF/container.xml",
        br#"<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"#,
    );
    add(
        "book.opf",
        br#"<package xmlns:dc="http://purl.org/dc/elements/1.1/">
      <metadata><dc:title>Panels</dc:title><dc:creator>Mariner</dc:creator></metadata>
      <manifest>
        <item id="one" href="one.png" media-type="image/png"/>
        <item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>
        <item id="b" href="b.xhtml" media-type="application/xhtml+xml"/>
      </manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>"#,
    );
    add("a.xhtml", r#"<html><head><title>First</title></head><body><p>水</p><img src="one.png" alt="Panel"/><img src="one.png" alt="Panel"/></body></html>"#.as_bytes());
    add("b.xhtml",br#"<html><head><title>Second</title></head><body><img src="one.png" alt="Panel"/></body></html>"#);
    add("one.png", picture);
    zip.finish().expect("epub").into_inner()
}

fn import(db: &str, bytes: &[u8]) -> Result<u32, String> {
    let book = local::load_import_file(file(bytes), Path::new("book.epub"))?;
    assert_eq!(book.chapter_count(), 2);
    Ok(local::save_import(db, book)?.id)
}

fn plain(db: &str) -> u32 {
    let book = Manuscript {
        title: "Plain".into(),
        author: "Mariner".into(),
        cover: None,
        chapters: vec![Chapter {
            title: "Start".into(),
            text: "Words".into(),
        }],
    };
    assert_eq!(
        hex_digest(&book.digest().expect("digest")),
        "c6313011dc0f7679a58c689468ad0b84ada74ffd0b2c315f84e4edff00a813c3"
    );
    local::save(db, book).expect("plain").id
}

fn opened(db: &str, id: u32, value: u8) {
    sqlite::evict_path(db);
    let mut library = SqliteLibrary::open(db).expect("reopen");
    let tx = library.connection().transaction().expect("snapshot");
    for (index, body, count) in [(0, "水", 2), (1, "", 1)] {
        assert_eq!(
            sqlite::chapter_in(&tx, id, index).expect("chapter").text,
            body
        );
        let manifest = chapter_images::manifest_in(&tx, id, index, body)
            .expect("read")
            .expect("present");
        assert_eq!(manifest.images.len(), count);
        for (i, page) in manifest.images.iter().enumerate() {
            assert_eq!(page.sequence, i as u32);
            assert_eq!(page.text_offset as usize, body.len());
            assert_eq!(page.alt.as_deref(), Some("Panel"));
            let bytes = chapter_images::page_in(&tx, id, index, page.sequence, &manifest.revision)
                .expect("read");
            assert_eq!(
                image::load_from_memory(&bytes)
                    .expect("decode")
                    .into_rgba8()
                    .get_pixel(0, 0)
                    .0,
                [value, 30, 40, 255]
            );
        }
    }
}

#[test]
fn same_text_different_art_and_image_only_chapters_survive_restore_and_reimport() {
    let dir = tempfile::tempdir().expect("dir");
    let source = library(&dir, "source.db");
    let target = library(&dir, "target.db");
    let first = illustrated(&png(4));
    let second = illustrated(&png(5));
    assert_eq!(
        local::load_file(file(&first), Path::new("plain.epub")).expect_err("no loss"),
        "import.chapterImages"
    );
    let source_id = import(&source, &first).expect("first");
    opened(&source, source_id, 4);
    let backup = export_configured_to(&source, Vec::new(), Some(false)).expect("backup");
    assert_eq!(&backup[..12], IMAGES_MAGIC);
    let prior = plain(&target);
    let legacy = export(&target).expect("v1");
    assert_eq!(&legacy[..12], MAGIC);
    let review = PreparedRestore::read(file(&backup), false)
        .expect("read")
        .preview(&target)
        .expect("preview");
    assert_eq!((review.report.added, review.report.unavailable), (1, 0));
    let applied = PreparedRestore::read(file(&backup), false)
        .expect("read")
        .confirm(&target, &review.preview_id)
        .expect("confirm")
        .apply()
        .expect("restore");
    assert_eq!((applied.added, applied.unavailable), (1, 0));
    let id = import(&target, &first).expect("duplicate");
    assert_ne!(id, source_id);
    assert_ne!(id, prior);
    opened(&target, id, 4);
    // Export has new resource names and a new ZIP container. Default
    // settings leave the content and the chapter headings unchanged.
    let path = dir.path().join("exported.epub");
    let publication = local::epub_for_export(&target, id).expect("publication");
    drop(
        publication
            .write_to(Default::default(), File::create(&path).expect("output"))
            .expect("export"),
    );
    let saved = local::load_import(&path).expect("file path import");
    assert_eq!(local::save_import(&target, saved).expect("same art").id, id);
    let different = import(&target, &second).expect("distinct book");
    assert_ne!(id, different);
    opened(&target, different, 5);
    {
        let lib = SqliteLibrary::open(&target).expect("open");
        assert_eq!(lib.list().expect("list").len(), 3);
        lib.bookmark(id, 1, true).expect("mark");
        lib.position(id, 1, 0.5).expect("position");
    }
    for data in [&legacy, &backup] {
        let report = restore_file(&target, file(data), true).expect("again");
        assert_eq!((report.added, report.duplicates), (0, 1));
    }
    assert_eq!(import(&target, &first).expect("same"), id);
    assert_eq!(plain(&target), prior);
    opened(&target, id, 4);
    let lib = SqliteLibrary::open(&target).expect("reopen");
    assert!(lib.contents(id).expect("chapters")[1].bookmarked);
    assert!(
        lib.list()
            .expect("positions")
            .iter()
            .any(|b| b.id == id && b.chapter == 1 && b.progress == 0.5)
    );
}

#[test]
fn invalid_local_page_identity_and_over_budget_records_never_open_destination() {
    let dir = tempfile::tempdir().expect("dir");
    let source = library(&dir, "source.db");
    let target = library(&dir, "absent.db");
    assert!(import(&target, &illustrated(&png(3)[..33])).is_err());
    assert!(!Path::new(&target).exists());
    import(&source, &illustrated(&png(3))).expect("source");
    let backup = export(&source).expect("backup");
    for case in 0..7 {
        let bad = altered(&backup, |records, i| {
            let mut page = ImageFrame::decode(records[i + 1].as_slice()).expect("image");
            match case {
                0 => page.png = png(4),
                1 => page.text_offset = 0,
                2 => page.alt = Some("Other".into()),
                3 => page.png.truncate(33),
                4 => page.png.resize(DEFAULT_MAX_COVER_BYTES + 1, 0),
                5 => {
                    // Linked pages can have gaps where source text appears.
                    // A local illustrated list has dense occurrence numbers.
                    let mut second = ImageFrame::decode(records[i + 2].as_slice()).expect("second");
                    second.sequence = 2;
                    records[i + 2] = second.encode_to_vec();
                }
                _ => {
                    let mut chapter =
                        BackupChapter::decode(records[i + 3].as_slice()).expect("chapter");
                    chapter.image_count = 0;
                    records[i + 3] = chapter.encode_to_vec();
                    records.remove(i + 4);
                }
            }
            records[i + 1] = page.encode_to_vec();
        });
        assert!(inspect_file(file(&bad)).is_err());
        for apply in [false, true] {
            assert!(restore_file(&target, file(&bad), apply).is_err());
            assert!(!Path::new(&target).exists());
        }
    }
    let tagged = altered(&backup, |records, i| {
        let mut page = ImageFrame::decode(records[i + 1].as_slice()).expect("image");
        page.png.splice(
            33..33,
            b"\0\0\0\x16tEXtSource\0sample-metadata\x44\xa2\x6f\xc6"
                .iter()
                .copied(),
        );
        records[i + 1] = page.encode_to_vec();
    });
    let applied = restore_file(&target, file(&tagged), true).expect("same pixels");
    assert_eq!(applied.added, 1);
    assert_eq!(
        restore_file(&target, file(&backup), true)
            .expect("repeat")
            .duplicates,
        1
    );
}

#[test]
fn late_local_page_abort_rolls_back_both_import_and_restore_and_retry_works() {
    let dir = tempfile::tempdir().expect("dir");
    let source = library(&dir, "source.db");
    let target = library(&dir, "target.db");
    let book = illustrated(&png(9));
    import(&source, &book).expect("source");
    let archive = export(&source).expect("backup");
    let kept = plain(&target);
    let conn = Connection::open(&target).expect("fixture");
    conn.execute_batch("CREATE TRIGGER reject_last BEFORE INSERT ON chapter_images WHEN NEW.ordinal=1 BEGIN SELECT RAISE(ABORT,'full'); END;").expect("inject");
    assert!(import(&target, &book).is_err());
    assert!(restore_file(&target, file(&archive), true).is_err());
    assert_eq!(conn.query_row("SELECT (SELECT count(*) FROM books)+(SELECT count(*) FROM chapters)+(SELECT count(*) FROM chapter_images)+(SELECT count(*) FROM chapter_image_sets)",[],|r|r.get::<_,u32>(0)).expect("retained"),2);
    conn.execute_batch("DROP TRIGGER reject_last")
        .expect("retry");
    drop(conn);
    assert_eq!(plain(&target), kept);
    let id = import(&target, &book).expect("retry");
    opened(&target, id, 9);
    assert_eq!(
        restore_file(&target, file(&archive), true)
            .expect("repeat")
            .duplicates,
        1
    );
}
