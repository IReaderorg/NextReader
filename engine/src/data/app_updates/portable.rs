//! Unpack only the signed Windows portable layout from tool/release.py into
//! a fresh sibling directory. The running reader and its data stay in place.
use crate::data::ownership;
use std::{
    collections::HashSet,
    fs::{self, File, OpenOptions},
    io::{Read, Seek, SeekFrom, Write},
    path::Path,
};
use zip::{CompressionMethod, ZipArchive};

const INVALID: &str = "update.signature";
const STORAGE: &str = "update.storage";
const REQUIRED: &[&str] = &[
    "omnira.exe",
    "flutter_windows.dll",
    "omnira_engine.dll",
    "data/app.so",
    "THIRD_PARTY_NOTICES.txt",
];

fn allowed(name: &str) -> bool {
    if name.len() > 512
        || name.split('/').count() > 32
        || name.chars().any(char::is_control)
        || name.contains(['\\', ':', '*', '?', '"', '<', '>', '|'])
    {
        return false;
    }
    for part in name.split('/') {
        if part.is_empty() || part.ends_with(['.', ' ']) {
            return false;
        }
        let stem = part
            .split('.')
            .next()
            .unwrap_or_default()
            .trim_end()
            .to_ascii_uppercase();
        if matches!(
            stem.as_str(),
            "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
        ) || ["COM", "LPT"].iter().any(|prefix| {
            stem.strip_prefix(*prefix).is_some_and(|n| {
                matches!(
                    n,
                    "0" | "1" | "2" | "3" | "4" | "5" | "6" | "7" | "8" | "9" | "¹" | "²" | "³"
                )
            })
        }) {
            return false;
        }
    }
    name.starts_with("data/")
        || REQUIRED.contains(&name)
        || matches!(name, "native_assets.json" | "LICENSE" | "NOTICE.md")
        || (!name.contains('/') && name.ends_with(".dll"))
}

// Release bundles are ordinary single-disk, comment-free ZIPs. Bound the
// central index before asking the decoder to allocate a file table.
fn archive(mut file: File) -> Result<ZipArchive<File>, String> {
    let offset = file.seek(SeekFrom::End(-22)).map_err(|_| INVALID)?;
    let mut end = [0u8; 22];
    file.read_exact(&mut end).map_err(|_| INVALID)?;
    let count = usize::from(u16::from_le_bytes([end[10], end[11]]));
    let size = u32::from_le_bytes([end[12], end[13], end[14], end[15]]);
    let start = u32::from_le_bytes([end[16], end[17], end[18], end[19]]);
    if &end[..8] != b"PK\x05\x06\0\0\0\0"
        || end[8..10] != end[10..12]
        || end[20..] != [0, 0]
        || !(REQUIRED.len()..=8192).contains(&count)
        || size > 8 * 1024 * 1024
        || u64::from(start) + u64::from(size) != offset
    {
        return Err(INVALID.into());
    }
    file.rewind().map_err(|_| STORAGE)?;
    let mut zip = ZipArchive::new(file).map_err(|_| INVALID)?;
    if zip.len() != count
        || zip.has_duplicate_names()
        || zip.has_overlapping_entries().map_err(|_| INVALID)?
    {
        return Err(INVALID.into());
    }
    Ok(zip)
}

// The signed filename selects the x64 archive. Check the machine of the
// staged Windows images too, before publishing a potentially mixed build.
fn check_x64(file: &mut File, length: u64) -> Result<(), String> {
    const AMD64: u16 = 0x8664;
    const PE32_PLUS: u16 = 0x20b;
    if length < 64 {
        return Err(INVALID.into());
    }
    file.rewind().map_err(|_| STORAGE)?;
    let mut dos = [0; 64];
    file.read_exact(&mut dos).map_err(|_| STORAGE)?;
    let offset = u64::from(u32::from_le_bytes([dos[60], dos[61], dos[62], dos[63]]));
    // PE signature, 20-byte COFF header and optional-header magic.
    let mut pe = [0; 26];
    if &dos[..2] != b"MZ" || offset < 64 || offset + pe.len() as u64 > length {
        return Err(INVALID.into());
    }
    file.seek(SeekFrom::Start(offset)).map_err(|_| STORAGE)?;
    file.read_exact(&mut pe).map_err(|_| STORAGE)?;
    let optional = u64::from(u16::from_le_bytes([pe[20], pe[21]]));
    if &pe[..4] != b"PE\0\0"
        || u16::from_le_bytes([pe[4], pe[5]]) != AMD64
        || optional < 2
        || offset + 24 + optional > length
        || u16::from_le_bytes([pe[24], pe[25]]) != PE32_PLUS
    {
        return Err(INVALID.into());
    }
    Ok(())
}

pub(super) fn install(
    file: File,
    selected: &str,
    version: &str,
    active: impl Fn() -> Result<(), String>,
) -> Result<String, String> {
    active()?;
    let parent = Path::new(selected);
    if !parent.is_absolute() {
        return Err(STORAGE.into());
    }
    #[cfg(windows)]
    {
        use std::path::{Component, Prefix};
        if !matches!(parent.components().next(), Some(Component::Prefix(p)) if matches!(p.kind(), Prefix::Disk(_)))
        {
            return Err(STORAGE.into());
        }
    }
    for ancestor in parent.ancestors() {
        let metadata = ancestor.symlink_metadata().map_err(|_| STORAGE)?;
        if !metadata.is_dir() || ownership::link(&metadata) {
            return Err(STORAGE.into());
        }
    }
    let destination = parent.join(format!("Omnira-v{version}"));
    if destination.try_exists().map_err(|_| STORAGE)? {
        return Err("update.exists".into());
    }
    let mut zip = archive(file)?;
    let mut remaining = 512_u64 * 1024 * 1024;
    let mut names = HashSet::new();
    let staging = tempfile::Builder::new()
        .prefix(".omnira-")
        .tempdir_in(parent)
        .map_err(|_| STORAGE)?;
    let mut buffer = vec![0; 64 * 1024];
    for i in 0..zip.len() {
        active()?;
        let mut entry = zip.by_index(i).map_err(|_| INVALID)?;
        let name: &str = &entry.name().map_err(|_| INVALID)?;
        let length = entry.size();
        if !allowed(name)
            || !names.insert(name.to_lowercase())
            || entry.enclosed_name().is_none()
            || entry.encrypted()
            || entry.is_dir()
            || entry.is_symlink()
            || entry
                .unix_mode()
                .is_some_and(|mode| !matches!(mode & 0o170000, 0 | 0o100000))
            || !matches!(
                entry.compression(),
                CompressionMethod::Stored | CompressionMethod::Deflated
            )
            || (length == 0 && REQUIRED.contains(&name))
        {
            return Err(INVALID.into());
        }
        remaining = remaining.checked_sub(length).ok_or(INVALID)?;
        let path = staging.path().join(name);
        fs::create_dir_all(path.parent().ok_or(INVALID)?).map_err(|_| STORAGE)?;
        let windows_image = name == "omnira.exe" || (!name.contains('/') && name.ends_with(".dll"));
        let mut out = ownership::open_single(
            &path,
            OpenOptions::new()
                .read(windows_image)
                .write(true)
                .create_new(true),
        )
        .map_err(|_| STORAGE)?;
        let mut pending = length;
        loop {
            active()?;
            let read = entry.read(&mut buffer).map_err(|_| INVALID)?;
            if read == 0 {
                break;
            }
            pending = pending.checked_sub(read as u64).ok_or(INVALID)?;
            out.write_all(&buffer[..read]).map_err(|_| STORAGE)?;
        }
        if pending != 0 {
            return Err(INVALID.into());
        }
        out.sync_data().map_err(|_| STORAGE)?;
        if windows_image {
            check_x64(&mut out, length)?;
        }
    }
    if REQUIRED
        .iter()
        .any(|name| !names.contains(&name.to_ascii_lowercase()))
    {
        return Err(INVALID.into());
    }
    active()?;
    if destination.try_exists().map_err(|_| STORAGE)? {
        return Err("update.exists".into());
    }
    #[cfg(windows)]
    {
        // A native stream download does not inherit a browser's Internet
        // zone. Preserve the shell's normal security checks on first launch.
        // This is a fixed stream name, never an archive-supplied path.
        let mut zone = OpenOptions::new()
            .create_new(true)
            .write(true)
            .open(staging.path().join("omnira.exe:Zone.Identifier"))
            .map_err(|_| "update.unsupported")?;
        zone.write_all(b"[ZoneTransfer]\r\nZoneId=3\r\n")
            .and_then(|()| zone.sync_data())
            .map_err(|_| STORAGE)?;
    }
    active()?;
    fs::rename(staging.path(), &destination).map_err(|_| STORAGE)?;
    let _ = staging.keep();
    Ok(destination.to_string_lossy().into_owned())
}

#[cfg(test)]
mod tests;
