use nextreader_engine::data::epub;
use std::io::{Cursor, Seek, SeekFrom, Write};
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
fn hidden_headings_do_not_block_export_or_change_the_visible_chapter() {
    use nextreader_engine::api;

    let dir = tempfile::tempdir().expect("private library");
    let db = dir.path().join("library.db").display().to_string();
    let path = dir.path().join("book.epub").display().to_string();
    let page = format!(
        "<section hidden><h1>{}</h1></section>
         <nav><h1>Contents</h1></nav>
         <h2>Sea <em>and</em> sky</h2><p>First.</p><h3>Later</h3><p>Last.</p>",
        "x".repeat(4097)
    );
    std::fs::write(&path, single_chapter("c.xhtml", page.as_bytes())).expect("fixture");
    let book = api::import_file(db.clone(), path.clone()).expect("import");
    let exported = api::export_book(db.clone(), book.id).expect("export visible content");
    let chapter = api::read_chapter(db.clone(), book.id, 0).expect("read");
    assert_eq!(chapter.title, "Sea and sky");
    assert_eq!(chapter.text, "First.\n\nLater\n\nLast.");
    assert_eq!(
        epub::parse(&exported).expect("reopen export").chapters,
        [chapter]
    );
    api::set_position(db.clone(), book.id, 0, 0.25).expect("position");
    api::release_idle_library(db.clone());
    let retry = api::import_file(db.clone(), path).expect("reimport");
    assert_eq!(retry.id, book.id);
    let shelf = api::list_books(db.clone()).expect("shelf");
    assert_eq!(shelf.len(), 1);
    assert_eq!(shelf[0].progress, 0.25);
    api::release_idle_library(db);
}

#[test]
fn headings_follow_the_same_visibility_rules_as_body_text() {
    for (page, title) in [
        ("<nav><h1>Menu</h1></nav><h2>Title</h2>", "Title"),
        ("<h1 hidden>Banner</h1><h3>Opening</h3>", "Opening"),
        ("<h1><span hidden>Absent</span></h1><h2>First</h2>", "First"),
        // Keep the text-node identity used by previous imports.
        ("<h2><em>Inter</em><br/>lude</h2>", "Interlude"),
        (
            "<h1>Sea <ruby>海<rt>umi</rt></ruby><script>noise</script><span hidden>ad</span></h1>",
            "Sea 海",
        ),
        (
            "<head><title>Fallback</title></head><body><h1 hidden>Absent</h1>",
            "Fallback",
        ),
        (
            "<svg><title>Artwork</title></svg><nav><h1>Menu</h1></nav>",
            "Chapter 1",
        ),
    ] {
        let page = format!("{page}<p>Story.</p>");
        let book = epub::parse(&single_chapter("c.xhtml", page.as_bytes())).expect("fixture");
        assert_eq!(book.chapters[0].title, title);
        assert_eq!(book.chapters[0].text, "Story.");
    }
}

#[test]
fn malformed_heading_retry_preserves_an_earlier_copy_and_its_marks() {
    use nextreader_engine::{api, domain::Chapter};

    let dir = tempfile::tempdir().expect("private library");
    let db = dir.path().join("library.db").display().to_string();
    let path = dir.path().join("book.epub").display().to_string();
    // The older parser took the menu as title and kept the heading in the body.
    let previous = Chapter {
        title: "Menu".into(),
        text: "Opening\n\nStory.".into(),
    };
    let old = api::save_book(
        db.clone(),
        "Test".into(),
        String::new(),
        vec![previous.clone()],
    )
    .expect("earlier copy");
    api::set_position(db.clone(), old.id, 0, 0.5).expect("position");
    api::bookmark(db.clone(), old.id, 0, true).expect("bookmark");

    let deep = format!(
        "<h1>{}Title{}</h1><p>Story.</p>",
        "<em>".repeat(101),
        "</em>".repeat(101)
    );
    std::fs::write(&path, single_chapter("c.xhtml", deep.as_bytes())).expect("deep heading");
    assert_eq!(
        api::import_file(db.clone(), path.clone()).expect_err("depth limit"),
        "EPUB markup is too deeply nested"
    );
    api::release_idle_library(db.clone());
    let shelf = api::list_books(db.clone()).expect("reopen after failure");
    assert_eq!(shelf.len(), 1);
    assert_eq!(shelf[0].progress, 0.5);

    let page = b"<nav><h1>Menu</h1></nav><h2>Opening</h2><p>Story.</p>";
    std::fs::write(&path, single_chapter("c.xhtml", page)).expect("corrected file");
    let new = api::import_file(db.clone(), path).expect("retry");
    assert_ne!(new.id, old.id);
    assert_eq!(
        api::read_chapter(db.clone(), new.id, 0).expect("new").text,
        "Story."
    );
    assert_eq!(
        api::read_chapter(db.clone(), old.id, 0).expect("old"),
        previous
    );
    assert!(api::contents(db.clone(), old.id).expect("marks")[0].bookmarked);
    api::release_idle_library(db);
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

#[test]
fn a_long_visible_heading_remains_readable_in_the_body_and_survives_export() {
    let heading = "海".repeat(2731);
    for (head, expected) in [
        ("<title>Daybreak</title>".to_owned(), "Daybreak"),
        (format!("<title>{heading}</title>"), "Chapter 1"),
        (String::new(), "Chapter 1"),
    ] {
        let page =
            format!("<head>{head}</head><body><p>Before</p><h1>{heading}</h1><p>After</p></body>");
        let parsed = epub::parse(&single_chapter("c.xhtml", page.as_bytes())).expect("import");
        assert_eq!(parsed.chapters[0].title, expected);
        assert_eq!(
            parsed.chapters[0].text,
            format!("Before\n\n{heading}\n\nAfter")
        );
        let saved = epub::export(&parsed).expect("export retained text");
        assert_eq!(
            epub::parse(&saved).expect("reopen").chapters,
            parsed.chapters
        );
    }

    let at_limit = "é".repeat(2048);
    let page = format!("<h2>{at_limit}</h2><p>After</p>");
    let original = epub::parse(&single_chapter("c.xhtml", page.as_bytes())).expect("boundary");
    assert_eq!(original.chapters[0].title, at_limit);
    assert_eq!(original.chapters[0].text, "After");
    let options = nextreader_engine::domain::EpubOptions {
        numbered_chapters: true,
        ..Default::default()
    };
    assert!(
        epub::export_configured_to(&original, options, std::io::Cursor::new(Vec::new())).is_err()
    );
}

#[test]
fn title_and_author_share_the_export_budget_before_a_first_import() {
    let dir = tempfile::tempdir().expect("private library");
    let db = dir.path().join("book.db");
    let path = dir.path().join("book.epub");
    for delta in [1, 0] {
        let title = "海".repeat(5460);
        let author = "a".repeat(4 + delta);
        let opf = format!(
            r#"<package><metadata><title>{title}</title><creator>{author}</creator></metadata><manifest><item id="c" href="c.xhtml"/></manifest><spine><itemref idref="c"/></spine></package>"#
        );
        let bytes = archive(&[
            ("META-INF/container.xml", CONTAINER),
            ("OEBPS/book.opf", opf.as_bytes()),
            ("OEBPS/c.xhtml", b"<p>Story.</p>"),
        ]);
        std::fs::write(&path, bytes).expect("fixture");
        let result = nextreader_engine::api::import_file(
            db.display().to_string(),
            path.display().to_string(),
        );
        if delta > 0 {
            assert!(result.is_err());
            assert!(!db.exists());
        } else {
            let book = result.expect("title and author fit");
            assert_eq!(book.title, title);
            assert_eq!(book.author, author);
            nextreader_engine::api::release_idle_library(db.display().to_string());
        }
    }
}

#[test]
fn utf16_chapters_must_also_fit_the_decoded_entry_budget() {
    let source = format!("\u{feff}<p>{}</p>", "海".repeat(1_400_000));
    let bytes = source
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect::<Vec<_>>();
    assert!(bytes.len() < 4 * 1024 * 1024 && source.len() > 4 * 1024 * 1024);
    let archive = single_chapter("c.xhtml", &bytes);
    assert!(epub::parse(&archive).is_err());
}

#[test]
fn export_does_not_create_a_chapter_the_reader_will_reject_for_excessive_tags() {
    use nextreader_engine::domain::{Chapter, Manuscript};
    let mut book = Manuscript {
        title: "Sea".into(),
        author: String::new(),
        cover: None,
        chapters: vec![Chapter {
            title: "Tides".into(),
            text: "OK\n\n".repeat(50_001),
        }],
    };
    assert_eq!(
        epub::export(&book).expect_err("tag budget"),
        "EPUB export is too large"
    );
    book.chapters[0].text = "One\n\nTwo".into();
    let bytes = epub::export(&book).expect("retry");
    assert_eq!(epub::parse(&bytes).expect("valid").chapters, book.chapters);
}

#[test]
fn a_failed_epub_writer_reports_only_the_stable_storage_error() {
    use nextreader_engine::domain::{Chapter, Manuscript};
    let dir = tempfile::tempdir().expect("private destination");
    let path = dir.path().join("private.epub");
    std::fs::write(&path, b"retained").expect("existing");
    let output = std::fs::File::open(&path).expect("read-only fixture");
    let book = Manuscript {
        title: "Sea".into(),
        author: String::new(),
        cover: None,
        chapters: vec![Chapter {
            title: "Tides".into(),
            text: "One".into(),
        }],
    };
    assert_eq!(
        epub::export_to(&book, output).expect_err("write failed"),
        "transfer.storage"
    );
    assert_eq!(std::fs::read(path).expect("preserved"), b"retained");

    for fault in [
        Fault::Write,
        Fault::Zero,
        Fault::Seek,
        Fault::Footer,
        Fault::Flush,
    ] {
        let mut writer = Destination::new(fault);
        assert_eq!(
            epub::export_to(&book, &mut writer).expect_err("incomplete destination"),
            "transfer.storage"
        );
        assert_eq!(
            writer.failures, 1,
            "failed destination retried on {fault:?}"
        );
        if fault == Fault::Footer {
            // Complete-looking bytes cannot overrule the final I/O failure.
            assert!(epub::parse(writer.bytes.get_ref()).is_ok());
        }
    }
    let writer = epub::export_to(&book, Destination::new(Fault::Short)).expect("short writes");
    assert_eq!(
        epub::parse(writer.bytes.get_ref())
            .expect("complete ZIP")
            .chapters,
        book.chapters
    );
}

#[test]
fn epub_writer_cleanup_keeps_stderr_private() {
    // The dependency writes directly to the process stderr handle on Drop.
    let case = "a_failed_epub_writer_reports_only_the_stable_storage_error";
    let child = std::process::Command::new(std::env::current_exe().expect("test binary"))
        .args(["--exact", case, "--nocapture"])
        .output()
        .expect("capture writer diagnostics");
    assert!(child.status.success() && String::from_utf8_lossy(&child.stdout).contains(case));
    let stderr = String::from_utf8_lossy(&child.stderr);
    assert!(!stderr.contains("ZipWriter::drop") && !stderr.contains("private.epub"));
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Fault {
    Write,
    Zero,
    Seek,
    Footer,
    Flush,
    Short,
}

#[derive(Debug)]
struct Destination {
    bytes: Cursor<Vec<u8>>,
    fault: Fault,
    failures: usize,
}

impl Destination {
    fn new(fault: Fault) -> Self {
        Self {
            bytes: Cursor::new(Vec::new()),
            fault,
            failures: 0,
        }
    }

    fn check(&mut self, operation: Fault) -> std::io::Result<()> {
        if self.failures != 0
            || (self.fault == operation && (operation != Fault::Write || self.bytes.position() > 0))
        {
            self.failures += 1;
            return Err(std::io::Error::other("private.epub"));
        }
        Ok(())
    }
}

impl Write for Destination {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.check(Fault::Write)?;
        if self.fault == Fault::Zero && !bytes.is_empty() {
            self.failures += 1;
            return Ok(0);
        }
        self.bytes.write(&bytes[..bytes.len().min(3)])
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.check(Fault::Flush)
    }
}

impl Seek for Destination {
    fn seek(&mut self, from: SeekFrom) -> std::io::Result<u64> {
        // The seek to EOF checks for a stale tail after writing the central directory.
        self.check(if matches!(from, SeekFrom::End(0)) {
            Fault::Footer
        } else {
            Fault::Seek
        })?;
        self.bytes.seek(from)
    }
}
