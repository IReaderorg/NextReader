//! EPUB files are read entirely in memory. Archive paths never touch the filesystem.
use super::cover::{MAX_COVER, cover_media};
use super::xml_text::escape;
use crate::domain::{Chapter, EpubOptions, Manuscript};
use roxmltree::{Document, ParsingOptions};
use scraper::{ElementRef, Html, Selector};
use std::collections::HashMap;
use std::io::{Cursor, Read};
use zip::ZipArchive;

const MIB: usize = 1024 * 1024;
pub const MAX_ARCHIVE: usize = 128 * MIB;
pub(super) const MAX_EXPANDED: usize = 96 * MIB;
pub(super) const MAX_CHAPTER: usize = 4 * MIB;
const MAX_ENTRIES: usize = 25_000;
pub(super) const MAX_CHAPTERS: usize = 10_000;
pub(super) const MAX_HEADING: usize = 4096;
pub(super) const MAX_METADATA: usize = 16 * 1024;

struct Archive<'a> {
    zip: ZipArchive<Cursor<&'a [u8]>>,
    remaining: usize,
}

impl<'a> Archive<'a> {
    fn open(bytes: &'a [u8]) -> Result<Self, String> {
        if bytes.len() > MAX_ARCHIVE {
            return Err("EPUB exceeds the 128 MiB file limit".into());
        }
        // Check the ZIP record count before the decoder allocates its name index.
        // A ZIP64 directory is unnecessary at our file and entry limits.
        let start = bytes.len().saturating_sub(22 + u16::MAX as usize);
        let tail = &bytes[start..];
        let offset = tail
            .windows(22)
            .rposition(|p| p.starts_with(b"PK\x05\x06"))
            .ok_or("Missing ZIP directory")?;
        let directory = &tail[offset..];
        if usize::from(u16::from_le_bytes([directory[10], directory[11]])) > MAX_ENTRIES
            || (offset >= 20 && tail[offset - 20..offset].starts_with(b"PK\x06\x07"))
        {
            return Err("EPUB exceeds ZIP directory limits".into());
        }
        let zip = ZipArchive::new(Cursor::new(bytes)).map_err(|_| "Invalid EPUB archive")?;
        if zip.has_duplicate_names() {
            return Err("Duplicate EPUB entries".into());
        }
        if zip.len() > MAX_ENTRIES {
            return Err("EPUB contains too many entries".into());
        }
        Ok(Self {
            zip,
            remaining: MAX_EXPANDED,
        })
    }

    fn read(&mut self, name: &str, limit: usize) -> Result<Vec<u8>, String> {
        let entry = self
            .zip
            .by_name(name)
            .map_err(|_| "Missing or encrypted EPUB entry")?;
        let limit = limit.min(self.remaining);
        if entry.size() > limit as u64 {
            return Err("EPUB expansion limit exceeded".into());
        }
        let mut data = Vec::new();
        entry
            .take(limit as u64 + 1)
            .read_to_end(&mut data)
            .map_err(|_| "Damaged EPUB entry")?;
        if data.len() > limit {
            return Err("EPUB expansion limit exceeded".into());
        }
        self.remaining -= data.len();
        Ok(data)
    }

    fn text(&mut self, name: &str, limit: usize) -> Result<String, String> {
        let raw = self.read(name, limit)?;
        let order = match raw.as_slice() {
            [0xff, 0xfe, ..] => u16::from_le_bytes,
            [0xfe, 0xff, ..] => u16::from_be_bytes,
            _ => return String::from_utf8(raw).map_err(|_| "Unsupported EPUB encoding".into()),
        };
        let (pairs, remainder) = raw[2..].as_chunks::<2>();
        if !remainder.is_empty() {
            return Err("Truncated UTF-16 in EPUB".into());
        }
        let decoded = char::decode_utf16(pairs.iter().copied().map(order))
            .collect::<Result<String, _>>()
            .map_err(|_| "Invalid UTF-16 in EPUB")?;
        self.remaining = self
            .remaining
            .checked_sub(decoded.len().saturating_sub(raw.len()))
            .ok_or("Expanded EPUB too large")?;
        Ok(decoded)
    }
}

fn xml(text: &str) -> Result<Document<'_>, String> {
    let options = ParsingOptions {
        nodes_limit: 100_000,
        ..Default::default()
    };
    Document::parse_with_options(text, options).map_err(|_| "Invalid EPUB metadata".into())
}

/// Resolve a package-relative URI, including percent-encoded chapter names.
fn resolve(package: &str, href: &str) -> Result<String, String> {
    if href.len() > 4096 {
        return Err("EPUB path is too long".into());
    }
    let href = href.split(['#', '?']).next().unwrap_or_default();
    let mut bytes = href.bytes();
    let mut decoded = Vec::with_capacity(href.len());
    while let Some(b) = bytes.next() {
        if b == b'%' {
            let mut hex = || {
                bytes
                    .next()
                    .and_then(|d| (d as char).to_digit(16))
                    .ok_or("Invalid EPUB escape")
            };
            decoded.push((hex()? * 16 + hex()?) as u8);
        } else {
            decoded.push(b);
        }
    }
    let href = std::str::from_utf8(&decoded).map_err(|_| "Invalid EPUB path")?;
    if href.is_empty() || href.starts_with('/') || href.contains([':', '\\', '\0']) {
        return Err("Invalid EPUB path".into());
    }
    let mut parts: Vec<_> = package.split('/').collect();
    parts.pop();
    for segment in href.split('/') {
        match segment {
            "." => {}
            ".." => {
                parts.pop().ok_or("EPUB path escapes the book")?;
            }
            "" => return Err("Empty EPUB path component".into()),
            part => parts.push(part),
        }
    }
    Ok(parts.join("/"))
}

pub fn parse(bytes: &[u8]) -> Result<Manuscript, String> {
    let mut archive = Archive::open(bytes)?;
    let container = archive.text("META-INF/container.xml", 64 * 1024)?;
    let root = xml(&container)?;
    let package = root
        .descendants()
        .find(|n| n.has_tag_name("rootfile"))
        .and_then(|n| n.attribute("full-path"))
        .ok_or("EPUB package missing")?;
    let package = resolve("", package)?;
    let opf = archive.text(&package, 4 * MIB)?;
    let document = xml(&opf)?;
    let element = |name: &str| document.descendants().find(|node| node.has_tag_name(name));
    let metadata = |name: &str| {
        element(name)
            .and_then(|node| node.text())
            .unwrap_or_default()
            .trim()
            .to_owned()
    };
    let mut cover_id = document
        .descendants()
        .find(|n| n.has_tag_name("meta") && n.attribute("name") == Some("cover"))
        .and_then(|n| n.attribute("content"));
    let mut items = HashMap::new();
    for item in element("manifest")
        .ok_or("Missing EPUB manifest")?
        .children()
    {
        if let (Some(id), Some(href)) = (item.attribute("id"), item.attribute("href")) {
            if item
                .attribute("properties")
                .is_some_and(|p| p.split_whitespace().any(|t| t == "cover-image"))
            {
                cover_id = Some(id);
            }
            if items.insert(id, href).is_some() {
                return Err("Ambiguous EPUB manifest".into());
            }
        }
    }
    let navigation_page = element("guide")
        .and_then(|guide| {
            guide.children().find(|node| {
                node.has_tag_name("reference") && node.attribute("type") == Some("toc")
            })
        })
        .and_then(|node| node.attribute("href"));
    let mut chapters = Vec::new();
    let mut linear_count = 0;
    for (index, item) in element("spine")
        .ok_or("Missing EPUB spine")?
        .children()
        .filter(|n| n.has_tag_name("itemref"))
        .enumerate()
    {
        if index > MAX_CHAPTERS {
            return Err("Too many EPUB chapters".into());
        }
        let href = item
            .attribute("idref")
            .and_then(|id| items.get(id))
            .ok_or("Missing EPUB chapter reference")?;
        let path = resolve(&package, href)?;
        // A non-linear table of contents is navigational, not a chapter.
        // Keep other supplemental chapters from older books.
        if item.attribute("linear") == Some("no") && navigation_page == Some(*href) {
            continue;
        }
        linear_count += 1;
        if linear_count > MAX_CHAPTERS {
            return Err("Too many EPUB chapters".into());
        }
        let source = archive.text(&path, MAX_CHAPTER)?;
        if let Some(chapter) = read_chapter(&source, chapters.len() + 1)? {
            chapters.push(chapter);
        }
    }
    if chapters.is_empty() {
        return Err("No readable chapters found in EPUB".into());
    }
    // A missing thumbnail must not make the book unreadable.
    let cover = items
        .get(cover_id.unwrap_or("cover"))
        .and_then(|href| resolve(&package, href).ok())
        .and_then(|path| archive.read(&path, MAX_COVER).ok())
        .filter(|bytes| cover_media(bytes).is_some());
    Ok(Manuscript {
        title: metadata("title"),
        author: metadata("creator"),
        chapters,
        cover,
    })
}

fn read_chapter(source: &str, index: usize) -> Result<Option<Chapter>, String> {
    // Bound DOM allocation independently of the compressed entry size.
    if source.bytes().filter(|&b| b == b'<').count() > 100_000 {
        return Err("EPUB chapter has too many tags".into());
    }
    let document = Html::parse_document(source);
    let select = |selector: &str| -> Option<ElementRef<'_>> {
        let parsed = Selector::parse(selector).ok()?;
        document.select(&parsed).next()
    };
    let Some(body) = select("body") else {
        return Ok(None);
    };
    let heading = select("h1, h2, h3");
    let title = heading
        .or_else(|| select("title"))
        .map(|tag| {
            tag.text()
                .collect::<String>()
                .split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
        })
        .filter(|text| !text.is_empty())
        .unwrap_or_else(|| format!("Chapter {index}"));
    let mut out = String::new();
    visible_text(body, heading, 0, &mut out)?;
    let text = out.trim();
    Ok((!text.is_empty()).then(|| Chapter {
        title,
        text: text.into(),
    }))
}

fn visible_text(
    tag: ElementRef<'_>,
    heading: Option<ElementRef<'_>>,
    depth: usize,
    out: &mut String,
) -> Result<(), String> {
    if depth > 100 {
        return Err("EPUB markup is too deeply nested".into());
    }
    let name = tag.value().name();
    if Some(tag) == heading
        || tag.attr("hidden").is_some()
        || matches!(
            name,
            "script" | "style" | "iframe" | "svg" | "noscript" | "nav" | "rt" | "rp"
        )
    {
        return Ok(());
    }
    if name == "br" {
        out.push('\n');
        return Ok(());
    }
    let block = matches!(
        name,
        "div"
            | "p"
            | "li"
            | "blockquote"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "section"
            | "pre"
    );
    let paragraph = |out: &mut String| {
        if !out.is_empty() && !out.ends_with("\n\n") {
            out.push_str(if out.ends_with('\n') { "\n" } else { "\n\n" });
        }
    };
    if block {
        paragraph(out);
    }
    for child in tag.children() {
        if let Some(nested) = ElementRef::wrap(child) {
            visible_text(nested, heading, depth + 1, out)?;
        } else if let Some(text) = child.value().as_text() {
            for c in text.chars() {
                if c.is_whitespace() {
                    if !out.is_empty() && !out.ends_with(['\n', ' ']) {
                        out.push(' ');
                    }
                } else {
                    out.push(c);
                }
            }
        }
    }
    if block {
        paragraph(out);
    }
    Ok(())
}

/// Emit an EPUB 2 publication with a navigable NCX and an optional raster cover.
pub fn export(book: &Manuscript) -> Result<Vec<u8>, String> {
    export_to(book, Cursor::new(Vec::new())).map(Cursor::into_inner)
}

pub fn export_to<W: std::io::Write + std::io::Seek>(
    book: &Manuscript,
    output: W,
) -> Result<W, String> {
    export_configured_to(book, EpubOptions::default(), output)
}

pub fn export_configured_to<W: std::io::Write + std::io::Seek>(
    book: &Manuscript,
    options: EpubOptions,
    output: W,
) -> Result<W, String> {
    use sha2::{Digest, Sha256};
    use std::io::Write;
    use zip::{CompressionMethod, ZipWriter, write::SimpleFileOptions};

    if book.chapters.is_empty() || book.chapters.len() > MAX_CHAPTERS {
        return Err("Invalid chapter count for EPUB".into());
    }
    if book.title.trim().is_empty() || book.title.len() + book.author.len() > MAX_METADATA {
        return Err("Invalid EPUB metadata".into());
    }

    let mut zip = ZipWriter::new(output);
    let mut budget = MAX_EXPANDED;
    let mut add = |path: &str, bytes: &[u8]| -> Result<(), String> {
        budget = budget
            .checked_sub(bytes.len())
            .ok_or("EPUB export is too large")?;
        let method = if path == "mimetype" {
            CompressionMethod::Stored
        } else {
            CompressionMethod::Deflated
        };
        zip.start_file(
            path,
            SimpleFileOptions::default().compression_method(method),
        )
        .map_err(|e| e.to_string())?;
        zip.write_all(bytes).map_err(|e| e.to_string())
    };
    add("mimetype", b"application/epub+zip")?;
    add("META-INF/container.xml", br#"<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>"#)?;

    let mut digest = Sha256::new();
    let title = escape(&book.title);
    let author = escape(&book.author);
    digest.update(title.as_bytes());
    digest.update(author.as_bytes());
    let mut manifest = String::new();
    let mut spine = String::new();
    let mut nav = String::new();
    let mut links = String::new();
    let style = if options.relaxed_spacing {
        r#"<style type="text/css">p { margin: 0 0 1.5em 0; line-height: 1.6; }</style>"#
    } else {
        ""
    };
    for (index, chapter) in book.chapters.iter().enumerate() {
        if chapter.text.trim().is_empty()
            || chapter.text.len() > MAX_CHAPTER
            || chapter.title.len() > MAX_HEADING
        {
            return Err(format!("Invalid text or title in chapter {}", index + 1));
        }
        let number = index + 1;
        let label = if options.numbered_chapters {
            format!("{number}. {}", escape(&chapter.title))
        } else {
            escape(&chapter.title)
        };
        let paragraphs = escape(&chapter.text)
            .replace("\r\n", "\n")
            .replace("\n\n", "</p><p>")
            .replace('\n', "<br/>");
        let body = format!(
            r#"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{label}</title>{style}</head>
        <body><h1>{label}</h1><p>{paragraphs}</p></body></html>"#
        );
        if body.len() > MAX_CHAPTER {
            return Err(format!("EPUB chapter {number} is too large"));
        }
        digest.update(body.as_bytes());
        let path = format!("c{number}.xhtml");
        add(&path, body.as_bytes())?;
        manifest.push_str(&format!(
            r#"<item id="c{number}" href="{path}" media-type="application/xhtml+xml"/>"#
        ));
        spine.push_str(&format!(r#"<itemref idref="c{number}"/>"#));
        if options.include_toc {
            links.push_str(&format!(r#"<li><a href="{path}">{label}</a></li>"#));
            if links.len() > MAX_CHAPTER {
                return Err("EPUB export is too large".into());
            }
        }
        nav.push_str(&format!(r#"<navPoint id="n{number}" playOrder="{number}"><navLabel><text>{label}</text></navLabel><content src="{path}"/></navPoint>"#));
    }
    let mut guide = String::new();
    if options.include_toc {
        let contents = format!(
            r#"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title></head><body><h1>{title}</h1><ul>{links}</ul></body></html>"#
        );
        if contents.len() > MAX_CHAPTER {
            return Err("EPUB export is too large".into());
        }
        add("contents.xhtml", contents.as_bytes())?;
        manifest.push_str(
            r#"<item id="contents" href="contents.xhtml" media-type="application/xhtml+xml"/>"#,
        );
        spine.insert_str(0, r#"<itemref idref="contents" linear="no"/>"#);
        let guide_title = title.replace('"', "&quot;");
        guide = format!(
            r#"<guide><reference type="toc" title="{guide_title}" href="contents.xhtml"/></guide>"#
        );
    }
    let mut cover = "";
    if options.include_cover
        && let Some(bytes) = &book.cover
    {
        if bytes.len() > MAX_COVER {
            return Err("EPUB cover is too large".into());
        }
        let (ext, mime) = cover_media(bytes).ok_or("Unsupported EPUB cover format")?;
        add(&format!("cover.{ext}"), bytes)?;
        manifest.push_str(&format!(
            r#"<item id="cover" href="cover.{ext}" media-type="{mime}"/>"#
        ));
        cover = r#"<meta name="cover" content="cover"/>"#;
    }
    let id = digest
        .finalize()
        .iter()
        .fold(String::from("urn:sha256:"), |mut id, b| {
            use std::fmt::Write;
            let _ = write!(id, "{b:02x}");
            id
        });
    let package = format!(
        r#"<package version="2.0" unique-identifier="uid" xmlns="http://www.idpf.org/2007/opf">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">{id}</dc:identifier><dc:title>{title}</dc:title>
        <dc:language>und</dc:language><dc:creator>{author}</dc:creator>{cover}
      </metadata>
      <manifest><item id="toc" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{manifest}</manifest>
      <spine toc="toc">{spine}</spine>{guide}
    </package>"#
    );
    let toc = format!(
        r#"<ncx version="2005-1" xmlns="http://www.daisy.org/z3986/2005/ncx/">
      <head><meta name="dtb:uid" content="{id}"/><meta name="dtb:depth" content="1"/>
        <meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head>
      <docTitle><text>{title}</text></docTitle><navMap>{nav}</navMap>
    </ncx>"#
    );
    add("book.opf", package.as_bytes())?;
    add("toc.ncx", toc.as_bytes())?;
    zip.finish().map_err(|e| e.to_string())
}
