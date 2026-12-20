//! Portable v14 places a bounded sequence of still image records directly
//! after each owning chapter. URLs, cookies and local database IDs stay out.
use super::{BackupChapter, Frames, INVALID, LIMIT, Record, db_error};
use crate::data::{
    chapter_images, cover,
    wasm_sources::parts::{
        self, ChapterImage, MAX_ALT, MAX_IMAGES, MAX_PARTS, MAX_PIXELS, MAX_STORED,
    },
};
use crate::domain::Illustrations;
use nextreader_source_host::http::DEFAULT_MAX_COVER_BYTES;
use prost::Message;
use rusqlite::Connection;
use std::{
    collections::BTreeMap,
    io::{Read, Write},
};

pub(in crate::data) const MAX_ARCHIVE_IMAGES: usize = 4096;
pub(in crate::data) const MAX_ARCHIVE_PIXELS: u64 = 256 * 1024 * 1024;
pub(super) type Pages = BTreeMap<u32, Vec<ChapterImage>>;

#[derive(Message)]
struct ImageFrame {
    #[prost(uint32, tag = "1")]
    sequence: u32,
    #[prost(uint32, tag = "2")]
    text_offset: u32,
    #[prost(string, optional, tag = "3")]
    alt: Option<String>,
    #[prost(bytes = "vec", tag = "4")]
    png: Vec<u8>,
}

impl Record for ImageFrame {
    const MAX_BYTES: usize = DEFAULT_MAX_COVER_BYTES + MAX_ALT + 64;
}

pub(super) struct Budget {
    images: usize,
    pixels: u64,
}

impl Budget {
    pub(super) fn new() -> Self {
        Self {
            images: MAX_ARCHIVE_IMAGES,
            pixels: MAX_ARCHIVE_PIXELS,
        }
    }

    fn charge(&mut self, width: u32, height: u32) -> Result<(), String> {
        let images = self.images.checked_sub(1).ok_or(LIMIT)?;
        let pixels = self
            .pixels
            .checked_sub(u64::from(width) * u64::from(height))
            .ok_or(LIMIT)?;
        *self = Self { images, pixels };
        Ok(())
    }

    pub(super) fn any(&self) -> bool {
        self.images != MAX_ARCHIVE_IMAGES
    }

    pub(super) fn read(
        &mut self,
        input: &mut Frames<impl Read>,
        chapter: &BackupChapter,
        index: u32,
        mut local: Option<&mut Illustrations>,
    ) -> Result<Vec<ChapterImage>, String> {
        let count = chapter.image_count as usize;
        if !chapter.available || count == 0 {
            return Err(INVALID.into());
        }
        if count > MAX_IMAGES || count > self.images {
            return Err(LIMIT.into());
        }
        let mut encoded = MAX_STORED.checked_sub(chapter.body.len()).ok_or(LIMIT)?;
        let mut stored = encoded;
        let mut pixels = MAX_PIXELS;
        let mut images = Vec::<ChapterImage>::with_capacity(count);
        for _ in 0..count {
            let frame: ImageFrame = input.get()?;
            if frame.sequence as usize >= MAX_PARTS
                || !chapter.body.is_char_boundary(frame.text_offset as usize)
                || images.last().is_some_and(|p| {
                    p.sequence >= frame.sequence || p.text_offset > frame.text_offset
                })
                || frame
                    .alt
                    .as_ref()
                    .is_some_and(|s| s.trim().is_empty() || s.contains("://"))
                || !matches!(cover::cover_media(&frame.png), Some(("png", _)))
            {
                return Err(INVALID.into());
            }
            let alt = frame.alt.as_ref().map_or(0, String::len);
            if alt > MAX_ALT || frame.png.len() > DEFAULT_MAX_COVER_BYTES {
                return Err(LIMIT.into());
            }
            encoded = encoded.checked_sub(alt + frame.png.len()).ok_or(LIMIT)?;
            stored = stored.checked_sub(alt).ok_or(LIMIT)?;
            let decode_error = |error| {
                if error == parts::Failure::Limit {
                    LIMIT
                } else {
                    INVALID
                }
            };
            let available = pixels.min(self.pixels);
            let asset = if let Some(identity) = local.as_deref_mut() {
                let (asset, digest) = parts::Asset::decode_local(&frame.png, stored, available)
                    .map_err(decode_error)?;
                identity
                    .record(
                        index,
                        frame.sequence,
                        frame.text_offset,
                        frame.alt.as_deref(),
                        digest,
                    )
                    .map_err(|_| INVALID)?;
                asset
            } else {
                parts::Asset::decode(&frame.png, stored, available).map_err(decode_error)?
            };
            self.charge(asset.width, asset.height)?;
            pixels = pixels
                .checked_sub(u64::from(asset.width) * u64::from(asset.height))
                .ok_or(LIMIT)?;
            stored = stored.checked_sub(asset.png.len()).ok_or(LIMIT)?;
            // Both the incoming records and the normalized resident payload
            // must fit the shared expansion budget, even for small input PNGs.
            input.remaining = input
                .remaining
                .checked_sub(asset.png.len().saturating_sub(frame.png.len()))
                .ok_or(LIMIT)?;
            images.push(ChapterImage {
                sequence: frame.sequence,
                text_offset: frame.text_offset,
                alt: frame.alt,
                width: asset.width,
                height: asset.height,
                png: asset.png,
            });
        }
        Ok(images)
    }
}

/// Read only bounded keys up front. Ordinary libraries never run a page
/// query for each chapter. Unmatched sets or orphan pages fail the export.
pub(super) struct Writer {
    sets: BTreeMap<(i64, u32), u32>,
    remaining: Budget,
}

impl Writer {
    pub(super) fn inspect(conn: &Connection) -> Result<Self, String> {
        let mut sets = BTreeMap::new();
        let mut expected = 0u32;
        let limit = (MAX_ARCHIVE_IMAGES + 1) as u32;
        let mut query=conn.prepare(
            "SELECT book_id,ordinal,image_count FROM chapter_image_sets ORDER BY book_id,ordinal LIMIT ?"
        ).map_err(db_error)?;
        let mut rows = query.query([limit]).map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let id: i64 = row.get(0).map_err(db_error)?;
            let ordinal: u32 = row.get(1).map_err(db_error)?;
            let count: u32 = row.get(2).map_err(db_error)?;
            if !(1..=MAX_IMAGES as u32).contains(&count) {
                return Err(INVALID.into());
            }
            expected = expected
                .checked_add(count)
                .filter(|n| *n < limit)
                .ok_or(LIMIT)?;
            sets.insert((id, ordinal), count);
        }
        let actual = conn
            .query_row(
                "SELECT count(*) FROM (SELECT 1 FROM chapter_images LIMIT ?)",
                [limit],
                |r| r.get::<_, u32>(0),
            )
            .map_err(db_error)?;
        if actual != expected {
            return Err(INVALID.into());
        }
        Ok(Self {
            sets,
            remaining: Budget::new(),
        })
    }

    pub(super) fn has_sets(&self) -> bool {
        !self.sets.is_empty()
    }

    pub(super) fn write(
        &mut self,
        conn: &Connection,
        out: &mut Frames<impl Write>,
        id: i64,
        index: u32,
        chapter: &mut BackupChapter,
        mut local: Option<&mut Illustrations>,
    ) -> Result<(), String> {
        let Some(expected) = self.sets.remove(&(id, index)) else {
            return out.put(chapter);
        };
        let id = u32::try_from(id).map_err(|_| INVALID)?;
        let manifest =
            chapter_images::manifest_in(conn, id, index, &chapter.body)?.ok_or(INVALID)?;
        if !chapter.available || manifest.images.len() != expected as usize {
            return Err(INVALID.into());
        }
        chapter.image_count = expected;
        out.put(chapter)?;
        for page in manifest.images {
            self.remaining.charge(page.width, page.height)?;
            let png = chapter_images::page_in(conn, id, index, page.sequence, &manifest.revision)?;
            if let Some(identity) = local.as_deref_mut() {
                if !matches!(cover::cover_media(&png), Some(("png", _))) {
                    return Err(INVALID.into());
                }
                let digest = cover::with_image(&png, |image| {
                    if image.width() != page.width || image.height() != page.height {
                        return Err(INVALID.into());
                    }
                    Ok(parts::local_pixels(&image.into_rgba8()))
                })
                .map_err(|_| INVALID)?;
                identity
                    .record(
                        index,
                        page.sequence,
                        page.text_offset,
                        page.alt.as_deref(),
                        digest,
                    )
                    .map_err(|_| INVALID)?;
            }
            out.put(&ImageFrame {
                sequence: page.sequence,
                text_offset: page.text_offset,
                alt: page.alt,
                png,
            })?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests;
