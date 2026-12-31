//! Additional release metadata is kept out of ABI 1 guest and index literals.
//! The caller supplies the approved primary index URL. No origin, trust key,
//! mirror or installation permission is acquired by parsing a catalog.
use super::{
    ABI_VERSION, IconPins, InstalledWasmSource, MAX_INDEX_BYTES, MAX_SOURCES_PER_REPO,
    REPO_SCHEMA_VERSION, RepoSourceEntry, RepositoryIcon, SourceInstaller, WASM_LIMIT,
    is_valid_sha256, is_valid_source_id, validate_entry, validate_public_https_url,
};
use serde::Deserialize;
use std::collections::{BTreeMap, HashSet};

const INVALID: &str = "repository.invalid";

impl SourceInstaller {
    /// One metadata snapshot for review. The installer still verifies the
    /// retained binary and exact registry pair when a rollback is approved.
    pub fn release_history(
        &self,
    ) -> Result<(Vec<InstalledWasmSource>, Vec<InstalledWasmSource>), String> {
        let registry = self.load_registry()?;
        Ok((registry.sources, registry.previous))
    }
}

#[derive(Deserialize)]
pub struct Catalog {
    repo_version: u32,
    #[serde(default)]
    pub name: String,
    #[serde(rename = "sources")]
    pub rows: Vec<Release>,
    #[serde(default)]
    releases: Vec<Release>,
}

#[derive(Deserialize)]
pub struct Release {
    #[serde(flatten)]
    pub entry: RepoSourceEntry,
    #[serde(default, rename = "supportedTypes", alias = "supported_types")]
    pub supported_types: Option<crate::media::SourceTypes>,
    #[serde(
        default,
        alias = "extractorOnly",
        alias = "provider_only",
        alias = "providerOnly"
    )]
    pub extractor_only: bool,
    #[serde(flatten)]
    pins: IconPins,
    #[serde(skip)]
    icon: Option<RepositoryIcon>,
    #[serde(default = "stable")]
    pub channel: String,
    pub size: Option<u32>,
    #[serde(default)]
    pub dependencies: Vec<String>,
    #[serde(default)]
    pub requirements: Vec<crate::dependencies::Requirement>,
    #[serde(default)]
    pub replacements: Vec<String>,
    #[serde(default = "unknown")]
    pub maintenance: String,
    #[serde(default)]
    pub changelog: String,
    #[serde(default)]
    pub screenshots: Vec<Screenshot>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Screenshot {
    pub url: String,
    pub sha256: String,
    pub size: u32,
}

fn stable() -> String {
    "stable".into()
}
fn unknown() -> String {
    "unknown".into()
}

pub fn channel_level(channel: &str) -> Option<u8> {
    match channel {
        "stable" => Some(0),
        "beta" => Some(1),
        "development" => Some(2),
        _ => None,
    }
}

fn names(ids: &[String], owner: &str) -> bool {
    let mut seen = HashSet::new();
    ids.len() <= 16
        && ids.iter().all(|id| {
            is_valid_source_id(id)
                && !id.eq_ignore_ascii_case(owner)
                && seen.insert(id.to_ascii_lowercase())
        })
}

fn asset(raw: &str, origin: &url::Origin) -> bool {
    raw.len() <= 2048
        && !raw.contains('\\')
        && !raw.chars().any(|c| c.is_control() || c.is_whitespace())
        && validate_public_https_url(raw).is_ok_and(|url| {
            &url.origin() == origin && url.query().is_none() && url.fragment().is_none()
        })
}

fn text(raw: &str, max_bytes: usize) -> bool {
    raw.len() <= max_bytes
        && raw
            .chars()
            .all(|c| !c.is_control() || matches!(c, '\n' | '\r' | '\t'))
}

impl Release {
    fn validate(&mut self, origin: &url::Origin, stable_head: bool) -> Result<(), String> {
        let entry = &mut self.entry;
        crate::dependencies::validate(&entry.id, &self.requirements).map_err(|_| INVALID)?;
        if !self.requirements.is_empty()
            && !self
                .requirements
                .iter()
                .map(|r| r.id.as_str())
                .eq(self.dependencies.iter().map(String::as_str))
        {
            return Err(INVALID.into());
        }
        if entry.version == 0
            || entry.abi == 0
            || !text(&entry.name, 120)
            || !text(&entry.lang, 48)
            || !text(&entry.description, 4096)
            || entry.cover_origins.len() > 32
            || !asset(&entry.wasm_url, origin)
            || channel_level(&self.channel).is_none()
            || (stable_head && (self.channel != "stable" || entry.abi != ABI_VERSION))
            || self
                .size
                .is_some_and(|size| !(1..=WASM_LIMIT).contains(&u64::from(size)))
            || !names(&self.dependencies, &entry.id)
            || !names(&self.replacements, &entry.id)
            || !matches!(
                self.maintenance.as_str(),
                "active" | "maintenance" | "deprecated" | "archived" | "unknown"
            )
            || !text(&self.changelog, 4096)
            || self.screenshots.len() > 6
            || self.screenshots.iter().any(|image| {
                !(1..=512 * 1024).contains(&image.size)
                    || !is_valid_sha256(&image.sha256)
                    || !asset(&image.url, origin)
            })
        {
            return Err(INVALID.into());
        }
        // Historical rows for newer ABIs remain viewable. Validate the rest
        // through the v1 validator without ever changing the real install ABI.
        if entry.abi == ABI_VERSION {
            validate_entry(entry, false).map_err(|_| INVALID)?;
        } else {
            let checked = RepoSourceEntry {
                abi: ABI_VERSION,
                ..entry.clone()
            };
            validate_entry(&checked, false).map_err(|_| INVALID)?;
        }
        self.icon = self
            .pins
            .review(entry, origin)
            .filter(|icon| asset(&icon.url, origin));
        if self.icon.is_none() {
            entry.icon_url = None;
        }
        Ok(())
    }

    /// Project only the selected rows into the regular profile icon review.
    /// The original pins must survive channel selection.
    pub fn preview_entry(&self) -> Result<serde_json::Value, String> {
        let mut row = serde_json::to_value(&self.entry).map_err(|_| INVALID)?;
        if let Some(types) = &self.supported_types {
            row["supportedTypes"] = serde_json::json!(types);
        }
        if let Some(icon) = &self.icon {
            if let Some(digest) = &icon.sha256 {
                row["icon_sha256"] = serde_json::Value::String(digest.clone());
            }
            if let Some(size) = icon.size {
                row["icon_size"] = serde_json::Value::from(size);
            }
        }
        Ok(row)
    }
}

pub fn parse(raw: &[u8], primary: &str) -> Result<Catalog, String> {
    if raw.is_empty() || raw.len() > MAX_INDEX_BYTES {
        return Err("repository.limit".into());
    }
    let origin = validate_public_https_url(primary)
        .map_err(|_| INVALID)?
        .origin();
    let mut catalog: Catalog = serde_json::from_slice(raw).map_err(|_| INVALID)?;
    let heads = catalog.rows.len();
    if catalog.repo_version != REPO_SCHEMA_VERSION
        || !text(&catalog.name, 256)
        || heads + catalog.releases.len() > MAX_SOURCES_PER_REPO
    {
        return Err(INVALID.into());
    }
    catalog.rows.append(&mut catalog.releases);
    let mut names = BTreeMap::new();
    let mut versions = HashSet::new();
    for (n, row) in catalog.rows.iter_mut().enumerate() {
        row.validate(&origin, n < heads)?;
        let entry = &row.entry;
        let id = entry.id.to_ascii_lowercase();
        if let Some(prior) = names.insert(id, &entry.id)
            && (n < heads || prior != &entry.id)
        {
            return Err(INVALID.into());
        }
        if !versions.insert((&entry.id, entry.version, &row.channel)) {
            return Err(INVALID.into());
        }
    }
    Ok(catalog)
}

const SIGNATURE: &str = "repository.signature";
const STALE: &str = "repository.stale";

fn signed_now() -> Result<i64, String> {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|time| time.as_secs() as i64)
        .map_err(|_| STALE.into())
}

pub fn hex<const N: usize>(value: &str) -> Option<[u8; N]> {
    if value.len() != N * 2
        || !value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        return None;
    }
    let mut bytes = [0; N];
    for (out, pair) in bytes.iter_mut().zip(value.as_bytes().as_chunks::<2>().0) {
        *out = u8::from_str_radix(std::str::from_utf8(pair).ok()?, 16).ok()?;
    }
    Some(bytes)
}

#[derive(Deserialize)]
struct Package {
    id: String,
}

#[derive(Deserialize)]
pub struct SignedIndex {
    repository_url: String,
    repo_version: u32,
    pub sequence: i64,
    pub expires_at: i64,
    #[serde(default)]
    sources: Vec<Package>,
    #[serde(default)]
    releases: Vec<Package>,
}

impl SignedIndex {
    pub fn check(&self, primary: &str) -> Result<Vec<String>, String> {
        if self.repository_url != primary
            || self.repo_version != 1
            || self.sequence <= 0
            || self.sources.len() + self.releases.len() > MAX_SOURCES_PER_REPO
        {
            return Err(INVALID.into());
        }
        if self.expires_at <= signed_now()? {
            return Err(STALE.into());
        }
        let mut ids = std::collections::BTreeSet::new();
        for package in self.sources.iter().chain(&self.releases) {
            if !is_valid_source_id(&package.id) {
                return Err(INVALID.into());
            }
            ids.insert(package.id.clone());
        }
        Ok(ids.into_iter().collect())
    }
}

/// Validate an already supplied detached signature. Network fetches and the
/// profile's monotonic sequence floor belong to the caller, never the guest.
pub fn verify_signature(
    primary: &str,
    key: &str,
    bytes: &[u8],
    signature: &[u8],
) -> Result<SignedIndex, String> {
    use ring::signature::{ED25519, UnparsedPublicKey};
    if signature.len() > 130 || bytes.is_empty() || bytes.len() > MAX_INDEX_BYTES {
        return Err("repository.limit".into());
    }
    let url = validate_public_https_url(primary).map_err(|_| INVALID)?;
    if primary.len() > 2048
        || url.as_str() != primary
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(INVALID.into());
    }
    let text = std::str::from_utf8(signature).map_err(|_| SIGNATURE)?;
    let text = text
        .strip_suffix("\r\n")
        .or_else(|| text.strip_suffix('\n'))
        .unwrap_or(text);
    let signature = hex::<64>(text).ok_or(SIGNATURE)?;
    let public = hex::<32>(key).ok_or(SIGNATURE)?;
    UnparsedPublicKey::new(&ED25519, public)
        .verify(bytes, &signature)
        .map_err(|_| SIGNATURE)?;
    let envelope: SignedIndex = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    envelope.check(primary)?;
    if !envelope.sources.is_empty() || !envelope.releases.is_empty() {
        parse(bytes, primary)?;
    }
    Ok(envelope)
}
