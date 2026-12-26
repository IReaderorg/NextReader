//! Optional, in-memory source operations. A resolved reference is only data:
//! the caller still needs the ordinary host policy and grant for every fetch.
use crate::policy::validate_public_https_url;
use image::{
    DynamicImage, ImageDecoder, Limits,
    codecs::{jpeg::JpegDecoder, png::PngDecoder, webp::WebPDecoder},
};
use roxmltree::{Document, Node, ParsingOptions};
use serde::Serialize;
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    io::{Cursor, Read},
    sync::Mutex,
};
use url::Url;
use zip::{CompressionMethod, ZipArchive};

const INVALID: &str = "source.invalid_response";
const LIMIT: &str = "source.limit";
const UNSUPPORTED: &str = "source.unsupported";
const PERMISSION: &str = "source.permission";
const MIB: usize = 1024 * 1024;
const MAX_DIMENSION: u32 = 4096;
const MAX_DECODED: u64 = 16 * MIB as u64;
const MAX_FILES: usize = 256;
const MAX_ENTRIES: usize = 2048;
const MAX_URL: usize = 4096;
type Asset<T> = Result<T, &'static str>;

pub(super) fn execute(name: &str, input: &Value) -> Result<Value, String> {
    match name {
        "image" => raster(input),
        "archive_list" => archive(input, false),
        "archive_entry" => archive(input, true),
        "playlist" => playlist(input),
        _ => Err(UNSUPPORTED),
    }
    .map_err(str::to_owned)
}

fn bytes(input: &Value) -> Asset<Vec<u8>> {
    let values = input["bytes"].as_array().ok_or(INVALID)?;
    if values.len() > MIB {
        return Err(LIMIT);
    }
    if values.is_empty() {
        return Err(INVALID);
    }
    values
        .iter()
        .map(|value| {
            value
                .as_u64()
                .and_then(|n| u8::try_from(n).ok())
                .ok_or(INVALID)
        })
        .collect()
}

fn dimension(input: &Value, key: &str) -> Asset<u32> {
    let Some(value) = input.get(key) else {
        return Ok(MAX_DIMENSION);
    };
    let n = value.as_u64().filter(|n| *n != 0).ok_or(INVALID)?;
    if n > u64::from(MAX_DIMENSION) {
        return Err(LIMIT);
    }
    Ok(n as u32)
}

fn image_error(error: image::ImageError) -> &'static str {
    match error {
        image::ImageError::Limits(_) => LIMIT,
        image::ImageError::Unsupported(_) => UNSUPPORTED,
        _ => INVALID,
    }
}

fn decode(mut decoder: impl ImageDecoder, mut limits: Limits) -> Asset<DynamicImage> {
    let (width, height) = decoder.dimensions();
    limits.check_dimensions(width, height).map_err(|_| LIMIT)?;
    let pixels = u64::from(width) * u64::from(height);
    if pixels == 0 || pixels > MAX_DECODED / 4 || decoder.total_bytes() > MAX_DECODED {
        return Err(LIMIT);
    }
    limits.reserve(decoder.total_bytes()).map_err(|_| LIMIT)?;
    decoder.set_limits(limits).map_err(|_| LIMIT)?;
    let orientation = decoder.orientation().map_err(image_error)?;
    let mut image = DynamicImage::from_decoder(decoder).map_err(image_error)?;
    image.apply_orientation(orientation);
    Ok(image)
}

fn raster(input: &Value) -> Asset<Value> {
    let width = dimension(input, "width")?;
    let height = dimension(input, "height")?;
    let rotation = match input.get("rotate") {
        None => 0,
        Some(value) => value.as_u64().ok_or(INVALID)?,
    };
    if !matches!(rotation, 0 | 90 | 180 | 270) {
        return Err(INVALID);
    }
    // A guest cannot multiply simultaneous full-size raster allocations.
    static DECODE: Mutex<()> = Mutex::new(());
    let _lane = DECODE.try_lock().map_err(|_| LIMIT)?;
    let source = bytes(input)?;
    let cursor = Cursor::new(source.as_slice());
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_DIMENSION);
    limits.max_image_height = Some(MAX_DIMENSION);
    limits.max_alloc = Some(2 * MAX_DECODED);
    let image = if source.starts_with(b"\x89PNG\r\n\x1a\n") {
        if !source.ends_with(b"\0\0\0\0IEND\xaeB\x60\x82") {
            return Err(INVALID);
        }
        let decoder = PngDecoder::with_limits(cursor, limits.clone()).map_err(image_error)?;
        if decoder.is_apng().map_err(image_error)? {
            return Err(UNSUPPORTED);
        }
        decode(decoder, limits)?
    } else if source.starts_with(&[0xff, 0xd8, 0xff]) {
        if !source.ends_with(&[0xff, 0xd9]) {
            return Err(INVALID);
        }
        decode(JpegDecoder::new(cursor).map_err(image_error)?, limits)?
    } else if source.starts_with(b"RIFF") && source.get(8..12) == Some(b"WEBP") {
        let decoder = WebPDecoder::new(cursor).map_err(image_error)?;
        if decoder.has_animation() {
            return Err(UNSUPPORTED);
        }
        decode(decoder, limits)?
    } else {
        return Err(UNSUPPORTED);
    };
    let image = match rotation {
        90 => image.rotate90(),
        180 => image.rotate180(),
        270 => image.rotate270(),
        _ => image,
    };
    let image = if image.width() > width || image.height() > height {
        image.thumbnail(width, height)
    } else {
        image
    };
    let (width, height) = (image.width(), image.height());
    let cap = (width as usize * height as usize * 5 + 8192).min(MIB);
    let mut png = vec![0; cap];
    let mut out = Cursor::new(png.as_mut_slice());
    // Re-encode pixels only. Embedded profiles, metadata and original file
    // trailers cannot travel through the normalized result.
    DynamicImage::ImageRgba8(image.into_rgba8())
        .write_to(&mut out, image::ImageFormat::Png)
        .map_err(|_| LIMIT)?;
    let length = out.position() as usize;
    png.truncate(length);
    Ok(json!({"width":width, "height":height, "bytes":png}))
}

fn directory_count(data: &[u8]) -> Asset<usize> {
    // Limit the central directory before the ZIP decoder builds its index.
    let start = data.len().saturating_sub(22 + u16::MAX as usize);
    let offset = start
        + data[start..]
            .windows(22)
            .rposition(|w| w.starts_with(b"PK\x05\x06"))
            .ok_or(INVALID)?;
    let end = &data[offset..];
    let short = |i: usize| usize::from(u16::from_le_bytes([end[i], end[i + 1]]));
    if short(4) != 0 || short(6) != 0 || short(8) != short(10) || end.len() != 22 + short(20) {
        return Err(INVALID);
    }
    if short(10) > MAX_FILES || offset >= 20 && data[offset - 20..offset].starts_with(b"PK\x06\x07")
    {
        return Err(LIMIT);
    }
    Ok(short(10))
}

fn safe_name(name: &str) -> Asset<()> {
    if name.len() > 512 || name.split('/').count() > 32 {
        return Err(LIMIT);
    }
    let path = name.strip_suffix('/').unwrap_or(name);
    if path.contains(['\\', ':'])
        || path.chars().any(char::is_control)
        || path
            .split('/')
            .any(|part| matches!(part, "" | "." | "..") || part.ends_with([' ', '.']))
    {
        return Err(PERMISSION);
    }
    Ok(())
}

fn archive(input: &Value, extract: bool) -> Asset<Value> {
    let target = if extract {
        let name = input["entry"].as_str().ok_or(INVALID)?;
        safe_name(name)?;
        Some(name)
    } else {
        None
    };
    let data = bytes(input)?;
    let count = directory_count(&data)?;
    let mut zip = ZipArchive::new(Cursor::new(data.as_slice())).map_err(|_| INVALID)?;
    if zip.len() != count
        || zip.has_duplicate_names()
        || zip.has_overlapping_entries().map_err(|_| INVALID)?
    {
        return Err(INVALID);
    }
    let mut names = HashSet::new();
    let mut listing = Vec::new();
    let mut selected = None;
    let mut remaining = 8 * MIB as u64;
    // Inspect the entire directory even when the requested file is first.
    for index in 0..count {
        let file = zip.by_index_raw(index).map_err(|_| INVALID)?;
        if file.encrypted()
            || file.is_symlink()
            || file.enclosed_name().is_none()
            || file
                .unix_mode()
                .is_some_and(|mode| !matches!(mode & 0o170000, 0 | 0o100000 | 0o040000))
        {
            return Err(PERMISSION);
        }
        if !matches!(
            file.compression(),
            CompressionMethod::Stored | CompressionMethod::Deflated
        ) {
            return Err(UNSUPPORTED);
        }
        let name = file.name().map_err(|_| INVALID)?;
        safe_name(&name)?;
        if !names.insert(name.trim_end_matches('/').to_owned()) {
            return Err(INVALID);
        }
        let size = file.size();
        if size > MIB as u64 || size > file.compressed_size().saturating_mul(128).max(64 * 1024) {
            return Err(LIMIT);
        }
        remaining = remaining.checked_sub(size).ok_or(LIMIT)?;
        if file.is_dir() {
            if size > 0 {
                return Err(INVALID);
            }
            continue;
        }
        if target == Some(name.as_ref()) {
            selected = Some((index, size));
        }
        if !extract {
            listing.push(json!({"name":name, "size":size}));
        }
    }
    if !extract {
        return Ok(Value::Array(listing));
    }
    let (index, size) = selected.ok_or(INVALID)?;
    let mut body = Vec::with_capacity(size as usize);
    zip.by_index(index)
        .map_err(|_| INVALID)?
        .take(size + 1)
        .read_to_end(&mut body)
        .map_err(|_| INVALID)?;
    if body.len() as u64 != size {
        return Err(INVALID);
    }
    serde_json::to_value(body).map_err(|_| INVALID)
}

// Templates, byte-range addressing and protected media are not direct clear
// entries. Do not silently turn any of them into a full-resource URL.
fn resolve(base: Option<&Url>, raw: &str) -> Asset<Url> {
    if raw.len() > MAX_URL {
        return Err(LIMIT);
    }
    if raw.is_empty()
        || raw.contains(['\\', '|', '{', '}'])
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(INVALID);
    }
    let authority = raw
        .strip_prefix("//")
        .or_else(|| raw.split_once("://").map(|(_, s)| s));
    if authority.is_some_and(|s| {
        s.split(['/', '?', '#'])
            .next()
            .is_some_and(|a| a.contains('@'))
    }) {
        return Err(PERMISSION);
    }
    let url = match base {
        Some(origin) => origin.join(raw),
        None => Url::parse(raw),
    }
    .map_err(|_| INVALID)?;
    if url.as_str().len() > MAX_URL {
        return Err(LIMIT);
    }
    if url.domain().is_some_and(|domain| !domain.contains('.')) {
        return Err(PERMISSION);
    }
    // This host policy is purely syntactic. Never use validate_request_url
    // here: a playlist descriptor must not even perform DNS resolution.
    validate_public_https_url(url.as_str()).map_err(|_| PERMISSION)
}

#[derive(Default, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct Metadata {
    #[serde(skip_serializing_if = "Option::is_none")]
    title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    bandwidth: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    width: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    height: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    duration_ms: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    mime_type: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    codecs: Option<String>,
}

struct Playlist {
    entries: Vec<Value>,
    remaining: usize,
}

impl Playlist {
    fn add(&mut self, kind: &str, url: &Url, metadata: &Metadata) -> Asset<()> {
        if self.entries.len() >= MAX_ENTRIES {
            return Err(LIMIT);
        }
        let mut item = serde_json::to_value(metadata).map_err(|_| INVALID)?;
        item["kind"] = Value::String(kind.to_owned());
        item["url"] = Value::String(url.as_str().to_owned());
        let size = serde_json::to_vec(&item).map_err(|_| INVALID)?.len() + 1;
        self.remaining = self.remaining.checked_sub(size).ok_or(LIMIT)?;
        self.entries.push(item);
        Ok(())
    }

    fn finish(self, format: &str, live: bool) -> Asset<Value> {
        if self.entries.iter().all(|item| item["kind"] == "init") {
            return Err(INVALID);
        }
        let mut result = json!({"format":format, "live":live});
        result["entries"] = Value::Array(self.entries);
        Ok(result)
    }
}

fn playlist(input: &Value) -> Asset<Value> {
    let text = input["text"].as_str().ok_or(INVALID)?;
    if text.len() > MIB / 2 {
        return Err(LIMIT);
    }
    if text
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
    {
        return Err(INVALID);
    }
    let text = text.trim_start_matches('\u{feff}').trim();
    let base = resolve(None, input["base"].as_str().ok_or(INVALID)?)?;
    let list = Playlist {
        entries: Vec::new(),
        remaining: 2 * MIB - 64,
    };
    if text.starts_with('<') {
        dash(list, &base, text)
    } else {
        m3u(list, &base, text)
    }
}

fn label(value: &str) -> Asset<String> {
    let value = value.trim();
    if value.len() > 512 {
        return Err(LIMIT);
    }
    if value.chars().any(char::is_control) {
        return Err(INVALID);
    }
    Ok(value.to_owned())
}

fn positive(value: &str) -> Asset<u32> {
    value.parse().ok().filter(|n| *n > 0).ok_or(INVALID)
}

fn duration(value: &str) -> Asset<u32> {
    let seconds: f64 = value.parse().map_err(|_| INVALID)?;
    if !seconds.is_finite() || seconds < 0.0 {
        return Err(INVALID);
    }
    let millis = (seconds * 1000.0).round();
    if millis > f64::from(u32::MAX) {
        return Err(LIMIT);
    }
    Ok(millis as u32)
}

// HLS attributes use quotes around comma-bearing lists such as CODECS.
pub fn attributes(mut input: &str) -> Asset<HashMap<String, &str>> {
    let mut fields = HashMap::new();
    while !input.is_empty() {
        if fields.len() >= 32 {
            return Err(LIMIT);
        }
        let (key, tail) = input.split_once('=').ok_or(INVALID)?;
        let key = key.trim().to_ascii_uppercase();
        if key.is_empty() || !key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') {
            return Err(INVALID);
        }
        let tail = tail.trim_start();
        let (value, rest) = if let Some(quoted) = tail.strip_prefix('"') {
            let (value, rest) = quoted.split_once('"').ok_or(INVALID)?;
            let rest = rest.trim_start();
            (
                value,
                if rest.is_empty() {
                    ""
                } else {
                    rest.strip_prefix(',').ok_or(INVALID)?
                },
            )
        } else {
            tail.split_once(',').unwrap_or((tail, ""))
        };
        if fields.insert(key, value.trim()).is_some() {
            return Err(INVALID);
        }
        input = rest.trim_start();
    }
    Ok(fields)
}

fn stream(fields: &HashMap<String, &str>) -> Asset<Metadata> {
    if fields.contains_key("BYTERANGE") || fields.contains_key("KEYFORMAT") {
        return Err(UNSUPPORTED);
    }
    let mut item = Metadata {
        title: fields.get("NAME").map(|s| label(s)).transpose()?,
        bandwidth: fields.get("BANDWIDTH").map(|s| positive(s)).transpose()?,
        codecs: fields.get("CODECS").map(|s| label(s)).transpose()?,
        duration_ms: fields.get("DURATION").map(|s| duration(s)).transpose()?,
        ..Default::default()
    };
    if let Some(size) = fields.get("RESOLUTION") {
        let (width, height) = size.split_once(['x', 'X']).ok_or(INVALID)?;
        item.width = Some(positive(width)?);
        item.height = Some(positive(height)?);
    }
    Ok(item)
}

fn track(value: &str, hls: bool) -> Asset<Metadata> {
    let mut quoted = false;
    let split = value.find(|c| {
        if c == '"' {
            quoted = !quoted;
        }
        c == ',' && !quoted
    });
    let (info, title) = split.map_or((value, ""), |i| (&value[..i], &value[i + 1..]));
    let seconds = info.split_ascii_whitespace().next().ok_or(INVALID)?;
    Ok(Metadata {
        title: (!title.trim().is_empty())
            .then(|| label(title))
            .transpose()?,
        duration_ms: if seconds == "-1" && !hls {
            None
        } else {
            Some(duration(seconds)?)
        },
        ..Default::default()
    })
}

fn m3u(mut list: Playlist, base: &Url, text: &str) -> Asset<Value> {
    let hls = text.lines().any(|line| {
        line.trim_start()
            .get(..7)
            .is_some_and(|tag| tag.eq_ignore_ascii_case("#EXT-X-"))
    });
    let header = text.split_ascii_whitespace().next().ok_or(INVALID)?;
    if !header.eq_ignore_ascii_case("#EXTM3U")
        && (hls || !text.starts_with("https://") && !base.path().ends_with(".m3u"))
    {
        return Err(INVALID);
    }
    let mut pending = None;
    let mut ended = false;
    let mut segments = false;
    for line in text.lines().map(str::trim).filter(|s| !s.is_empty()) {
        if line.len() > 8192 {
            return Err(LIMIT);
        }
        if line.contains('\r') {
            return Err(INVALID);
        }
        if !line.starts_with('#') {
            let (kind, item) = pending
                .take()
                .unwrap_or((if hls { "segment" } else { "media" }, Metadata::default()));
            segments |= kind == "segment";
            list.add(kind, &resolve(Some(base), line)?, &item)?;
            continue;
        }
        let (tag, body) = line.split_once(':').unwrap_or((line, ""));
        let key = tag.trim().to_ascii_uppercase();
        match key.as_str() {
            "#EXT-X-KEY" => {
                let fields = attributes(body)?;
                if fields.len() != 1 || fields.get("METHOD") != Some(&"NONE") {
                    return Err(UNSUPPORTED);
                }
            }
            "#EXT-X-SESSION-KEY"
            | "#EXT-X-BYTERANGE"
            | "#EXT-X-DEFINE"
            | "#EXT-X-CONTENT-STEERING"
            | "#KODIPROP"
            | "#EXTVLCOPT" => return Err(UNSUPPORTED),
            "#EXT-X-ENDLIST" => ended = true,
            "#EXT-X-PLAYLIST-TYPE" if body.trim().eq_ignore_ascii_case("VOD") => ended = true,
            "#EXT-X-STREAM-INF" | "#EXTINF" => {
                if pending.is_some() {
                    return Err(INVALID);
                }
                pending = Some(if key == "#EXTINF" {
                    (if hls { "segment" } else { "media" }, track(body, hls)?)
                } else {
                    ("variant", stream(&attributes(body)?)?)
                });
            }
            "#EXT-X-MEDIA" | "#EXT-X-MAP" | "#EXT-X-I-FRAME-STREAM-INF" | "#EXT-X-PART" => {
                let fields = attributes(body)?;
                let Some(url) = fields.get("URI") else {
                    if key == "#EXT-X-MEDIA" {
                        continue;
                    }
                    return Err(INVALID);
                };
                let kind = match key.as_str() {
                    "#EXT-X-MAP" => "init",
                    "#EXT-X-I-FRAME-STREAM-INF" => "variant",
                    "#EXT-X-PART" => "segment",
                    _ => "media",
                };
                segments |= kind == "segment";
                list.add(kind, &resolve(Some(base), url)?, &stream(&fields)?)?;
            }
            _ => {}
        }
    }
    if pending.is_some() {
        return Err(INVALID);
    }
    list.finish(if hls { "hls" } else { "m3u" }, hls && segments && !ended)
}

fn dash(mut list: Playlist, base: &Url, text: &str) -> Asset<Value> {
    if text.contains("<!DOCTYPE") || text.contains("<!ENTITY") {
        return Err(UNSUPPORTED);
    }
    let options = ParsingOptions {
        nodes_limit: 16_384,
        ..Default::default()
    };
    let doc = Document::parse_with_options(text, options).map_err(|_| INVALID)?;
    let root = doc.root_element();
    if root.tag_name().name() != "MPD" {
        return Err(INVALID);
    }
    let live = match root.attribute("type") {
        None | Some("static") => false,
        Some("dynamic") => true,
        _ => return Err(INVALID),
    };
    // Reject protection and external resolution anywhere, including in an
    // inherited adaptation set or a representation we would otherwise skip.
    for node in doc.descendants().filter(Node::is_element) {
        if node.ancestors().take(17).count() > 16 {
            return Err(LIMIT);
        }
        let name = node.tag_name().name();
        if [
            "ContentProtection",
            "pssh",
            "pro",
            "laurl",
            "license",
            "SegmentTemplate",
            "SegmentTimeline",
            "SegmentBase",
            "Location",
            "PatchLocation",
        ]
        .iter()
        .any(|tag| name.eq_ignore_ascii_case(tag))
            || node.attributes().any(|a| {
                matches!(
                    a.name(),
                    "href"
                        | "base"
                        | "default_KID"
                        | "mediaRange"
                        | "indexRange"
                        | "range"
                        | "initialization"
                        | "encryption"
                )
            })
        {
            return Err(UNSUPPORTED);
        }
    }
    dash_scope(&mut list, root, base, false, Metadata::default(), 0)?;
    list.finish("dash", live)
}

fn dash_scope(
    list: &mut Playlist,
    node: Node<'_, '_>,
    inherited: &Url,
    direct: bool,
    mut item: Metadata,
    depth: u8,
) -> Asset<()> {
    if depth > 4 {
        return Err(LIMIT);
    }
    let mut local_base = None;
    let mut segments = None;
    for child in node.children().filter(Node::is_element) {
        match child.tag_name().name() {
            "BaseURL" => {
                if local_base.is_some() || child.children().any(|n| n.is_element()) {
                    return Err(UNSUPPORTED);
                }
                let reference = child.text().ok_or(INVALID)?.trim();
                local_base = Some(resolve(Some(inherited), reference)?);
            }
            "Label" => item.title = child.text().map(label).transpose()?,
            "SegmentList" if segments.replace(child).is_some() => return Err(INVALID),
            _ => {}
        }
    }
    let base = local_base.as_ref().unwrap_or(inherited);
    let direct = direct || local_base.is_some();
    for (name, field) in [
        ("width", &mut item.width),
        ("height", &mut item.height),
        ("bandwidth", &mut item.bandwidth),
    ] {
        if let Some(value) = node.attribute(name) {
            *field = Some(positive(value)?);
        }
    }
    if let Some(value) = node.attribute("codecs") {
        item.codecs = Some(label(value)?);
    }
    if let Some(value) = node.attribute("mimeType") {
        item.mime_type = Some(label(value)?);
    }
    let mut nested = false;
    for child in node.children().filter(Node::is_element) {
        if matches!(
            child.tag_name().name(),
            "Period" | "AdaptationSet" | "Representation"
        ) {
            if segments.is_some() {
                return Err(UNSUPPORTED);
            }
            nested = true;
            dash_scope(list, child, base, direct, item.clone(), depth + 1)?;
        }
    }
    if nested {
        return Ok(());
    }
    if let Some(segments) = segments {
        return dash_segments(list, segments, base, item);
    }
    if !direct || base.path().ends_with('/') {
        return Err(UNSUPPORTED);
    }
    let kind = if node.tag_name().name() == "Representation" {
        "variant"
    } else {
        "media"
    };
    list.add(kind, base, &item)
}

fn dash_segments(
    list: &mut Playlist,
    segments: Node<'_, '_>,
    base: &Url,
    mut item: Metadata,
) -> Asset<()> {
    let timescale = positive(segments.attribute("timescale").unwrap_or("1"))?;
    let duration = segments.attribute("duration").map(positive).transpose()?;
    let mut found = false;
    for child in segments.children().filter(Node::is_element) {
        let (kind, attribute) = match child.tag_name().name() {
            "Initialization" => ("init", "sourceURL"),
            "SegmentURL" => ("segment", "media"),
            _ => return Err(UNSUPPORTED),
        };
        let url = resolve(Some(base), child.attribute(attribute).ok_or(INVALID)?)?;
        item.duration_ms = None;
        if kind == "segment" {
            found = true;
            if let Some(ticks) = duration {
                let ms = u64::from(ticks) * 1000 / u64::from(timescale);
                item.duration_ms = Some(ms.try_into().map_err(|_| LIMIT)?);
            }
        }
        list.add(kind, &url, &item)?;
    }
    if !found {
        return Err(INVALID);
    }
    Ok(())
}
