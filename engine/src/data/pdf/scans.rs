//! Import only a single axis-aligned, fully visible scan. A page's XObject
//! dictionary can also contain unused originals, thumbnails or redacted data.
use super::{INVALID, LIMIT, MAX_STREAM, UNSUPPORTED_SCAN, cover};
use crate::data::cbz::ScanRaster;
use flate2::{Decompress, FlushDecompress, Status};
use image::{DynamicImage, GrayImage, RgbImage};
use lopdf::{Dictionary, Document, Object, ObjectId, Stream, content::Content};
use std::borrow::Cow;

const MAX_COMMANDS: usize = 8 * 1024;

fn get<'a>(doc: &'a Document, dict: &'a Dictionary, key: &[u8]) -> Result<&'a Object, String> {
    dict.get_deref(key, doc).map_err(|_| INVALID.into())
}

fn exclude(dict: &Dictionary, keys: &[&[u8]]) -> Result<(), String> {
    if keys.iter().any(|key| dict.has(key)) {
        return Err(UNSUPPORTED_SCAN.into());
    }
    Ok(())
}

fn single<'a>(doc: &'a Document, object: &'a Object) -> Result<&'a Object, String> {
    match object {
        Object::Array(items) if items.len() == 1 => {
            doc.dereference(&items[0]).map(|(_, v)| v).map_err(|_| INVALID.into())
        }
        Object::Array(_) => Err(UNSUPPORTED_SCAN.into()),
        _ => Ok(object),
    }
}

fn filter<'a>(doc: &'a Document, stream: &'a Stream) -> Result<Option<&'a [u8]>, String> {
    if stream.content.len() > MAX_STREAM {
        return Err(LIMIT.into());
    }
    let dict = &stream.dict;
    exclude(dict, &[b"F", b"FFilter", b"FDecodeParms", b"DecodeParms", b"DP"])?;
    if dict.has(b"Length")
        && get(doc, dict, b"Length")?.as_i64().map_err(|_| INVALID)? != stream.content.len() as i64
    {
        return Err(INVALID.into());
    }
    if !dict.has(b"Filter") {
        return Ok(None);
    }
    let value = single(doc, get(doc, dict, b"Filter")?)?;
    Ok(Some(value.as_name().map_err(|_| INVALID)?))
}

// Partial decompression can conceal a later painting command or a damaged
// scan. Leave one sentinel byte to distinguish an exact fit from overflow.
fn inflate(input: &[u8], limit: usize) -> Result<Vec<u8>, String> {
    let mut plain = vec![0; limit + 1];
    let mut decoder = Decompress::new(true);
    let status = decoder
        .decompress(input, &mut plain, FlushDecompress::Finish)
        .map_err(|_| INVALID)?;
    if decoder.total_out() > limit as u64 {
        return Err(LIMIT.into());
    }
    if status != Status::StreamEnd || decoder.total_in() != input.len() as u64 {
        return Err(INVALID.into());
    }
    plain.truncate(decoder.total_out() as usize);
    Ok(plain)
}

fn commands<'a>(doc: &'a Document, page: &'a Dictionary) -> Result<Cow<'a, [u8]>, String> {
    let stream = single(doc, get(doc, page, b"Contents")?)?
        .as_stream()
        .map_err(|_| INVALID)?;
    exclude(&stream.dict, &[b"OC", b"Subtype"])?;
    if stream.content.len() > MAX_COMMANDS {
        return Err(LIMIT.into());
    }
    match filter(doc, stream)? {
        None => Ok(Cow::Borrowed(&stream.content)),
        Some(b"FlateDecode") => inflate(&stream.content, MAX_COMMANDS).map(Cow::Owned),
        _ => Err(UNSUPPORTED_SCAN.into()),
    }
}

fn number(value: &Object) -> Result<f64, String> {
    let n = value.as_float_f64().map_err(|_| INVALID)?;
    if !n.is_finite() || n.abs() > 1e8 {
        return Err(INVALID.into());
    }
    Ok(n)
}

// Axis-aligned PDF transform of the image's unit square (width, height, x, y).
fn drawing(bytes: &[u8]) -> Result<(Vec<u8>, [f64; 4]), String> {
    // Refuse inline images before the general content parser visits their data.
    if bytes.windows(2).any(|s| s == b"BI")
        || bytes.iter().any(|&b| matches!(b, b'[' | b'<' | b'('))
    {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let content = Content::decode_strict(bytes).map_err(|_| INVALID)?;
    if content.operations.len() > 32 {
        return Err(LIMIT.into());
    }
    let mut draw = None;
    let mut stack = Vec::new();
    let mut matrix = [1.0, 1.0, 0.0, 0.0];
    for op in content.operations {
        match (op.operator.as_str(), op.operands.as_slice()) {
            ("q", []) => stack.push(matrix),
            ("Q", []) => matrix = stack.pop().ok_or(INVALID)?,
            ("cm", [a, b, c, d, e, f]) => {
                let (sx, sy) = (number(a)?, number(d)?);
                if sx <= 0.0 || sy <= 0.0 || number(b)? != 0.0 || number(c)? != 0.0 {
                    return Err(UNSUPPORTED_SCAN.into());
                }
                let [w, h, x, y] = matrix;
                matrix = [w * sx, h * sy, x + w * number(e)?, y + h * number(f)?];
            }
            ("Do", [Object::Name(name)]) if draw.is_none() => {
                draw = Some((name.clone(), matrix));
            }
            _ => return Err(UNSUPPORTED_SCAN.into()),
        }
    }
    if !stack.is_empty() {
        return Err(INVALID.into());
    }
    draw.ok_or_else(|| UNSUPPORTED_SCAN.into())
}

fn bounds(doc: &Document, object: &Object) -> Result<[f64; 4], String> {
    let values = object.as_array().map_err(|_| INVALID)?;
    let mut rect = [0.0; 4];
    if values.len() != rect.len() {
        return Err(INVALID.into());
    }
    for (out, v) in rect.iter_mut().zip(values) {
        *out = number(doc.dereference(v).map_err(|_| INVALID)?.1)?;
    }
    if rect[2] <= rect[0] || rect[3] <= rect[1] {
        return Err(INVALID.into());
    }
    Ok(rect)
}

fn resources<'a>(
    doc: &'a Document,
    mut node: &'a Dictionary,
    [w, h, x, y]: [f64; 4],
) -> Result<(&'a Dictionary, u8), String> {
    // Page-tree attributes inherit independently from the nearest ancestor.
    let mut inherited = [None; 4];
    for depth in 0..32 {
        let kind: &[u8] = if depth == 0 { b"Page" } else { b"Pages" };
        if get(doc, node, b"Type")?.as_name().map_err(|_| INVALID)? != kind {
            return Err(INVALID.into());
        }
        exclude(node, &[b"OC", b"AA", b"A", b"Group", b"PresSteps"])?;
        if node.has(b"Annots")
            && !get(doc, node, b"Annots")?.as_array().map_err(|_| INVALID)?.is_empty()
        {
            return Err(UNSUPPORTED_SCAN.into());
        }
        let keys: [&[u8]; 4] = [b"Resources", b"MediaBox", b"CropBox", b"Rotate"];
        for (attr, key) in inherited.iter_mut().zip(keys) {
            if attr.is_none() && node.has(key) {
                *attr = Some(get(doc, node, key)?);
            }
        }
        if !node.has(b"Parent") {
            break;
        }
        if depth == 31 {
            return Err(LIMIT.into());
        }
        node = get(doc, node, b"Parent")?.as_dict().map_err(|_| INVALID)?;
    }
    let [resources, media, crop, rotation] = inherited;
    let degrees = rotation
        .map(|angle| angle.as_i64().map_err(|_| UNSUPPORTED_SCAN))
        .transpose()?
        .unwrap_or(0);
    if degrees % 90 != 0 {
        return Err(UNSUPPORTED_SCAN.into());
    }
    // Rotate applies to the whole page after clipping in default user space.
    let turns = (degrees.rem_euclid(360) / 90) as u8;
    let [l, b, r, t] = bounds(doc, media.ok_or(INVALID)?)?;
    let crop = crop.map(|v| bounds(doc, v)).transpose()?.unwrap_or([l, b, r, t]);
    let (left, bottom) = (l.max(crop[0]), b.max(crop[1]));
    let (right, top) = (r.min(crop[2]), t.min(crop[3]));
    // No clipped pixels or tiny icons masquerading as a scanned page.
    if ![w, h, x, y].iter().all(|n| n.is_finite())
        || x + w <= x || y + h <= y
        || x < left || y < bottom || x + w > right || y + h > top
        || w < (right - left) * 0.5 || h < (top - bottom) * 0.5
    {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let resources = resources.ok_or(INVALID)?.as_dict().map_err(|_| INVALID)?;
    Ok((resources, turns))
}

// Check the JPEG frame header only. PictureBook owns all pixel decoding,
// normalization and allocation limits, including the final archived size.
fn frame(data: &[u8], width: u32, height: u32, components: u8) -> Result<(), String> {
    let mut rest = data.strip_prefix(&[0xff, 0xd8]).ok_or(INVALID)?;
    if !rest.ends_with(&[0xff, 0xd9]) {
        return Err(INVALID.into());
    }
    let mut found = false;
    for _ in 0..128 {
        rest = rest.strip_prefix(&[0xff]).ok_or(INVALID)?;
        while let Some(next) = rest.strip_prefix(&[0xff]) {
            rest = next;
        }
        let [marker, hi, lo, tail @ ..] = rest else {
            return Err(INVALID.into());
        };
        let len = usize::from(u16::from_be_bytes([*hi, *lo])).checked_sub(2).ok_or(INVALID)?;
        let segment = tail.get(..len).ok_or(INVALID)?;
        rest = &tail[len..];
        match *marker {
            0xc0..=0xc2 if !found => {
                let [precision, h1, h2, w1, w2, channels, ..] = segment else {
                    return Err(INVALID.into());
                };
                if *precision != 8 || *channels != components {
                    return Err(UNSUPPORTED_SCAN.into());
                }
                if segment.len() != 6 + 3 * usize::from(components)
                    || u32::from(u16::from_be_bytes([*w1, *w2])) != width
                    || u32::from(u16::from_be_bytes([*h1, *h2])) != height
                {
                    return Err(INVALID.into());
                }
                found = true;
            }
            0xda if found => return Ok(()),
            // The artwork importer honors EXIF orientation but PDF does not.
            0xe1 if segment.starts_with(b"Exif\0\0") => return Err(UNSUPPORTED_SCAN.into()),
            0xc4 | 0xdb | 0xdd | 0xe0..=0xef | 0xfe => {}
            _ => return Err(UNSUPPORTED_SCAN.into()),
        }
    }
    Err(LIMIT.into())
}

fn samples(
    input: &[u8],
    compressed: bool,
    width: u32,
    height: u32,
    components: u8,
    bits: u8,
) -> Result<DynamicImage, String> {
    // Budget the final 8-bit samples even when the PDF stores fewer bits.
    let size = u64::from(width) * u64::from(height) * u64::from(components);
    if size > MAX_STREAM as u64 {
        return Err(LIMIT.into());
    }
    let stride = (width as usize * usize::from(components) * usize::from(bits)).div_ceil(8);
    let expected = stride * height as usize;
    let mut pixels = if compressed {
        inflate(input, expected)?
    } else if input.len() == expected {
        let mut pixels = Vec::with_capacity(size as usize);
        pixels.extend_from_slice(input);
        pixels
    } else {
        return Err(INVALID.into());
    };
    // Rows start on byte boundaries. Only the final byte of a row may
    // contain padding, and even a single extra byte is invalid.
    if pixels.len() != expected {
        return Err(INVALID.into());
    }
    if bits < 8 {
        // Only DeviceGray reaches this path. Expand backwards in the same
        // buffer so writes never cover an unread sample. Each row restarts
        // at the most significant bits, ignoring its low padding bits.
        let mask = (1u8 << bits) - 1;
        let scale = 255 / mask;
        let bits = usize::from(bits);
        let cols = width as usize;
        pixels.try_reserve_exact(size as usize - expected).map_err(|_| LIMIT)?;
        pixels.resize(size as usize, 0);
        for y in (0..height as usize).rev() {
            for x in (0..cols).rev() {
                let bit = x * bits;
                let byte = pixels[y * stride + bit / 8];
                let sample = (byte >> (8 - bits - bit % 8)) & mask;
                pixels[y * cols + x] = sample * scale;
            }
        }
    }
    match components {
        1 => GrayImage::from_raw(width, height, pixels).map(DynamicImage::ImageLuma8),
        3 => RgbImage::from_raw(width, height, pixels).map(DynamicImage::ImageRgb8),
        _ => return Err(UNSUPPORTED_SCAN.into()),
    }
    .ok_or_else(|| INVALID.into())
}

pub(super) fn page_scan(doc: &Document, page: ObjectId) -> Result<(ScanRaster<'_>, u8), String> {
    let catalog = doc.catalog().map_err(|_| INVALID)?;
    exclude(catalog, &[b"OCProperties", b"AcroForm", b"OpenAction", b"AA"])?;
    if catalog.has(b"Names") {
        let names = get(doc, catalog, b"Names")?.as_dict().map_err(|_| INVALID)?;
        exclude(names, &[b"JavaScript", b"EmbeddedFiles"])?;
    }
    let page = doc.get_dictionary(page).map_err(|_| INVALID)?;
    if !page.has(b"Contents") {
        return Err(UNSUPPORTED_SCAN.into());
    }
    if page.has(b"UserUnit") {
        let unit = number(get(doc, page, b"UserUnit")?)?;
        if unit <= 0.0 || unit > 75_000.0 {
            return Err(UNSUPPORTED_SCAN.into());
        }
    }
    let (name, matrix) = drawing(&commands(doc, page)?)?;
    let (resources, turns) = resources(doc, page, matrix)?;
    if resources.has(b"ColorSpace") {
        let spaces = get(doc, resources, b"ColorSpace")?.as_dict().map_err(|_| INVALID)?;
        exclude(spaces, &[b"DefaultRGB", b"DefaultGray"])?;
    }
    let objects = get(doc, resources, b"XObject")?.as_dict().map_err(|_| INVALID)?;
    let image = get(doc, objects, &name)?.as_stream().map_err(|_| INVALID)?;
    let dict = &image.dict;
    if get(doc, dict, b"Subtype")?.as_name().map_err(|_| INVALID)? != b"Image" {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let encoding = filter(doc, image)?;
    exclude(dict, &[
        b"Mask", b"SMask", b"SMaskInData", b"Matte", b"OC", b"Alternates",
        b"OPI", b"Ref", b"Decode", b"AA", b"A",
    ])?;
    if (dict.has(b"Type") && get(doc, dict, b"Type")?.as_name().map_err(|_| INVALID)? != b"XObject")
        || (dict.has(b"ImageMask") && get(doc, dict, b"ImageMask")?.as_bool().map_err(|_| INVALID)?)
    {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let bits = match get(doc, dict, b"BitsPerComponent")?.as_i64().map_err(|_| INVALID)? {
        8 => 8,
        n @ (1 | 2 | 4) if matches!(encoding, None | Some(b"FlateDecode")) => n as u8,
        _ => return Err(UNSUPPORTED_SCAN.into()),
    };
    let components = match get(doc, dict, b"ColorSpace")?.as_name().map_err(|_| UNSUPPORTED_SCAN)? {
        b"DeviceGray" => 1,
        b"DeviceRGB" if bits == 8 => 3,
        _ => return Err(UNSUPPORTED_SCAN.into()),
    };
    let dimension = |key: &[u8]| -> Result<u32, String> {
        let n = get(doc, dict, key)?.as_i64().map_err(|_| INVALID)?;
        if n <= 0 {
            return Err(INVALID.into());
        }
        u32::try_from(n).map_err(|_| LIMIT.into())
    };
    let (width, height) = (dimension(b"Width")?, dimension(b"Height")?);
    if height > 4096 || !cover::page_dimensions(width, height) {
        return Err(LIMIT.into());
    }
    let raster = match encoding {
        Some(b"DCTDecode") => {
            frame(&image.content, width, height, components)?;
            ScanRaster::Jpeg(&image.content)
        }
        None | Some(b"FlateDecode") => ScanRaster::Pixels(samples(
            &image.content,
            encoding.is_some(),
            width,
            height,
            components,
            bits,
        )?),
        _ => return Err(UNSUPPORTED_SCAN.into()),
    };
    Ok((raster, turns))
}
