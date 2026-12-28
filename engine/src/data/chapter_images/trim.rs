//! A temporary reader rendition. The original PNG and its revision stay intact.
use crate::data::cover;
use image::{DynamicImage, RgbaImage};
use nextreader_source_host::http::DEFAULT_MAX_COVER_BYTES;

pub(in crate::data) fn borders(bytes: Vec<u8>) -> Vec<u8> {
    if bytes.len() > DEFAULT_MAX_COVER_BYTES
        || !matches!(cover::cover_media(&bytes), Some(("png", _)))
    {
        return bytes;
    }
    let result = cover::with_raster(&bytes, false, |image| {
        // Stored pages are RGBA8. Other 8-bit still PNGs can also be expanded
        // without quantizing any samples. Leave higher bit depths untouched.
        match image {
            DynamicImage::ImageRgba8(_)
            | DynamicImage::ImageRgb8(_)
            | DynamicImage::ImageLuma8(_)
            | DynamicImage::ImageLumaA8(_) => crop(image.into_rgba8())
                .map(|page| cover::bounded_png(page, DEFAULT_MAX_COVER_BYTES))
                .transpose(),
            _ => Ok(None),
        }
    });
    result.ok().flatten().unwrap_or(bytes)
}

fn paper([r, g, b, a]: [u8; 4]) -> bool {
    a == 0 || (a == 255 && r.min(g).min(b) >= 250)
}

// Inspect complete lines from the outer edge only. The first changed sample
// stops the scan, including faint marks. A broad gutter or a blank page has
// no trustworthy boundary within the scan limit, so abandon the whole crop.
fn margin(depth: usize, span: usize, at: impl Fn(usize, usize) -> [u8; 4]) -> Option<usize> {
    let edge = at(0, 0);
    if !paper(edge) {
        return Some(0);
    }
    for line in 0..=(depth / 8).min(192) {
        for i in 0..span {
            let pixel = at(line, i);
            if pixel == edge || (edge[3] == 0 && pixel[3] == 0) {
                continue;
            }
            // A transition to another paper shade is ambiguous.
            if paper(pixel) {
                return Some(0);
            }
            let keep = (depth / 200).clamp(2, 8);
            return Some(line.saturating_sub(keep));
        }
    }
    None
}

fn crop(page: RgbaImage) -> Option<RgbaImage> {
    let (w, h) = (page.width() as usize, page.height() as usize);
    if w < 64 || h < 64 {
        return None;
    }
    let (pixels, _) = page.as_raw().as_chunks::<4>();
    let top = margin(h, w, |y, x| pixels[y * w + x])?;
    let bottom = margin(h, w, |y, x| pixels[(h - 1 - y) * w + x])?;
    let left = margin(w, h, |x, y| pixels[y * w + x])?;
    let right = margin(w, h, |x, y| pixels[y * w + w - 1 - x])?;
    let width = w - left - right;
    let height = h - top - bottom;
    // Skip the encoder for less than 2% area saved. The shared decoder
    // bounds both axes to 4096 and total area to 4,194,304 pixels.
    if (w * h - width * height) * 50 < w * h {
        return None;
    }
    // Compact forward in the existing pixel allocation. No row can overwrite
    // an unread one, and retained pixels keep all four original channels.
    let mut data = page.into_raw();
    for y in 0..height {
        let from = ((top + y) * w + left) * 4;
        let to = y * width * 4;
        if from != to {
            data.copy_within(from..from + width * 4, to);
        }
    }
    data.truncate(width * height * 4);
    RgbaImage::from_raw(width as u32, height as u32, data)
}
