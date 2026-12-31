//! Native app updates only. The release tag determines all three URLs. No
//! asset name, redirect destination or executable path comes from the UI.
use super::version;
use crate::data::{ownership, service_http};
use crate::domain::app_updates::{AppUpdateCacheStats, AppUpdateProgress};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use ring::signature::{ED25519, UnparsedPublicKey};
use sha2::{Digest, Sha256};
use std::{
    fs::{self, File, OpenOptions},
    io::{Read, Seek, Write},
    path::{Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};
use url::Url;

const INVALID: &str = "update.signature";
const NETWORK: &str = "update.network";
const STORAGE: &str = "update.storage";
const BUSY: &str = "update.busy";
const CANCELLED: &str = "update.cancelled";
const UNSUPPORTED: &str = "update.unsupported";
const MAX_PACKAGE: usize = 256 * 1024 * 1024;
const RELEASES: &str = "https://github.com/IReaderorg/Omnira/releases/download";

/// Keep only the reviewed package. A dialog that loses its session can
/// cancel a download but cannot release or install a newer dialog's files.
static ACTIVE: Mutex<Option<Arc<Transfer>>> = Mutex::new(None);

struct Transfer {
    id: String,
    version: String,
    started: Instant,
    cancelled: AtomicBool,
    received_bytes: AtomicU64,
    total_bytes: AtomicU64,
    cached: AtomicBool,
    ready: Mutex<Option<Verified>>,
}

impl Transfer {
    fn new(id: &str, version: &str) -> Self {
        Self {
            id: id.into(),
            version: version.into(),
            started: Instant::now(),
            cancelled: AtomicBool::new(false),
            received_bytes: AtomicU64::new(0),
            total_bytes: AtomicU64::new(0),
            cached: AtomicBool::new(false),
            ready: Mutex::new(None),
        }
    }

    fn snapshot(&self) -> AppUpdateProgress {
        AppUpdateProgress {
            received_bytes: self
                .received_bytes
                .load(Ordering::Acquire)
                .min(u32::MAX as u64) as u32,
            total_bytes: self
                .total_bytes
                .load(Ordering::Acquire)
                .min(u32::MAX as u64) as u32,
            cached: self.cached.load(Ordering::Acquire),
        }
    }

    fn check(&self) -> Result<(), String> {
        if self.cancelled.load(Ordering::Acquire)
            || self.started.elapsed() >= Duration::from_secs(30 * 60)
        {
            return Err(CANCELLED.into());
        }
        Ok(())
    }
}

struct Verified {
    file: PathBuf,
    digest: [u8; 32],
    remove_on_drop: AtomicBool,
}

impl Drop for Verified {
    fn drop(&mut self) {
        if self.remove_on_drop.load(Ordering::Acquire) {
            let _ = fs::remove_file(&self.file);
        }
    }
}

impl Verified {
    fn reopen(&self, transfer: &Transfer) -> Result<File, String> {
        transfer.check()?;
        let mut options = OpenOptions::new();
        #[cfg(windows)]
        {
            use std::os::windows::fs::OpenOptionsExt;
            use windows_sys::Win32::Storage::FileSystem::FILE_SHARE_READ;
            options.share_mode(FILE_SHARE_READ);
        }
        let mut file =
            ownership::open_single(&self.file, options.read(true)).map_err(|_| INVALID)?;
        let size = file.metadata().map_err(|_| STORAGE)?.len();
        if size == 0 || size > MAX_PACKAGE as u64 {
            self.remove_on_drop.store(true, Ordering::Release);
            return Err(INVALID.into());
        }
        let digest = copy_verified(transfer, &mut file, &mut std::io::sink(), Some(size), false)?;
        if digest != self.digest {
            self.remove_on_drop.store(true, Ordering::Release);
            return Err(INVALID.into());
        }
        file.rewind().map_err(|_| STORAGE)?;
        Ok(file)
    }
}

fn newer(installed: &str, requested: &str) -> Result<(), String> {
    let current = version(installed).ok_or("update.version")?;
    let target = version(requested).ok_or("update.version")?;
    if !target.pre.is_empty()
        || !target.build.is_empty()
        || target.to_string() != requested
        || !target.cmp_precedence(&current).is_gt()
    {
        return Err("update.version".into());
    }
    Ok(())
}

pub(crate) fn download(
    id: &str,
    cache: &str,
    installed: &str,
    requested: &str,
    approved: bool,
) -> Result<(), String> {
    if !approved {
        return Err("update.consent".into());
    }
    newer(installed, requested)?;
    if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(CANCELLED.into());
    }
    let suffix = match (std::env::consts::OS, std::env::consts::ARCH) {
        ("android", "aarch64") => "android-arm64.apk",
        ("android", "arm") => "android-armeabi-v7a.apk",
        ("android", "x86_64") => "android-x86_64.apk",
        ("windows", "x86_64") => "windows-x64.zip",
        _ => return Err(UNSUPPORTED.into()),
    };
    let cache = Path::new(cache);
    let metadata = cache.symlink_metadata().map_err(|_| STORAGE)?;
    if !cache.is_absolute() || !metadata.is_dir() || ownership::link(&metadata) {
        return Err(STORAGE.into());
    }
    let transfer = Arc::new(Transfer::new(id, requested));
    {
        let mut active = ACTIVE.lock().map_err(|_| BUSY)?;
        if active.as_ref().is_some_and(|other| other.check().is_ok()) {
            return Err(BUSY.into());
        }
        *active = Some(transfer.clone());
    }
    let name = format!("Omnira-v{requested}-{suffix}");
    let result = (|| {
        let file = fetch(&transfer, cache, &name, &release_key()?)?;
        transfer.check()?;
        *transfer.ready.lock().map_err(|_| BUSY)? = Some(file);
        Ok(())
    })();
    if result.is_err() {
        discard(id)?;
    }
    result
}

pub(crate) fn install(
    id: &str,
    requested: &str,
    destination: &str,
    approved: bool,
) -> Result<String, String> {
    if !approved {
        return Err("update.consent".into());
    }
    let transfer = ACTIVE
        .lock()
        .map_err(|_| BUSY)?
        .as_ref()
        .filter(|item| item.id == id && item.version == requested)
        .cloned()
        .ok_or(CANCELLED)?;
    let ready = transfer.ready.try_lock().map_err(|_| BUSY)?;
    let package = ready.as_ref().ok_or(CANCELLED)?;
    let file = package.reopen(&transfer)?;
    transfer.check()?;
    if cfg!(target_os = "android") && destination.is_empty() {
        // The private cache path stays native. PackageInstaller also requires
        // matching installed signers, application ID and a higher build number.
        return package
            .file
            .file_name()
            .and_then(|name| name.to_str())
            .map(str::to_owned)
            .ok_or_else(|| STORAGE.into());
    }
    #[cfg(windows)]
    {
        super::portable::install(file, destination, requested, || transfer.check())
    }
    #[cfg(not(windows))]
    {
        drop(file);
        Err(UNSUPPORTED.into())
    }
}

pub(crate) fn progress(id: &str) -> Option<AppUpdateProgress> {
    let active = ACTIVE.lock().ok()?;
    let item = active.as_ref().filter(|item| item.id == id)?;
    if item.check().is_err() {
        return None;
    }
    Some(item.snapshot())
}

fn is_cached_package_name(name: &str) -> bool {
    name.starts_with("omnira-update-cached") && (name.ends_with(".apk") || name.ends_with(".zip"))
}

fn cached_package_filename(release_version: &str, asset_name: &str, hex: &str) -> String {
    let ext = if asset_name.ends_with(".apk") {
        "apk"
    } else {
        "zip"
    };
    let safe_version = release_version.replace('.', "_");
    format!("omnira-update-cached_v{safe_version}-{hex}.{ext}")
}

fn cached_package_version(name: &str) -> Option<semver::Version> {
    let rest = name.strip_prefix("omnira-update-cached_v")?;
    let (raw_version, _) = rest.split_once('-')?;
    version(&raw_version.replace('_', "."))
}

fn active_cached_path() -> Option<PathBuf> {
    let active = ACTIVE.lock().ok()?;
    let item = active.as_ref()?;
    if item.check().is_err() {
        return None;
    }
    let ready = item.ready.try_lock().ok()?;
    ready.as_ref().map(|verified| verified.file.clone())
}

pub(crate) fn cache_stats(cache: &str, clear: bool) -> Result<AppUpdateCacheStats, String> {
    let cache = Path::new(cache);
    if !cache.is_absolute() {
        return Err(STORAGE.into());
    }
    let Ok(metadata) = cache.symlink_metadata() else {
        return Ok(AppUpdateCacheStats {
            file_count: 0,
            total_bytes: 0,
        });
    };
    if !metadata.is_dir() || ownership::link(&metadata) {
        return Err(STORAGE.into());
    }
    let protected = active_cached_path();
    let mut file_count = 0u32;
    let mut total_bytes = 0u64;
    if let Ok(entries) = fs::read_dir(cache) {
        for entry in entries.flatten() {
            let path = entry.path();
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if !is_cached_package_name(name) {
                continue;
            }
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if !meta.is_file() {
                continue;
            }
            if clear && protected.as_ref() != Some(&path) && fs::remove_file(&path).is_ok() {
                continue;
            }
            file_count = file_count.saturating_add(1);
            total_bytes = total_bytes.saturating_add(meta.len());
        }
    }
    Ok(AppUpdateCacheStats {
        file_count,
        total_bytes: total_bytes.min(u32::MAX as u64) as u32,
    })
}

pub(crate) fn prune_cache(cache: &str, installed: &str) -> Result<u32, String> {
    let current = version(installed).ok_or("update.version")?;
    let cache = Path::new(cache);
    if !cache.is_absolute() {
        return Err(STORAGE.into());
    }
    let Ok(metadata) = cache.symlink_metadata() else {
        return Ok(0);
    };
    if !metadata.is_dir() || ownership::link(&metadata) {
        return Err(STORAGE.into());
    }
    let protected = active_cached_path();
    let mut removed = 0u32;
    if let Ok(entries) = fs::read_dir(cache) {
        for entry in entries.flatten() {
            let path = entry.path();
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
                continue;
            };
            if !is_cached_package_name(name) || protected.as_ref() == Some(&path) {
                continue;
            }
            let Some(cached_ver) = cached_package_version(name) else {
                continue;
            };
            if !cached_ver.cmp_precedence(&current).is_gt() && fs::remove_file(&path).is_ok() {
                removed = removed.saturating_add(1);
            }
        }
    }
    Ok(removed)
}

pub(crate) fn discard(id: &str) -> Result<(), String> {
    let mut active = ACTIVE.lock().map_err(|_| BUSY)?;
    if active.as_ref().is_some_and(|item| item.id == id)
        && let Some(old) = active.take()
    {
        old.cancelled.store(true, Ordering::Release);
    }
    Ok(())
}

fn release_key() -> Result<[u8; 32], String> {
    const PUBLIC: &str = include_str!("../../../../release-signing.pub");
    const ED25519_SPKI: &[u8] = &[
        0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0,
    ];
    let encoded: String = PUBLIC
        .lines()
        .filter(|line| !line.starts_with("-----"))
        .collect();
    let der = STANDARD.decode(encoded).map_err(|_| INVALID)?;
    der.strip_prefix(ED25519_SPKI)
        .ok_or(INVALID)?
        .try_into()
        .map_err(|_| INVALID.into())
}

fn signed_digest(
    sums: &[u8],
    signature: &[u8],
    public: &[u8],
    name: &str,
) -> Result<[u8; 32], String> {
    // Verify the original signed bytes before parsing any checksum. Binding
    // the exact filename also binds the release, architecture and platform.
    UnparsedPublicKey::new(&ED25519, public)
        .verify(sums, signature)
        .map_err(|_| INVALID)?;
    let mut digest = None;
    for line in std::str::from_utf8(sums).map_err(|_| INVALID)?.lines() {
        let (hex, filename) = line.split_once("  ").ok_or(INVALID)?;
        if filename != name {
            continue;
        }
        if digest.is_some() || hex.len() != 64 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(INVALID.into());
        }
        let mut bytes = [0; 32];
        for (i, byte) in bytes.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&hex[i * 2..i * 2 + 2], 16).map_err(|_| INVALID)?;
        }
        digest = Some(bytes);
    }
    digest.ok_or_else(|| INVALID.into())
}

fn asset_location(location: &str) -> bool {
    Url::parse(location).is_ok_and(|url| {
        url.origin().ascii_serialization() == "https://release-assets.githubusercontent.com"
            && url.username().is_empty()
            && url.password().is_none()
            && url.fragment().is_none()
            && url.path().starts_with("/github-production-release-asset/")
    })
}

fn get(transfer: &Transfer, name: &str, limit: usize) -> Result<service_http::Response, String> {
    let send = |url: &str, body_limit| {
        transfer.check()?;
        service_http::send(
            "GET",
            url,
            &[
                ("User-Agent", "Omnira"),
                ("Accept", "application/octet-stream"),
            ],
            None,
            body_limit,
        )
        .map_err(|error| match error.as_str() {
            "service.limit" => INVALID.to_owned(),
            _ => NETWORK.to_owned(),
        })
    };
    // The transport checks Content-Length before exposing the status. A
    // redirect can carry a small HTML body longer than the raw signature.
    // Drop that body unopened. The actual asset is still bounded below.
    let mut response = send(
        &format!("{RELEASES}/v{}/{name}", transfer.version),
        limit.max(16 * 1024),
    )?;
    if matches!(response.status, 302 | 307) {
        let location = response
            .location
            .take()
            .filter(|url| asset_location(url))
            .ok_or(INVALID)?;
        drop(response);
        response = send(&location, limit)?;
    }
    match response.status {
        200 if response.content_length.is_none_or(|n| n <= limit as u64) => Ok(response),
        404 => Err("update.missing".into()),
        403 | 429 => Err("update.limited".into()),
        500..=599 => Err(NETWORK.into()),
        _ => Err(INVALID.into()),
    }
}

fn fetch(transfer: &Transfer, cache: &Path, name: &str, public: &[u8]) -> Result<Verified, String> {
    let small = |name: &str, limit| -> Result<Vec<u8>, String> {
        let response = get(transfer, name, limit)?;
        let mut data = Vec::new();
        response
            .body
            .take(limit as u64 + 1)
            .read_to_end(&mut data)
            .map_err(|_| NETWORK)?;
        if data.len() > limit
            || response
                .content_length
                .is_some_and(|n| n != data.len() as u64)
        {
            return Err(INVALID.into());
        }
        Ok(data)
    };
    let sums = small("SHA256SUMS", 64 * 1024)?;
    let signature = small("SHA256SUMS.sig", 64)?;
    let digest = signed_digest(&sums, &signature, public, name)?;
    let hex = crate::domain::hex_digest(&digest);
    // Keep a deterministic version-tagged filename in the private cache
    // directory so granting Android's "Install unknown apps" permission never
    // loses the already-downloaded APK, and stale APKs can be auto-pruned once
    // the installed version catches up.
    let cached_name = cached_package_filename(&transfer.version, name, &hex);
    let cached_path = cache.join(&cached_name);
    let candidate = Verified {
        file: cached_path.clone(),
        digest,
        remove_on_drop: AtomicBool::new(false),
    };
    if let Ok(existing) = candidate.reopen(transfer) {
        let size = existing.metadata().map(|m| m.len()).unwrap_or(0);
        transfer.cached.store(true, Ordering::Release);
        transfer.total_bytes.store(size, Ordering::Release);
        transfer.received_bytes.store(size, Ordering::Release);
        return Ok(candidate);
    }
    // Remove any stale or corrupted cached file before downloading fresh bytes.
    let _ = fs::remove_file(&cached_path);

    let mut response = get(transfer, name, MAX_PACKAGE)?;
    transfer.check()?;
    transfer.cached.store(false, Ordering::Release);
    transfer
        .total_bytes
        .store(response.content_length.unwrap_or(0), Ordering::Release);
    transfer.received_bytes.store(0, Ordering::Release);
    let suffix = if name.ends_with(".apk") {
        format!("-{hex}.apk")
    } else {
        ".zip".to_owned()
    };
    let mut file = tempfile::Builder::new()
        .prefix("omnira-update-")
        .suffix(&suffix)
        .tempfile_in(cache)
        .map_err(|_| STORAGE)?;
    if copy_verified(
        transfer,
        &mut response.body,
        &mut file,
        response.content_length,
        true,
    )? != digest
    {
        return Err(INVALID.into());
    }
    file.as_file().sync_all().map_err(|_| STORAGE)?;
    // Clean up older cached update packages before persisting the new verified copy.
    if let Ok(entries) = fs::read_dir(cache) {
        for entry in entries.flatten() {
            let path = entry.path();
            if path != cached_path
                && path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(is_cached_package_name)
            {
                let _ = fs::remove_file(path);
            }
        }
    }
    file.persist(&cached_path).map_err(|_| STORAGE)?;
    Ok(Verified {
        file: cached_path,
        digest,
        remove_on_drop: AtomicBool::new(false),
    })
}

fn copy_verified(
    transfer: &Transfer,
    source: &mut impl Read,
    output: &mut impl Write,
    expected: Option<u64>,
    track_progress: bool,
) -> Result<[u8; 32], String> {
    let mut sha = Sha256::new();
    let mut bytes = 0u64;
    let mut buffer = vec![0; 64 * 1024];
    loop {
        transfer.check()?;
        let count = source.read(&mut buffer).map_err(|_| NETWORK)?;
        if count == 0 {
            break;
        }
        bytes += count as u64;
        if bytes > MAX_PACKAGE as u64 {
            return Err(INVALID.into());
        }
        transfer.check()?;
        sha.update(&buffer[..count]);
        output.write_all(&buffer[..count]).map_err(|_| STORAGE)?;
        if track_progress {
            transfer.received_bytes.store(bytes, Ordering::Release);
        }
    }
    if bytes == 0 || expected.is_some_and(|length| length != bytes) {
        return Err(INVALID.into());
    }
    if track_progress && expected.is_none() {
        transfer.total_bytes.store(bytes, Ordering::Release);
    }
    Ok(sha.finalize().into())
}

#[cfg(test)]
mod tests;
