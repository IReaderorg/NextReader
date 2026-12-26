//! Inspect every ZIP member before decoding any pixels. Names are used only
//! for ordering and metadata selection, never as filesystem paths.
use super::{INVALID, LIMIT, UNSUPPORTED};
use crate::data::{backup::MAX_ARCHIVE_IMAGES, cover::MAX_RASTER_BYTES, epub};
use std::cmp::Ordering;
use std::collections::HashSet;
use std::io::{Cursor, Read};
use zip::{CompressionMethod, ZipArchive};

const MAX_ENTRIES: usize = 8192;
const MAX_INFO: u64 = 128 * 1024;

pub(super) struct Archive<'a> {
    zip: ZipArchive<Cursor<&'a [u8]>>,
    pub pages: Vec<Page>,
    pub info: Option<usize>,
    pub remaining: usize,
}

pub(super) struct Page {
    pub name: String,
    pub index: usize,
}

impl Page {
    pub fn folder(&self) -> &str {
        self.name.rsplit_once('/').map_or("", |(folder, _)| folder)
    }

    pub fn cover(&self) -> bool {
        self.name
            .rsplit('/')
            .next()
            .and_then(|name| name.rsplit_once('.'))
            .is_some_and(|(stem, _)| stem.eq_ignore_ascii_case("cover"))
    }
}

// Bound the decoder's index before allocating it. A multi-disk, ZIP64 or
// prefixed self-extracting container is unnecessary at these limits.
fn directory(bytes: &[u8]) -> Result<usize, String> {
    if bytes.len() > epub::MAX_ARCHIVE {
        return Err(LIMIT.into());
    }
    let start = bytes.len().saturating_sub(22 + u16::MAX as usize);
    let offset = start
        + bytes[start..]
            .windows(22)
            .rposition(|p| p.starts_with(b"PK\x05\x06"))
            .ok_or(INVALID)?;
    let end = &bytes[offset..];
    let short = |i: usize| usize::from(u16::from_le_bytes([end[i], end[i + 1]]));
    let word = |i: usize| u32::from_le_bytes([end[i], end[i + 1], end[i + 2], end[i + 3]]) as usize;
    if short(4) != 0
        || short(6) != 0
        || short(8) != short(10)
        || offset >= 20 && bytes[offset - 20..offset].starts_with(b"PK\x06\x07")
    {
        return Err(UNSUPPORTED.into());
    }
    if short(10) > MAX_ENTRIES || word(12) > 8 * 1024 * 1024 {
        return Err(LIMIT.into());
    }
    if !bytes.starts_with(b"PK\x03\x04")
        || short(10) == 0
        || end.len() != 22 + short(20)
        || word(16).checked_add(word(12)) != Some(offset)
    {
        return Err(INVALID.into());
    }
    Ok(short(10))
}

fn safe_path(name: &str) -> Result<&str, String> {
    let path = name.strip_suffix('/').unwrap_or(name);
    if name.len() > 512 || path.split('/').count() > 32 {
        return Err(LIMIT.into());
    }
    if path.contains(['\\', ':'])
        || path.chars().any(char::is_control)
        || path
            .split('/')
            .any(|p| p.is_empty() || p.ends_with(['.', ' ']))
    {
        return Err(INVALID.into());
    }
    Ok(path)
}

impl<'a> Archive<'a> {
    pub fn open(bytes: &'a [u8]) -> Result<Self, String> {
        let count = directory(bytes)?;
        let mut zip = ZipArchive::new(Cursor::new(bytes)).map_err(|_| INVALID)?;
        if zip.len() != count
            || zip.has_duplicate_names()
            || zip.has_overlapping_entries().map_err(|_| INVALID)?
        {
            return Err(INVALID.into());
        }
        let mut remaining = epub::MAX_EXPANDED;
        let mut paths = HashSet::new();
        let mut files = HashSet::new();
        let mut pages = Vec::new();
        let mut info = None;
        let mut nested_info = Vec::new();
        for index in 0..count {
            let item = zip.by_index_raw(index).map_err(|_| INVALID)?;
            if item.is_symlink()
                || item.enclosed_name().is_none()
                || item
                    .unix_mode()
                    .is_some_and(|mode| !matches!(mode & 0o170000, 0 | 0o100000 | 0o040000))
            {
                return Err(INVALID.into());
            }
            if item.encrypted()
                || !matches!(
                    item.compression(),
                    CompressionMethod::Stored | CompressionMethod::Deflated
                )
            {
                return Err(UNSUPPORTED.into());
            }
            let name = item.name().map_err(|_| INVALID)?;
            let path = safe_path(&name)?;
            let canonical = path.to_ascii_lowercase();
            if !paths.insert(canonical.clone()) {
                return Err(INVALID.into());
            }
            let size = item.size();
            if size > MAX_RASTER_BYTES as u64
                || size > item.compressed_size().saturating_mul(128).max(64 * 1024)
            {
                return Err(LIMIT.into());
            }
            remaining = remaining.checked_sub(size as usize).ok_or(LIMIT)?;
            if item.is_dir() {
                if size != 0 {
                    return Err(INVALID.into());
                }
                continue;
            }
            files.insert(canonical);
            if path
                .split('/')
                .any(|part| part == "__MACOSX" || part.starts_with("._"))
            {
                continue;
            }
            let (folder, leaf) = path.rsplit_once('/').unwrap_or(("", path));
            if leaf.eq_ignore_ascii_case("ComicInfo.xml") {
                if size > MAX_INFO {
                    return Err(LIMIT.into());
                }
                if folder.is_empty() {
                    info = Some(index);
                } else {
                    nested_info.push((folder.to_owned(), index));
                }
                continue;
            }
            let Some((_, ext)) = leaf.rsplit_once('.') else {
                continue;
            };
            match ext.to_ascii_lowercase().as_str() {
                "jpg" | "jpeg" | "png" | "webp" => {
                    if pages.len() == MAX_ARCHIVE_IMAGES {
                        return Err(LIMIT.into());
                    }
                    if size == 0 {
                        return Err(INVALID.into());
                    }
                    pages.push(Page {
                        name: path.to_owned(),
                        index,
                    });
                }
                "gif" | "bmp" | "avif" | "heif" | "heic" | "tif" | "tiff" | "jxl" | "svg"
                | "jp2" => {
                    // A mixed archive must not silently lose unreadable pages.
                    return Err(UNSUPPORTED.into());
                }
                _ => {} // Non-image extras stay compressed and inert.
            }
        }
        if pages.is_empty()
            || paths.iter().any(|path| {
                path.match_indices('/')
                    .any(|(i, _)| files.contains(&path[..i]))
            })
        {
            return Err(INVALID.into());
        }
        pages.sort_unstable_by(|a, b| natural(&a.name, &b.name));
        // A single enclosing folder is common. Do not assign arbitrary
        // per-chapter metadata to the whole collection.
        if info.is_none()
            && let [(folder, index)] = nested_info.as_slice()
        {
            let prefix = format!("{folder}/");
            if pages.iter().all(|page| page.name.starts_with(&prefix)) {
                info = Some(*index);
            }
        }
        Ok(Self {
            zip,
            pages,
            info,
            remaining,
        })
    }

    pub fn read(&mut self, index: usize) -> Result<Vec<u8>, String> {
        let entry = self.zip.by_index(index).map_err(|_| INVALID)?;
        let size = entry.size();
        if size > MAX_RASTER_BYTES as u64 {
            return Err(LIMIT.into());
        }
        let mut bytes = Vec::with_capacity(size as usize + 1);
        entry
            .take(size + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| INVALID)?;
        if bytes.len() as u64 != size {
            return Err(INVALID.into());
        }
        Ok(bytes)
    }
}

// Compare digit runs by significant length and digits, without integer
// conversion. An arbitrarily long number stays deterministic. Finish ties
// within the component so differently named folders never interleave.
fn natural(a: &str, b: &str) -> Ordering {
    let mut left = a.split('/');
    let mut right = b.split('/');
    loop {
        match (left.next(), right.next()) {
            (Some(a), Some(b)) => {
                let order = component(a.as_bytes(), b.as_bytes()).then_with(|| a.cmp(b));
                if order != Ordering::Equal {
                    return order;
                }
            }
            (Some(_), None) => return Ordering::Greater,
            (None, Some(_)) => return Ordering::Less,
            (None, None) => return Ordering::Equal,
        }
    }
}

fn digits(bytes: &[u8]) -> (&[u8], &[u8]) {
    let count = bytes.iter().take_while(|n| n.is_ascii_digit()).count();
    let (run, rest) = bytes.split_at(count);
    let zeros = run.iter().take_while(|&&n| n == b'0').count();
    (&run[zeros..], rest)
}

fn component(mut a: &[u8], mut b: &[u8]) -> Ordering {
    while let (Some(x), Some(y)) = (a.first(), b.first()) {
        let order = if x.is_ascii_digit() && y.is_ascii_digit() {
            let (left, tail) = digits(a);
            let (right, other) = digits(b);
            a = tail;
            b = other;
            left.len().cmp(&right.len()).then_with(|| left.cmp(right))
        } else {
            a = &a[1..];
            b = &b[1..];
            x.to_ascii_lowercase().cmp(&y.to_ascii_lowercase())
        };
        if order != Ordering::Equal {
            return order;
        }
    }
    a.len().cmp(&b.len())
}
