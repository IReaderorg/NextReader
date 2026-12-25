//! Only explicit downloads populate this profile-local, disposable WAV cache.
//! Offline reads never enter the transport, even on a miss or damaged file.
use super::{
    BAD_RESPONSE, CANCELLED, MAX_WAVE, REJECTED, SpeechServer, TOO_LARGE, validate_passage,
    validate_payload,
};
use crate::data::ownership;
use crate::domain::hex_digest;
use crate::domain::speech_service::{MAX_PASSAGE_UTF16, passage_ends};
use sha2::{Digest, Sha256};
use std::{
    fs::{self, OpenOptions},
    io::{ErrorKind, Read, Write},
    path::{Path, PathBuf},
    sync::Mutex,
};

const STORAGE: &str = "speech.storage";
const BUDGET: u32 = 256 * 1024 * 1024;
const MAX_FILES: usize = 2048;
const MAX_CLIPS: usize = 512;
static GENERATION: Mutex<u64> = Mutex::new(0);

fn directory(db: &str) -> Result<PathBuf, String> {
    let path = Path::new(db);
    if !path.is_absolute()
        || !path
            .symlink_metadata()
            .is_ok_and(|m| m.is_file() && !ownership::link(&m))
    {
        return Err(STORAGE.into());
    }
    let name = path.file_name().and_then(|n| n.to_str()).ok_or(STORAGE)?;
    let root = path
        .parent()
        .ok_or(STORAGE)?
        .canonicalize()
        .map_err(|_| STORAGE)?;
    let digest = Sha256::digest(name.as_bytes());
    let dir = root.join(format!("speech-cache-v1-{}", hex_digest(&digest)));
    let builder = fs::DirBuilder::new();
    #[cfg(unix)]
    let builder = {
        use std::os::unix::fs::DirBuilderExt;
        let mut builder = builder;
        builder.mode(0o700);
        builder
    };
    if let Err(e) = builder.create(&dir)
        && e.kind() != ErrorKind::AlreadyExists
    {
        return Err(STORAGE.into());
    }
    if !dir
        .symlink_metadata()
        .is_ok_and(|m| m.is_dir() && !ownership::link(&m))
    {
        return Err(STORAGE.into());
    }
    Ok(dir)
}

fn usage(dir: &Path, clear: bool) -> Result<(u32, usize), String> {
    let mut used = 0u32;
    let mut count = 0;
    for (i, entry) in fs::read_dir(dir).map_err(|_| STORAGE)?.enumerate() {
        if i >= MAX_FILES + 32 {
            return Err(TOO_LARGE.into());
        }
        let entry = entry.map_err(|_| STORAGE)?;
        let path = entry.path();
        let name = entry.file_name();
        let Some(key) = name.to_str().and_then(|n| n.strip_suffix(".wav")) else {
            continue;
        };
        if key.len() != 64 || !key.bytes().all(|c| c.is_ascii_hexdigit()) {
            continue;
        }
        let meta = path.symlink_metadata().map_err(|_| STORAGE)?;
        if !meta.is_file() || ownership::link(&meta) {
            return Err(STORAGE.into());
        }
        if clear {
            fs::remove_file(path).map_err(|_| STORAGE)?;
        } else {
            count += 1;
            used = used.saturating_add(u32::try_from(meta.len()).unwrap_or(u32::MAX));
        }
    }
    Ok((used, count))
}

pub fn cache_size(db: &str, clear: bool) -> Result<u32, String> {
    let mut generation = GENERATION.lock().map_err(|_| STORAGE)?;
    if clear {
        *generation = generation.wrapping_add(1);
    }
    usage(&directory(db)?, clear).map(|(bytes, _)| bytes)
}

fn read(path: &Path) -> Result<Option<Vec<u8>>, String> {
    let file = match ownership::open_single(path, OpenOptions::new().read(true)) {
        Ok(file) => file,
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(STORAGE.into()),
    };
    let mut bytes = Vec::new();
    file.take(MAX_WAVE as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| STORAGE)?;
    validate_payload(&bytes).map_err(|_| BAD_RESPONSE)?;
    Ok(Some(bytes))
}

pub fn cache(
    db: &str,
    server: SpeechServer,
    passage: String,
    action: &str,
    approved: bool,
    request_id: String,
) -> Result<Vec<u8>, String> {
    let downloading = match action {
        "download" if approved => true,
        "replay" => false,
        _ => return Err(REJECTED.into()),
    };
    cached(db, server, passage, downloading, request_id, None)
}

pub(super) fn cached(
    db: &str,
    server: SpeechServer,
    passage: String,
    downloading: bool,
    request_id: String,
    secret: Option<&str>,
) -> Result<Vec<u8>, String> {
    validate_passage(&passage)?;
    let server = super::validate(server)?;
    let key = Sha256::new()
        .chain_update(serde_json::to_vec(&server).map_err(|_| REJECTED)?)
        .chain_update([0])
        .chain_update(passage.as_bytes())
        .finalize();
    let dir = directory(db)?;
    let path = dir.join(format!("{}.wav", hex_digest(&key)));
    let generation = {
        let guard = GENERATION.lock().map_err(|_| STORAGE)?;
        match read(&path) {
            Ok(Some(bytes)) => return Ok(if downloading { Vec::new() } else { bytes }),
            Ok(None) if !downloading => return Err(STORAGE.into()),
            Err(error) if downloading && error == BAD_RESPONSE => {
                fs::remove_file(&path).map_err(|_| STORAGE)?;
            }
            Err(error) => return Err(error),
            Ok(None) => {}
        }
        *guard
    };
    let (bytes, _) = super::synthesize_with_key(server, &passage, downloading, request_id, secret)?;
    let guard = GENERATION.lock().map_err(|_| STORAGE)?;
    if generation != *guard || dir != directory(db)? {
        return Err(CANCELLED.into());
    }
    if read(&path)?.is_some() {
        return Ok(Vec::new());
    }
    let (used, count) = usage(&dir, false)?;
    if count >= MAX_FILES || used.saturating_add(bytes.len() as u32) > BUDGET {
        return Err(TOO_LARGE.into());
    }
    let mut temp = tempfile::NamedTempFile::new_in(&dir).map_err(|_| STORAGE)?;
    temp.write_all(&bytes).map_err(|_| STORAGE)?;
    temp.as_file().sync_all().map_err(|_| STORAGE)?;
    temp.persist_noclobber(path).map_err(|_| STORAGE)?;
    Ok(Vec::new())
}

/// Match each existing renderer's UTF-16 boundaries with merging disabled.
/// Keep all paragraph starts independently playable after a manual seek.
pub fn cache_plan(passage: &str, platform: &str) -> Result<Vec<u32>, String> {
    if passage.len() > 256 * 1024 {
        return Err(TOO_LARGE.into());
    }
    if !matches!(platform, "web" | "android" | "windows") || passage.contains('\0') {
        return Err(REJECTED.into());
    }
    let text: Vec<u16> = passage.encode_utf16().collect();
    let line = |c| matches!(c, 10 | 13 | 0x2028 | 0x2029);
    let space = |c: u16| match platform {
        "windows" => matches!(c, 9..=13 | 32 | 0x2028 | 0x2029),
        "android" => {
            matches!(c, 9..=13 | 28..=32 | 160 | 0x1680 | 0x2000..=0x200a | 0x2028 | 0x2029 | 0x202f | 0x205f | 0x3000)
        }
        _ => c <= 32 || c == 0xfeff || char::from_u32(c.into()).is_some_and(char::is_whitespace),
    };
    let mut result = Vec::new();
    let mut start = 0;
    while start < text.len() {
        if space(text[start]) {
            start += 1;
            continue;
        }
        let mut end = start;
        if platform == "web" {
            while end < text.len() && !line(text[end]) {
                end += 1;
            }
            let mut trimmed = end;
            while trimmed > start && space(text[trimmed - 1]) {
                trimmed -= 1;
            }
            let paragraph = String::from_utf16(&text[start..trimmed]).map_err(|_| REJECTED)?;
            let mut from = start;
            for cut in passage_ends(&paragraph)? {
                let to = start + cut as usize;
                if !text[from..to].iter().all(|&c| space(c)) {
                    result.extend([from as u32, to as u32]);
                }
                from = to;
            }
        } else {
            let bound = text.len().min(start + MAX_PASSAGE_UTF16);
            let mut word = bound;
            while end < bound && !line(text[end]) {
                if space(text[end]) {
                    word = end;
                }
                end += 1;
            }
            if end == bound && bound < text.len() {
                end = word;
                if (0xd800..=0xdbff).contains(&text[end - 1]) {
                    end -= 1;
                }
            }
            result.extend([start as u32, end as u32]);
        }
        if result.len() > MAX_CLIPS * 2 {
            return Err(TOO_LARGE.into());
        }
        start = end;
    }
    if result.is_empty() {
        return Err(REJECTED.into());
    }
    Ok(result)
}
