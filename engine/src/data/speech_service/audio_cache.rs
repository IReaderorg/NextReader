//! Only explicit downloads populate this profile-local, disposable WAV cache.
//! Offline reads never enter the transport, even on a miss or damaged file.
use super::{
    BAD_RESPONSE, CANCELLED, MAX_WAVE, REJECTED, SpeechServer, TOO_LARGE, validate_passage,
    validate_payload,
};
use crate::data::ownership;
use crate::domain::hex_digest;
use crate::domain::speech_service::{
    MAX_PASSAGE_UTF16, SpeechCacheCoverage, SpeechCacheInventory, SpeechDownloadReview,
    passage_ends,
};
use crate::domain::waveform;
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions},
    io::{ErrorKind, Read, Write},
    path::{Path, PathBuf},
    sync::Mutex,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

const STORAGE: &str = "speech.storage";
const STALE: &str = "speech.stale";
const BUDGET: u32 = 256 * 1024 * 1024;
const MAX_FILES: usize = 2048;
const MAX_CLIPS: usize = 512;
const MASK_BYTES: usize = MAX_CLIPS / 8;
const APPROVAL_BYTES: usize = MASK_BYTES + 32;
static GENERATION: Mutex<u64> = Mutex::new(0);

fn location(db: &str) -> Result<PathBuf, String> {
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
    Ok(root.join(format!("speech-cache-v1-{}", hex_digest(&digest))))
}

fn directory_exists(dir: &Path) -> Result<bool, String> {
    match dir.symlink_metadata() {
        Ok(meta) if meta.is_dir() && !ownership::link(&meta) => Ok(true),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(false),
        _ => Err(STORAGE.into()),
    }
}

fn directory(db: &str) -> Result<PathBuf, String> {
    let dir = location(db)?;
    if directory_exists(&dir)? {
        return Ok(dir);
    }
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
    if !directory_exists(&dir)? {
        return Err(STORAGE.into());
    }
    Ok(dir)
}

fn wave_name(name: &str) -> bool {
    name.strip_suffix(".wav")
        .is_some_and(|key| key.len() == 64 && key.bytes().all(|c| c.is_ascii_hexdigit()))
}

fn visit_waves(
    dir: &Path,
    mut visit: impl FnMut(&Path, &str) -> Result<(), String>,
) -> Result<(), String> {
    for (i, entry) in fs::read_dir(dir).map_err(|_| STORAGE)?.enumerate() {
        if i >= MAX_FILES + 32 {
            return Err(TOO_LARGE.into());
        }
        let entry = entry.map_err(|_| STORAGE)?;
        if let Some(name) = entry.file_name().to_str().filter(|name| wave_name(name)) {
            visit(&entry.path(), name)?;
        }
    }
    Ok(())
}

fn usage(dir: &Path, clear: bool) -> Result<(u32, usize), String> {
    let mut used = 0u32;
    let mut count = 0;
    visit_waves(dir, |path, _| {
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
        Ok(())
    })?;
    Ok((used, count))
}

pub fn cache_size(db: &str, clear: bool) -> Result<u32, String> {
    let mut generation = GENERATION.lock().map_err(|_| STORAGE)?;
    if clear {
        *generation = generation.wrapping_add(1);
    }
    usage(&directory(db)?, clear).map(|(bytes, _)| bytes)
}

fn open_clip(path: &Path) -> Result<Option<File>, String> {
    match ownership::open_single(path, OpenOptions::new().read(true)) {
        Ok(file) => Ok(Some(file)),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
        Err(_) => Err(STORAGE.into()),
    }
}

fn read(path: &Path) -> Result<Option<Vec<u8>>, String> {
    let Some(file) = open_clip(path)? else {
        return Ok(None);
    };
    let mut bytes = Vec::new();
    file.take(MAX_WAVE as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| STORAGE)?;
    validate_payload(&bytes).map_err(|_| BAD_RESPONSE)?;
    Ok(Some(bytes))
}

fn voice_key(server: &SpeechServer) -> Result<Sha256, String> {
    Ok(Sha256::new()
        .chain_update(serde_json::to_vec(server).map_err(|_| REJECTED)?)
        .chain_update([0]))
}

fn clip_key(voice: &Sha256, passage: &str) -> [u8; 32] {
    voice
        .clone()
        .chain_update(passage.as_bytes())
        .finalize()
        .into()
}

fn clip_name(key: &[u8; 32]) -> String {
    format!("{}.wav", hex_digest(key))
}

fn clip_path(dir: &Path, key: &[u8; 32]) -> PathBuf {
    dir.join(clip_name(key))
}

type FileStamp = (u64, u128);

fn file_stamp(file: &File) -> Result<FileStamp, String> {
    let meta = file.metadata().map_err(|_| STORAGE)?;
    let modified = meta
        .modified()
        .map_err(|_| STORAGE)?
        .duration_since(UNIX_EPOCH)
        .map_err(|_| STORAGE)?;
    Ok((meta.len(), modified.as_nanos()))
}

fn valid_review(revision: &str) -> bool {
    revision.len() == 64
        && revision
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

struct Inventory {
    summary: SpeechCacheInventory,
    files: BTreeMap<String, FileStamp>,
}

// Hold GENERATION throughout both the review and the removal preflight.
// The inventory includes damaged regular files too. Only their metadata is
// needed to review disk usage, never the WAV headers or samples.
fn inventory(dir: &Path, generation: u64) -> Result<Inventory, String> {
    let mut files = BTreeMap::new();
    let mut bytes = 0u32;
    if directory_exists(dir)? {
        visit_waves(dir, |path, name| {
            if files.len() == MAX_FILES {
                return Err(TOO_LARGE.into());
            }
            let file = open_clip(path)?.ok_or(STALE)?;
            let stamp = file_stamp(&file)?;
            if stamp.0 > MAX_WAVE as u64 {
                return Err(TOO_LARGE.into());
            }
            bytes = bytes
                .checked_add(stamp.0 as u32)
                .filter(|n| *n <= BUDGET)
                .ok_or(TOO_LARGE)?;
            if files.insert(name.to_owned(), stamp).is_some() {
                return Err(STALE.into());
            }
            Ok(())
        })?;
    }
    let mut hash = Sha256::new()
        .chain_update(b"speech-cache-inventory.v1\0")
        .chain_update(dir.as_os_str().as_encoded_bytes())
        .chain_update([0])
        .chain_update(generation.to_be_bytes());
    // The name and both stamp components are fixed width.
    for (name, (size, modified)) in &files {
        hash.update(name.as_bytes());
        hash.update(size.to_be_bytes());
        hash.update(modified.to_be_bytes());
    }
    Ok(Inventory {
        summary: SpeechCacheInventory {
            bytes,
            clips: files.len() as u32,
            revision: hex_digest(&hash.finalize()),
        },
        files,
    })
}

pub fn cache_inventory(db: &str) -> Result<SpeechCacheInventory, String> {
    let generation = GENERATION.lock().map_err(|_| STORAGE)?;
    Ok(inventory(&location(db)?, *generation)?.summary)
}

fn minimum_age(days: u32) -> Result<Duration, String> {
    if !(1..=365).contains(&days) {
        return Err(REJECTED.into());
    }
    Ok(Duration::from_secs(u64::from(days) * 86_400))
}

fn aged(mut current: Inventory, age: Duration) -> Result<Inventory, String> {
    // Sample once after inspecting every file. The full digest already binds
    // profile, generation, sorted names, sizes and nanosecond timestamps.
    // Bind membership rather than the clock so a review remains usable until
    // a file changes or crosses the age boundary.
    let cutoff = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| STORAGE)?
        .checked_sub(age)
        .map(|time| time.as_nanos());
    let mut hash = Sha256::new()
        .chain_update(b"speech-cache-aged-inventory.v1\0")
        .chain_update(age.as_secs().to_be_bytes())
        .chain_update(current.summary.revision.as_bytes());
    let mut bytes = 0u32;
    current.files.retain(|name, (size, modified)| {
        if cutoff.is_none_or(|limit| *modified > limit) {
            return false;
        }
        hash.update(name.as_bytes());
        bytes += *size as u32; // Subset of the bounded full inventory.
        true
    });
    current.summary = SpeechCacheInventory {
        bytes,
        clips: current.files.len() as u32,
        revision: hex_digest(&hash.finalize()),
    };
    Ok(current)
}

pub fn aged_inventory(db: &str, days: u32) -> Result<SpeechCacheInventory, String> {
    let age = minimum_age(days)?;
    let generation = GENERATION.lock().map_err(|_| STORAGE)?;
    Ok(aged(inventory(&location(db)?, *generation)?, age)?.summary)
}

fn remove_reviewed(dir: &Path, name: &str, stamp: FileStamp) -> Result<(), String> {
    if !wave_name(name) || !directory_exists(dir)? {
        return Err(STALE.into());
    }
    let path = dir.join(name);
    let file = open_clip(&path)?.ok_or(STALE)?;
    if file_stamp(&file)? != stamp {
        return Err(STALE.into());
    }
    fs::remove_file(path).map_err(|err| match err.kind() {
        ErrorKind::NotFound => STALE.into(),
        _ => STORAGE.into(),
    })
}

pub fn clear_inventory(db: &str, revision: &str) -> Result<(), String> {
    clear_reviewed(db, revision, None)
}

pub fn clear_aged_inventory(db: &str, days: u32, revision: &str) -> Result<(), String> {
    clear_reviewed(db, revision, Some(minimum_age(days)?))
}

fn clear_reviewed(db: &str, revision: &str, age: Option<Duration>) -> Result<(), String> {
    if !valid_review(revision) {
        return Err(REJECTED.into());
    }
    let mut generation = GENERATION.lock().map_err(|_| STORAGE)?;
    let dir = location(db)?;
    let current = inventory(&dir, *generation).map_err(|error| {
        // An over-budget inventory could not have been reviewed.
        if error == TOO_LARGE {
            STALE.into()
        } else {
            error
        }
    })?;
    if location(db)? != dir {
        return Err(STALE.into());
    }
    let current = match age {
        Some(age) => aged(current, age)?,
        None => current,
    };
    if current.summary.revision != revision {
        return Err(STALE.into());
    }
    if age.is_some() && current.files.is_empty() {
        return Ok(());
    }
    // Earlier syntheses cannot publish while we hold the lock. Invalidate
    // them on the first successful removal, or an approved empty full clear.
    let mut files = current.files.into_iter();
    if let Some((name, stamp)) = files.next() {
        remove_reviewed(&dir, &name, stamp)?;
    }
    *generation = generation.wrapping_add(1);
    for (name, stamp) in files {
        remove_reviewed(&dir, &name, stamp)?;
    }
    Ok(())
}

struct PlannedClip {
    first: [u32; 2],
    uses: u32,
}

struct ChapterPlan {
    voice: Sha256,
    keys: BTreeMap<[u8; 32], PlannedClip>,
    clips: u32,
}

fn chapter_plan(
    server: SpeechServer,
    passage: &str,
    platform: &str,
) -> Result<ChapterPlan, String> {
    let (text, plan) = planned_text(passage, platform)?;
    let voice = voice_key(&super::validate(server)?)?;
    let mut keys = BTreeMap::new();
    for pair in plan.chunks_exact(2) {
        let phrase =
            String::from_utf16(&text[pair[0] as usize..pair[1] as usize]).map_err(|_| REJECTED)?;
        validate_passage(&phrase)?;
        let clip = keys
            .entry(clip_key(&voice, &phrase))
            .or_insert(PlannedClip {
                first: [pair[0], pair[1]],
                uses: 0,
            });
        clip.uses += 1;
    }
    Ok(ChapterPlan {
        voice,
        keys,
        clips: (plan.len() / 2) as u32,
    })
}

struct ClipHeader<'a> {
    size: u64,
    modified: u128,
    header: &'a [u8],
}

fn inspect_clip<'a>(
    path: &Path,
    buffer: &'a mut [u8],
    bytes: &mut u32,
) -> Result<Option<ClipHeader<'a>>, String> {
    let Some(mut file) = open_clip(path)? else {
        return Ok(None);
    };
    let (size, modified) = file_stamp(&file)?;
    if size > MAX_WAVE as u64 {
        return Ok(None);
    }
    let header = &mut buffer[..(size as usize).min(waveform::MAX_HEADER)];
    file.read_exact(header)
        .map_err(|error| match error.kind() {
            ErrorKind::UnexpectedEof => STALE,
            _ => STORAGE,
        })?;
    // Damaged clips are misses. Explicit download already owns repair.
    if waveform::validate(header, size as u32).is_err() {
        return Ok(None);
    }
    *bytes = bytes
        .checked_add(size as u32)
        .filter(|n| *n <= BUDGET)
        .ok_or(TOO_LARGE)?;
    Ok(Some(ClipHeader {
        size,
        modified,
        header,
    }))
}

/// Return the first UTF-16 range of each missing clip, in playback order.
pub fn cache_download_plan(
    db: &str,
    server: SpeechServer,
    passage: String,
    platform: String,
) -> Result<Vec<u32>, String> {
    cache_reviewed_plan(db, server, passage, platform, None).map(|review| review.missing)
}

struct MissingClips {
    scope: [u8; 32],
    mask: [u8; MASK_BYTES],
    ranges: Vec<[u32; 2]>,
}

impl MissingClips {
    fn seal(&self, mask: &[u8]) -> [u8; APPROVAL_BYTES] {
        let digest = Sha256::new()
            .chain_update(b"speech-cache-download.v1\0")
            .chain_update(self.scope)
            .chain_update(mask)
            .finalize();
        let mut token = [0; APPROVAL_BYTES];
        token[..MASK_BYTES].copy_from_slice(mask);
        token[MASK_BYTES..].copy_from_slice(&digest);
        token
    }
}

/// Earlier chapters in an approved batch can populate shared phrases.
/// A new miss still needs a fresh review, even if the total count shrank.
pub fn cache_reviewed_plan(
    db: &str,
    server: SpeechServer,
    passage: String,
    platform: String,
    approval: Option<String>,
) -> Result<SpeechDownloadReview, String> {
    let expected = approval
        .map(|value| {
            if value.len() != APPROVAL_BYTES * 4 / 3 {
                return Err(REJECTED);
            }
            let raw = URL_SAFE_NO_PAD.decode(value).map_err(|_| REJECTED)?;
            <[u8; APPROVAL_BYTES]>::try_from(raw).map_err(|_| REJECTED)
        })
        .transpose()?;
    let mut plan = MissingClips {
        scope: [0; 32],
        mask: [0; MASK_BYTES],
        ranges: Vec::new(),
    };
    let coverage = inspect_chapter(db, server, &passage, &platform, None, Some(&mut plan))?;
    if let Some(expected) = expected {
        let approved = &expected[..MASK_BYTES];
        if plan.seal(approved) != expected
            || plan
                .mask
                .iter()
                .zip(approved)
                .any(|(&now, &old)| now & !old != 0)
        {
            return Err(STALE.into());
        }
    }
    plan.ranges.sort_unstable();
    Ok(SpeechDownloadReview {
        coverage,
        approval: URL_SAFE_NO_PAD.encode(plan.seal(&plan.mask)),
        missing: plan.ranges.into_iter().flatten().collect(),
    })
}

/// Inspect only the files named by the playback plan. No synthesis request,
/// credential access or cache creation is needed, even for an offline miss.
pub fn cache_chapter(
    db: &str,
    server: SpeechServer,
    passage: String,
    platform: String,
    review: Option<String>,
) -> Result<SpeechCacheCoverage, String> {
    inspect_chapter(db, server, &passage, &platform, review, None)
}

fn inspect_chapter(
    db: &str,
    server: SpeechServer,
    passage: &str,
    platform: &str,
    review: Option<String>,
    mut missing: Option<&mut MissingClips>,
) -> Result<SpeechCacheCoverage, String> {
    if review.as_deref().is_some_and(|id| !valid_review(id)) {
        return Err(REJECTED.into());
    }
    let ChapterPlan { voice, keys, clips } = chapter_plan(server, passage, platform)?;
    let dir = location(db)?;
    let scope = voice
        .chain_update(b"speech-cache-review.v1\0")
        .chain_update(dir.as_os_str().as_encoded_bytes())
        .chain_update([0])
        .chain_update(platform.as_bytes())
        .chain_update([0])
        .chain_update(passage.as_bytes());
    let scoped = |generation: u64| scope.clone().chain_update(generation.to_be_bytes());
    let mut generation = GENERATION.lock().map_err(|_| STORAGE)?;
    let mut digest = scoped(*generation);
    if let Some(plan) = &mut missing {
        // Bind voice, location, platform, complete text and clear generation.
        // Only the exact removal revision below includes file metadata.
        plan.scope = digest.clone().finalize().into();
    }
    let mut available = 0;
    let mut bytes = 0u32;
    let mut selected = Vec::new();
    let exists = directory_exists(&dir)?;
    if exists || missing.is_some() {
        let mut buffer = vec![0; if exists { waveform::MAX_HEADER } else { 0 }];
        // Sorted unique keys give each phrase a stable bit independent of
        // which files exist. The first occurrence supplies the playback range.
        for (ordinal, (key, clip)) in keys.into_iter().enumerate() {
            let inspected = if exists {
                inspect_clip(&clip_path(&dir, &key), &mut buffer, &mut bytes)?
            } else {
                None
            };
            let Some(ClipHeader {
                size,
                modified,
                header,
            }) = inspected
            else {
                if let Some(plan) = &mut missing {
                    plan.mask[ordinal / 8] |= 1 << (ordinal % 8);
                    plan.ranges.push(clip.first);
                }
                continue;
            };
            available += clip.uses;
            digest.update(key);
            digest.update(size.to_be_bytes());
            digest.update(modified.to_be_bytes());
            digest.update(header);
            if review.is_some() {
                selected.push((key, (size, modified)));
            }
        }
    }
    let mut result = SpeechCacheCoverage {
        clips,
        available,
        bytes,
        revision: hex_digest(&digest.finalize()),
    };
    let Some(expected) = review else {
        return Ok(result);
    };
    if expected != result.revision || location(db)? != dir {
        return Err(STALE.into());
    }
    if selected.is_empty() {
        return Ok(result);
    }
    if !directory_exists(&dir)? {
        return Err(STALE.into());
    }
    // No earlier in-flight synthesis may publish after a reviewed removal.
    *generation = generation.wrapping_add(1);
    for (key, stamp) in selected {
        remove_reviewed(&dir, &clip_name(&key), stamp)?;
    }
    result.available = 0;
    result.bytes = 0;
    result.revision = hex_digest(&scoped(*generation).finalize());
    Ok(result)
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
    let key = clip_key(&voice_key(&server)?, &passage);
    let dir = directory(db)?;
    let path = clip_path(&dir, &key);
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
    planned_text(passage, platform).map(|(_, offsets)| offsets)
}

fn planned_text(passage: &str, platform: &str) -> Result<(Vec<u16>, Vec<u32>), String> {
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
    Ok((text, result))
}
