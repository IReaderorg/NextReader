//! Sequential storage for in-memory illustrated publications. The caller
//! supplies each selected segment exactly once, in reading order.
use super::{EncodedPage, INVALID, LIMIT, PageInput, ScanRaster, decode};
use crate::data::{
    backup::{MAX_ARCHIVE_IMAGES, MAX_ARCHIVE_PIXELS},
    cover,
    epub::{self, ImportedPages},
    wasm_sources::parts::{MAX_ALT, MAX_IMAGES, MAX_PARTS, MAX_PIXELS, MAX_STORED},
};
use crate::domain::{Chapter, Manuscript, linked};

#[derive(Default)]
struct Pending {
    text: String,
    images: Vec<EncodedPage>,
    parts: usize,
    bytes: usize,
    pixels: u64,
}

pub(in crate::data) struct PictureBook {
    book: Manuscript,
    pages: ImportedPages,
    pending: Pending,
    remaining: usize,
    pixels: u64,
    image_count: usize,
}

impl PictureBook {
    pub(in crate::data) fn new(
        title: String,
        author: String,
        budget: usize,
    ) -> Result<Self, String> {
        if !linked::valid_title(&title) || !linked::valid_author(&author) {
            return Err(INVALID.into());
        }
        let remaining = budget.min(epub::MAX_EXPANDED)
            .checked_sub(title.len() + author.len()).ok_or(LIMIT)?;
        Ok(Self {
            book: Manuscript { title, author, chapters: Vec::new(), cover: None },
            pages: ImportedPages::new(),
            pending: Pending::default(),
            remaining,
            pixels: MAX_ARCHIVE_PIXELS,
            image_count: 0,
        })
    }

    /// Append a literal paragraph. A separator following an illustration
    /// belongs to the suffix, matching the existing source chapter assembler.
    pub(in crate::data) fn text(&mut self, text: &str) -> Result<(), String> {
        if text.len() > epub::MAX_CHAPTER {
            return Err(LIMIT.into());
        }
        let text = text.trim();
        if text.is_empty() {
            return Ok(());
        }
        linked::validate_text(text).map_err(|_| INVALID)?;
        let mut separator = if self.pending.text.is_empty() { "" } else { "\n\n" };
        let added = separator.len() + text.len();
        if self.pending.parts >= MAX_PARTS
            || self.pending.bytes + added > MAX_STORED
            || self.pending.text.len() + added > epub::MAX_CHAPTER
        {
            self.flush()?;
            separator = "";
        }
        let bytes = separator.len() + text.len();
        self.remaining = self.remaining.checked_sub(bytes).ok_or(LIMIT)?;
        self.pending.bytes += bytes;
        self.pending.parts += 1;
        self.pending.text.push_str(separator);
        self.pending.text.push_str(text);
        Ok(())
    }

    /// Source importers budget the original transfer separately. Charge all
    /// normalized image bytes against this publication's storage allowance.
    pub(in crate::data) fn page(
        &mut self,
        raw: &[u8],
        alt: Option<String>,
        new_group: bool,
        is_cover: bool,
    ) -> Result<(), String> {
        self.push(PageInput::Source(raw), alt, new_group, is_cover)
    }

    /// Archive::open already charged each expanded member, including pages.
    /// Only this local archive path can credit the original length.
    pub(super) fn archive_page(
        &mut self,
        raw: &[u8],
        new_group: bool,
        is_cover: bool,
    ) -> Result<(), String> {
        self.push(PageInput::Archive(raw), None, new_group, is_cover)
    }

    /// The PDF importer supplies one validated scan and its clockwise
    /// quarter turns. Scans are charged their full normalized storage size.
    pub(in crate::data) fn scan_page(
        &mut self,
        raster: ScanRaster<'_>,
        clockwise: u8,
        new_group: bool,
        is_cover: bool,
    ) -> Result<(), String> {
        self.push(PageInput::Scan(raster, clockwise), None, new_group, is_cover)
    }

    fn push(
        &mut self,
        input: PageInput<'_>,
        alt: Option<String>,
        new_group: bool,
        is_cover: bool,
    ) -> Result<(), String> {
        if self.image_count >= MAX_ARCHIVE_IMAGES || self.pixels == 0
            || alt.as_ref().is_some_and(|s| s.len() > MAX_ALT)
        {
            return Err(LIMIT.into());
        }
        if is_cover && self.book.cover.is_some() || alt.as_ref().is_some_and(|s| s.contains('\0')) {
            return Err(INVALID.into());
        }
        // Never store temporary fetch URLs masquerading as alternative text.
        let alt = alt.filter(|s| !s.trim().is_empty() && !s.contains("://"));
        let alt_len = alt.as_ref().map_or(0, String::len);
        let remaining = self.remaining.checked_sub(alt_len).ok_or(LIMIT)?;
        let reserved = match &input {
            PageInput::Archive(raw) => raw.len(),
            _ => 0,
        };
        let (first, second) = decode(
            input,
            remaining + reserved,
            self.pixels,
            self.image_count + 2 <= MAX_ARCHIVE_IMAGES,
        )?;
        // The archive reservation belongs to the whole member, even if its
        // normalized pixels occupy two separate reader pages.
        let stored = first.0.png.len() + second.as_ref().map_or(0, |(page, _)| page.png.len());
        let mut remaining = remaining.checked_sub(stored.saturating_sub(reserved)).ok_or(LIMIT)?;
        let thumbnail = if is_cover {
            let data = cover::thumbnail(&first.0.png).map_err(|_| INVALID)?;
            remaining = remaining.checked_sub(data.len()).ok_or(LIMIT)?;
            Some(data)
        } else {
            None
        };
        self.append(first, alt, new_group)?;
        if let Some(bottom) = second {
            self.append(bottom, None, false)?;
        }
        self.remaining = remaining;
        if let Some(data) = thumbnail {
            self.book.cover = Some(data);
        }
        Ok(())
    }

    fn append(
        &mut self,
        (mut page, identity): EncodedPage,
        alt: Option<String>,
        new_group: bool,
    ) -> Result<(), String> {
        let bytes = page.png.len() + alt.as_ref().map_or(0, String::len);
        let pixels = u64::from(page.width) * u64::from(page.height);
        if new_group || self.pending.parts >= MAX_PARTS || self.pending.images.len() >= MAX_IMAGES
            || self.pending.bytes + bytes > MAX_STORED || self.pending.pixels + pixels > MAX_PIXELS
        {
            self.flush()?;
        }
        // SQLite, restore and EPUB use original UTF-8 byte positions. The
        // reader maps these monotonic boundaries to UTF-16 in one pass.
        page.sequence = self.pending.images.len() as u32;
        page.text_offset = self.pending.text.len() as u32;
        page.alt = alt;
        self.pending.images.push((page, identity));
        self.pending.parts += 1;
        self.pending.bytes += bytes;
        self.pending.pixels += pixels;
        self.image_count += 1;
        self.pixels -= pixels;
        Ok(())
    }

    fn flush(&mut self) -> Result<(), String> {
        if self.pending.parts == 0 {
            return Ok(());
        }
        let index = self.book.chapters.len();
        if index >= epub::MAX_CHAPTERS {
            return Err(LIMIT.into());
        }
        let pending = std::mem::take(&mut self.pending);
        self.book.chapters.push(Chapter { title: String::new(), text: pending.text });
        if !pending.images.is_empty() {
            self.pages.insert(index as u32, pending.images);
        }
        Ok(())
    }

    pub(in crate::data) fn finish(mut self) -> Result<(Manuscript, ImportedPages), String> {
        self.flush()?;
        let count = self.book.chapters.len();
        if count == 0 {
            return Err(INVALID.into());
        }
        let pictures_only = self.book.chapters.iter().all(|c| c.text.is_empty());
        let mut first = 1;
        for (index, chapter) in self.book.chapters.iter_mut().enumerate() {
            let heading = if count == 1 {
                self.book.title.clone()
            } else if pictures_only {
                let pages = self.pages.get(&(index as u32)).ok_or(INVALID)?;
                let last = first + pages.len() - 1;
                let range = if first == last {
                    first.to_string()
                } else {
                    format!("{first}–{last}")
                };
                first = last + 1;
                range
            } else {
                (index + 1).to_string()
            };
            self.remaining = self.remaining.checked_sub(heading.len()).ok_or(LIMIT)?;
            chapter.title = heading;
        }
        Ok((self.book, self.pages))
    }
}
