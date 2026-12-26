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

mod archive;
mod picture_book;

pub(in crate::data) use picture_book::PictureBook;

pub(in crate::data) enum ScanRaster<'a> {
    Jpeg(&'a [u8]),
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
    details: ImportedBookDetails,
}

fn front_cover(root: roxmltree::Node<'_, '_>, images: &[archive::Page]) -> Option<usize> {
    let mut lists = root.descendants().filter(|n| n.has_tag_name("Pages"));
    let list = lists.next()?;
    if lists.next().is_some() || list.parent() != Some(root)
        || root.tag_name().namespace().is_some() || list.tag_name().namespace().is_some()
        || list.children().any(|n| {
            n.is_element() && !n.has_tag_name("Page")
                || n.is_text() && !n.text().unwrap_or_default().trim().is_empty()
        })
    {
        return None;
    }
    let mut seen = vec![false; images.len()];
    let mut cover = None;
    for page in root.descendants().filter(|n| n.has_tag_name("Page")) {
        if page.parent() != Some(list) || page.tag_name().namespace().is_some()
            || page.has_children() || page.attributes().any(|a| a.namespace().is_some())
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
            } else if kind.is_empty() || !kind.bytes().all(|c| c.is_ascii_alphabetic())
                || kind.eq_ignore_ascii_case("FrontCover")
            {
                return None;
            }
        }
    }
    let index = cover?;
    // Image numbers exclude non-image members and precede any tall-page split.
    // If ZIP and natural image order disagree here, keep the filename fallback.
    let member = images[index].index;
    (images.iter().filter(|p| p.index < member).count() == index).then_some(index)
}

// ComicInfo is optional. Read bounded scalar fields and a local page hint.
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
    Some(ComicInfo {
        title: field("Title"),
        author: field("Writer").or_else(|| field("Author")),
        right_to_left,
        front_cover: front_cover(root, images),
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
    room_for_two: bool,
) -> Result<(EncodedPage, Option<EncodedPage>), String> {
    let archive = matches!(&input, PageInput::Archive(_));
    let clockwise = match &input {
        PageInput::Scan(_, turns) if *turns > 3 => return Err(INVALID.into()),
        PageInput::Scan(_, turns) => *turns,
        _ => 0,
    };
    let normalize = |mut image: DynamicImage| {
        let (width, height) = (image.width(), image.height());
        if !cover::page_dimensions(width, height) || u64::from(width) * u64::from(height) > pixels {
            return Err(ImageFailure::Limit);
        }
        if height <= 4096 {
            match clockwise {
                1 => image.apply_orientation(Orientation::Rotate90),
                2 => image.apply_orientation(Orientation::Rotate180),
                3 => image.apply_orientation(Orientation::Rotate270),
                _ => {}
            }
            return Ok((encode(image.into_rgba8(), bytes)?, None));
        }
        if !archive || !room_for_two {
            return Err(ImageFailure::Limit);
        }
        // Split row-major pixels once. The top half reuses the original
        // allocation and is dropped before we encode the remaining rows.
        let rows = height.div_ceil(2);
        let mut top = image.into_rgba8().into_raw();
        let bottom = top.split_off(width as usize * rows as usize * 4);
        let top = RgbaImage::from_raw(width, rows, top).ok_or(ImageFailure::Invalid)?;
        let first = encode(top, bytes)?;
        let left = bytes.checked_sub(first.0.png.len()).ok_or(ImageFailure::Limit)?;
        let bottom = RgbaImage::from_raw(width, height - rows, bottom).ok_or(ImageFailure::Invalid)?;
        Ok((first, Some(encode(bottom, left)?)))
    };
    match input {
        PageInput::Archive(raw) => cover::with_archive_page(raw, normalize),
        PageInput::Scan(ScanRaster::Pixels(image), _) => cover::with_scan_pixels(image, normalize),
        PageInput::Source(raw) | PageInput::Scan(ScanRaster::Jpeg(raw), _)
            if raw.len() > cover::MAX_RASTER_BYTES => Err(ImageFailure::Limit),
        PageInput::Source(raw) => cover::with_artwork(raw, normalize),
        PageInput::Scan(ScanRaster::Jpeg(raw), _) => {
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
    parse_import_with_details(bytes, title).map(|(book, pages, _, _)| (book, pages))
}

pub(in crate::data) fn parse_import_with_details(
    bytes: &[u8],
    title: String,
) -> Result<(Manuscript, ImportedPages, bool, ImportedBookDetails), String> {
    let mut archive = Archive::open(bytes)?;
    let info = match archive.info {
        Some(index) => metadata(&archive.read(index)?, &archive.pages).unwrap_or_default(),
        None => ComicInfo::default(),
    };
    let title = info.title.or_else(|| label(&title)).ok_or(INVALID)?;
    let author = info.author.unwrap_or_default();
    let mut book = PictureBook::new(title, author, archive.remaining)?;
    let cover_index = info.front_cover
        .or_else(|| archive.pages.iter().position(|page| page.cover()))
        .unwrap_or(0);

    for index in 0..archive.pages.len() {
        let member = archive.pages[index].index;
        let raw = archive.read(member)?;
        let new_group = index > 0 && archive.pages[index].folder() != archive.pages[index - 1].folder();
        book.archive_page(&raw, new_group, index == cover_index)?;
    }
    let (book, pages) = book.finish()?;
    Ok((book, pages, info.right_to_left, info.details))
}
