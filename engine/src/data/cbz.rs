//! Import a comic into the ordinary local illustrated-book transaction.
//! The sole persisted image representation is a bounded still PNG. Archive
//! paths, ancillary records and image metadata never become reader content.
use super::{
    cover::{self, ImageFailure},
    epub::{self, ImportedPages},
    wasm_sources::parts::{ChapterImage, local_pixels},
};
use crate::domain::Manuscript;
use archive::Archive;
use roxmltree::{Document, ParsingOptions};

mod archive;
mod picture_book;

pub(in crate::data) use picture_book::PictureBook;

const INVALID: &str = "import.cbzInvalid";
const LIMIT: &str = "import.cbzLimit";
const UNSUPPORTED: &str = "import.cbzUnsupported";

fn label(value: &str) -> Option<String> {
    let value = value.trim();
    (!value.is_empty() && value.len() <= epub::MAX_HEADING && !value.chars().any(char::is_control))
        .then(|| value.to_owned())
}

// ComicInfo is optional. Only bounded plain-text fields directly under the
// root are considered. No XML entities, external references or URLs are loaded.
fn metadata(bytes: &[u8]) -> Option<(Option<String>, Option<String>)> {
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
    Some((field("Title"), field("Writer").or_else(|| field("Author"))))
}

fn decode(
    raw: &[u8],
    bytes: usize,
    pixels: u64,
) -> Result<(ChapterImage, [u8; 32]), String> {
    cover::with_artwork(raw, |image| {
        let (width, height) = (image.width(), image.height());
        if u64::from(width) * u64::from(height) > pixels {
            return Err(ImageFailure::Limit);
        }
        let rgba = image.into_rgba8();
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
    }).map_err(|error| match error {
        ImageFailure::Limit => LIMIT.to_owned(),
        _ => INVALID.to_owned(),
    })
}

pub(in crate::data) fn parse_import(
    bytes: &[u8],
    title: String,
) -> Result<(Manuscript, ImportedPages), String> {
    let mut archive = Archive::open(bytes)?;
    let (info_title, author) = match archive.info {
        Some(index) => metadata(&archive.read(index)?).unwrap_or_default(),
        None => (None, None),
    };
    let title = info_title.or_else(|| label(&title)).ok_or(INVALID)?;
    let author = author.unwrap_or_default();
    let mut book = PictureBook::new(title, author, archive.remaining)?;
    let cover_index = archive.pages.iter().position(|page| page.cover()).unwrap_or(0);

    for index in 0..archive.pages.len() {
        let member = archive.pages[index].index;
        let raw = archive.read(member)?;
        let new_group = index > 0 && archive.pages[index].folder() != archive.pages[index - 1].folder();
        book.archive_page(&raw, new_group, index == cover_index)?;
    }
    book.finish()
}
