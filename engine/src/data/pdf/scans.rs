//! Import only a single axis-aligned, fully visible scan. A page's XObject
//! dictionary can also contain unused originals, thumbnails or redacted data.
use super::{INVALID, LIMIT, MAX_STREAM, UNSUPPORTED_SCAN, cover};
use crate::data::cbz::ScanRaster;
use flate2::{Decompress, FlushDecompress, Status};
use image::{DynamicImage, GrayImage, RgbImage};
use lopdf::{Dictionary, Document, Object, ObjectId, Stream, content::Content};
use std::borrow::Cow;

const MAX_COMMANDS: usize = 8 * 1024;
const MAX_COMMAND_STREAMS: usize = 16;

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
        Object::Array(items) if items.len() == 1 => doc
            .dereference(&items[0])
            .map(|(_, v)| v)
            .map_err(|_| INVALID.into()),
        Object::Array(_) => Err(UNSUPPORTED_SCAN.into()),
        _ => Ok(object),
    }
}

fn filter<'a>(doc: &'a Document, stream: &'a Stream) -> Result<Option<&'a [u8]>, String> {
    if stream.content.len() > MAX_STREAM {
        return Err(LIMIT.into());
    }
    let dict = &stream.dict;
    exclude(dict, &[b"F", b"FFilter", b"FDecodeParms", b"DP"])?;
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
fn inflate_into(input: &[u8], output: &mut [u8]) -> Result<usize, String> {
    let mut decoder = Decompress::new(true);
    let status = decoder
        .decompress(input, output, FlushDecompress::Finish)
        .map_err(|_| INVALID)?;
    if decoder.total_out() >= output.len() as u64 {
        return Err(LIMIT.into());
    }
    if status != Status::StreamEnd || decoder.total_in() != input.len() as u64 {
        return Err(INVALID.into());
    }
    Ok(decoder.total_out() as usize)
}

fn inflate(input: &[u8], limit: usize) -> Result<Vec<u8>, String> {
    let mut plain = vec![0; limit + 1];
    let size = inflate_into(input, &mut plain)?;
    plain.truncate(size);
    Ok(plain)
}

fn command_stream<'a>(doc: &Document, object: &'a Object) -> Result<(&'a [u8], bool), String> {
    let stream = object.as_stream().map_err(|_| INVALID)?;
    exclude(&stream.dict, &[b"OC", b"Subtype", b"DecodeParms"])?;
    if stream.content.len() > MAX_COMMANDS {
        return Err(LIMIT.into());
    }
    match filter(doc, stream)? {
        None => Ok((&stream.content, false)),
        Some(b"FlateDecode") => Ok((&stream.content, true)),
        _ => Err(UNSUPPORTED_SCAN.into()),
    }
}

fn commands<'a>(doc: &'a Document, page: &'a Dictionary) -> Result<Cow<'a, [u8]>, String> {
    let contents = get(doc, page, b"Contents")?;
    let streams = match contents {
        Object::Array(items) if items.len() > 1 => items,
        _ => {
            let (raw, compressed) = command_stream(doc, single(doc, contents)?)?;
            return if compressed {
                inflate(raw, MAX_COMMANDS).map(Cow::Owned)
            } else {
                Ok(Cow::Borrowed(raw))
            };
        }
    };
    if streams.len() > MAX_COMMAND_STREAMS {
        return Err(LIMIT.into());
    }

    // Contents is one byte sequence. Keep the final sentinel available for
    // every decode and parse the combined graphics state and operations once.
    let mut plain = vec![0; MAX_COMMANDS + 1];
    let mut seen = std::collections::HashSet::with_capacity(streams.len());
    let mut raw_left = MAX_COMMANDS;
    let mut used = 0;
    for (index, item) in streams.iter().enumerate() {
        let (id, object) = doc.dereference(item).map_err(|_| INVALID)?;
        if !seen.insert(id.ok_or(INVALID)?) {
            return Err(UNSUPPORTED_SCAN.into());
        }
        let (raw, compressed) = command_stream(doc, object)?;
        raw_left = raw_left.checked_sub(raw.len()).ok_or(LIMIT)?;
        let size = if compressed {
            inflate_into(raw, &mut plain[used..])?
        } else {
            if raw.len() > MAX_COMMANDS - used {
                return Err(LIMIT.into());
            }
            plain[used..used + raw.len()].copy_from_slice(raw);
            raw.len()
        };
        // Never insert separators to repair a split token or terminate a
        // comment. Reject joins that can change how a drawing command reads.
        if size == 0
            || (used != 0
                && !plain[used - 1].is_ascii_whitespace()
                && !plain[used].is_ascii_whitespace()
                && plain[used] != b'/')
            || (index + 1 < streams.len()
                && plain[used..used + size]
                    .rsplit(|&b| matches!(b, b'\r' | b'\n'))
                    .next()
                    .is_some_and(|line| line.contains(&b'%')))
        {
            return Err(UNSUPPORTED_SCAN.into());
        }
        used += size;
    }
    plain.truncate(used);
    Ok(Cow::Owned(plain))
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
            && !get(doc, node, b"Annots")?
                .as_array()
                .map_err(|_| INVALID)?
                .is_empty()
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
    let crop = crop
        .map(|v| bounds(doc, v))
        .transpose()?
        .unwrap_or([l, b, r, t]);
    let (left, bottom) = (l.max(crop[0]), b.max(crop[1]));
    let (right, top) = (r.min(crop[2]), t.min(crop[3]));
    // No clipped pixels or tiny icons masquerading as a scanned page.
    if ![w, h, x, y].iter().all(|n| n.is_finite())
        || x + w <= x
        || y + h <= y
        || x < left
        || y < bottom
        || x + w > right
        || y + h > top
        || w < (right - left) * 0.5
        || h < (top - bottom) * 0.5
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
        let len = usize::from(u16::from_be_bytes([*hi, *lo]))
            .checked_sub(2)
            .ok_or(INVALID)?;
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

#[derive(Clone, Copy, PartialEq, Eq)]
enum Predictor {
    Identity,
    Tiff,
    Png,
}

// Only one Flate image filter may declare prediction. Never allocate from
// an independently supplied column or component count.
fn flate_predictor(
    doc: &Document,
    dict: &Dictionary,
    width: u32,
    components: u8,
    bits: u8,
) -> Result<Predictor, String> {
    let params = get(doc, dict, b"DecodeParms")?;
    if matches!(params, Object::Array(_)) != matches!(get(doc, dict, b"Filter")?, Object::Array(_))
    {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let params = single(doc, params)?
        .as_dict()
        .map_err(|_| UNSUPPORTED_SCAN)?;
    let value = |key: &[u8], default: i64| -> Result<i64, String> {
        if !params.has(key) {
            return Ok(default);
        }
        get(doc, params, key)?.as_i64().map_err(|_| INVALID.into())
    };
    if params.iter().any(|(k, _)| {
        !matches!(
            k.as_slice(),
            b"Predictor" | b"Colors" | b"BitsPerComponent" | b"Columns"
        )
    }) {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let predictor = match value(b"Predictor", 1)? {
        1 => Predictor::Identity,
        2 => Predictor::Tiff,
        10..=15 => Predictor::Png,
        _ => return Err(UNSUPPORTED_SCAN.into()),
    };
    // Identity needs no row parameters. Any supplied values must still
    // match, and actual predictors must also agree with omitted PDF defaults.
    for (key, default, expected) in [
        (b"Colors".as_slice(), 1, i64::from(components)),
        (b"BitsPerComponent".as_slice(), 8, i64::from(bits)),
        (b"Columns".as_slice(), 1, i64::from(width)),
    ] {
        if (predictor != Predictor::Identity || params.has(key)) && value(key, default)? != expected
        {
            return Err(UNSUPPORTED_SCAN.into());
        }
    }
    Ok(predictor)
}

fn paeth(left: u8, up: u8, diagonal: u8) -> u8 {
    let estimate = i16::from(left) + i16::from(up) - i16::from(diagonal);
    let distance = |v: u8| (estimate - i16::from(v)).abs();
    let (a, b, c) = (distance(left), distance(up), distance(diagonal));
    if a <= b && a <= c {
        left
    } else if b <= c {
        up
    } else {
        diagonal
    }
}

// Each row declares its own PNG filter. Compact forward over the tags,
// keeping the previous decoded row available without another page buffer.
fn png_rows(data: &mut Vec<u8>, stride: usize, step: usize) -> Result<(), String> {
    let rows = data.len() / (stride + 1);
    for y in 0..rows {
        let out = y * stride;
        let src = out + y;
        let filter = data[src];
        if filter == 0 {
            data.copy_within(src + 1..src + 1 + stride, out);
            continue;
        }
        for x in 0..stride {
            let i = out + x;
            let left = if x < step { 0 } else { data[i - step] };
            let up = if y == 0 { 0 } else { data[i - stride] };
            let prediction = match filter {
                1 => left,
                2 => up,
                3 => ((u16::from(left) + u16::from(up)) / 2) as u8,
                4 => {
                    let diagonal = if y == 0 || x < step {
                        0
                    } else {
                        data[i - stride - step]
                    };
                    paeth(left, up, diagonal)
                }
                _ => return Err(INVALID.into()),
            };
            data[i] = data[src + 1 + x].wrapping_add(prediction);
        }
    }
    data.truncate(rows * stride);
    Ok(())
}

// Accept only the identity mapping per component or a single reversed
// DeviceGray pair. Never approximate a custom range with a threshold.
fn inverted_gray(doc: &Document, dict: &Dictionary, components: u8) -> Result<bool, String> {
    if !dict.has(b"Decode") {
        return Ok(false);
    }
    let values = get(doc, dict, b"Decode")?.as_array().map_err(|_| INVALID)?;
    if values.len() != 2 * usize::from(components) {
        return Err(INVALID.into());
    }
    for [low, high] in values.as_chunks::<2>().0 {
        let low = number(doc.dereference(low).map_err(|_| INVALID)?.1)?;
        let high = number(doc.dereference(high).map_err(|_| INVALID)?.1)?;
        if components == 1 && low == 1.0 && high == 0.0 {
            return Ok(true);
        }
        if low != 0.0 || high != 1.0 {
            return Err(UNSUPPORTED_SCAN.into());
        }
    }
    Ok(false)
}

fn samples(
    input: &[u8],
    compressed: bool,
    predictor: Predictor,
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
    let encoded = (stride + usize::from(predictor == Predictor::Png))
        .checked_mul(height as usize)
        .filter(|&bytes| bytes <= MAX_STREAM)
        .ok_or(LIMIT)?;
    let mut pixels = if compressed {
        inflate(input, encoded)?
    } else if input.len() == expected {
        let mut pixels = Vec::with_capacity(size as usize);
        pixels.extend_from_slice(input);
        pixels
    } else {
        return Err(INVALID.into());
    };
    // Rows start on byte boundaries. Only the final byte of a row may
    // contain padding, and even a single extra byte is invalid.
    if pixels.len() != encoded {
        return Err(INVALID.into());
    }
    if predictor == Predictor::Png {
        // RGB is always 8-bit. For packed grayscale the left neighbor is
        // the previous complete byte, including any padding in the row above.
        png_rows(&mut pixels, stride, usize::from(components))?;
    }
    if bits < 8 {
        // Only DeviceGray reaches this path. Expand backwards in the same
        // buffer so writes never cover an unread sample. Each row restarts
        // at the most significant bits, ignoring its low padding bits.
        let mask = (1u8 << bits) - 1;
        let scale = 255 / mask;
        let multiplier = if predictor == Predictor::Tiff {
            1
        } else {
            scale
        };
        let bits = usize::from(bits);
        let cols = width as usize;
        pixels
            .try_reserve_exact(size as usize - expected)
            .map_err(|_| LIMIT)?;
        pixels.resize(size as usize, 0);
        for y in (0..height as usize).rev() {
            for x in (0..cols).rev() {
                let bit = x * bits;
                let byte = pixels[y * stride + bit / 8];
                let sample = (byte >> (8 - bits - bit % 8)) & mask;
                pixels[y * cols + x] = sample * multiplier;
            }
            if predictor == Predictor::Tiff {
                // TIFF differences wrap at the original sample depth,
                // before scaling. The unpacked row excludes padding bits.
                let mut left = 0u8;
                for sample in &mut pixels[y * cols..(y + 1) * cols] {
                    left = (left + *sample) & mask;
                    *sample = left * scale;
                }
            }
        }
    } else if predictor == Predictor::Tiff {
        let step = usize::from(components);
        for row in pixels.chunks_exact_mut(stride) {
            for i in step..row.len() {
                row[i] = row[i].wrapping_add(row[i - step]);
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
    exclude(
        catalog,
        &[b"OCProperties", b"AcroForm", b"OpenAction", b"AA"],
    )?;
    if catalog.has(b"Names") {
        let names = get(doc, catalog, b"Names")?
            .as_dict()
            .map_err(|_| INVALID)?;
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
        let spaces = get(doc, resources, b"ColorSpace")?
            .as_dict()
            .map_err(|_| INVALID)?;
        exclude(spaces, &[b"DefaultRGB", b"DefaultGray"])?;
    }
    let objects = get(doc, resources, b"XObject")?
        .as_dict()
        .map_err(|_| INVALID)?;
    let image = get(doc, objects, &name)?.as_stream().map_err(|_| INVALID)?;
    let dict = &image.dict;
    if get(doc, dict, b"Subtype")?.as_name().map_err(|_| INVALID)? != b"Image" {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let encoding = filter(doc, image)?;
    exclude(
        dict,
        &[
            b"Mask",
            b"SMask",
            b"SMaskInData",
            b"Matte",
            b"OC",
            b"Alternates",
            b"OPI",
            b"Ref",
            b"D",
            b"TR",
            b"TR2",
            b"AA",
            b"A",
        ],
    )?;
    if (dict.has(b"Type") && get(doc, dict, b"Type")?.as_name().map_err(|_| INVALID)? != b"XObject")
        || (dict.has(b"ImageMask")
            && get(doc, dict, b"ImageMask")?
                .as_bool()
                .map_err(|_| INVALID)?)
    {
        return Err(UNSUPPORTED_SCAN.into());
    }
    let bits = match get(doc, dict, b"BitsPerComponent")?
        .as_i64()
        .map_err(|_| INVALID)?
    {
        8 => 8,
        n @ (1 | 2 | 4) if matches!(encoding, None | Some(b"FlateDecode")) => n as u8,
        _ => return Err(UNSUPPORTED_SCAN.into()),
    };
    let components = match get(doc, dict, b"ColorSpace")?
        .as_name()
        .map_err(|_| UNSUPPORTED_SCAN)?
    {
        b"DeviceGray" => 1,
        b"DeviceRGB" if bits == 8 => 3,
        _ => return Err(UNSUPPORTED_SCAN.into()),
    };
    let invert = inverted_gray(doc, dict, components)?;
    let dimension = |key: &[u8]| -> Result<u32, String> {
        let n = get(doc, dict, key)?.as_i64().map_err(|_| INVALID)?;
        if n <= 0 {
            return Err(INVALID.into());
        }
        u32::try_from(n).map_err(|_| LIMIT.into())
    };
    let (width, height) = (dimension(b"Width")?, dimension(b"Height")?);
    if height > 4096 || !cover::archive_page_dimensions(width, height) {
        return Err(LIMIT.into());
    }
    let predictor = if dict.has(b"DecodeParms") {
        if !matches!(encoding, Some(b"FlateDecode")) {
            return Err(UNSUPPORTED_SCAN.into());
        }
        flate_predictor(doc, dict, width, components, bits)?
    } else {
        Predictor::Identity
    };
    let raster = match encoding {
        Some(b"DCTDecode") => {
            frame(&image.content, width, height, components)?;
            ScanRaster::Jpeg {
                raw: &image.content,
                invert_gray: invert,
            }
        }
        None | Some(b"FlateDecode") => {
            let mut pixels = samples(
                &image.content,
                encoding.is_some(),
                predictor,
                width,
                height,
                components,
                bits,
            )?;
            if invert {
                // Prediction and packed row padding are already removed.
                let DynamicImage::ImageLuma8(gray) = &mut pixels else {
                    return Err(UNSUPPORTED_SCAN.into());
                };
                let samples: &mut [u8] = gray.as_mut();
                for sample in samples {
                    *sample = 255 - *sample;
                }
            }
            ScanRaster::Pixels(pixels)
        }
        _ => return Err(UNSUPPORTED_SCAN.into()),
    };
    Ok((raster, turns))
}
