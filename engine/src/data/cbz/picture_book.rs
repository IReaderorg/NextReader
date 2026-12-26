//! Sequential storage for in-memory illustrated publications. The caller
//! supplies each selected segment exactly once, in reading order.
use super::{EncodedPage, INVALID, LIMIT, PageInput, ScanRaster, decode};
use crate::data::{
    backup::{MAX_ARCHIVE_IMAGES, MAX_ARCHIVE_PIXELS},
    cover,
    epub::{self, ImportedPages},
    wasm_sources::parts::{MAX_ALT, MAX_IMAGES, MAX_PARTS, MAX_PIXELS, MAX_STORED},
};
use crate::domain::{Chapter, Illustrations, Manuscript, digest_with_illustrations, linked};
use std::collections::BTreeMap;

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
        let remaining = budget
            .min(epub::MAX_EXPANDED)
            .checked_sub(title.len() + author.len())
            .ok_or(LIMIT)?;
        Ok(Self {
            book: Manuscript {
                title,
                author,
                chapters: Vec::new(),
                cover: None,
            },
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
        let mut separator = if self.pending.text.is_empty() {
            ""
        } else {
            "\n\n"
        };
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
        self.push(
            PageInput::Scan(raster, clockwise),
            None,
            new_group,
            is_cover,
        )
    }

    fn push(
        &mut self,
        input: PageInput<'_>,
        alt: Option<String>,
        new_group: bool,
        is_cover: bool,
    ) -> Result<(), String> {
        if self.image_count >= MAX_ARCHIVE_IMAGES
            || self.pixels == 0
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
        let (first, rest) = decode(
            input,
            remaining + reserved,
            self.pixels,
            MAX_ARCHIVE_IMAGES - self.image_count,
        )?;
        // Charge the archive member's reservation just once across its tiles.
        let stored = first.0.png.len() + rest.iter().map(|(page, _)| page.png.len()).sum::<usize>();
        let mut remaining = remaining
            .checked_sub(stored.saturating_sub(reserved))
            .ok_or(LIMIT)?;
        let thumbnail = if is_cover {
            let data = cover::thumbnail(&first.0.png).map_err(|_| INVALID)?;
            remaining = remaining.checked_sub(data.len()).ok_or(LIMIT)?;
            Some(data)
        } else {
            None
        };
        self.append(first, alt, new_group)?;
        for tile in rest {
            self.append(tile, None, false)?;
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
        if new_group
            || self.pending.parts >= MAX_PARTS
            || self.pending.images.len() >= MAX_IMAGES
            || self.pending.bytes + bytes > MAX_STORED
            || self.pending.pixels + pixels > MAX_PIXELS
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
        self.book.chapters.push(Chapter {
            title: String::new(),
            text: pending.text,
        });
        if !pending.images.is_empty() {
            self.pages.insert(index as u32, pending.images);
        }
        Ok(())
    }

    pub(super) fn image_count(&self) -> usize {
        self.image_count
    }

    pub(in crate::data) fn finish(self) -> Result<(Manuscript, ImportedPages), String> {
        let ready = self.complete()?;
        Ok((ready.book, ready.pages))
    }

    fn complete(mut self) -> Result<Self, String> {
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
                let range = page_range(first, last);
                first = last + 1;
                range
            } else {
                (index + 1).to_string()
            };
            self.remaining = self.remaining.checked_sub(heading.len()).ok_or(LIMIT)?;
            chapter.title = heading;
        }
        Ok(self)
    }

    /// ComicInfo can split existing folder and budget groups, never combine
    /// them. Page positions here already account for strips split on import.
    pub(super) fn finish_comic(
        self,
        mut bookmarks: BTreeMap<usize, String>,
        legacy: Option<&mut Option<[u8; 32]>>,
    ) -> Result<(Manuscript, ImportedPages), String> {
        if bookmarks.is_empty() {
            return self.finish();
        }
        let ready = self.complete()?;
        let mut book = ready.book;
        let pages = ready.pages;
        let total = ready.image_count;
        let mut start = 0;
        for group in pages.values() {
            // Unmarked prefixes retain a page-range heading. None of the
            // original storage boundaries can disappear in the new outline.
            bookmarks.entry(start).or_default();
            start += group.len();
        }
        if start != total
            || bookmarks.len() > epub::MAX_CHAPTERS
            || bookmarks.last_key_value().is_some_and(|(&i, _)| i >= total)
        {
            return Ok((book, pages));
        }
        let original = book.chapters.iter().map(|c| c.title.len()).sum::<usize>();
        let mut budget = ready.remaining + original;
        let mut sections = Vec::with_capacity(bookmarks.len());
        let mut starts = bookmarks.into_iter().peekable();
        while let Some((first, name)) = starts.next() {
            let end = starts.peek().map_or(total, |(position, _)| *position);
            let name = if name.is_empty() {
                page_range(first + 1, end)
            } else {
                name
            };
            let Some(left) = budget.checked_sub(name.len()) else {
                // Metadata is optional. A large outline cannot invalidate the comic.
                return Ok((book, pages));
            };
            budget = left;
            sections.push((name, end - first));
        }

        if let Some(legacy) = legacy {
            // Reuse pixel digests computed during the first and only decode.
            // Reimport of an existing book must not renumber saved chapters.
            let mut images = Illustrations::default();
            for (&ordinal, group) in &pages {
                for (page, pixels) in group {
                    images.record(
                        ordinal,
                        page.sequence,
                        page.text_offset,
                        page.alt.as_deref(),
                        *pixels,
                    )?;
                }
            }
            *legacy = Some(digest_with_illustrations(
                &book.title,
                &book.author,
                book.chapters
                    .iter()
                    .map(|c| (c.title.as_str(), c.text.as_str())),
                images,
            )?);
        }

        let mut tiles = pages.into_values().flatten();
        let mut grouped = ImportedPages::new();
        book.chapters.clear();
        for (index, (title, count)) in sections.into_iter().enumerate() {
            let mut group = Vec::with_capacity(count);
            for sequence in 0..count {
                let (mut page, digest) = tiles.next().ok_or(INVALID)?;
                page.sequence = sequence as u32;
                group.push((page, digest));
            }
            grouped.insert(index as u32, group);
            book.chapters.push(Chapter {
                title,
                text: String::new(),
            });
        }
        Ok((book, grouped))
    }
}

fn page_range(first: usize, last: usize) -> String {
    if first == last {
        first.to_string()
    } else {
        format!("{first}–{last}")
    }
}
