use super::*;
use crate::data::chapter_images::Location;
use std::sync::Arc;

const PNG_ITEM: &str = r#"<item id="a" href="Art/sky%20blue.png" media-type="image/png"/>"#;
const PNG_PATH: &str = "OEBPS/Art/sky blue.png";
const SRC: &str = "../Art/sky%20blue.png";

fn image(format: image::ImageFormat) -> Vec<u8> {
    let mut buffer = Cursor::new(Vec::new());
    image::RgbImage::from_pixel(2, 1, image::Rgb([17, 47, 99]))
        .write_to(&mut buffer, format)
        .expect("fixture");
    buffer.into_inner()
}

fn document(html: &str, items: &str, assets: &[(&str, &[u8])]) -> Vec<u8> {
    let opf = format!(
        r#"<package><metadata><title>Fixture</title></metadata><manifest>
           <item id="c" href="Text/page.xhtml" media-type="application/xhtml+xml"/>{items}
           </manifest><spine><itemref idref="c"/></spine></package>"#
    );
    archive(
        &[
            (
                "META-INF/container.xml",
                br#"<container><rootfile full-path="OEBPS/package.opf"/></container>"#,
            ),
            ("OEBPS/package.opf", opf.as_bytes()),
            ("OEBPS/Text/page.xhtml", html.as_bytes()),
        ],
        assets,
    )
}

fn archive(entries: &[(&str, &[u8])], assets: &[(&str, &[u8])]) -> Vec<u8> {
    let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
    for (name, bytes) in entries.iter().chain(assets) {
        zip.start_file(*name, zip::write::SimpleFileOptions::default())
            .expect("member");
        zip.write_all(bytes).expect("fixture");
    }
    zip.finish().expect("zip").into_inner()
}

#[test]
fn writer_refuses_a_book_above_the_same_aggregate_limits_as_import() {
    use crate::data::backup::{MAX_ARCHIVE_IMAGES, MAX_ARCHIVE_PIXELS};
    assert_eq!(picture_slots(MAX_CHAPTERS + 2), MAX_ARCHIVE_IMAGES);
    let mut pictures = Pictures::new(tempfile::tempfile().expect("stage"));
    let page = Location {
        sequence: 0,
        text_offset: 0,
        alt: None,
        width: 2048,
        height: 2048,
        bytes: 1,
    };
    // Exercise staging metadata without allocating 256 million pixels.
    let count = (MAX_ARCHIVE_PIXELS / (2048 * 2048)) as usize;
    for chapter in 0..count {
        pictures.push(chapter, &page, &[1]).expect("in bounds");
    }
    assert_eq!(
        pictures.push(count, &page, &[1]).expect_err("over pixels"),
        EXPORT_LIMIT
    );
}

#[test]
fn illustrated_export_reimports_mixed_and_visual_chapters_in_order() {
    let png = image(image::ImageFormat::Png);
    let book = Manuscript {
        title: "Illustrations".into(),
        author: "".into(),
        cover: Some(png.clone()),
        chapters: vec![
            Chapter {
                title: "Mixed".into(),
                text: "水&🌊\n\né".into(),
            },
            Chapter {
                title: "Visual".into(),
                text: "".into(),
            },
        ],
    };
    let mut pictures = Pictures::new(tempfile::tempfile().expect("stage"));
    let alt = "Sea \"&\" <sky>\n水";
    for (chapter, offset) in [(0, 0), (0, 8), (0, 8), (0, 12), (1, 0), (1, 0)] {
        let page = Location {
            sequence: 0,
            text_offset: offset,
            alt: Some(alt.to_owned()),
            width: 2,
            height: 1,
            bytes: png.len() as u32,
        };
        pictures.push(chapter, &page, &png).expect("stage image");
    }
    let output = write_book(
        &book,
        Some(pictures),
        EpubOptions {
            include_toc: true,
            ..Default::default()
        },
        None,
        None,
        Cursor::new(Vec::new()),
    )
    .expect("write")
    .into_inner();
    assert_eq!(
        parse(&output).expect_err("no lossy conversion"),
        "import.chapterImages"
    );
    let (copy, pages) = parse_import(&output).expect("reimport");
    assert_eq!(copy.chapters, book.chapters);
    assert_eq!(copy.cover, book.cover);
    assert_eq!(pages.len(), 2);
    for (chapter, expected) in [(0, &[0, 8, 8, 12][..]), (1, &[0, 0][..])] {
        assert_eq!(pages[&chapter].len(), expected.len());
        for (i, (page, _)) in pages[&chapter].iter().enumerate() {
            assert_eq!(page.sequence, i as u32);
            assert_eq!(page.text_offset, expected[i]);
            assert_eq!(page.alt.as_deref(), Some(alt));
            assert!(
                copy.chapters[chapter as usize]
                    .text
                    .is_char_boundary(page.text_offset as usize)
            );
        }
    }
}

#[test]
fn relative_declared_png_and_jpeg_use_visible_text_positions_and_safe_alt() {
    let png = image(image::ImageFormat::Png);
    let jpeg = image(image::ImageFormat::Jpeg);
    let items = format!(r#"{PNG_ITEM}<item id="b" href="Art/x.jpg" media-type="image/jpeg"/>"#);
    let html = format!(
        r#"<body><nav><img src="absent"/></nav><h1>Heading</h1>
          <div hidden><img src="https://invalid.example"/></div><br/>
          <p>é   <i>雪</i><img src="{SRC}" alt="A &amp; B"/><img src="../Art/sky blue.png" alt="https://invalid.example/private"/> end<br/>Next<img src="../Art/x.jpg"/></p></body>"#
    );
    let data = document(
        &html,
        &items,
        &[(PNG_PATH, &png), ("OEBPS/Art/x.jpg", &jpeg)],
    );
    let (book, pages) = parse_import(&data).expect("read");
    assert_eq!(book.chapters[0].title, "Heading");
    assert_eq!(book.chapters[0].text, "é 雪 end\nNext");
    let panels = &pages[&0];
    assert_eq!(panels.len(), 3);
    assert_eq!(panels[0].0.text_offset, "é 雪".len() as u32);
    assert_eq!(panels[1].0.text_offset, panels[0].0.text_offset);
    assert_eq!(panels[2].0.text_offset, book.chapters[0].text.len() as u32);
    assert_eq!(panels[0].0.alt.as_deref(), Some("A & B"));
    assert!(panels[1].0.alt.is_none());
    assert!(Arc::ptr_eq(&panels[0].0.png, &panels[1].0.png));
    assert_eq!(panels[0].1, panels[1].1);
    for (page, _) in panels {
        assert_eq!((page.width, page.height), (2, 1));
        assert_eq!(cover_media(&page.png), Some(("png", "image/png")));
    }
}

#[test]
fn a_declared_cover_page_stays_a_cover_and_the_prose_stays_at_ordinal_zero() {
    let png = image(image::ImageFormat::Png);
    let data = archive(&[
        ("META-INF/container.xml", br#"<container><rootfile full-path="book.opf"/></container>"#),
        ("book.opf", br#"<package><metadata><title>Sea</title></metadata>
            <manifest><item id="image" href="art.png" properties="cover-image" media-type="image/png"/>
            <item id="front" href="front.xhtml"/><item id="story" href="story.xhtml"/></manifest>
            <spine><itemref idref="front"/><itemref idref="story"/></spine></package>"#),
        ("front.xhtml", br#"<p><img src="art.png" alt="Front cover"/></p>"#),
        ("story.xhtml", b"<h2>Start</h2><p>Day   one.</p><p>Next.</p>"),
        ("art.png", &png),
    ], &[]);
    let plain = parse(&data).expect("legacy cover");
    assert_eq!(plain.cover, Some(png));
    assert_eq!(
        plain.chapters,
        [Chapter {
            title: "Start".into(),
            text: "Day one.\n\nNext.".into()
        }]
    );
}

#[test]
fn a_single_picture_that_is_also_the_cover_remains_a_readable_book() {
    let png = image(image::ImageFormat::Png);
    let items = PNG_ITEM.replace("id=\"a\"", "id=\"a\" properties=\"cover-image\"");
    let data = document(
        &format!(r#"<p><img src="{SRC}"/></p>"#),
        &items,
        &[(PNG_PATH, &png)],
    );
    let (book, pages) = parse_import(&data).expect("one-page book");
    assert_eq!(book.cover, Some(png));
    assert_eq!(book.chapters.len(), 1);
    assert!(book.chapters[0].text.is_empty());
    assert_eq!(pages[&0][0].0.text_offset, 0);
}

#[test]
fn image_offsets_follow_visible_heading_selection_and_outer_whitespace_trim() {
    let png = image(image::ImageFormat::Png);
    let html =
        format!(r#"<h1>Title<img src="{SRC}"/></h1><p>水</p><img src="{SRC}"/><img src="{SRC}"/>"#);
    let (book, pages) =
        parse_import(&document(&html, PNG_ITEM, &[(PNG_PATH, &png)])).expect("read");
    assert_eq!(book.chapters[0].title, "Title");
    assert_eq!(book.chapters[0].text, "水");
    assert_eq!(
        pages[&0]
            .iter()
            .map(|(page, _)| page.text_offset)
            .collect::<Vec<_>>(),
        [0, 3, 3]
    );
}

#[test]
fn required_images_cannot_escape_the_archive_or_disappear_into_text() {
    let png = image(image::ImageFormat::Png);
    for src in [
        "",
        "file:///x.png",
        "https://invalid.example/sensitive",
        "//invalid.example/x",
        "data:image/png;base64,AA==",
        "%68ttps%3A//invalid.example",
        "..\\Art\\sky%20blue.png",
        "../../../OEBPS/Art/sky%20blue.png",
        "%2e%2e/%2e%2e/%2e%2e/x",
        "missing.png",
    ] {
        let html = format!(r#"<p>Story<img src="{src}"/></p>"#);
        let data = document(&html, PNG_ITEM, &[(PNG_PATH, &png)]);
        let error = parse_import(&data).err().expect("must refuse");
        assert!(!error.contains("invalid.example"));
    }
    let html = format!(r#"<p>Story<img src="{SRC}"/></p>"#);
    let alias = format!(
        r#"{PNG_ITEM}<item id="duplicate" href="Art/sky blue.png" media-type="image/png"/>"#
    );
    for data in [
        document(&html, PNG_ITEM, &[]),
        document(&html, "", &[(PNG_PATH, &png)]),
        document(&html, &alias, &[(PNG_PATH, &png)]),
        document(
            &html,
            &PNG_ITEM.replace("id=\"a\"", "id=\"a\" xml:base=\"https://invalid.example/\""),
            &[(PNG_PATH, &png)],
        ),
        document(&html, PNG_ITEM, &[(PNG_PATH, b"\x89PNG\r\n\x1a\n")]),
        document(
            &html,
            &PNG_ITEM.replace("image/png", "image/jpeg"),
            &[(PNG_PATH, &png)],
        ),
        document(
            &format!(r#"<base href="https://invalid.example/">{html}"#),
            PNG_ITEM,
            &[(PNG_PATH, &png)],
        ),
        document(
            "<p>Story<img alt='absent'/></p>",
            PNG_ITEM,
            &[(PNG_PATH, &png)],
        ),
        document(
            &format!(r#"<img src="{SRC}" alt="{}"/>"#, "a".repeat(4097)),
            PNG_ITEM,
            &[(PNG_PATH, &png)],
        ),
    ] {
        assert!(parse_import(&data).is_err());
    }
}

#[test]
fn repeated_references_are_charged_at_every_occurrence() {
    let png = image(image::ImageFormat::Png);
    let tag = format!(r#"<img src="{SRC}"/>"#);
    let at = document(&tag.repeat(128), PNG_ITEM, &[(PNG_PATH, &png)]);
    let (book, pages) = parse_import(&at).expect("exact limit");
    assert!(book.chapters[0].text.is_empty());
    assert_eq!(pages[&0].len(), 128);
    let over = document(&tag.repeat(129), PNG_ITEM, &[(PNG_PATH, &png)]);
    assert!(parse_import(&over).is_err());
}

#[test]
fn repeated_spine_documents_cannot_bypass_book_occurrence_or_pixel_limits() {
    let mut buffer = Cursor::new(Vec::new());
    image::RgbImage::new(512, 512)
        .write_to(&mut buffer, image::ImageFormat::Png)
        .expect("fixture");
    for (png, panels, chapters) in [
        (image(image::ImageFormat::Png), 128, 32),
        (buffer.into_inner(), 64, 16),
    ] {
        let body = r#"<img src="p.png"/>"#.repeat(panels);
        for count in [chapters, chapters + 1] {
            let spine = r#"<itemref idref="c"/>"#.repeat(count);
            let package = format!(
                r#"<package><metadata><title>Pictures</title></metadata>
                <manifest><item id="a" href="p.png" media-type="image/png"/>
                <item id="c" href="page.xhtml"/></manifest><spine>{spine}</spine></package>"#
            );
            let data = archive(
                &[
                    (
                        "META-INF/container.xml",
                        br#"<container><rootfile full-path="package.opf"/></container>"#,
                    ),
                    ("package.opf", package.as_bytes()),
                    ("page.xhtml", body.as_bytes()),
                    ("p.png", &png),
                ],
                &[],
            );
            assert_eq!(parse_import(&data).is_ok(), count == chapters);
        }
    }
}
