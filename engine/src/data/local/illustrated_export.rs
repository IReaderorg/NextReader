use super::{book_for_export, epub_for_export, preview_export, save};
use crate::{
    data::{
        chapter_images, epub, linked, sqlite::SqliteLibrary, wasm_sources::parts::ChapterImage,
    },
    domain::{
        Chapter, EpubOptions, Manuscript,
        linked::{LinkedChapter, LinkedDetails, link_book},
    },
};
use std::io::{Cursor, Read};

const ALT: &str = "A \"<panel>\" & B\n水";

fn png(value: u8) -> Vec<u8> {
    let mut buffer = Cursor::new(Vec::new());
    image::RgbaImage::from_pixel(2, 1, image::Rgba([value, 30, 40, 255]))
        .write_to(&mut buffer, image::ImageFormat::Png)
        .expect("fixture");
    buffer.into_inner()
}

fn illustrated(db: &str, texts: &[&str]) -> u32 {
    let url = |i| format!("https://books.example/chapter/{i}");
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
            chapters: (0..texts.len())
                .map(|i| LinkedChapter {
                    uploaded_at_ms: None,
                    title: format!("Chapter {i}"),
                    url: url(i),
                })
                .collect(),
        },
    )
    .expect("link")
    .id;
    let mut lib = SqliteLibrary::open(db).expect("library");
    let tx = lib.connection().transaction().expect("begin");
    for (i, &text) in texts.iter().enumerate() {
        linked::set_download(&tx, id, 0, Some(i as u32), &url(i), Some(text)).expect("chapter");
        let pages = [1, 4].map(|sequence| ChapterImage {
            sequence,
            text_offset: text.split('\n').next().expect("prefix").len() as u32,
            width: 2,
            height: 1,
            alt: (sequence == 1).then(|| ALT.to_owned()),
            png: png((i * 10 + sequence as usize) as u8).into(),
        });
        chapter_images::save(&tx, id, i as u32, text, &pages).expect("images");
    }
    tx.commit().expect("commit");
    id
}

fn entry(zip: &mut zip::ZipArchive<Cursor<Vec<u8>>>, path: &str) -> Vec<u8> {
    let mut bytes = vec![];
    zip.by_name(path)
        .expect("member")
        .read_to_end(&mut bytes)
        .expect("read");
    bytes
}

#[test]
fn illustrated_export_preserves_original_offsets_order_and_only_local_pngs() {
    let dir = tempfile::tempdir().expect("profile");
    let db = dir.path().join("books.db").display().to_string();
    let id = illustrated(&db, &["水&🌊\n\né", ""]);
    assert_eq!(
        book_for_export(&db, id).expect_err("lossy manuscript"),
        "export.chapterImages"
    );
    preview_export(&db, id).expect("available");
    let captured = epub_for_export(&db, id).expect("snapshot");
    SqliteLibrary::open(&db)
        .expect("reopen")
        .connection()
        .execute(
            "UPDATE chapter_images SET png=zeroblob(length(png)) WHERE book_id=?",
            [id],
        )
        .expect("damage later copy");
    assert!(matches!(epub_for_export(&db, id), Err(e) if e=="collection.storage"));
    let options = EpubOptions {
        include_cover: false,
        include_toc: true,
        numbered_chapters: true,
        relaxed_spacing: true,
    };
    let output = captured
        .write_to(options, Cursor::new(Vec::new()))
        .expect("captured before damage");
    let mut zip = zip::ZipArchive::new(output).expect("archive");
    let opf = String::from_utf8(entry(&mut zip, "book.opf")).expect("OPF");
    let package = roxmltree::Document::parse(&opf).expect("manifest XML");
    let paths = package
        .descendants()
        .filter(|node| node.attribute("media-type") == Some("image/png"))
        .map(|node| node.attribute("href").expect("local resource"))
        .collect::<Vec<_>>();
    assert_eq!(paths.len(), 4);
    assert!(!opf.contains("books.example"));
    assert!(zip.by_name("contents.xhtml").is_ok());
    for (i, value) in [1, 4, 11, 14].into_iter().enumerate() {
        assert_eq!(entry(&mut zip, paths[i]), png(value));
    }
    for (i, path) in ["c1.xhtml", "c2.xhtml"].into_iter().enumerate() {
        let xhtml = String::from_utf8(entry(&mut zip, path)).expect("UTF-8");
        let body = roxmltree::Document::parse(&xhtml).expect("chapter XML");
        let images = body
            .descendants()
            .filter(|n| n.has_tag_name("img"))
            .collect::<Vec<_>>();
        assert_eq!(images.len(), 2);
        assert_eq!(images[0].attribute("alt"), Some(ALT));
        assert_eq!(images[1].attribute("alt"), Some(""));
        assert_eq!(images[0].attribute("src"), Some(paths[i * 2]));
        assert_eq!(images[1].attribute("src"), Some(paths[i * 2 + 1]));
        assert!(xhtml.contains("line-height: 1.6"));
        assert!(!xhtml.contains("books.example"));
        if i == 0 {
            assert!(xhtml.contains("<p>水&amp;🌊<img"));
            assert!(xhtml.contains("/></p><p>é</p>"));
        }
    }
}

#[test]
fn illustrated_export_allows_an_entirely_visual_book_and_rejects_stale_records() {
    for mutation in [
        "UPDATE chapter_image_sets SET revision=zeroblob(32) WHERE book_id=?",
        "UPDATE chapter_images SET text_offset=1 WHERE book_id=?",
        "DELETE FROM chapter_images WHERE book_id=? AND sequence=1",
    ] {
        let dir = tempfile::tempdir().expect("profile");
        let db = dir.path().join("pictures.db").display().to_string();
        let id = illustrated(&db, &[""]);
        let output = epub_for_export(&db, id)
            .expect("snapshot")
            .write_to(EpubOptions::default(), Cursor::new(Vec::new()))
            .expect("image-only EPUB");
        let mut zip = zip::ZipArchive::new(output).expect("archive");
        let xhtml = String::from_utf8(entry(&mut zip, "c1.xhtml")).expect("UTF-8");
        assert_eq!(xhtml.matches("<img ").count(), 2);
        SqliteLibrary::open(&db)
            .expect("reopen")
            .connection()
            .execute(mutation, [id])
            .expect("damage");
        assert!(matches!(epub_for_export(&db, id), Err(e) if e=="collection.storage"));
    }
}

#[test]
fn text_only_publication_matches_the_existing_configured_export_byte_for_byte() {
    let dir = tempfile::tempdir().expect("profile");
    let db = dir.path().join("text.db").display().to_string();
    let id = save(
        &db,
        Manuscript {
            title: "A & B".to_owned(),
            author: "C".to_owned(),
            chapters: vec![Chapter {
                title: "Start".to_owned(),
                text: "One\r\n\nTwo".to_owned(),
            }],
            cover: Some(png(3)),
        },
    )
    .expect("book")
    .id;
    let original = book_for_export(&db, id).expect("manuscript");
    for options in [
        EpubOptions::default(),
        EpubOptions {
            include_cover: false,
            include_toc: true,
            numbered_chapters: true,
            relaxed_spacing: true,
        },
    ] {
        let expected = epub::export_configured_to(&original, options, Cursor::new(Vec::new()))
            .expect("legacy");
        let actual = epub_for_export(&db, id)
            .expect("snapshot")
            .write_to(options, Cursor::new(Vec::new()))
            .expect("output");
        assert_eq!(actual.get_ref(), expected.get_ref());
        if !options.numbered_chapters {
            // Pin the original writer's escaped title and author, paragraph
            // boundaries and exact XHTML bytes independently of either caller.
            let mut zip = zip::ZipArchive::new(actual).expect("archive");
            let opf = String::from_utf8(entry(&mut zip, "book.opf")).expect("OPF");
            assert!(opf.contains(
                "urn:sha256:bd60b23bf873ba8057671213906685d1b8cbc3a7a4a8c314e6c4fc52dec67964"
            ));
        }
    }
}

#[test]
fn illustrated_export_counts_all_pages_and_original_text_before_staging() {
    let dir = tempfile::tempdir().expect("profile");
    let db = dir.path().join("metadata.db").display().to_string();
    let conn = rusqlite::Connection::open(&db).expect("fixture");
    // Generate the size metadata lazily, without a 96 MiB file or fixture.
    conn.execute_batch(
        "PRAGMA user_version=26;
         CREATE TABLE books(id,chapter_count,title,author,cover);
         INSERT INTO books VALUES(1,8,'Book','',NULL);
         CREATE VIEW chapters AS WITH RECURSIVE n(i) AS (
             SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<7
         ) SELECT 1 AS book_id,i AS ordinal,'Title' AS title,'Text' AS body,1 AS available FROM n;
         CREATE VIEW chapter_image_sets AS SELECT book_id,ordinal,3 AS image_count FROM chapters;
         CREATE VIEW chapter_images AS SELECT book_id,ordinal,NULL AS alt,zeroblob(4194304) AS png
           FROM chapters CROSS JOIN (SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3);",
    )
    .expect("metadata");
    assert_eq!(
        preview_export(&db, 1).expect_err("over book budget"),
        "EPUB export is too large"
    );
    conn.execute_batch(
        "DROP VIEW chapter_images; DROP VIEW chapter_image_sets; PRAGMA user_version=25;",
    )
    .expect("pre-image schema");
    preview_export(&db, 1).expect("legacy preview");
    assert_eq!(
        conn.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("schema"),
        25
    );
}
