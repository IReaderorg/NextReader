//! Import a comic into the ordinary local illustrated-book transaction.
//! The sole persisted image representation is a bounded still PNG. Archive
//! paths, ancillary records and image metadata never become reader content.
use super::{
    cover::{self, ImageFailure},
    epub::{self, ImportedPages},
    wasm_sources::parts::{ChapterImage, local_pixels},
};
use crate::domain::{ImportedBookDetails, Manuscript};
use archive::Archive;
use image::{DynamicImage, RgbaImage, metadata::Orientation};
use roxmltree::{Document, ParsingOptions};
use std::collections::BTreeMap;

mod archive;
mod picture_book;

pub(in crate::data) use picture_book::PictureBook;

pub(in crate::data) enum ScanRaster<'a> {
    Jpeg { raw: &'a [u8], invert_gray: bool },
    Pixels(DynamicImage),
}

enum PageInput<'a> {
    Source(&'a [u8]),
    Archive(&'a [u8]),
    Scan(ScanRaster<'a>, u8),
}

type EncodedPage = (ChapterImage, [u8; 32]);

const INVALID: &str = "import.cbzInvalid";
const LIMIT: &str = "import.cbzLimit";
const UNSUPPORTED: &str = "import.cbzUnsupported";

fn label(value: &str) -> Option<String> {
    let value = value.trim();
    (!value.is_empty() && value.len() <= epub::MAX_HEADING && !value.chars().any(char::is_control))
        .then(|| value.to_owned())
}

#[derive(Default)]
struct ComicInfo {
    title: Option<String>,
    author: Option<String>,
    right_to_left: bool,
    front_cover: Option<usize>,
    bookmarks: BTreeMap<usize, String>,
    details: ImportedBookDetails,
}

fn bookmark_label(raw: &str) -> Option<&str> {
    let text = epub::detail_label(raw, 512)?;
    if matches!(text, "." | "..")
        || text.contains(['/', '\\'])
        || matches!(text.as_bytes(), [drive, b':', ..] if drive.is_ascii_alphabetic())
        || raw.chars().any(|c| {
            c.is_control()
                || matches!(c, '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{2028}'..='\u{202e}'
                    | '\u{2066}'..='\u{2069}')
        })
    {
        return None;
    }
    Some(text)
}

fn page_hints(
    root: roxmltree::Node<'_, '_>,
    images: &[archive::Page],
) -> Option<(Option<usize>, BTreeMap<usize, String>)> {
    let mut lists = root.descendants().filter(|n| n.has_tag_name("Pages"));
    let list = lists.next()?;
    if lists.next().is_some()
        || list.parent() != Some(root)
        || root.tag_name().namespace().is_some()
        || list.tag_name().namespace().is_some()
        || list.children().any(|n| {
            n.is_element() && !n.has_tag_name("Page")
                || n.is_text() && !n.text().unwrap_or_default().trim().is_empty()
        })
    {
        return None;
    }
    // Image numbers exclude non-image members and precede any tall-page split.
    // A hint is unambiguous only if ZIP and natural order agree at its index.
    let mut members: Vec<_> = images.iter().map(|image| image.index).collect();
    members.sort_unstable();
    let same_order = |index: usize| members[index] == images[index].index;
    let mut seen = vec![false; images.len()];
    let mut cover = None;
    let mut bookmarks = BTreeMap::new();
    let mut remaining = 64 * 1024;
    for page in root.descendants().filter(|n| n.has_tag_name("Page")) {
        if page.parent() != Some(list)
            || page.tag_name().namespace().is_some()
            || page.has_children()
            || page.attributes().any(|a| a.namespace().is_some())
        {
            return None;
        }
        let image = page.attribute("Image")?;
        if !image.bytes().all(|c| c.is_ascii_digit()) {
            return None;
        }
        let index = image.parse::<usize>().ok()?;
        if std::mem::replace(seen.get_mut(index)?, true) {
            return None;
        }
        if let Some(kind) = page.attribute("Type") {
            if kind == "FrontCover" {
                if cover.replace(index).is_some() {
                    return None;
                }
            } else if kind.is_empty()
                || !kind.bytes().all(|c| c.is_ascii_alphabetic())
                || kind.eq_ignore_ascii_case("FrontCover")
            {
                return None;
            }
        }
        if same_order(index)
            && let Some(text) = page.attribute("Bookmark").and_then(bookmark_label)
        {
            if text.len() > remaining {
                // Discard the whole oversized outline, preserving the cover hint.
                bookmarks.clear();
                remaining = 0;
            } else {
                remaining -= text.len();
                bookmarks.insert(index, text.to_owned());
            }
        }
    }
    Some((cover.filter(|&index| same_order(index)), bookmarks))
}

// ComicInfo is optional. Read bounded scalar fields and local page hints.
// No external references or URLs are loaded.
fn metadata(bytes: &[u8], images: &[archive::Page]) -> Option<ComicInfo> {
    let text = std::str::from_utf8(bytes).ok()?;
    let options = ParsingOptions {
        allow_dtd: false,
        nodes_limit: 4096,
        ..Default::default()
    };
    let document = Document::parse_with_options(text, options).ok()?;
    let root = document.root_element();
    if !root.has_tag_name("ComicInfo") {
        return None;
    }
    let field = |key: &str| {
        let node = root.children().find(|node| node.has_tag_name(key))?;
        if node.children().any(|child| child.is_element()) {
            return None;
        }
        label(node.text()?)
    };
    // A generic Manga=Yes says nothing about direction. Require one literal
    // value, never a duplicate, mixed content or an encoded lookalike.
    let mut hints = root.children().filter(|node| node.has_tag_name("Manga"));
    let right_to_left = root.tag_name().namespace().is_none()
        && hints.next().is_some_and(|hint| {
            let mut children = hint.children();
            hint.tag_name().namespace().is_none()
                && hint.attributes().next().is_none()
                && children.next().is_some_and(|child| {
                    let literal = text.get(child.range()).map(str::trim);
                    child.is_text()
                        && literal == Some("YesAndRightToLeft")
                        && child.text().map(str::trim) == literal
                })
                && children.next().is_none()
        })
        && hints.next().is_none();
    let scalar = |name: &str, limit| {
        root.children()
            .find(|node| node.has_tag_name(name))
            .and_then(|node| epub::detail_text(node, limit))
            .unwrap_or_default()
            .to_owned()
    };
    let mut genres = Vec::new();
    for node in root.children().filter(|n| n.has_tag_name("Genre")).take(32) {
        if genres.len() == 32 {
            break;
        }
        if let Some(list) = epub::detail_text(node, 32 * (128 + 2)) {
            for value in list.split([',', ';']).take(32) {
                epub::add_genre(&mut genres, value.trim());
            }
        }
    }
    let details = ImportedBookDetails {
        synopsis: root
            .children()
            .find(|node| node.has_tag_name("Summary"))
            .map(|node| epub::synopsis(node, text))
            .unwrap_or_default(),
        genres,
        publisher: scalar("Publisher", 512),
        language: scalar("LanguageISO", 64),
        series: scalar("Series", 512),
    };
    let (front_cover, bookmarks) = page_hints(root, images).unwrap_or_default();
    Some(ComicInfo {
        title: field("Title"),
        author: field("Writer").or_else(|| field("Author")),
        right_to_left,
        front_cover,
        bookmarks,
        details,
    })
}

fn encode(rgba: RgbaImage, bytes: usize) -> Result<EncodedPage, ImageFailure> {
    let (width, height) = rgba.dimensions();
    let digest = local_pixels(&rgba);
    let png = cover::bounded_png(rgba, bytes)?;
    let page = ChapterImage {
        sequence: 0,
        text_offset: 0,
        alt: None,
        width,
        height,
        png: png.into(),
    };
    Ok((page, digest))
}

fn decode(
    input: PageInput<'_>,
    bytes: usize,
    pixels: u64,
    slots: usize,
) -> Result<(EncodedPage, Vec<EncodedPage>), String> {
    let archive = matches!(&input, PageInput::Archive(_));
    let (clockwise, invert_gray) = match &input {
        PageInput::Scan(_, turns) if *turns > 3 => return Err(INVALID.into()),
        PageInput::Scan(ScanRaster::Jpeg { invert_gray, .. }, turns) => (*turns, *invert_gray),
        PageInput::Scan(_, turns) => (*turns, false),
        _ => (0, false),
    };
    let normalize = |mut image: DynamicImage| {
        let (width, height) = (image.width(), image.height());
        if !cover::archive_page_dimensions(width, height)
            || u64::from(width) * u64::from(height) > pixels
        {
            return Err(ImageFailure::Limit);
        }
        if height <= 4096 {
            if invert_gray {
                let DynamicImage::ImageLuma8(gray) = &mut image else {
                    return Err(ImageFailure::Invalid);
                };
                let samples: &mut [u8] = gray.as_mut();
                for sample in samples {
                    *sample = 255 - *sample;
                }
            }
            match clockwise {
                1 => image.apply_orientation(Orientation::Rotate90),
                2 => image.apply_orientation(Orientation::Rotate180),
                3 => image.apply_orientation(Orientation::Rotate270),
                _ => {}
            }
            return Ok((encode(image.into_rgba8(), bytes)?, Vec::new()));
        }
        let tiles = height.div_ceil(4096);
        if !archive || tiles as usize > slots {
            return Err(ImageFailure::Limit);
        }
        // Keep the previous midpoint for existing two-part pages, including
        // odd heights. Detach from the bottom so each row is copied at most
        // once, then return the tiles in top-to-bottom reading order.
        let rows = height.div_ceil(tiles);
        let mut top = image.into_rgba8().into_raw();
        let mut end = height;
        let mut remaining = bytes;
        let mut tail = Vec::with_capacity(tiles as usize - 1);
        for part in (1..tiles).rev() {
            let start = part * rows;
            let data = top.split_off(width as usize * start as usize * 4);
            let block =
                RgbaImage::from_raw(width, end - start, data).ok_or(ImageFailure::Invalid)?;
            let tile = encode(block, remaining)?;
            remaining = remaining
                .checked_sub(tile.0.png.len())
                .ok_or(ImageFailure::Limit)?;
            tail.push(tile);
            end = start;
        }
        tail.reverse();
        let first = RgbaImage::from_raw(width, end, top).ok_or(ImageFailure::Invalid)?;
        Ok((encode(first, remaining)?, tail))
    };
    match input {
        PageInput::Archive(raw) => cover::with_archive_page(raw, normalize),
        PageInput::Scan(ScanRaster::Pixels(image), _) => cover::with_scan_pixels(image, normalize),
        PageInput::Source(raw) | PageInput::Scan(ScanRaster::Jpeg { raw, .. }, _)
            if raw.len() > cover::MAX_RASTER_BYTES =>
        {
            Err(ImageFailure::Limit)
        }
        PageInput::Source(raw) => cover::with_artwork(raw, normalize),
        PageInput::Scan(ScanRaster::Jpeg { raw, .. }, _) => {
            if !matches!(cover::cover_media(raw), Some(("jpg", _))) {
                return Err(INVALID.into());
            }
            // PDF placement supplies orientation. Never apply EXIF twice.
            cover::with_raster(raw, false, normalize)
        }
    }
    .map_err(|error| match error {
        ImageFailure::Limit => LIMIT.to_owned(),
        _ => INVALID.to_owned(),
    })
}

pub(in crate::data) fn parse_import(
    bytes: &[u8],
    title: String,
) -> Result<(Manuscript, ImportedPages), String> {
    parse_import_with_details(bytes, title, None).map(|(book, pages, _, _)| (book, pages))
}

pub(in crate::data) fn parse_import_with_details(
    bytes: &[u8],
    title: String,
    legacy: Option<&mut Option<[u8; 32]>>,
) -> Result<(Manuscript, ImportedPages, bool, ImportedBookDetails), String> {
    let mut archive = Archive::open(bytes)?;
    let info = match archive.info {
        Some(index) => metadata(&archive.read(index)?, &archive.pages).unwrap_or_default(),
        None => ComicInfo::default(),
    };
    let title = info.title.or_else(|| label(&title)).ok_or(INVALID)?;
    let author = info.author.unwrap_or_default();
    let mut book = PictureBook::new(title, author, archive.remaining)?;
    let cover_index = info
        .front_cover
        .or_else(|| archive.pages.iter().position(|page| page.cover()))
        .unwrap_or(0);

    let mut labels = info.bookmarks;
    let mut bookmarks = BTreeMap::new();
    for index in 0..archive.pages.len() {
        let member = archive.pages[index].index;
        let raw = archive.read(member)?;
        let new_group =
            index > 0 && archive.pages[index].folder() != archive.pages[index - 1].folder();
        if let Some(text) = labels.remove(&index) {
            bookmarks.insert(book.image_count(), text);
        }
        book.archive_page(&raw, new_group, index == cover_index)?;
    }
    let (book, pages) = book.finish_comic(bookmarks, legacy)?;
    Ok((book, pages, info.right_to_left, info.details))
}
