//! Keep only compact positions and checksums in memory across the DB/ZIP
//! boundary. The app-private anonymous file is dropped on every exit path.
use super::{EXPORT_LIMIT, STORAGE};
use crate::data::{
    backup::{MAX_ARCHIVE_IMAGES, MAX_ARCHIVE_PIXELS},
    chapter_images::Location,
};
use sha2::{Digest, Sha256};
use std::{
    collections::VecDeque,
    fs::File,
    io::{Read, Seek, Write},
};

struct Entry {
    chapter: usize,
    offset: usize,
    alt_len: usize,
    png_len: usize,
    digest: [u8; 32],
}

pub(super) struct Page {
    pub offset: usize,
    pub alt: String,
    pub png: Vec<u8>,
    pub digest: [u8; 32],
}

pub(in crate::data) struct Pictures {
    file: File,
    pending: VecDeque<Entry>,
    pixels: u64,
}

fn checksum(alt: &[u8], png: &[u8]) -> [u8; 32] {
    Sha256::new()
        .chain_update(alt)
        .chain_update(png)
        .finalize()
        .into()
}

impl Pictures {
    pub(in crate::data) fn new(file: File) -> Self {
        Self {
            file,
            pending: VecDeque::new(),
            pixels: MAX_ARCHIVE_PIXELS,
        }
    }

    pub(in crate::data) fn push(
        &mut self,
        chapter: usize,
        page: &Location,
        png: &[u8],
    ) -> Result<(), String> {
        if self.pending.len() >= MAX_ARCHIVE_IMAGES {
            return Err(EXPORT_LIMIT.into());
        }
        let cost = u64::from(page.width) * u64::from(page.height);
        self.pixels = self.pixels.checked_sub(cost).ok_or(EXPORT_LIMIT)?;
        let alt = page.alt.as_deref().unwrap_or_default();
        self.file.write_all(alt.as_bytes()).map_err(|_| STORAGE)?;
        self.file.write_all(png).map_err(|_| STORAGE)?;
        self.pending.push_back(Entry {
            chapter,
            offset: page.text_offset as usize,
            alt_len: alt.len(),
            png_len: png.len(),
            digest: checksum(alt.as_bytes(), png),
        });
        Ok(())
    }

    pub(super) fn begin(&mut self, slots: usize) -> Result<(), String> {
        if self.pending.len() > slots {
            return Err(EXPORT_LIMIT.into());
        }
        self.file.rewind().map_err(|_| STORAGE.to_owned())
    }

    pub(super) fn has_page(&self, index: usize) -> bool {
        self.pending
            .front()
            .is_some_and(|entry| entry.chapter == index)
    }

    pub(super) fn finished(&self) -> bool {
        self.pending.is_empty()
    }

    pub(super) fn read(&mut self) -> Result<Page, String> {
        let entry = self.pending.pop_front().ok_or(STORAGE)?;
        let mut alt = vec![0; entry.alt_len];
        let mut png = vec![0; entry.png_len];
        self.file.read_exact(&mut alt).map_err(|_| STORAGE)?;
        self.file.read_exact(&mut png).map_err(|_| STORAGE)?;
        if checksum(&alt, &png) != entry.digest {
            return Err(STORAGE.into());
        }
        Ok(Page {
            offset: entry.offset,
            alt: String::from_utf8(alt).map_err(|_| STORAGE)?,
            png,
            digest: entry.digest,
        })
    }
}
