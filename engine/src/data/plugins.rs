//! Explicitly installed data extensions, independent of source permissions.
//! Checking the catalog is the only discovery operation that uses the network.
pub mod dependencies;
mod package;
mod registry;
#[cfg(test)]
mod tests;
pub mod tools;

use super::wasm_sources::{download_package, repositories, source_guard, source_write_guard};
use crate::domain::plugins::{PluginItem, PluginLibrary, PluginOffer};
use nextreader_source_host::policy::validate_public_https_url;
use nextreader_source_host::repository::is_valid_source_id;
use nextreader_source_host::runtime::sha256_hex;
use serde::Deserialize;
use std::collections::BTreeSet;

pub use dependencies::preview_install;
pub use package::inspect;
pub use registry::{change, list};

pub const MAX_BYTES: usize = 32 * 1024;
const MAX_INDEX: usize = 2 * 1024 * 1024;
const MAX_ITEMS: usize = 128;
const INVALID: &str = "plugin.invalid";
const UNSUPPORTED: &str = "plugin.unsupported";
const MISMATCH: &str = "plugin.mismatch";
const STORAGE: &str = "plugin.storage";
const NETWORK: &str = "plugin.network";
const CONFLICT: &str = "plugin.conflict";
const STALE: &str = "plugin.stale";
const LIMIT: &str = "plugin.limit";

fn label(value: &str, max: usize) -> bool {
    !value.is_empty() && value.len() <= max && value.trim() == value &&
        !value.chars().any(|c| c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{2028}' | '\u{2029}'))
}

pub fn digest(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
}

pub fn metadata(info: &PluginOffer) -> Result<(), String> {
    if info.abi != 1 || !tools::supported(&info.kind) {
        return Err(UNSUPPORTED.into());
    }
    if !is_valid_source_id(&info.id)
        || !info.id.as_bytes()[0].is_ascii_alphanumeric()
        || !label(&info.name, 96)
        || !label(&info.author, 96)
        || !label(&info.description, 512)
        || !(1..=i32::MAX as u32).contains(&info.version)
        || !(1..=MAX_BYTES).contains(&(info.size as usize))
        || !digest(&info.sha256)
    {
        return Err(INVALID.into());
    }
    Ok(())
}

pub fn repository(raw: &str) -> Result<url::Url, String> {
    let url = validate_public_https_url(raw).map_err(|_| INVALID)?;
    if url.query().is_some() || url.as_str() != raw || url.path().ends_with('/') {
        return Err(INVALID.into());
    }
    Ok(url)
}

fn package_url(index: &url::Url, id: &str) -> Result<String, String> {
    index
        .join(&format!("plugins/{id}.json"))
        .map(String::from)
        .map_err(|_| INVALID.into())
}

#[derive(Deserialize)]
struct Index {
    repo_version: u32,
    #[serde(default)]
    plugins: Vec<Box<serde_json::value::RawValue>>,
}

#[derive(Deserialize)]
struct Compatibility {
    abi: u32,
    kind: String,
}

fn parse_catalog(url: &str, bytes: &[u8]) -> Result<Vec<PluginOffer>, String> {
    let base = repository(url)?;
    if bytes.len() > MAX_INDEX {
        return Err(LIMIT.into());
    }
    let index: Index = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    if index.repo_version != 1 {
        return Err(UNSUPPORTED.into());
    }
    if index.plugins.len() > MAX_ITEMS {
        return Err(LIMIT.into());
    }
    let mut ids = BTreeSet::new();
    let mut rows = Vec::new();
    for raw in index.plugins {
        // A future capability in a mixed repository must not hide v1 packages.
        let header: Compatibility = serde_json::from_str(raw.get()).map_err(|_| INVALID)?;
        if header.abi != 1 || !tools::supported(&header.kind) {
            continue;
        }
        let item: PluginOffer = serde_json::from_str(raw.get()).map_err(|_| INVALID)?;
        metadata(&item)?;
        if !ids.insert(item.id.clone()) || item.package_url != package_url(&base, &item.id)? {
            return Err(INVALID.into());
        }
        rows.push(item);
    }
    Ok(rows)
}

pub fn catalog(url: &str) -> Result<Vec<PluginOffer>, String> {
    repository(url)?;
    parse_catalog(url, &download_package(url, MAX_INDEX).map_err(|_| NETWORK)?)
}

// The repository stays the authority for package URLs. Bind approval to the
// exact accepted index so a concurrent policy change cannot approve old bytes.
fn profile_index(dir: &str, url: &str) -> Result<(Vec<PluginOffer>, String), String> {
    repository(url)?;
    let pending = repositories::pending_index(dir, url).map_err(|_| NETWORK)?;
    let offers = parse_catalog(url, pending.bytes())?;
    let digest = sha256_hex(pending.bytes());
    let _guard = source_write_guard();
    pending.publish_guarded(dir).map_err(|_| NETWORK)?;
    Ok((offers, digest))
}

pub fn catalog_for_profile(dir: &str, url: &str) -> Result<Vec<PluginOffer>, String> {
    Ok(profile_index(dir, url)?.0)
}

pub fn install(
    dir: &str,
    url: &str,
    id: &str,
    sha256: &str,
    revision: u32,
) -> Result<PluginLibrary, String> {
    if !is_valid_source_id(id) || !digest(sha256) {
        return Err(INVALID.into());
    }
    // Never trust a client-supplied download URL. Pin exactly the bytes reviewed
    // and finish both network operations before beginning the local write.
    let (offers, index) = profile_index(dir, url)?;
    let offer = offers
        .into_iter()
        .find(|row| row.id == id && row.sha256 == sha256)
        .ok_or(STALE)?;
    let raw = download_package(&offer.package_url, MAX_BYTES).map_err(|_| NETWORK)?;
    let _guard = source_guard();
    repositories::current_index(dir, url, &index).map_err(|_| STALE)?;
    install_reviewed(dir, url, &offer, &raw, revision)
}

fn install_reviewed(
    dir: &str,
    url: &str,
    offer: &PluginOffer,
    bytes: &[u8],
    revision: u32,
) -> Result<PluginLibrary, String> {
    let item = reviewed(url, offer, bytes)?;
    registry::save(dir, item, bytes, revision)
}

fn reviewed(url: &str, offer: &PluginOffer, bytes: &[u8]) -> Result<PluginItem, String> {
    reviewed_package(url, offer, bytes).map(|(item, _)| item)
}

fn reviewed_package(
    url: &str,
    offer: &PluginOffer,
    bytes: &[u8],
) -> Result<(PluginItem, Vec<crate::domain::plugins::PluginDependency>), String> {
    if bytes.len() != offer.size as usize || sha256_hex(bytes) != offer.sha256 {
        return Err(MISMATCH.into());
    }
    let (item, dependencies) = package::decode_with_dependencies(bytes, Some(url))?;
    if item.info != *offer {
        return Err(MISMATCH.into());
    }
    Ok((item, dependencies))
}

/// One catalog read, bounded sequential downloads, then a single commit.
/// A stale review, missing package or interruption leaves all versions intact.
pub fn upgrade(
    dir: &str,
    url: &str,
    digests: &[String],
    revision: u32,
) -> Result<PluginLibrary, String> {
    let count = digests.len();
    if !(1..=MAX_ITEMS).contains(&count) || !digests.iter().all(|sha| digest(sha)) {
        return Err(INVALID.into());
    }
    let approved: BTreeSet<_> = digests.iter().collect();
    if approved.len() != count {
        return Err(INVALID.into());
    }
    let snapshot = list(dir)?;
    if snapshot.revision != revision {
        return Err(STALE.into());
    }
    let start = std::time::Instant::now();
    let (offers, index) = profile_index(dir, url)?;
    let rows: Vec<_> = offers
        .into_iter()
        .filter(|row| approved.contains(&row.sha256))
        .collect();
    if rows.len() != count {
        return Err(STALE.into());
    }
    let mut changes = Vec::with_capacity(rows.len());
    for row in rows {
        if !snapshot.installed.iter().any(|old| {
            old.info.id == row.id
                && old.info.version < row.version
                && old.info.kind == row.kind
                && old.repository_url.as_deref() == Some(url)
        }) {
            return Err(CONFLICT.into());
        }
        if start.elapsed().as_secs() >= 60 {
            return Err(NETWORK.into());
        }
        let bytes = download_package(&row.package_url, MAX_BYTES).map_err(|_| NETWORK)?;
        changes.push((reviewed(url, &row, &bytes)?, bytes));
    }
    let _guard = source_guard();
    repositories::current_index(dir, url, &index).map_err(|_| STALE)?;
    registry::upgrade(dir, &changes, revision)
}

pub fn import(
    dir: &str,
    bytes: &[u8],
    sha256: &str,
    revision: u32,
) -> Result<PluginLibrary, String> {
    if bytes.len() > MAX_BYTES {
        return Err(LIMIT.into());
    }
    if !digest(sha256) || sha256_hex(bytes) != sha256 {
        return Err(MISMATCH.into());
    }
    registry::save(dir, inspect(bytes)?, bytes, revision)
}
