//! Static remote covers must pass a bounded raster decode. Existing imported
//! EPUB covers retain their original media support and file size ceiling.
use super::sqlite::{by_digest, db_error};
use crate::domain::{BookSummary, linked::parse_url};
use image::{
    DynamicImage, ImageDecoder, Limits,
    codecs::{jpeg::JpegDecoder, png::PngDecoder},
};
use rusqlite::{Connection, params};
use std::{io::Cursor, sync::Mutex};

const MIB: usize = 1024 * 1024;
pub(super) const MAX_COVER: usize = 8 * MIB;
const LINKED_TOTAL: usize = 128 * MIB;
const MAX_DECODED: u64 = 16 * 1024 * 1024;
const INVALID: &str = "Choose a valid still PNG or JPEG cover.";
const LIMIT: &str = "This cover exceeds the image limits.";
// Concurrent requests must not multiply peak image decoding allocations.
static DECODE: Mutex<()> = Mutex::new(());

// Only expose raster data, never executable SVG or arbitrary manifest bytes.
pub(super) fn cover_media(bytes: &[u8]) -> Option<(&'static str, &'static str)> {
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some(("png", "image/png"))
    } else if bytes.starts_with(&[0xff, 0xd8, 0xff]) {
        Some(("jpg", "image/jpeg"))
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        Some(("gif", "image/gif"))
    } else {
        None
    }
}

fn decode(mut decoder: impl ImageDecoder, mut limits: Limits) -> Result<DynamicImage, String> {
    let (width, height) = decoder.dimensions();
    limits.check_dimensions(width, height).map_err(|_| LIMIT)?;
    let pixels = u64::from(width) * u64::from(height);
    // Budget the RGBA display surface as well as the native decoder output.
    if pixels == 0 || pixels > MAX_DECODED / 4 || decoder.total_bytes() > MAX_DECODED {
        return Err(LIMIT.into());
    }
    limits.reserve(decoder.total_bytes()).map_err(|_| LIMIT)?;
    decoder.set_limits(limits).map_err(|_| LIMIT)?;
    DynamicImage::from_decoder(decoder).map_err(|_| INVALID.into())
}

pub(super) fn validate_remote(bytes: &[u8]) -> Result<(), String> {
    with_image(bytes, |_| Ok(()))
}

/// Re-encode only a bounded thumbnail before showing remote data in a list.
/// No source metadata, animation or full-size pixels cross back to the UI.
pub(crate) fn thumbnail(bytes: &[u8]) -> Result<Vec<u8>, String> {
    with_image(bytes, |image| {
        let reduced = if image.width() > 360 || image.height() > 540 {
            image.thumbnail(360, 540)
        } else {
            image
        };
        let mut encoded = Cursor::new(Vec::new());
        let rgba = DynamicImage::ImageRgba8(reduced.into_rgba8());
        rgba.write_to(&mut encoded, image::ImageFormat::Png)
            .map_err(|_| INVALID)?;
        Ok(encoded.into_inner())
    })
}

pub(super) fn with_image<T>(
    bytes: &[u8],
    consume: impl FnOnce(DynamicImage) -> Result<T, String>,
) -> Result<T, String> {
    if bytes.is_empty() || bytes.len() > 4 * MIB {
        return Err("Choose a cover up to 4 MiB.".into());
    }
    let _guard = DECODE
        .lock()
        .map_err(|_| "The cover decoder is unavailable.")?;
    let mut limits = Limits::default();
    limits.max_image_width = Some(4096);
    limits.max_image_height = Some(4096);
    limits.max_alloc = Some(MAX_DECODED * 2);
    let input = Cursor::new(bytes);
    let image = match cover_media(bytes) {
        Some(("jpg", _)) if bytes.ends_with(&[0xff, 0xd9]) => {
            decode(JpegDecoder::new(input).map_err(|_| INVALID)?, limits)
        }
        Some(("png", _)) if bytes.ends_with(b"\0\0\0\0IEND\xaeB\x60\x82") => {
            let decoder = PngDecoder::with_limits(input, limits.clone()).map_err(|_| INVALID)?;
            if decoder.is_apng().map_err(|_| INVALID)? {
                return Err(INVALID.into());
            }
            decode(decoder, limits)
        }
        _ => Err(INVALID.into()),
    }?;
    consume(image)
}

fn reserve_space(conn: &Connection, id: u32, len: usize) -> Result<(), String> {
    // Include covers retained after an undo. A replacement counts only once.
    let other: i64 = conn
        .query_row(
            "SELECT coalesce(sum(length(cover)),0) FROM books
        WHERE id<>? AND (link_revision>0 OR id IN(SELECT book_id FROM linked_books))",
            [id],
            |r| r.get(0),
        )
        .map_err(db_error)?;
    if other > LINKED_TOTAL.saturating_sub(len) as i64 || len > LINKED_TOTAL {
        return Err("Linked covers exceed 128 MiB in total.".into());
    }

    Ok(())
}

pub(super) fn save(
    conn: &Connection,
    id: u32,
    url: &str,
    bytes: &[u8],
) -> Result<BookSummary, String> {
    let (book_url, digest): (String, Vec<u8>) = conn
        .query_row(
            "SELECT book_url,digest FROM linked_books JOIN books ON id=book_id WHERE id=?",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .map_err(db_error)?;
    if parse_url(&book_url)?.origin() != parse_url(url)?.origin() {
        return Err("The cover must come from the selected source.".into());
    }
    reserve_space(conn, id, bytes.len())?;
    conn.execute("UPDATE books SET cover=? WHERE id=?", params![bytes, id])
        .map_err(db_error)?;
    by_digest(conn, &digest).map_err(db_error)
}

#[cfg(test)]
mod tests {
    use super::{Connection, LINKED_TOTAL, reserve_space};

    #[test]
    fn storage_budget_includes_detached_covers_and_excludes_local_imports_and_the_replaced_image() {
        let conn = Connection::open_in_memory().expect("memory");
        conn.execute_batch("CREATE TABLE books(id INTEGER PRIMARY KEY,cover BLOB,link_revision INTEGER);
            CREATE TABLE linked_books(book_id INTEGER PRIMARY KEY);
            INSERT INTO books VALUES(1,zeroblob(12),0),(2,zeroblob(7),0),(3,zeroblob(4),2),(4,zeroblob(30),0);
            INSERT INTO linked_books VALUES(1),(2);").expect("covers");
        assert!(reserve_space(&conn, 1, LINKED_TOTAL - 11).is_ok());
        assert!(reserve_space(&conn, 1, LINKED_TOTAL - 10).is_err());
    }
}
