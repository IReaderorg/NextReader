//! Static remote covers must pass a bounded raster decode. Existing imported
//! EPUB covers retain their original media support and file size ceiling.
use super::sqlite::{by_digest, db_error};
use crate::domain::{BookSummary, linked::parse_url};
use image::{
    DynamicImage, ImageDecoder, Limits,
    codecs::{jpeg::JpegDecoder, png::PngDecoder},
};
use rusqlite::{Connection, params};
use std::{
    collections::HashSet,
    io::{Cursor, Read},
    sync::Mutex,
};
use url::Url;

const MIB: usize = 1024 * 1024;
pub(super) const MAX_COVER: usize = 8 * MIB;
const LINKED_TOTAL: usize = 128 * MIB;
const MAX_DECODED: u64 = 16 * 1024 * 1024;
// Online webtoon/manhwa strips are narrow (e.g. 760px) but up to 16,384px tall
// (~10-16 MP). Keep cover, EPUB, CBZ and PDF budgets on MAX_DECODED.
const MAX_STRIP_DECODED: u64 = 64 * 1024 * 1024;
const INVALID: &str = "Choose a valid still PNG or JPEG cover.";
const LIMIT: &str = "This cover exceeds the image limits.";
// Concurrent requests must not multiply peak image decoding allocations.
static DECODE: Mutex<()> = Mutex::new(());
static FAILED_LEGACY_COVERS: Mutex<Option<HashSet<String>>> = Mutex::new(None);
const LEGACY_COVER_UA: &str = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";

/// Normalize an IReader backup `cover_url` (`https://`, `http://`, `//cdn...`,
/// or a root-relative `/path` resolved against `book_key`) into a validated
/// public HTTPS URL.
pub(super) fn normalize_legacy_cover_url(
    cover_url: &str,
    book_key: Option<&str>,
) -> Option<String> {
    let trimmed = cover_url.trim();
    if trimmed.is_empty()
        || trimmed.len() > 4096
        || trimmed.contains('\\')
        || trimmed.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return None;
    }
    let candidate = if trimmed.starts_with("https://") {
        trimmed.to_owned()
    } else if let Some(rest) = trimmed.strip_prefix("http://") {
        format!("https://{rest}")
    } else if trimmed.starts_with("//") {
        format!("https:{trimmed}")
    } else if trimmed.starts_with('/') {
        let key = book_key?.trim();
        let base_str = if key.starts_with("https://") {
            key.to_owned()
        } else {
            let rest = key.strip_prefix("http://")?;
            format!("https://{rest}")
        };
        let base = Url::parse(&base_str).ok()?;
        base.join(trimmed).ok()?.to_string()
    } else {
        return None;
    };
    let validated = omnira_source_host::policy::validate_public_https_url(&candidate).ok()?;
    Some(validated.to_string())
}

fn is_failed_legacy_cover(url: &str) -> bool {
    FAILED_LEGACY_COVERS
        .lock()
        .ok()
        .and_then(|guard| guard.as_ref().map(|set| set.contains(url)))
        .unwrap_or(false)
}

fn mark_failed_legacy_cover(url: &str) {
    if let Ok(mut guard) = FAILED_LEGACY_COVERS.lock() {
        let set = guard.get_or_insert_with(HashSet::new);
        if set.len() >= 2048 {
            set.clear();
        }
        set.insert(url.to_owned());
    }
}

#[cfg(test)]
pub(super) fn clear_failed_legacy_covers() {
    if let Ok(mut guard) = FAILED_LEGACY_COVERS.lock() {
        *guard = None;
    }
}

fn download_legacy_cover_once(start_url: &str, with_referer: bool) -> Result<Vec<u8>, u16> {
    let mut current = start_url.to_owned();
    for _ in 0..=4 {
        let referer = if with_referer {
            Url::parse(&current)
                .ok()
                .map(|u| format!("{}/", u.origin().ascii_serialization()))
        } else {
            None
        };
        let mut headers = vec![
            ("User-Agent", LEGACY_COVER_UA),
            (
                "Accept",
                "image/avif,image/webp,image/png,image/jpeg,*/*;q=0.8",
            ),
        ];
        if let Some(ref value) = referer {
            headers.push(("Referer", value.as_str()));
        }
        let response = super::service_http::send("GET", &current, &headers, None, MAX_RASTER_BYTES)
            .map_err(|_| 0u16)?;
        match response.status {
            301 | 302 | 303 | 307 | 308 => {
                let Some(location) = response.location else {
                    return Err(response.status);
                };
                let next = if location.starts_with("http://")
                    || location.starts_with("https://")
                    || location.starts_with("//")
                {
                    normalize_legacy_cover_url(&location, None)
                } else {
                    Url::parse(&current)
                        .ok()
                        .and_then(|base| base.join(location.trim()).ok())
                        .and_then(|joined| normalize_legacy_cover_url(joined.as_str(), None))
                };
                let Some(next) = next else {
                    return Err(response.status);
                };
                current = next;
            }
            200 => {
                let mut bytes = Vec::new();
                response
                    .body
                    .take(MAX_RASTER_BYTES as u64 + 1)
                    .read_to_end(&mut bytes)
                    .map_err(|_| 0u16)?;
                if bytes.is_empty() || bytes.len() > MAX_RASTER_BYTES {
                    return Err(0);
                }
                return source_cover(bytes, false).map_err(|_| 0u16);
            }
            other => return Err(other),
        }
    }
    Err(0)
}

/// Fetch, validate, and normalize an imported IReader book's remote cover URL
/// into static PNG/JPEG bytes suitable for storing permanently in `books.cover`.
pub(super) fn fetch_legacy_cover(cover_url: &str, book_key: Option<&str>) -> Option<Vec<u8>> {
    let url = normalize_legacy_cover_url(cover_url, book_key)?;
    if is_failed_legacy_cover(&url) {
        return None;
    }
    match download_legacy_cover_once(&url, true) {
        Ok(bytes) => Some(bytes),
        Err(401 | 403) => match download_legacy_cover_once(&url, false) {
            Ok(bytes) => Some(bytes),
            Err(_) => {
                mark_failed_legacy_cover(&url);
                None
            }
        },
        Err(_) => {
            mark_failed_legacy_cover(&url);
            None
        }
    }
}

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
    decoder: impl ImageDecoder,
    limits: Limits,
    orient: bool,
) -> Result<DynamicImage, ImageFailure> {
    decode_with_budget(decoder, limits, orient, MAX_DECODED)
}

fn decode_with_budget(
    mut decoder: impl ImageDecoder,
    mut limits: Limits,
    orient: bool,
    max_decoded: u64,
) -> Result<DynamicImage, ImageFailure> {
    use ImageFailure::{Invalid, Limit};
    let (width, height) = decoder.dimensions();
    limits.check_dimensions(width, height).map_err(|_| Limit)?;
    let pixels = u64::from(width) * u64::from(height);
    // Budget the RGBA display surface as well as the native decoder output.
    if pixels == 0 || pixels > max_decoded / 4 || decoder.total_bytes() > max_decoded {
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
    if height > 4096 || !archive_page_dimensions(width, height) {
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
    raster_limits_with_budget(max_height, MAX_DECODED)
}

fn raster_limits_with_budget(max_height: u32, max_decoded: u64) -> Limits {
    let mut limits = Limits::default();
    limits.max_image_width = Some(4096);
    limits.max_image_height = Some(max_height);
    limits.max_alloc = Some(max_decoded * 2);
    limits
}

fn raster<T>(
    bytes: &[u8],
    orient: bool,
    artwork: bool,
    max_height: u32,
    consume: impl FnOnce(DynamicImage) -> Result<T, ImageFailure>,
) -> Result<T, ImageFailure> {
    raster_with_budget(bytes, orient, artwork, max_height, MAX_DECODED, consume)
}

fn raster_with_budget<T>(
    bytes: &[u8],
    orient: bool,
    artwork: bool,
    max_height: u32,
    max_decoded: u64,
    consume: impl FnOnce(DynamicImage) -> Result<T, ImageFailure>,
) -> Result<T, ImageFailure> {
    use ImageFailure::{Input, Invalid, Unavailable};
    if bytes.is_empty() || bytes.len() > (if artwork { 10 * MIB } else { MAX_RASTER_BYTES }) {
        return Err(Input);
    }
    let _guard = DECODE.lock().map_err(|_| Unavailable)?;
    let limits = raster_limits_with_budget(max_height, max_decoded);
    let image = if artwork && bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        let decoder =
            image::codecs::webp::WebPDecoder::new(Cursor::new(bytes)).map_err(|_| Invalid)?;
        if decoder.has_animation() {
            return Err(Invalid);
        }
        decode_with_budget(decoder, limits, orient, max_decoded)?
    } else {
        let (image, still) = decode_standard_with_budget(bytes, limits, orient, max_decoded)?;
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
    decode_standard_with_budget(bytes, limits, orient, MAX_DECODED)
}

fn decode_standard_with_budget(
    bytes: &[u8],
    limits: Limits,
    orient: bool,
    max_decoded: u64,
) -> Result<(DynamicImage, bool), ImageFailure> {
    use ImageFailure::{Invalid, Limit};
    let input = Cursor::new(bytes);
    match cover_media(bytes) {
        Some(("jpg", _)) if bytes.ends_with(&[0xff, 0xd9]) => decode_with_budget(
            JpegDecoder::new(input).map_err(|_| Invalid)?,
            limits,
            orient,
            max_decoded,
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
            decode_with_budget(decoder, limits, orient, max_decoded).map(|image| (image, !animated))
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

fn encode_jpeg(
    image: &DynamicImage,
    max_bytes: usize,
    quality: u8,
) -> Result<Vec<u8>, ImageFailure> {
    let cap = max_bytes.min(MAX_RASTER_BYTES);
    if cap == 0 {
        return Err(ImageFailure::Limit);
    }
    let rgb = image.to_rgb8();
    let mut buffer = vec![0u8; cap];
    let mut out = Cursor::new(buffer.as_mut_slice());
    let mut encoder = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, quality);
    encoder
        .encode_image(&rgb)
        .map_err(|_| ImageFailure::Limit)?;
    let length = out.position() as usize;
    buffer.truncate(length);
    Ok(buffer)
}

/// A narrow webtoon strip can be up to 16,384px tall (~10-16 MP). The
/// transient viewer accepts it directly while local archives stay on the
/// stricter archive budget.
pub(super) fn page_dimensions(width: u32, height: u32) -> bool {
    (1..=4096).contains(&width)
        && (1..=ARCHIVE_HEIGHT).contains(&height)
        && u64::from(width) * u64::from(height) <= MAX_STRIP_DECODED / 4
}

pub(super) fn archive_page_dimensions(width: u32, height: u32) -> bool {
    (1..=4096).contains(&width)
        && (1..=ARCHIVE_HEIGHT).contains(&height)
        && u64::from(width) * u64::from(height) <= MAX_DECODED / 4
}

/// Extract verified dimensions from a cached `reader_preview` PNG or JPEG
/// without decoding its pixels.
pub(super) fn preview_dimensions(image: &[u8]) -> Option<(u32, u32)> {
    if image.starts_with(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR") {
        let width = u32::from_be_bytes(image.get(16..20)?.try_into().ok()?);
        let height = u32::from_be_bytes(image.get(20..24)?.try_into().ok()?);
        return page_dimensions(width, height).then_some((width, height));
    }
    if image.starts_with(&[0xff, 0xd8, 0xff]) && image.ends_with(&[0xff, 0xd9]) {
        let decoder = JpegDecoder::new(Cursor::new(image)).ok()?;
        let (width, height) = decoder.dimensions();
        return page_dimensions(width, height).then_some((width, height));
    }
    None
}

pub(super) fn reader_preview(bytes: &[u8], limit: usize) -> Result<Vec<u8>, ImageFailure> {
    if bytes.len() > limit {
        return Err(ImageFailure::Limit);
    }
    raster_with_budget(
        bytes,
        true,
        true,
        ARCHIVE_HEIGHT,
        MAX_STRIP_DECODED,
        |image| {
            // Keep a full-size, metadata-free still when it already fits as PNG.
            // Tall webtoon/manhwa strips that exceed the PNG byte cap fall back to
            // a metadata-free JPEG so they remain crisp at full resolution instead
            // of being downscaled to unreadable widths.
            let image = match image {
                DynamicImage::ImageRgb8(_)
                | DynamicImage::ImageRgba8(_)
                | DynamicImage::ImageLuma8(_)
                | DynamicImage::ImageLumaA8(_) => image,
                other => DynamicImage::ImageRgba8(other.into_rgba8()),
            };
            let limit = limit.min(MAX_RASTER_BYTES);
            let pixels = u64::from(image.width()) * u64::from(image.height());
            let jpeg_first = pixels > 2 * 1024 * 1024
                && matches!(
                    image,
                    DynamicImage::ImageRgb8(_) | DynamicImage::ImageLuma8(_)
                );
            let initial = if jpeg_first {
                Err(ImageFailure::Limit)
            } else {
                encode_png(&image, limit)
            };
            match initial {
                Err(ImageFailure::Limit) => encode_jpeg(&image, limit, 92)
                    .or_else(|_| encode_jpeg(&image, limit, 85))
                    .or_else(|_| {
                        let target = limit.saturating_sub(8192) as u64;
                        if target == 0 || pixels <= target {
                            return Err(ImageFailure::Limit);
                        }
                        let scale = (target as f64 / pixels as f64).sqrt();
                        let dimension = |px| ((f64::from(px) * scale) as u32).max(1);
                        let reduced =
                            image.thumbnail(dimension(image.width()), dimension(image.height()));
                        encode_jpeg(&reduced, limit, 85)
                    }),
                result => result,
            }
        },
    )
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
    use super::{
        Connection, LINKED_TOTAL, MAX_RASTER_BYTES, archive_page_dimensions, page_dimensions,
        preview_dimensions, reader_preview, reserve_space,
    };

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

    #[test]
    fn reader_preview_accepts_tall_webtoon_strips_while_archive_budget_stays_bounded() {
        assert!(page_dimensions(760, 13_000));
        assert!(!archive_page_dimensions(760, 13_000));
        assert!(!page_dimensions(760, 16_385));

        // Build a synthetic 760x13000 JPEG strip (~9.88 MP) similar to long-strip manhwa.
        let img = image::RgbImage::from_fn(760, 13_000, |x, y| {
            image::Rgb([(x % 251) as u8, (y % 251) as u8, ((x + y) % 251) as u8])
        });
        let mut encoded = Vec::new();
        image::codecs::jpeg::JpegEncoder::new_with_quality(&mut encoded, 75)
            .encode_image(&img)
            .expect("encode tall strip");
        assert!(encoded.len() < MAX_RASTER_BYTES);

        let preview = reader_preview(&encoded, MAX_RASTER_BYTES)
            .ok()
            .expect("tall strip preview");
        assert!(preview.len() <= MAX_RASTER_BYTES);
        assert_eq!(preview_dimensions(&preview), Some((760, 13_000)));
    }

    #[test]
    fn legacy_cover_urls_normalize_schemes_protocol_relative_and_relative_paths() {
        use super::normalize_legacy_cover_url;

        assert_eq!(
            normalize_legacy_cover_url("  https://cdn.example.org/a.jpg  ", None).as_deref(),
            Some("https://cdn.example.org/a.jpg")
        );
        assert_eq!(
            normalize_legacy_cover_url("http://cdn.example.org/a.jpg", None).as_deref(),
            Some("https://cdn.example.org/a.jpg")
        );
        assert_eq!(
            normalize_legacy_cover_url("//cdn.example.org/a.jpg", None).as_deref(),
            Some("https://cdn.example.org/a.jpg")
        );
        assert_eq!(
            normalize_legacy_cover_url(
                "/files/image/123.jpg",
                Some("https://freewebnovel.com/novel/shadow-slave")
            )
            .as_deref(),
            Some("https://freewebnovel.com/files/image/123.jpg")
        );
        assert_eq!(
            normalize_legacy_cover_url("http://127.0.0.1/a.jpg", None),
            None
        );
        assert_eq!(normalize_legacy_cover_url("file:///etc/passwd", None), None);
        assert_eq!(
            normalize_legacy_cover_url("/relative/no-base.jpg", None),
            None
        );
    }

    #[test]
    fn ireader_imported_book_fetches_legacy_cover_once_and_caches_in_sqlite() {
        use crate::data::{service_http::with_test_origin, shelf_query, sqlite::SqliteLibrary};
        use crate::domain::{LibraryRepository, shelf_query::ShelfQuery};
        use std::io::{Read, Write};
        use std::net::TcpListener;
        use std::sync::{
            Arc,
            atomic::{AtomicUsize, Ordering},
        };

        super::clear_failed_legacy_covers();
        let mut png = Vec::new();
        image::DynamicImage::ImageRgba8(image::RgbaImage::from_pixel(
            4,
            6,
            image::Rgba([20, 120, 220, 255]),
        ))
        .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
        .expect("encode png");

        let listener = TcpListener::bind("127.0.0.1:0").expect("bind test server");
        let addr = listener.local_addr().expect("addr");
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_bg = Arc::clone(&hits);
        let body = png.clone();
        let server = std::thread::spawn(move || {
            for _ in 0..2 {
                let Ok((mut stream, _)) = listener.accept() else {
                    break;
                };
                let mut req = [0u8; 2048];
                let n = stream.read(&mut req).unwrap_or(0);
                let line = std::str::from_utf8(&req[..n]).unwrap_or("");
                hits_bg.fetch_add(1, Ordering::SeqCst);
                if line.starts_with("GET /missing.png ") {
                    let _ = stream.write_all(
                        b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                    );
                } else {
                    let header = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        body.len()
                    );
                    let _ = stream.write_all(header.as_bytes());
                    let _ = stream.write_all(&body);
                }
            }
        });

        let tmp = tempfile::tempdir().expect("temp db");
        let db = tmp.path().join("library.sqlite3");
        let db_str = db.to_str().expect("utf8");
        let mut lib = SqliteLibrary::open(db_str).expect("open db");
        lib.connection()
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS legacy_books(
                    source_id INTEGER NOT NULL,
                    book_key TEXT NOT NULL,
                    book_id INTEGER,
                    title TEXT NOT NULL,
                    author TEXT NOT NULL DEFAULT '',
                    description TEXT NOT NULL DEFAULT '',
                    cover_url TEXT NOT NULL DEFAULT '',
                    category_names TEXT NOT NULL DEFAULT '[]',
                    publication_status INTEGER NOT NULL DEFAULT 0,
                    last_updated REAL NOT NULL DEFAULT 0,
                    legacy_genres TEXT,
                    PRIMARY KEY(source_id, book_key)
                );
                INSERT INTO books(id, digest, title, author, chapter_count)
                VALUES(1, X'01020304', 'Imported Novel', 'Author', 1),
                      (2, X'05060708', 'Broken Cover Novel', 'Author', 1);
                INSERT INTO chapters(book_id, ordinal, title, body, available)
                VALUES(1, 0, 'Ch 1', 'Hello', 1),
                      (2, 0, 'Ch 1', 'Hello', 1);
                INSERT INTO legacy_books(source_id, book_key, book_id, title, cover_url)
                VALUES(42, 'https://covers.example.org/novel/1', 1, 'Imported Novel', '/cover.png'),
                      (42, 'https://covers.example.org/novel/2', 2, 'Broken Cover Novel', 'http://covers.example.org/missing.png');",
            )
            .expect("seed legacy books");

        // Shelf query reports has_cover = true for imported IReader books with fetchable URLs.
        let page = shelf_query::query(
            db_str,
            ShelfQuery {
                order: crate::domain::shelf_query::ShelfOrder::Title,
                ascending: true,
                filters: Vec::new(),
                category: 0,
                search: None,
                show_all: true,
                show_smart: false,
                hide_categorized: false,
                limit: 20,
            },
        )
        .expect("shelf query");
        assert_eq!(page.items.len(), 2);
        assert!(page.items.iter().all(|b| b.has_cover));

        let local_base = format!("http://{addr}");
        with_test_origin("https://covers.example.org", &local_base, || {
            // First cover fetch downloads from remote URL and persists into books.cover.
            let fetched = lib.cover(1).expect("cover 1").expect("cover bytes");
            assert!(fetched.starts_with(b"\x89PNG\r\n\x1a\n"));
            assert_eq!(hits.load(Ordering::SeqCst), 1);

            // Second fetch reads directly from SQLite with ZERO network requests.
            let cached = lib.cover(1).expect("cover 1 cached").expect("cached bytes");
            assert_eq!(cached, fetched);
            assert_eq!(hits.load(Ordering::SeqCst), 1);

            // 404 cover returns None and is negatively cached for this session.
            assert!(lib.cover(2).expect("cover 2").is_none());
            assert_eq!(hits.load(Ordering::SeqCst), 2);
            assert!(lib.cover(2).expect("cover 2 retry").is_none());
            assert_eq!(hits.load(Ordering::SeqCst), 2);
        });
        let _ = server.join();
    }
}
