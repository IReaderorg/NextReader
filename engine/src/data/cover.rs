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

#[derive(Clone, Copy)]
pub(super) enum ImageFailure {
    Input,
    Limit,
    Invalid,
    Unavailable,
}

impl ImageFailure {
    fn cover(self) -> String {
        match self {
            Self::Input => "Choose a cover up to 4 MiB.",
            Self::Limit => LIMIT,
            Self::Invalid => INVALID,
            Self::Unavailable => "The cover decoder is unavailable.",
        }
        .into()
    }
}

fn decode(
    mut decoder: impl ImageDecoder,
    mut limits: Limits,
    orient: bool,
) -> Result<DynamicImage, ImageFailure> {
    use ImageFailure::{Invalid, Limit};
    let (width, height) = decoder.dimensions();
    limits.check_dimensions(width, height).map_err(|_| Limit)?;
    let pixels = u64::from(width) * u64::from(height);
    // Budget the RGBA display surface as well as the native decoder output.
    if pixels == 0 || pixels > MAX_DECODED / 4 || decoder.total_bytes() > MAX_DECODED {
        return Err(Limit);
    }
    limits.reserve(decoder.total_bytes()).map_err(|_| Limit)?;
    decoder.set_limits(limits).map_err(|_| Limit)?;
    let rotation = if orient {
        Some(decoder.orientation().map_err(|_| Invalid)?)
    } else {
        None
    };
    let mut image = DynamicImage::from_decoder(decoder).map_err(|_| Invalid)?;
    if let Some(rotation) = rotation {
        image.apply_orientation(rotation);
    }
    Ok(image)
}

pub(super) fn validate_remote(bytes: &[u8]) -> Result<(), String> {
    with_image(bytes, |_| Ok(()))
}

/// Derive one local accent from a bounded grid. Ignore transparent pixels
/// and near-neutral paper so a white border cannot dominate the artwork.
pub fn accent(db: &str, id: u32) -> Result<Option<u32>, String> {
    use crate::domain::LibraryRepository;
    use image::GenericImageView;

    let Some(bytes) = super::sqlite::SqliteLibrary::open(db)?.cover(id)? else {
        return Ok(None);
    };
    with_image(&bytes, |image| {
        let mut bins = [(0_u32, 0_u32, 0_u32, 0_u32); 512];
        let (w, h) = image.dimensions();
        let cols = w.min(40);
        let rows = h.min(40);
        for y in 0..rows {
            for x in 0..cols {
                let px = (2 * x + 1) * w / (2 * cols);
                let py = (2 * y + 1) * h / (2 * rows);
                let [r, g, b, a] = image.get_pixel(px, py).0.map(u32::from);
                let chroma = r.max(g).max(b) - r.min(g).min(b);
                if a < 128 || chroma < 18 {
                    continue;
                }
                let bucket = ((r >> 5) << 6) | ((g >> 5) << 3) | (b >> 5);
                let (score, red, green, blue) = &mut bins[bucket as usize];
                *score += chroma;
                *red += chroma * r;
                *green += chroma * g;
                *blue += chroma * b;
            }
        }
        Ok(bins
            .into_iter()
            .filter(|bin| bin.0 > 0)
            .max_by_key(|bin| bin.0)
            .map(|(weight, r, g, b)| {
                0xff00_0000 | ((r / weight) << 16) | ((g / weight) << 8) | (b / weight)
            }))
    })
}

/// A display copy of existing local artwork. Avoid a second decode for
/// compact files, animation and formats only the platform can handle.
/// Never replace the original in storage or export it as a preview.
pub(crate) fn shelf_preview(bytes: Vec<u8>, max_width: u32) -> Vec<u8> {
    let width = max_width.clamp(128, 512);
    let height = width * 3 / 2;
    let budget = (width * height) as usize * 4 + 8192;
    if bytes.len() <= budget
        || bytes.len() > MAX_COVER
        || !matches!(cover_media(&bytes), Some(("jpg" | "png", _)))
    {
        return bytes;
    }
    // Only keep the extra encode if it at least halves the transfer. Reuse
    // the serialized artwork decoder and its orientation and pixel limits.
    let reduced = with_artwork(&bytes, |image| {
        if image.width() <= width && image.height() <= height {
            return Err(ImageFailure::Input);
        }
        let scaled = image.thumbnail(width, height);
        bounded_png(scaled.into_rgba8(), budget.min(bytes.len() / 2))
    });
    reduced.unwrap_or(bytes)
}

/// Re-encode only a bounded thumbnail before showing remote data in a list.
/// No source metadata, animation or full-size pixels cross back to the UI.
pub(crate) fn thumbnail(bytes: &[u8]) -> Result<Vec<u8>, String> {
    with_raster(bytes, false, thumbnail_png).map_err(ImageFailure::cover)
}

fn thumbnail_png(image: DynamicImage) -> Result<Vec<u8>, ImageFailure> {
    let reduced = if image.width() > 360 || image.height() > 540 {
        image.thumbnail(360, 540)
    } else {
        image
    };
    bounded_png(reduced.into_rgba8(), MAX_RASTER_BYTES)
}

/// Source artwork can use more formats than the library. Decode one still
/// under the shared budget. Only JPEG and static PNG can be stored as-is.
pub(super) fn source_cover(bytes: Vec<u8>, preview: bool) -> Result<Vec<u8>, String> {
    use ImageFailure::{Invalid, Limit, Unavailable};
    if bytes.len() > MAX_RASTER_BYTES {
        return Err(Limit.cover());
    }
    if !omnira_source_host::http::is_cover_image(&bytes) {
        return Err(Invalid.cover());
    }
    let _guard = DECODE.lock().map_err(|_| Unavailable.cover())?;
    let limits = raster_limits(4096);
    let (image, keep) = if matches!(cover_media(&bytes), Some(("png" | "jpg", _))) {
        decode_standard(&bytes, limits, true).map_err(ImageFailure::cover)?
    } else {
        let mut reader = image::ImageReader::new(Cursor::new(&bytes))
            .with_guessed_format()
            .map_err(|_| Invalid.cover())?;
        reader.limits(limits.clone());
        let decoder = reader.into_decoder().map_err(|_| Invalid.cover())?;
        (
            decode(decoder, limits, true).map_err(ImageFailure::cover)?,
            false,
        )
    };
    if preview {
        thumbnail_png(image).map_err(ImageFailure::cover)
    } else if keep {
        Ok(bytes)
    } else {
        bounded_png(image.into_rgba8(), MAX_RASTER_BYTES).map_err(ImageFailure::cover)
    }
}

pub(super) const MAX_RASTER_BYTES: usize = 4 * MIB;

/// Keep legacy cover validation and illustrated pages unrotated. Callers
/// can still return their own errors from the pixel consumer.
pub(super) fn with_image<T>(
    bytes: &[u8],
    consume: impl FnOnce(DynamicImage) -> Result<T, String>,
) -> Result<T, String> {
    with_raster(bytes, false, |image| Ok(consume(image))).map_err(ImageFailure::cover)?
}

/// Keep one decode budget through orientation, resizing and encoding.
pub(super) fn with_raster<T>(
    bytes: &[u8],
    orient: bool,
    consume: impl FnOnce(DynamicImage) -> Result<T, ImageFailure>,
) -> Result<T, ImageFailure> {
    raster(bytes, orient, false, 4096, consume)
}

// Accept still WebP for artwork without expanding EPUB or wallpaper formats.
pub(super) fn with_artwork<T>(
    bytes: &[u8],
    consume: impl FnOnce(DynamicImage) -> Result<T, ImageFailure>,
) -> Result<T, ImageFailure> {
    raster(bytes, true, true, 4096, consume)
}

// A local archive can store up to four tiles per still. Remote images
// remain subject to the smaller limit for a single viewer surface.
const ARCHIVE_HEIGHT: u32 = 4 * 4096;
pub(super) fn with_archive_page<T>(
    bytes: &[u8],
    consume: impl FnOnce(DynamicImage) -> Result<T, ImageFailure>,
) -> Result<T, ImageFailure> {
    if bytes.len() > MAX_RASTER_BYTES {
        return Err(ImageFailure::Limit);
    }
    raster(bytes, true, true, ARCHIVE_HEIGHT, consume)
}

/// PDF samples are already unpacked. Rotation, RGBA conversion and PNG
/// encoding still share the same allocation gate as compressed pictures.
pub(super) fn with_scan_pixels<T>(
    image: DynamicImage,
    consume: impl FnOnce(DynamicImage) -> Result<T, ImageFailure>,
) -> Result<T, ImageFailure> {
    let (width, height) = (image.width(), image.height());
    if height > 4096 || !page_dimensions(width, height) {
        return Err(ImageFailure::Limit);
    }
    let (channels, bytes) = match &image {
        DynamicImage::ImageRgb8(rgb) => (3, rgb.as_raw().len()),
        DynamicImage::ImageLuma8(gray) => (1, gray.as_raw().len()),
        _ => return Err(ImageFailure::Invalid),
    };
    if bytes > MAX_RASTER_BYTES {
        return Err(ImageFailure::Limit);
    }
    if bytes != width as usize * height as usize * channels {
        return Err(ImageFailure::Invalid);
    }
    let _guard = DECODE.lock().map_err(|_| ImageFailure::Unavailable)?;
    consume(image)
}

fn raster_limits(max_height: u32) -> Limits {
    let mut limits = Limits::default();
    limits.max_image_width = Some(4096);
    limits.max_image_height = Some(max_height);
    limits.max_alloc = Some(MAX_DECODED * 2);
    limits
}

fn raster<T>(
    bytes: &[u8],
    orient: bool,
    artwork: bool,
    max_height: u32,
    consume: impl FnOnce(DynamicImage) -> Result<T, ImageFailure>,
) -> Result<T, ImageFailure> {
    use ImageFailure::{Input, Invalid, Unavailable};
    if bytes.is_empty() || bytes.len() > (if artwork { 10 * MIB } else { MAX_RASTER_BYTES }) {
        return Err(Input);
    }
    let _guard = DECODE.lock().map_err(|_| Unavailable)?;
    let limits = raster_limits(max_height);
    let image = if artwork && bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        let decoder =
            image::codecs::webp::WebPDecoder::new(Cursor::new(bytes)).map_err(|_| Invalid)?;
        if decoder.has_animation() {
            return Err(Invalid);
        }
        decode(decoder, limits, orient)?
    } else {
        let (image, still) = decode_standard(bytes, limits, orient)?;
        if !still {
            return Err(Invalid);
        }
        image
    };
    consume(image)
}

// Only source covers may use the default image of an animated PNG.
fn decode_standard(
    bytes: &[u8],
    limits: Limits,
    orient: bool,
) -> Result<(DynamicImage, bool), ImageFailure> {
    use ImageFailure::{Invalid, Limit};
    let input = Cursor::new(bytes);
    match cover_media(bytes) {
        Some(("jpg", _)) if bytes.ends_with(&[0xff, 0xd9]) => decode(
            JpegDecoder::new(input).map_err(|_| Invalid)?,
            limits,
            orient,
        )
        .map(|image| (image, true)),
        Some(("png", _)) if bytes.ends_with(b"\0\0\0\0IEND\xaeB\x60\x82") => {
            let decoder = PngDecoder::with_limits(input, limits.clone()).map_err(|error| {
                if matches!(error, image::ImageError::Limits(_)) {
                    Limit
                } else {
                    Invalid
                }
            })?;
            let animated = decoder.is_apng().map_err(|_| Invalid)?;
            decode(decoder, limits, orient).map(|image| (image, !animated))
        }
        _ => Err(Invalid),
    }
}

/// Bound the encoder even for incompressible data. A small illustration
/// should not allocate an entire page buffer.
pub(super) fn bounded_png(
    rgba: image::RgbaImage,
    max_bytes: usize,
) -> Result<Vec<u8>, ImageFailure> {
    encode_png(&DynamicImage::ImageRgba8(rgba), max_bytes)
}

fn encode_png(image: &DynamicImage, max_bytes: usize) -> Result<Vec<u8>, ImageFailure> {
    let pixels = u64::from(image.width()) * u64::from(image.height());
    let estimate = usize::try_from(pixels.saturating_mul(5).saturating_add(8192))
        .map_err(|_| ImageFailure::Limit)?;
    let cap = estimate.min(MAX_RASTER_BYTES).min(max_bytes);
    if cap == 0 {
        return Err(ImageFailure::Limit);
    }
    let mut buffer = vec![0u8; cap];
    let mut out = Cursor::new(buffer.as_mut_slice());
    image
        .write_to(&mut out, image::ImageFormat::Png)
        .map_err(|_| ImageFailure::Limit)?;
    let length = out.position() as usize;
    buffer.truncate(length);
    Ok(buffer)
}

/// A narrow webtoon can be taller than a cover while still using fewer
/// pixels. The transient viewer accepts it directly. Local comics split it
/// before storage, under the same pixel and concurrent decode budgets.
pub(super) fn page_dimensions(width: u32, height: u32) -> bool {
    height <= 8192 && archive_page_dimensions(width, height)
}

pub(super) fn archive_page_dimensions(width: u32, height: u32) -> bool {
    (1..=4096).contains(&width)
        && (1..=ARCHIVE_HEIGHT).contains(&height)
        && u64::from(width) * u64::from(height) <= MAX_DECODED / 4
}

pub(super) fn reader_preview(bytes: &[u8], limit: usize) -> Result<Vec<u8>, ImageFailure> {
    if bytes.len() > limit {
        return Err(ImageFailure::Limit);
    }
    raster(bytes, true, true, 8192, |image| {
        // Keep a full-size, metadata-free still when it already fits. Color
        // photographs sometimes encode larger as PNG than the input JPEG.
        let image = match image {
            DynamicImage::ImageRgb8(_)
            | DynamicImage::ImageRgba8(_)
            | DynamicImage::ImageLuma8(_)
            | DynamicImage::ImageLumaA8(_) => image,
            other => DynamicImage::ImageRgba8(other.into_rgba8()),
        };
        let limit = limit.min(MAX_RASTER_BYTES);
        let pixels = u64::from(image.width()) * u64::from(image.height());
        let target = limit.saturating_sub(8192) as u64 / 5;
        match encode_png(&image, limit) {
            Err(ImageFailure::Limit) if target > 0 && pixels > target => {
                let scale = (target as f64 / pixels as f64).sqrt();
                let dimension = |px| ((f64::from(px) * scale) as u32).max(1);
                let reduced = image.thumbnail(dimension(image.width()), dimension(image.height()));
                encode_png(&reduced, limit)
            }
            result => result,
        }
    })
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
