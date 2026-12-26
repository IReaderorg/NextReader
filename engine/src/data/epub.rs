//! EPUB files are read entirely in memory. Archive paths never touch the filesystem.
use super::cover::{MAX_COVER, cover_media};
use super::xml_text::escape;
use crate::domain::{
    Chapter, EpubOptions, EpubTypography, ImportedBookDetails, Manuscript,
    collection_page::MAX_BOOK_METADATA_BYTES,
};
use roxmltree::{Document, ParsingOptions};
use scraper::{ElementRef, Html, Selector};
use std::collections::HashMap;
use std::io::{self, Cursor, Read, Seek, SeekFrom, Write};
use zip::ZipArchive;

mod pictures;
pub(super) use pictures::Pictures;
#[cfg(test)]
mod illustrated_import;
mod illustrations;
mod navigation;
pub(super) use illustrations::ImportedPages;
use illustrations::{Reference, Resources};

const MIB: usize = 1024 * 1024;
pub const MAX_ARCHIVE: usize = 128 * MIB;
pub(super) const MAX_EXPANDED: usize = 96 * MIB;
pub(super) const MAX_CHAPTER: usize = 4 * MIB;
const MAX_ENTRIES: usize = 25_000;
const MAX_TAGS: usize = 100_000;
pub(super) const MAX_CHAPTERS: usize = 10_000;
pub(super) const MAX_HEADING: usize = 4096;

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
        let limit = limit.min(raw.len() + self.remaining);
        let mut decoded = String::with_capacity(raw.len());
        for scalar in char::decode_utf16(pairs.iter().copied().map(order)) {
            let scalar = scalar.map_err(|_| "Invalid UTF-16 in EPUB")?;
            if decoded.len() + scalar.len_utf8() > limit {
                return Err("EPUB expansion limit exceeded".into());
            }
            decoded.push(scalar);
        }
        self.remaining = self
            .remaining
            .checked_sub(decoded.len().saturating_sub(raw.len()))
            .ok_or("Expanded EPUB too large")?;
        Ok(decoded)
    }
}

fn xml(text: &str) -> Result<Document<'_>, String> {
    let options = ParsingOptions {
        allow_dtd: false,
        nodes_limit: 100_000,
        ..Default::default()
    };
    Document::parse_with_options(text, options).map_err(|_| "Invalid EPUB metadata".into())
}

// Optional EPUB and ComicInfo details are display text only. Never copy a
// large scalar, follow a reference or promote markup to a label.
fn link_word(word: &str) -> bool {
    let word = word.trim_start_matches(['(', '[', '{', '"', '\'']);
    word.contains("://")
        || word.starts_with("//")
        || ["www.", "mailto:", "file:", "data:", "javascript:"]
            .iter()
            .any(|prefix| {
                word.get(..prefix.len())
                    .is_some_and(|s| s.eq_ignore_ascii_case(prefix))
            })
}

pub(super) fn detail_label(value: &str, max: usize) -> Option<&str> {
    if value.len() > max {
        return None;
    }
    let value = value.trim();
    (!value.is_empty()
        && !value.contains(['<', '>'])
        && !value.chars().any(char::is_control)
        && !value.split_whitespace().any(link_word))
    .then_some(value)
}

pub(super) fn detail_text<'a>(node: roxmltree::Node<'a, '_>, max: usize) -> Option<&'a str> {
    let child = node.first_child()?;
    if !child.is_text() || child.next_sibling().is_some() {
        return None;
    }
    detail_label(child.text()?, max)
}

pub(super) fn add_genre(genres: &mut Vec<String>, value: &str) {
    if genres.len() < 32
        && let Some(genre) = detail_label(value, 128)
        && !genres.iter().any(|s| s.eq_ignore_ascii_case(genre))
    {
        genres.push(genre.to_owned());
    }
}

pub(super) fn synopsis(node: roxmltree::Node<'_, '_>, xml: &str) -> String {
    const LIMIT: usize = 16 * 1024;
    // XML may contain actual child markup or one escaped HTML / CDATA field.
    let raw = match node.first_child() {
        None => return String::new(),
        Some(text) if text.is_text() && text.next_sibling().is_none() => {
            text.text().unwrap_or_default()
        }
        _ => xml.get(node.range()).unwrap_or_default(),
    };
    if raw.len() > LIMIT || raw.matches('<').nth(256).is_some() {
        return String::new();
    }
    let mut out = String::new();
    let mut append = |text: &str| {
        for word in text.split_whitespace() {
            if link_word(word) || word.chars().any(char::is_control) {
                continue;
            }
            if out.len() + usize::from(!out.is_empty()) + word.len() > LIMIT {
                return false;
            }
            if !out.is_empty() {
                out.push(' ');
            }
            out.push_str(word);
        }
        true
    };
    if raw.contains('<') {
        let fragment = Html::parse_fragment(raw);
        for child in fragment.root_element().descendants() {
            let Some(text) = child.value().as_text() else {
                continue;
            };
            if child.ancestors().filter_map(ElementRef::wrap).any(|tag| {
                tag.attr("hidden").is_some()
                    || matches!(
                        tag.value().name(),
                        "script" | "style" | "iframe" | "svg" | "template" | "noscript" | "head"
                    )
            }) {
                continue;
            }
            if !append(text) {
                return String::new();
            }
        }
    } else if !append(raw) {
        return String::new();
    }
    out
}

fn opf_details(package: roxmltree::Node<'_, '_>, xml: &str) -> ImportedBookDetails {
    let mut details = ImportedBookDetails::default();
    if !package.has_tag_name("package") {
        return details;
    }
    let Some(metadata) = package.children().find(|n| n.has_tag_name("metadata")) else {
        return details;
    };
    let fields = || metadata.children().filter(|n| n.is_element()).take(512);
    let dc = |name: &'static str| {
        fields().filter(move |node| {
            node.has_tag_name(name)
                && matches!(
                    node.tag_name().namespace(),
                    None | Some("http://purl.org/dc/elements/1.1/" | "http://www.idpf.org/2007/opf")
                )
        })
    };
    if let Some(node) = dc("description").next() {
        details.synopsis = synopsis(node, xml);
    }
    for node in dc("subject") {
        if details.genres.len() == 32 {
            break;
        }
        if let Some(subject) = detail_text(node, 128) {
            add_genre(&mut details.genres, subject);
        }
    }
    let scalar = |name, limit| {
        dc(name)
            .find_map(|node| detail_text(node, limit))
            .unwrap_or_default()
            .to_owned()
    };
    details.publisher = scalar("publisher", 512);
    details.language = scalar("language", 64);

    // EPUB 3 collections can also denote sets. Only a series refinement
    // pointing to the collection's own ID gives it series semantics.
    let meta = || fields().filter(|n| n.has_tag_name("meta"));
    let series = meta().find_map(|node| {
        if node.attribute("property") != Some("collection-type")
            || detail_text(node, 32) != Some("series")
        {
            return None;
        }
        node.attribute("refines")?
            .strip_prefix('#')
            .filter(|id| !id.is_empty() && id.len() <= 128)
    });
    details.series = series
        .and_then(|id| {
            meta()
                .find(|node| {
                    node.attribute("id") == Some(id)
                        && node.attribute("property") == Some("belongs-to-collection")
                })
                .and_then(|node| detail_text(node, 512))
        })
        .or_else(|| {
            meta()
                .find(|node| node.attribute("name") == Some("calibre:series"))
                .and_then(|node| detail_label(node.attribute("content")?, 512))
        })
        .unwrap_or_default()
        .to_owned();
    details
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
    plain(parse_import(bytes)?)
}

pub(super) fn plain((book, pages): (Manuscript, ImportedPages)) -> Result<Manuscript, String> {
    if !pages.is_empty() {
        return Err("import.chapterImages".into());
    }
    Ok(book)
}

/// Keep image occurrences beside their original, zero-based chapter.
/// Text-only callers cannot silently discard a required illustration.
pub(super) fn parse_import(bytes: &[u8]) -> Result<(Manuscript, ImportedPages), String> {
    let (book, pages, _, _) = parse_import_with_details(bytes)?;
    Ok((book, pages))
}

/// Keep spine order intact. Only an unambiguous picture book can supply
/// the illustrated reader's initial right-to-left paging preference.
pub(super) fn parse_import_with_details(
    bytes: &[u8],
) -> Result<(Manuscript, ImportedPages, bool, ImportedBookDetails), String> {
    parse_import_with_navigation(bytes, None)
}

/// Only callers that can recognize the original import identity opt in to
/// navigation labels. Retain each replaced title at its final chapter index.
pub(super) fn parse_import_with_navigation(
    bytes: &[u8],
    mut legacy: Option<&mut Vec<(usize, String)>>,
) -> Result<(Manuscript, ImportedPages, bool, ImportedBookDetails), String> {
    if let Some(original) = legacy.as_deref_mut() {
        original.clear();
    }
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
    let title = metadata("title");
    let author = metadata("creator");
    if title.len() + author.len() > MAX_BOOK_METADATA_BYTES {
        return Err("Invalid EPUB metadata".into());
    }
    let mut cover_id = document
        .descendants()
        .find(|n| n.has_tag_name("meta") && n.attribute("name") == Some("cover"))
        .and_then(|n| n.attribute("content"));
    let mut items = HashMap::new();
    let manifest = element("manifest").ok_or("Missing EPUB manifest")?;
    for item in manifest.children() {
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
    let cover_path = items
        .get(cover_id.unwrap_or("cover"))
        .and_then(|href| resolve(&package, href).ok());
    let mut chapters = Vec::new();
    let mut unnamed = Vec::new();
    let mut pages = ImportedPages::new();
    let mut resources = None;
    let mut linear_count = 0;
    let spine_node = element("spine").ok_or("Missing EPUB spine")?;
    let package_node = document.root_element();
    // Legacy parsing accepts a descendant spine. Trust its direction only
    // when it is also the package's sole direct spine.
    let mut rtl = spine_node.attribute("page-progression-direction") == Some("rtl")
        && package_node.has_tag_name("package")
        && matches!(
            package_node.tag_name().namespace(),
            None | Some("http://www.idpf.org/2007/opf")
        )
        && spine_node.tag_name().namespace() == package_node.tag_name().namespace()
        && package_node
            .children()
            .filter(|node| node.has_tag_name("spine"))
            .eq([spine_node]);
    let mut spine = spine_node
        .children()
        .filter(|n| n.has_tag_name("itemref"))
        .enumerate()
        .peekable();
    while let Some((index, item)) = spine.next() {
        if index > MAX_CHAPTERS {
            return Err("Too many EPUB chapters".into());
        }
        let id = item.attribute("idref").ok_or("Missing EPUB chapter reference")?;
        let href = items.get(id).ok_or("Missing EPUB chapter reference")?;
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
        let mut refs = Vec::new();
        let Some(mut chapter) = read_chapter(&source, &mut refs)? else {
            continue;
        };
        if !refs.is_empty() {
            for reference in &mut refs {
                reference.path = resolve(&path, &reference.path)?;
                if reference.path.chars().any(char::is_control) {
                    return Err(illustrations::INVALID.into());
                }
            }
            // A standalone frontispiece that only displays the declared cover
            // is already represented by the optional cover field.
            if linear_count == 1
                && spine.peek().is_some()
                && chapter.text.is_empty()
                && refs.len() == 1
                && cover_path.as_deref() == Some(refs[0].path.as_str())
            {
                continue;
            }
            let files =
                resources.get_or_insert_with(|| Resources::new(&archive, &package, manifest));
            let images = files.chapter(&mut archive, &chapter.text, refs)?;
            rtl &= chapter.text.is_empty() && !images.is_empty();
            pages.insert(chapters.len() as u32, images);
        } else {
            rtl = false;
        }
        if chapter.title.is_empty() {
            if legacy.is_some() {
                unnamed.push((chapters.len(), id));
            }
            chapter.title = format!("Chapter {}", chapters.len() + 1);
        }
        chapters.push(chapter);
    }
    if chapters.is_empty() {
        return Err("No readable chapters found in EPUB".into());
    }
    // A missing thumbnail must not make the book unreadable.
    let cover = read_cover(&mut archive, &package, manifest, cover_path.as_deref());
    // Optional navigation gets only the expansion budget left after the book.
    if let Some(original) = legacy
        && !unnamed.is_empty()
        && !root.descendants().any(has_base)
        && let Some(mut labels) =
            navigation::read(&mut archive, &package, manifest, spine_node, &unnamed)
    {
        for (index, _) in unnamed {
            if let Some(Some(label)) = labels.remove(&index)
                && label != chapters[index].title
            {
                original.push((index, std::mem::replace(&mut chapters[index].title, label)));
            }
        }
    }
    Ok((
        Manuscript {
            title,
            author,
            chapters,
            cover,
        },
        pages,
        rtl,
        opf_details(package_node, &opf),
    ))
}

fn has_base(node: roxmltree::Node<'_, '_>) -> bool {
    node.attribute(("http://www.w3.org/XML/1998/namespace", "base"))
        .is_some()
}

// Consult the EPUB 2 guide only after processing the spine. A guide reference
// must never turn a previously imported chapter into a skipped frontispiece.
fn read_cover(
    archive: &mut Archive<'_>,
    package: &str,
    manifest: roxmltree::Node<'_, '_>,
    primary: Option<&str>,
) -> Option<Vec<u8>> {
    let original = primary.and_then(|path| archive.read(path, MAX_COVER).ok());
    if original.as_deref().and_then(cover_media).is_some() {
        return original;
    }

    let root = manifest.parent_element()?;
    let namespace = root.tag_name().namespace();
    if root.parent_element().is_some()
        || !root.has_tag_name("package")
        || !matches!(namespace, None | Some("http://www.idpf.org/2007/opf"))
        || manifest.tag_name().namespace() != namespace
        || has_base(manifest)
        || !root
            .children()
            .filter(|n| n.has_tag_name("manifest"))
            .eq([manifest])
    {
        return None;
    }
    let mut guides = root.children().filter(|n| n.has_tag_name("guide"));
    let guide = guides.next()?;
    let mut refs = guide.children().filter(|node| {
        node.has_tag_name("reference") && node.attribute("type") == Some("cover")
    });
    let reference = refs.next()?;
    if guides.next().is_some()
        || refs.next().is_some()
        || guide.tag_name().namespace() != namespace
        || reference.tag_name().namespace() != namespace
        || reference.ancestors().any(has_base)
    {
        return None;
    }
    let declared = |path: &str| {
        let mut items = manifest.children().filter(|item| {
            item.has_tag_name("item")
                && item
                    .attribute("href")
                    .and_then(|s| resolve(package, s).ok())
                    .as_deref()
                    == Some(path)
        });
        let item = items.next()?;
        if items.next().is_some()
            || item.tag_name().namespace() != namespace
            || item.attribute("id").is_none_or(|id| id.trim().is_empty())
            || has_base(item)
            || path.chars().any(char::is_control)
        {
            return None;
        }
        item.attribute("media-type")
    };
    let mut path = resolve(package, reference.attribute("href")?).ok()?;
    let mut mime = declared(&path)?;
    if mime.eq_ignore_ascii_case("application/xhtml+xml") {
        // A conventional id="cover" may name the wrapper itself. Reuse the
        // bytes already charged against the archive budget in that case.
        const MAX_WRAPPER: usize = 64 * 1024;
        let source = if primary == Some(path.as_str()) {
            String::from_utf8(original.filter(|v| v.len() <= MAX_WRAPPER)?).ok()?
        } else {
            archive.text(&path, MAX_WRAPPER).ok()?
        };
        let document = xml(&source).ok()?;
        if document.descendants().any(has_base) {
            return None;
        }
        path = wrapper_image(document.root_element(), &path)?;
        mime = declared(&path)?;
    }
    if primary == Some(path.as_str())
        || !["image/png", "image/jpeg", "image/gif"]
            .iter()
            .any(|s| mime.eq_ignore_ascii_case(s))
    {
        return None;
    }
    let bytes = archive.read(&path, MAX_COVER).ok()?;
    cover_media(&bytes)?
        .1
        .eq_ignore_ascii_case(mime)
        .then_some(bytes)
}

fn wrapper_image(html: roxmltree::Node<'_, '_>, path: &str) -> Option<String> {
    let namespace = html.tag_name().namespace();
    if !html.has_tag_name("html")
        || !matches!(namespace, None | Some("http://www.w3.org/1999/xhtml"))
        || html.descendants().any(|n| n.has_tag_name("base"))
    {
        return None;
    }
    let mut bodies = html.children().filter(|n| n.has_tag_name("body"));
    let body = bodies.next()?;
    if bodies.next().is_some() {
        return None;
    }
    let mut image = None;
    for node in body.descendants() {
        if node.is_text() && !node.text()?.trim().is_empty() {
            return None;
        }
        if !node.is_element() {
            continue;
        }
        if node.tag_name().namespace() != namespace || node.attribute("hidden").is_some() {
            return None;
        }
        match node.tag_name().name() {
            "body" if node == body => {}
            "div" | "p" | "span" => {}
            "img" if image.is_none() && node.attribute("srcset").is_none() => {
                image = Some(node.attribute("src")?);
            }
            _ => return None,
        }
    }
    resolve(path, image?).ok()
}

// Imported and generated XHTML must both fit the parser's DOM budget.
fn excessive_tags(source: &str) -> bool {
    source
        .bytes()
        .filter(|&b| b == b'<')
        .nth(MAX_TAGS)
        .is_some()
}

fn read_chapter(
    source: &str,
    refs: &mut Vec<Reference>,
) -> Result<Option<Chapter>, String> {
    if excessive_tags(source) {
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
    let mut title = String::new();
    let mut out = String::new();
    visible_text(body, Some(&mut title), 0, &mut out, refs)?;
    if !refs.is_empty() && select("base[href]").is_some() {
        return Err(illustrations::INVALID.into());
    }
    if title.is_empty() || title.len() > MAX_HEADING {
        title = select("head > title")
            .filter(|tag| tag.attr("hidden").is_none())
            .map(|tag| normalized_title(&tag.text().collect::<String>()))
            .filter(|title| !title.is_empty() && title.len() <= MAX_HEADING)
            .unwrap_or_default();
    }
    let trimmed = out.trim_start();
    let leading = out.len() - trimmed.len();
    let text = trimmed.trim_end();
    for reference in refs.iter_mut() {
        reference.offset = reference.offset.saturating_sub(leading).min(text.len());
        if !text.is_char_boundary(reference.offset) {
            return Err(illustrations::INVALID.into());
        }
    }
    Ok((!text.is_empty() || !refs.is_empty()).then(|| Chapter {
        title,
        text: text.into(),
    }))
}

fn normalized_title(text: &str) -> String {
    let mut title = String::new();
    for word in text.split_whitespace() {
        if !title.is_empty() {
            title.push(' ');
        }
        title.push_str(word);
    }
    title
}

fn visible_text(
    tag: ElementRef<'_>,
    mut heading: Option<&mut String>,
    depth: usize,
    out: &mut String,
    refs: &mut Vec<Reference>,
) -> Result<(), String> {
    if depth > 100 {
        return Err("EPUB markup is too deeply nested".into());
    }
    let name = tag.value().name();
    if tag.attr("hidden").is_some()
        || matches!(
            name,
            "script" | "style" | "iframe" | "svg" | "noscript" | "nav" | "rt" | "rp"
        )
    {
        return Ok(());
    }
    if name == "img" {
        return Reference::collect(refs, tag, out.len());
    }
    let paragraph = |out: &mut String| {
        if !out.is_empty() && !out.ends_with("\n\n") {
            out.push_str(if out.ends_with('\n') { "\n" } else { "\n\n" });
        }
    };
    // Choose the first readable heading while visiting the body. Its children
    // use the same visibility and depth checks, with heading selection disabled.
    if matches!(name, "h1" | "h2" | "h3")
        && let Some(title) = heading.as_deref_mut().filter(|s| s.is_empty())
    {
        let first = refs.len();
        visible_text(tag, None, depth, title, refs)?;
        *title = normalized_title(title);
        // Keep oversized headings as prose, in their original position.
        // Leave the candidate set so later headings stay in the body too.
        if title.len() > MAX_HEADING {
            paragraph(out);
            for image in &mut refs[first..] {
                image.offset = out.len() + image.offset.min(title.len());
            }
            out.push_str(title);
            paragraph(out);
        } else {
            for image in &mut refs[first..] {
                image.offset = out.len();
            }
        }
        return Ok(());
    }
    // Headings historically joined text nodes before collapsing whitespace.
    // Inserting body separators there would change ordinary book identities.
    let body = heading.is_some();
    if body && name == "br" {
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
    ) && body;
    if block {
        paragraph(out);
    }
    for child in tag.children() {
        if let Some(nested) = ElementRef::wrap(child) {
            visible_text(nested, heading.as_deref_mut(), depth + 1, out, refs)?;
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

// ZipWriter retries finalization on drop and prints unhandled I/O errors to
// stderr. Detach the first failed destination permanently. ZIP can finish its
// bookkeeping without touching it again or retaining any discarded bytes.
// The caller checks the sticky error after each entry and after the footer.
struct ExportTarget<W> {
    writer: io::Result<W>,
    position: u64,
    end: u64,
}

impl<W> ExportTarget<W> {
    fn attempt<T>(&mut self, operation: impl FnOnce(&mut W) -> io::Result<T>) -> Option<T> {
        match operation(self.writer.as_mut().ok()?) {
            Ok(value) => Some(value),
            Err(error) => {
                self.writer = Err(error);
                None
            }
        }
    }
}

impl<W: Write> Write for ExportTarget<W> {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        let _ = self.attempt(|out| out.write_all(bytes));
        self.position = self.position.saturating_add(bytes.len() as u64);
        self.end = self.end.max(self.position);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        let _ = self.attempt(Write::flush);
        Ok(())
    }
}

impl<W: Seek> Seek for ExportTarget<W> {
    fn seek(&mut self, from: SeekFrom) -> io::Result<u64> {
        self.position = self
            .attempt(|out| out.seek(from))
            .unwrap_or_else(|| match from {
                SeekFrom::Start(n) => n,
                SeekFrom::Current(n) => self.position.saturating_add_signed(n),
                SeekFrom::End(n) => self.end.saturating_add_signed(n),
            });
        self.end = self.end.max(self.position);
        Ok(self.position)
    }
}

pub(super) const EXPORT_LIMIT: &str = "EPUB export is too large";
const STORAGE: &str = "transfer.storage";

// Mimetype, container, OPF and NCX are mandatory. The exact optional cover
// and contents entries are checked when the caller supplies its options.
pub(super) fn picture_slots(other_entries: usize) -> usize {
    MAX_ENTRIES
        .saturating_sub(4 + other_entries)
        .min(super::backup::MAX_ARCHIVE_IMAGES)
}

/// A checked read snapshot. Consume it once, after releasing the DB lock.
pub struct Publication {
    pub(super) book: Manuscript,
    pub(super) pictures: Option<Pictures>,
}

impl Publication {
    pub fn write_to<W: Write + Seek>(self, options: EpubOptions, output: W) -> Result<W, String> {
        self.write_with_language(options, None, output)
    }

    /// Language describes the exported text, not the original work. Keep it
    /// in package metadata, outside the content digest and XHTML bodies.
    pub fn write_with_language<W: Write + Seek>(
        self,
        options: EpubOptions,
        language: Option<&str>,
        output: W,
    ) -> Result<W, String> {
        self.write_styled(options, language, None, output)
    }

    pub fn write_styled<W: Write + Seek>(
        self,
        options: EpubOptions,
        language: Option<&str>,
        typography: Option<&EpubTypography>,
        output: W,
    ) -> Result<W, String> {
        write_book(
            &self.book,
            self.pictures,
            options,
            language,
            typography,
            output,
        )
    }
}

fn publication_style(typography: &EpubTypography) -> Result<String, String> {
    // Validation permits only generic family keywords and bounded integers.
    // Emit local rules once, with exact hundredths and no font resources.
    typography.validate()?;
    let space = typography.paragraph_spacing;
    Ok(format!(
        r#"<style type="text/css">body {{ font-family: {}; font-size: {}px; }} h1 {{ font-size: {}%; }} p, li {{ margin: 0 0 {}.{:02}em 0; }}</style>"#,
        typography.family,
        typography.font_size,
        typography.heading_percent,
        space / 100,
        space % 100,
    ))
}

// Saved translations can contain arbitrary labels from old backups. Only
// emit a language code, optional script and optional region, all XML-safe.
fn publication_language(tag: &str) -> bool {
    if tag.len() > 12 {
        return false;
    }
    let letters = |s: &str| s.bytes().all(|b| b.is_ascii_alphabetic());
    let mut parts = tag.split('-').peekable();
    if !parts
        .next()
        .is_some_and(|s| (2..=3).contains(&s.len()) && letters(s))
    {
        return false;
    }
    parts.next_if(|s| s.len() == 4 && letters(s));
    parts.next_if(|s| {
        (s.len() == 2 && letters(s))
            || (s.len() == 3 && s.bytes().all(|b| b.is_ascii_digit()))
    });
    parts.next().is_none()
}

fn reserve_body(body: &mut String, bytes: usize, limit: usize) -> Result<(), String> {
    if bytes > limit.saturating_sub(body.len()) {
        return Err(EXPORT_LIMIT.into());
    }
    // Let geometric growth reach the 4 MiB ceiling without overshooting it.
    let capacity = (body.len() + bytes).next_power_of_two();
    body.reserve_exact(capacity - body.len());
    Ok(())
}

fn append_paragraphs(body: &mut String, text: &str, limit: usize) -> Result<(), String> {
    // XML entities and line-break markup never occupy fewer bytes than the
    // input. Reject an impossible fit before allocating any escaped copy.
    reserve_body(body, text.len(), limit)?;
    let mut push = |part: &str| -> Result<(), String> {
        if part.len() > limit.saturating_sub(body.len()) {
            return Err(EXPORT_LIMIT.into());
        }
        body.push_str(part);
        Ok(())
    };

    // Emit unchanged runs directly. Hold one normalized newline so pairs
    // form paragraphs, including pairs split across LF and CRLF.
    let mut start = 0;
    let mut newline = false;
    for (at, c) in text.char_indices() {
        let entity = super::xml_text::replacement(c);
        if entity.is_none() && c != '\n' {
            continue;
        }
        let mut run = &text[start..at];
        start = at + c.len_utf8();
        if c == '\n' {
            run = run.strip_suffix('\r').unwrap_or(run);
            if newline && run.is_empty() {
                push("</p><p>")?;
                newline = false;
                continue;
            }
        }
        if newline {
            push("<br/>")?;
        }
        newline = c == '\n';
        push(run)?;
        if let Some(entity) = entity {
            push(entity)?;
        }
    }
    if newline {
        push("<br/>")?;
    }
    push(&text[start..])
}

// Keep the accumulated index in its own buffer. Check the complete document
// before inserting a prefix or footer into a potentially large navigation map.
fn wrap_index(
    mut entries: String,
    prefix: &str,
    suffix: &str,
    limit: usize,
) -> Result<String, String> {
    let extra = prefix.len() + suffix.len();
    if extra > limit.saturating_sub(entries.len()) {
        return Err(EXPORT_LIMIT.into());
    }
    entries.reserve_exact(extra);
    entries.insert_str(0, prefix);
    entries.push_str(suffix);
    Ok(entries)
}

/// Emit an EPUB 2 publication with a navigable NCX and an optional raster cover.
pub fn export(book: &Manuscript) -> Result<Vec<u8>, String> {
    export_to(book, Cursor::new(Vec::new())).map(Cursor::into_inner)
}

pub fn export_to<W: Write + Seek>(book: &Manuscript, output: W) -> Result<W, String> {
    export_configured_to(book, EpubOptions::default(), output)
}

pub fn export_configured_to<W: Write + Seek>(
    book: &Manuscript,
    options: EpubOptions,
    output: W,
) -> Result<W, String> {
    write_book(book, None, options, None, None, output)
}

fn write_book<W: Write + Seek>(
    book: &Manuscript,
    mut pictures: Option<Pictures>,
    options: EpubOptions,
    language: Option<&str>,
    typography: Option<&EpubTypography>,
    output: W,
) -> Result<W, String> {
    use sha2::{Digest, Sha256};
    use zip::{CompressionMethod, ZipWriter, write::SimpleFileOptions};

    if book.chapters.is_empty() || book.chapters.len() > MAX_CHAPTERS {
        return Err("Invalid chapter count for EPUB".into());
    }
    if book.title.trim().is_empty()
        || book.title.len() + book.author.len() > MAX_BOOK_METADATA_BYTES
    {
        return Err("Invalid EPUB metadata".into());
    }

    let custom_style = typography.map(publication_style).transpose()?;
    if let Some(pictures) = &mut pictures {
        let extras = usize::from(options.include_toc)
            + usize::from(options.include_cover && book.cover.is_some());
        pictures.begin(picture_slots(book.chapters.len() + extras))?;
    }
    let mut zip = ZipWriter::new(ExportTarget {
        writer: Ok(output),
        position: 0,
        end: 0,
    });
    let mut budget = MAX_EXPANDED;
    let mut add = |path: &str, bytes: &[u8]| -> Result<usize, String> {
        budget = budget.checked_sub(bytes.len()).ok_or(EXPORT_LIMIT)?;
        let method = if path == "mimetype" || path.starts_with("images/") {
            CompressionMethod::Stored
        } else {
            CompressionMethod::Deflated
        };
        zip.start_file(
            path,
            SimpleFileOptions::default().compression_method(method),
        )
        .map_err(|_| STORAGE)?;
        zip.write_all(bytes).map_err(|_| STORAGE)?;
        if zip.get_ref().is_none_or(|out| out.writer.is_err()) {
            return Err(STORAGE.into());
        }
        Ok(budget)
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
    let preset = if options.relaxed_spacing {
        r#"<style type="text/css">p { margin: 0 0 1.5em 0; line-height: 1.6; }</style>"#
    } else {
        ""
    };
    let style = custom_style.as_deref().unwrap_or(preset);
    for (index, chapter) in book.chapters.iter().enumerate() {
        let illustrated = pictures.as_ref().is_some_and(|p| p.has_page(index));
        if (!illustrated && chapter.text.trim().is_empty())
            || chapter.text.len() > MAX_CHAPTER
            || chapter.title.len() > MAX_HEADING
        {
            return Err(format!("Invalid text or title in chapter {}", index + 1));
        }
        let number = index + 1;
        let label = if options.numbered_chapters {
            let prefix = format!("{number}. ");
            if prefix.len() + chapter.title.len() > MAX_HEADING {
                return Err(EXPORT_LIMIT.into());
            }
            prefix + &escape(&chapter.title)
        } else {
            escape(&chapter.title)
        };
        const HEAD: &str = r#"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>"#;
        const TITLE_END: &str = "</title>";
        const END: &str = "</p></body></html>";
        let mut body = format!(
            r#"{HEAD}{label}{TITLE_END}{style}</head>
        <body><h1>{label}</h1><p>"#
        );
        let limit = MAX_CHAPTER - END.len();
        let mut start = 0;
        let mut part = 0;
        while let Some(pictures) = &mut pictures
            && pictures.has_page(index)
        {
            let page = pictures.read()?;
            let text = chapter.text.get(start..page.offset).ok_or(STORAGE)?;
            append_paragraphs(&mut body, text, limit)?;
            start = page.offset;
            part += 1;
            let id = format!("i{number}-{part}");
            let path = format!("images/{id}.png");
            let alt = escape(&page.alt)
                .replace('"', "&quot;")
                .replace('\n', "&#10;")
                .replace('\r', "&#13;")
                .replace('\t', "&#9;");
            let tag =
                format!(r#"<img src="{path}" alt="{alt}" style="max-width:100%;height:auto"/>"#);
            reserve_body(&mut body, tag.len(), limit)?;
            body.push_str(&tag);
            digest.update(page.digest);
            add(&path, &page.png)?;
            manifest.push_str(&format!(
                r#"<item id="{id}" href="{path}" media-type="image/png"/>"#
            ));
        }
        append_paragraphs(&mut body, &chapter.text[start..], limit)?;
        body.push_str(END);
        if excessive_tags(&body) {
            return Err(EXPORT_LIMIT.into());
        }
        if custom_style.is_some() {
            // Preserve the original publication ID for the same export
            // options without allocating a second copy of this chapter.
            let offset = HEAD.len() + label.len() + TITLE_END.len();
            let (head, rest) = body.as_bytes().split_at(offset);
            digest.update(head);
            digest.update(preset.as_bytes());
            digest.update(&rest[style.len()..]);
        } else {
            digest.update(body.as_bytes());
        }
        let path = format!("c{number}.xhtml");
        let remaining = add(&path, body.as_bytes())?;
        manifest.push_str(&format!(
            r#"<item id="c{number}" href="{path}" media-type="application/xhtml+xml"/>"#
        ));
        spine.push_str(&format!(r#"<itemref idref="c{number}"/>"#));
        if options.include_toc {
            let item = format!(r#"<li><a href="{path}">{label}</a></li>"#);
            if item.len() > MAX_CHAPTER.saturating_sub(links.len()) {
                return Err(EXPORT_LIMIT.into());
            }
            links.push_str(&item);
        }
        let point = format!(
            r#"<navPoint id="n{number}" playOrder="{number}"><navLabel><text>{label}</text></navLabel><content src="{path}"/></navPoint>"#
        );
        if point.len() > remaining.saturating_sub(nav.len() + links.len()) {
            return Err(EXPORT_LIMIT.into());
        }
        nav.push_str(&point);
    }
    if pictures.is_some_and(|p| !p.finished()) {
        return Err(STORAGE.into());
    }
    let mut guide = String::new();
    if options.include_toc {
        let contents_style = custom_style.as_deref().unwrap_or_default();
        let contents = wrap_index(
            links,
            &format!(
                r#"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{title}</title>{contents_style}</head><body><h1>{title}</h1><ul>"#
            ),
            "</ul></body></html>",
            MAX_CHAPTER,
        )?;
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
    let language = language
        .filter(|tag| publication_language(tag))
        .unwrap_or("und");
    let package = format!(
        r#"<package version="2.0" unique-identifier="uid" xmlns="http://www.idpf.org/2007/opf">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">{id}</dc:identifier><dc:title>{title}</dc:title>
        <dc:language>{language}</dc:language><dc:creator>{author}</dc:creator>{cover}
      </metadata>
      <manifest><item id="toc" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{manifest}</manifest>
      <spine toc="toc">{spine}</spine>{guide}
    </package>"#
    );
    if package.len() > MAX_CHAPTER {
        return Err(EXPORT_LIMIT.into());
    }
    let remaining = add("book.opf", package.as_bytes())?;
    let toc = wrap_index(
        nav,
        &format!(
            r#"<ncx version="2005-1" xmlns="http://www.daisy.org/z3986/2005/ncx/">
      <head><meta name="dtb:uid" content="{id}"/><meta name="dtb:depth" content="1"/>
        <meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head>
      <docTitle><text>{title}</text></docTitle><navMap>"#
        ),
        "</navMap>\n    </ncx>",
        remaining,
    )?;
    add("toc.ncx", toc.as_bytes())?;
    let mut output = zip
        .finish()
        .map_err(|_| STORAGE)?
        .writer
        .map_err(|_| STORAGE)?;
    output.flush().map_err(|_| STORAGE)?;
    Ok(output)
}

#[cfg(test)]
mod export_tests {
    use super::*;

    #[test]
    fn illustrated_export_rejects_split_utf8_damaged_staging_and_excess_entries() {
        let book = Manuscript {
            title: "Test".into(),
            author: String::new(),
            chapters: vec![Chapter {
                title: "Panel".into(),
                text: "水".into(),
            }],
            cover: None,
        };
        for (offset, damage) in [(1, false), (0, true)] {
            let mut handle = tempfile::tempfile().expect("private spool");
            let mut pictures = Pictures::new(handle.try_clone().expect("staging"));
            let page = crate::data::chapter_images::Location {
                sequence: 0,
                text_offset: offset,
                alt: Some("Test".to_owned()),
                width: 1,
                height: 1,
                bytes: 7,
            };
            pictures.push(0, &page, b"fixture").expect("page");
            assert_eq!(pictures.begin(0).expect_err("no slots"), EXPORT_LIMIT);
            if damage {
                handle.rewind().expect("start");
                handle.write_all(b"X").expect("damage");
            }
            let result = write_book(
                &book,
                Some(pictures),
                EpubOptions::default(),
                Cursor::new(Vec::new()),
            );
            assert_eq!(result.expect_err("cannot publish"), STORAGE);
        }
    }

    #[test]
    fn large_indexes_use_the_remaining_entry_budget_including_their_wrappers() {
        let entries = "x".repeat(MAX_CHAPTER - 7);
        let document = wrap_index(entries, "<a>", "</a>", MAX_CHAPTER).expect("exact fit");
        assert_eq!(document.len(), MAX_CHAPTER);
        assert!(document.starts_with("<a>x"));
        assert!(document.ends_with("x</a>"));
        assert_eq!(
            wrap_index("item".to_owned(), "<a>", "</a>", 10).expect_err("over"),
            EXPORT_LIMIT
        );
    }

    #[test]
    fn escaped_paragraphs_fit_the_buffer_even_while_rejecting_oversized_input() {
        for text in [
            "&".repeat(MAX_CHAPTER),
            "<".repeat(MAX_CHAPTER / 4 + 1),
            "\n".repeat(MAX_CHAPTER / 2),
        ] {
            let mut out = String::from("<p>");
            let result = append_paragraphs(&mut out, &text, MAX_CHAPTER);
            assert_eq!(result.expect_err("oversized"), EXPORT_LIMIT);
            assert!(out.len() <= MAX_CHAPTER, "oversized temporary output");
            assert!(
                out.capacity() <= MAX_CHAPTER,
                "oversized temporary capacity"
            );
        }
    }

    #[test]
    fn escaped_paragraphs_match_existing_xml_and_line_break_bytes_at_the_exact_limit() {
        assert_eq!(
            escape("<>&\t\r\n\u{0}\u{fffe}"),
            "&lt;&gt;&amp;\t\r\n\u{fffd}\u{fffd}"
        );
        let cases = [
            "",
            "\r",
            "\n",
            "\r\n",
            "\r\r\n",
            "\n\n\n",
            "\r\n\n\r\n\r\n\n",
            "A\r\nB\nC\n\nD\rE\n\r\nF\n",
            "\r\n\r\nlast\r\n",
            "<&>\t\u{0}\u{8}\u{b}\u{fffe}\u{ffff} \u{6d77}\u{1f305}\n\u{645}\r\n\r\n&",
        ];
        for text in cases {
            let expected = escape(text)
                .replace("\r\n", "\n")
                .replace("\n\n", "</p><p>")
                .replace('\n', "<br/>");
            let mut out = String::from("<p>");
            let limit = out.len() + expected.len();
            append_paragraphs(&mut out, text, limit).expect("exact fit");
            assert_eq!(&out[3..], expected);
            if !expected.is_empty() {
                let mut out = String::from("<p>");
                assert!(append_paragraphs(&mut out, text, limit - 1).is_err());
                assert!(out.len() < limit);
            }
        }
    }
}
