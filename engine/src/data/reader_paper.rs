//! One user-approved, device-local reader background per profile. No book,
//! preference or backup references this record. Call on an engine worker.
use super::{
    cover::{self, ImageFailure, MAX_RASTER_BYTES},
    ownership,
};
use image::DynamicImage;
use nextreader_source_host::runtime::sha256_hex;
use std::{
    fs::{self, File, OpenOptions},
    io::{ErrorKind, Read, Write},
    path::{Component, Path, PathBuf},
    sync::Arc,
};

pub const MAX_BYTES: usize = MAX_RASTER_BYTES;
const EDGE: u32 = 1440;
const INVALID: &str = "paper.invalid";
const LIMIT: &str = "paper.limit";
const STALE: &str = "paper.stale";
const DAMAGED: &str = "paper.damaged";
const BUSY: &str = "paper.busy";
const STORAGE: &str = "paper.storage";

fn clear_hidden_colors(pixels: &mut image::RgbaImage) {
    for pixel in pixels.pixels_mut() {
        if pixel[3] == 0 {
            pixel.0 = [0; 4];
        }
    }
}

/// Decode before any write. Only pixels go to the preview and the saved copy.
pub fn prepare(data: &[u8]) -> Result<Vec<u8>, String> {
    if data.is_empty() {
        return Err(INVALID.into());
    }
    cover::with_raster(data, true, |image| {
        let mut pixels = image.into_rgba8();
        clear_hidden_colors(&mut pixels);
        if pixels.width().max(pixels.height()) > EDGE {
            pixels = DynamicImage::ImageRgba8(pixels)
                .thumbnail(EDGE, EDGE)
                .into_rgba8();
            // Downsampling can round a faint pixel's alpha back to zero.
            clear_hidden_colors(&mut pixels);
        }
        let mut bytes = cover::bounded_png(pixels, MAX_BYTES)?;
        bytes.shrink_to_fit();
        Ok(bytes)
    })
    .map_err(|error| {
        match error {
            ImageFailure::Invalid => INVALID,
            ImageFailure::Limit | ImageFailure::Input => LIMIT,
            ImageFailure::Unavailable => STORAGE,
        }
        .into()
    })
}

const FOLDER: &str = "reader-paper-v1";
const CURRENT: &str = "current";
const STAGE: &str = ".pending";
const MAGIC: &[u8] = b"NextReader paper v1\n";
const NONCE: usize = 16;
const CHECKSUM: usize = MAGIC.len() + NONCE;
const HEADER: usize = CHECKSUM + 64;

struct Store {
    folder: PathBuf,
    _writer: File,
    _profile: Arc<File>,
}

fn regular_dir(path: &Path) -> bool {
    path.symlink_metadata()
        .is_ok_and(|info| info.is_dir() && !ownership::link(&info))
}

impl Store {
    fn open(db: &str, create: bool) -> Result<Option<Self>, String> {
        let path = Path::new(db);
        let root = path
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        if !ownership::is_profile(path)
            || path.components().any(|part| part == Component::ParentDir)
            || !regular_dir(root)
        {
            return Err(STORAGE.into());
        }
        let profile = ownership::database(db)
            .map_err(|error| {
                if error == "profile.busy" {
                    BUSY
                } else {
                    STORAGE
                }
            })?
            .ok_or(STORAGE)?;
        ownership::database_files(path).map_err(|_| STORAGE)?;
        let folder = root.join(FOLDER);
        if create {
            match fs::create_dir(&folder) {
                Ok(()) => {}
                Err(error) if error.kind() == ErrorKind::AlreadyExists => {}
                Err(_) => return Err(STORAGE.into()),
            }
        } else if folder
            .symlink_metadata()
            .is_err_and(|e| e.kind() == ErrorKind::NotFound)
        {
            return Ok(None);
        }
        if !regular_dir(&folder) {
            return Err(STORAGE.into());
        }
        let writer = ownership::open_single(
            &folder.join(".writer.lock"),
            OpenOptions::new().read(true).write(true).create(true),
        )
        .map_err(|_| STORAGE)?;
        writer.try_lock().map_err(|_| BUSY)?;
        Ok(Some(Self {
            folder,
            _profile: profile,
            _writer: writer,
        }))
    }

    fn record(&self, name: &str) -> Result<Option<Vec<u8>>, String> {
        if !regular_dir(&self.folder) {
            return Err(STORAGE.into());
        }
        let path = self.folder.join(name);
        let file = match ownership::open_single(&path, OpenOptions::new().read(true)) {
            Ok(file) => file,
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(None),
            Err(_) => return Err(STORAGE.into()),
        };
        let limit = (HEADER + MAX_BYTES) as u64;
        let size = file.metadata().map_err(|_| STORAGE)?.len();
        if size > limit {
            return Err(STORAGE.into());
        }
        let mut bytes = Vec::with_capacity(size as usize);
        file.take(limit + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| STORAGE)?;
        if bytes.len() as u64 != size || !bytes.starts_with(MAGIC) {
            return Err(STORAGE.into());
        }
        Ok(Some(bytes))
    }

    fn check(&self, expected: Option<&str>) -> Result<Option<Vec<u8>>, String> {
        let record = self.record(CURRENT)?;
        if record.as_deref().map(sha256_hex).as_deref() != expected {
            return Err(STALE.into());
        }
        Ok(record)
    }

    fn reclaim_stage(&self) -> Result<(), String> {
        if self.record(STAGE)?.is_some() {
            fs::remove_file(self.folder.join(STAGE)).map_err(|_| STORAGE)?;
        }
        Ok(())
    }

    fn sync(&self) -> Result<(), String> {
        #[cfg(unix)]
        File::open(&self.folder)
            .and_then(|folder| folder.sync_all())
            .map_err(|_| STORAGE)?;
        Ok(())
    }
}

/// A damaged marked copy remains selectable for explicit removal. A foreign
/// file never becomes a removable selection.
pub fn selection(db: &str) -> Result<Option<String>, String> {
    let Some(store) = Store::open(db, false)? else {
        return Ok(None);
    };
    Ok(store.record(CURRENT)?.as_deref().map(sha256_hex))
}

pub fn read(db: &str, expected: &str) -> Result<Vec<u8>, String> {
    let record = Store::open(db, false)?
        .ok_or(STALE)?
        .check(Some(expected))?
        .ok_or(STALE)?;
    let pixels = record.get(HEADER..).ok_or(DAMAGED)?;
    if sha256_hex(pixels).as_bytes() != &record[CHECKSUM..HEADER] {
        return Err(DAMAGED.into());
    }
    // A copy restored by the OS is untrusted even with a matching checksum.
    prepare(pixels).map_err(|_| DAMAGED.into())
}

/// None explicitly requires an empty selection. A fresh nonce prevents a
/// confirmation for an old copy from authorizing a later identical reimport.
pub fn replace(db: &str, expected: Option<&str>, data: &[u8]) -> Result<String, String> {
    let pixels = prepare(data)?;
    let store = Store::open(db, expected.is_none())?.ok_or(STALE)?;
    store.check(expected)?;
    store.reclaim_stage()?;
    let mut nonce = [0; NONCE];
    getrandom::fill(&mut nonce).map_err(|_| STORAGE)?;
    let mut bytes = Vec::with_capacity(HEADER + pixels.len());
    bytes.extend_from_slice(MAGIC);
    bytes.extend_from_slice(&nonce);
    bytes.extend_from_slice(sha256_hex(&pixels).as_bytes());
    bytes.extend_from_slice(&pixels);
    let mut temp = tempfile::Builder::new()
        .prefix(STAGE)
        .rand_bytes(0)
        .tempfile_in(&store.folder)
        .map_err(|_| STORAGE)?;
    temp.write_all(&bytes).map_err(|_| STORAGE)?;
    temp.as_file().sync_all().map_err(|_| STORAGE)?;
    let path = store.folder.join(CURRENT);
    if expected.is_some() {
        temp.persist(path).map_err(|_| STORAGE)?;
    } else {
        temp.persist_noclobber(path).map_err(|_| STORAGE)?;
    }
    store.sync()?;
    Ok(sha256_hex(&bytes))
}

pub fn remove(db: &str, expected: &str) -> Result<(), String> {
    let store = Store::open(db, false)?.ok_or(STALE)?;
    store.check(Some(expected))?;
    store.reclaim_stage()?;
    fs::remove_file(store.folder.join(CURRENT)).map_err(|_| STORAGE)?;
    store.sync()
}
