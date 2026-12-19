use nextreader_engine::data::epub;
use std::io::{Cursor, Write};
use zip::{ZipWriter, write::SimpleFileOptions};

fn archive(entries: &[(&str, &[u8])]) -> Vec<u8> {
    let mut zip = ZipWriter::new(Cursor::new(Vec::new()));
    for (name, bytes) in entries {
        zip.start_file(*name, SimpleFileOptions::default())
            .expect("start fixture entry");
        zip.write_all(bytes).expect("write fixture entry");
    }
    zip.finish().expect("finish fixture").into_inner()
}

const CONTAINER: &[u8] = br#"<?xml version="1.0"?>
    <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="OEBPS/book.opf"
        media-type="application/oebps-package+xml" /></rootfiles>
    </container>"#;

#[test]
fn imports_metadata_and_visible_text_in_spine_order() {
    let book = epub::parse(&archive(&[
        ("mimetype", b"application/epub+zip"),
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/book.opf", br#"<package xmlns:dc="http://purl.org/dc/elements/1.1/">
          <metadata><dc:title>Sky &amp; Sea</dc:title><dc:creator>N. Author</dc:creator></metadata>
          <manifest>
            <item id="last" href="second.xhtml" media-type="application/xhtml+xml"/>
            <item id="first" href="Text/first%20page.xhtml#start" media-type="application/xhtml+xml"/>
          </manifest>
          <spine><itemref idref="first"/><itemref idref="last"/></spine>
        </package>"#),
        ("OEBPS/second.xhtml", b"<html><head><title>Second</title></head><body><p>End.</p></body></html>"),
        ("OEBPS/Text/first page.xhtml", br#"<html><head><style>hidden</style></head>
            <body><h1>Opening</h1><script>ignored</script><p>Moon <i>and</i> stars.</p>
            <p>Sea &amp; shore.<br/>Again.</p></body></html>"#),
    ])).expect("import valid book");
    assert_eq!(book.title, "Sky & Sea");
    assert_eq!(book.author, "N. Author");
    assert_eq!(book.chapters.len(), 2);
    assert_eq!(book.chapters[0].title, "Opening");
    assert_eq!(
        book.chapters[0].text,
        "Moon and stars.\n\nSea & shore.\nAgain."
    );
    assert_eq!(book.chapters[1].title, "Second");
    assert_eq!(book.chapters[1].text, "End.");
}

// A 1x1 GIF, useful for exercising a raster cover without filesystem dependencies.
const COVER: &[u8] = b"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00;";

#[test]
fn reads_epub3_cover_image_without_treating_it_as_a_chapter() {
    let book = epub::parse(&archive(&[
        ("META-INF/container.xml", CONTAINER),
        (
            "OEBPS/book.opf",
            br#"<package><metadata><title>Sea</title></metadata>
          <manifest>
            <item id="art" properties="cover-image" href="../art/cover.gif" media-type="image/gif"/>
            <item id="text" href="text.xhtml" media-type="application/xhtml+xml"/>
          </manifest><spine><itemref idref="text"/></spine></package>"#,
        ),
        ("art/cover.gif", COVER),
        (
            "OEBPS/text.xhtml",
            b"<html><body><p>One day.</p></body></html>",
        ),
    ]))
    .expect("EPUB3 import");
    assert_eq!(book.cover.as_deref(), Some(COVER));
    assert_eq!(book.chapters.len(), 1);
}

#[test]
fn exports_valid_epub_with_uncompressed_mime_first_and_escaped_markup() {
    use nextreader_engine::domain::{Chapter, Manuscript};
    let book = Manuscript {
        title: "A < B & C".into(),
        author: "یک نویسنده".into(),
        chapters: vec![
            Chapter {
                title: "1 & 2".into(),
                text: "Line\nbreak\n\n<not html> & more".into(),
            },
            Chapter {
                title: "صبح".into(),
                text: "🌅".into(),
            },
        ],
        cover: Some(COVER.to_vec()),
    };
    let bytes = epub::export(&book).expect("export");
    assert_eq!(&bytes[30..58], b"mimetypeapplication/epub+zip");
    let mut zip = zip::ZipArchive::new(Cursor::new(&bytes)).expect("zip");
    assert_eq!(
        zip.by_index(0).expect("mime").compression(),
        zip::CompressionMethod::Stored
    );
    for i in 0..zip.len() {
        use std::io::Read;
        let mut entry = zip.by_index(i).expect("known member");
        if ["xml", "opf", "xhtml", "ncx"]
            .iter()
            .any(|ext| entry.name().expect("fixture name").ends_with(ext))
        {
            let mut text = String::new();
            entry.read_to_string(&mut text).expect("utf8");
            roxmltree::Document::parse(&text).expect("well-formed XML");
        }
    }
    let restored = epub::parse(&bytes).expect("import export");
    assert_eq!(restored.author, book.author);
    assert_eq!(restored.title, book.title);
    assert_eq!(restored.chapters, book.chapters);
    assert_eq!(restored.cover, book.cover);
}

fn single_chapter(href: &str, chapter: &[u8]) -> Vec<u8> {
    let opf = format!(
        r#"<package><metadata><title>Test</title></metadata>
        <manifest><item id="text" href="{href}" media-type="application/xhtml+xml"/></manifest>
        <spine><itemref idref="text"/></spine></package>"#
    );
    archive(&[
        ("META-INF/container.xml", CONTAINER),
        ("OEBPS/book.opf", opf.as_bytes()),
        ("OEBPS/c.xhtml", chapter),
    ])
}

#[test]
fn rejects_malformed_books_and_external_paths() {
    assert!(epub::parse(b"not a zip").is_err());
    for path in [
        "https://example.com",
        "../%2e%2e/OEBPS/c.xhtml",
        "file:///C:/book",
        "%zz",
        "absent",
    ] {
        assert!(
            epub::parse(&single_chapter(path, b"<p>denied</p>")).is_err(),
            "{path}"
        );
    }
    let blank = single_chapter("c.xhtml", b"<script>ignored()</script><div hidden>no</div>");
    assert!(epub::parse(&blank).is_err());
}

#[test]
fn limits_expansion_and_rejects_excessive_nesting() {
    let too_large = single_chapter("c.xhtml", &vec![b'A'; 4 * 1024 * 1024 + 1]);
    assert!(epub::parse(&too_large).is_err());
    let nested = format!("{}word{}", "<div>".repeat(200), "</div>".repeat(200));
    assert!(epub::parse(&single_chapter("c.xhtml", nested.as_bytes())).is_err());
}

#[test]
fn supports_utf16_chapters_in_both_byte_orders() {
    let text = "\u{feff}<html><body><p>مرحباً 🌍</p></body></html>";
    let le = text
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect::<Vec<_>>();
    let be = text
        .encode_utf16()
        .flat_map(u16::to_be_bytes)
        .collect::<Vec<_>>();
    for encoded in [le, be] {
        let book = epub::parse(&single_chapter("c.xhtml", &encoded)).expect("Unicode chapter");
        assert_eq!(book.chapters[0].text, "مرحباً 🌍");
    }
}

#[test]
fn rejects_ambiguous_manifests_and_excessively_complex_markup() {
    let duplicate = archive(&[
        ("META-INF/container.xml", CONTAINER),
        (
            "OEBPS/book.opf",
            br#"<package><metadata><title>Duplicate</title></metadata>
        <manifest><item id="a" href="old.xhtml"/><item id="a" href="new.xhtml"/></manifest>
        <spine><itemref idref="a"/></spine></package>"#,
        ),
        ("OEBPS/old.xhtml", b"<p>Old</p>"),
        ("OEBPS/new.xhtml", b"<p>New</p>"),
    ]);
    assert!(epub::parse(&duplicate).is_err());
    let many_tags = format!("<body>text{}</body>", "<br>".repeat(100_001));
    assert!(epub::parse(&single_chapter("c.xhtml", many_tags.as_bytes())).is_err());
}

#[test]
fn configured_export_keeps_navigation_valid_and_formats_only_the_exported_copy() {
    use nextreader_engine::domain::{Chapter, EpubOptions, Manuscript};
    use std::io::Read;
    let book = Manuscript {
        title: "A \"quoted\" title & a <tag>".into(),
        author: "Reader".into(),
        chapters: vec![Chapter {
            title: "Bread & Butter".into(),
            text: "First paragraph.\n\nLast.".into(),
        }],
        cover: Some(COVER.to_vec()),
    };
    for include_toc in [false, true] {
        let options = EpubOptions {
            include_cover: false,
            include_toc,
            numbered_chapters: true,
            relaxed_spacing: true,
        };
        let bytes = epub::export_configured_to(&book, options, Cursor::new(Vec::new()))
            .expect("export")
            .into_inner();
        let parsed = epub::parse(&bytes).expect("reimport");
        assert_eq!(parsed.title, book.title);
        assert!(parsed.cover.is_none());
        assert_eq!(parsed.chapters.len(), 1);
        assert_eq!(parsed.chapters[0].title, "1. Bread & Butter");
        assert_eq!(parsed.chapters[0].text, book.chapters[0].text);
        let mut zip = zip::ZipArchive::new(Cursor::new(&bytes)).expect("archive");
        assert!(zip.by_name("cover.gif").is_err());
        assert_eq!(zip.by_name("contents.xhtml").is_ok(), include_toc);
        let mut xml = |name: &str| {
            let mut s = String::new();
            zip.by_name(name)
                .expect("entry")
                .read_to_string(&mut s)
                .expect("document");
            roxmltree::Document::parse(&s).expect("well formed");
            s
        };
        let package = xml("book.opf");
        assert_eq!(package.contains("contents.xhtml"), include_toc);
        assert!(xml("c1.xhtml").contains("line-height: 1.6"));
        assert!(xml("toc.ncx").contains("1. Bread &amp; Butter"));
        if include_toc {
            assert!(
                xml("contents.xhtml").contains(r#"<a href="c1.xhtml">1. Bread &amp; Butter</a>"#)
            );
        }
    }
    assert_eq!(book.chapters[0].title, "Bread & Butter");
    assert_eq!(book.cover.as_deref(), Some(COVER));
}
