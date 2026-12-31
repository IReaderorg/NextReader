use crate::cache::HttpCache;
use crate::cookies::CookieJar;
use crate::policy::{NetworkPolicy, validate_public_https_url};
use crate::runtime::{SourceContext, WasmSourceHost, sha256_hex};
use omnira_source_sdk::protocol::ABI_VERSION;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};

mod book_cache;
mod catalog;
mod cover;
mod extractor;
pub mod index_groups;
mod recovery;
pub mod releases;
mod sets;
use crate::dependencies::Requirement;
pub use book_cache::{CachedBookEntry, CachedChapterEntry, UserAgentStore};
pub use sets::{DependencySnapshot, ReviewedModule, SourceRecovery};

pub use catalog::CatalogSession;
pub use extractor::ExtractorDirectory;

pub const REPO_SCHEMA_VERSION: u32 = 1;
pub const SOURCE_ID_MISMATCH: &str = "source.id_mismatch";
const MAX_INDEX_BYTES: usize = 2 * 1024 * 1024;
const MAX_SOURCES_PER_REPO: usize = 500;
const REGISTRY_LIMIT: u64 = 8 * 1024 * 1024;
pub const WASM_LIMIT: u64 = 8 * 1024 * 1024;

/// External repository `index.json` schema. Zero repositories are hardcoded in the app.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RepositoryIndex {
    pub repo_version: u32,
    #[serde(default)]
    pub name: String,
    pub sources: Vec<RepoSourceEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RepoSourceEntry {
    pub id: String,
    pub name: String,
    pub lang: String,
    pub version: u32,
    pub abi: u32,
    #[serde(default)]
    pub nsfw: bool,
    pub origins: Vec<String>,
    #[serde(default)]
    pub cover_origins: Vec<String>,
    pub wasm_url: String,
    pub sha256: String,
    #[serde(default, alias = "iconUrl", deserialize_with = "optional_icon_url")]
    pub icon_url: Option<String>,
    #[serde(default)]
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InstalledWasmSource {
    pub id: String,
    pub name: String,
    pub lang: String,
    pub version: u32,
    pub abi: u32,
    pub nsfw: bool,
    pub enabled: bool,
    pub sha256: String,
    pub approved_origins: Vec<String>,
    #[serde(default)]
    pub cover_origins: Vec<String>,
    pub repository_url: Option<String>,
    pub wasm_filename: String,
    #[serde(default)]
    pub description: String,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct RegistryFile {
    version: u32,
    repositories: Vec<String>,
    sources: Vec<InstalledWasmSource>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    previous: Vec<InstalledWasmSource>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    profiles: BTreeMap<String, InstalledFeatures>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    requirements: BTreeMap<String, Vec<Requirement>>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    groups: Vec<Vec<String>>,
}

#[derive(Debug, Serialize, Deserialize)]
struct InstalledFeatures {
    digest: String,
    host: String,
    hints: SourceFeatures,
}

impl InstalledFeatures {
    fn new(source: &InstalledWasmSource, hints: SourceFeatures) -> Self {
        Self {
            digest: source.sha256.clone(),
            host: Self::contracts(),
            hints,
        }
    }

    fn contracts() -> String {
        sha256_hex(&serde_json::to_vec(crate::capabilities::SUPPORTED).unwrap_or_default())
    }
}

/// Display hints only. Re-check the active module and grants for every operation.
/// Older registries have no hints and retain their normal runtime probes.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct SourceFeatures {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub supported_types: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub listings: Option<Vec<crate::protocol::Listing>>,
    #[serde(skip_serializing_if = "no_ireader_ids")]
    pub ireader_ids: [i64; 8],
    pub extractor: bool,
    pub extractor_only: bool,
    pub metadata_only: bool,
    pub content: bool,
    pub playback: bool,
    pub discovery: bool,
}

fn no_ireader_ids(ids: &[i64; 8]) -> bool {
    *ids == [0; 8]
}

impl SourceFeatures {
    fn from_installation(installation: &crate::runtime::InstallationReview) -> Self {
        let mut hints = Self::from_review(&installation.review, &installation.features);
        // Registry hints describe browsable sources. Extractor labels are
        // reviewed when validating the package but grant no catalog role.
        hints.supported_types = Some(if hints.extractor_only {
            Vec::new()
        } else {
            installation.supported_types.clone()
        });
        hints.listings.clone_from(&installation.listings);
        for (slot, &id) in hints.ireader_ids.iter_mut().zip(&installation.ireader_ids) {
            *slot = id;
        }
        hints
    }

    pub fn from_review(
        review: &crate::media::ManifestReview,
        features: &crate::capabilities::Negotiation,
    ) -> Self {
        let v1 = |id: &str| {
            features
                .enabled
                .iter()
                .any(|e| e.id == id && e.version == 1)
        };
        let content = v1(crate::content::ID);
        Self {
            supported_types: None,
            listings: None,
            ireader_ids: [0; 8],
            extractor: v1("source.extractor"),
            extractor_only: features.extractor_only(),
            metadata_only: v1("source.metadata"),
            content,
            playback: content
                || review.media.as_ref().is_some_and(|ad| {
                    crate::media::supports(ad, "movie") || crate::media::supports(ad, "serial")
                }),
            discovery: v1(crate::discovery::ID),
        }
    }
}

impl RegistryFile {
    fn remember(&mut self, source: &InstalledWasmSource, hints: SourceFeatures) {
        self.profiles
            .insert(source.id.clone(), InstalledFeatures::new(source, hints));
    }
}

// Read at most one byte past the budget even if the file grows between
// metadata inspection and the read. Reject symlinks and non-regular files.
fn read_limited(path: &Path, max_bytes: u64) -> Result<Vec<u8>, String> {
    const UNAVAILABLE: &str = "registry.unavailable";
    let metadata = fs::symlink_metadata(path).map_err(|_| UNAVAILABLE)?;
    if !metadata.is_file() {
        return Err(UNAVAILABLE.into());
    }
    if metadata.len() > max_bytes {
        return Err("registry.limit".into());
    }
    let mut bytes = Vec::new();
    fs::File::open(path)
        .map_err(|_| UNAVAILABLE)?
        .take(max_bytes.saturating_add(1))
        .read_to_end(&mut bytes)
        .map_err(|_| UNAVAILABLE)?;
    if bytes.len() as u64 > max_bytes {
        return Err("registry.limit".into());
    }
    Ok(bytes)
}

/// Shared bounded loader for the developer tool, installed source execution
/// and cover authorization. Do not copy paths into errors.
pub fn read_module(path: &Path) -> Result<Vec<u8>, String> {
    read_limited(path, WASM_LIMIT)
}

// Under the installation write guard, a leftover stage may be discarded but
// must never be opened for truncation. It could alias the live registry or a
// retained module. Rename is the commit point for both kinds of file.
fn publish_install_file(target: &Path, stage: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Err(error) = fs::remove_file(stage)
        && error.kind() != std::io::ErrorKind::NotFound
    {
        return Err(error);
    }
    let mut file = fs::OpenOptions::new()
        .create_new(true)
        .write(true)
        .open(stage)?;
    let written = file.write_all(bytes).and_then(|_| file.sync_all());
    drop(file);
    let result = written.and_then(|_| fs::rename(stage, target));
    if result.is_err() {
        let _ = fs::remove_file(stage);
    }
    result
}

/// Return only the reviewable public origins, never a path, query or login.
pub fn manifest_origins(urls: &[String]) -> Result<Vec<String>, String> {
    if urls.len() > 32 {
        return Err("source.permission".into());
    }
    let mut result = Vec::new();
    for raw in urls {
        if raw.contains('\\') || raw.chars().any(char::is_control) {
            return Err("source.permission".into());
        }
        let url = validate_public_https_url(raw).map_err(|_| "source.permission")?;
        let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| "source.permission")?;
        if !result.contains(&origin) {
            result.push(origin);
        }
    }
    Ok(result)
}

/// A terminal install has no repository approval or implied CDN grants.
pub fn approve_manifest_origins(base_urls: &[String], requested: &[String]) -> Result<(), String> {
    let allowed = manifest_origins(base_urls)?;
    if requested.is_empty()
        || requested.len() > allowed.len()
        || requested
            .iter()
            .enumerate()
            .any(|(index, origin)| !allowed.contains(origin) || requested[..index].contains(origin))
    {
        return Err("source.permission".into());
    }
    Ok(())
}

pub(crate) fn check_bundle_grants(
    bases: &[String],
    approved: &[String],
    allow_loopback: bool,
) -> Result<(), String> {
    if !allow_loopback {
        return approve_manifest_origins(bases, approved);
    }
    let origins = bases
        .iter()
        .map(|base| {
            let url = url::Url::parse(base).map_err(|_| "source.permission")?;
            NetworkPolicy::canonical_origin(&url)
        })
        .collect::<Result<Vec<_>, _>>()?;
    if approved.is_empty() || approved.iter().any(|origin| !origins.contains(origin)) {
        return Err("source.permission".into());
    }
    Ok(())
}

pub fn parse_repository_index(raw: &[u8], allow_loopback: bool) -> Result<RepositoryIndex, String> {
    if raw.is_empty() || raw.len() > MAX_INDEX_BYTES {
        return Err("repository index size out of bounds".into());
    }
    let index: RepositoryIndex =
        serde_json::from_slice(raw).map_err(|e| format!("invalid repository index JSON: {e}"))?;
    if index.repo_version != REPO_SCHEMA_VERSION {
        return Err(format!(
            "unsupported repository schema version {}",
            index.repo_version
        ));
    }
    if index.sources.len() > MAX_SOURCES_PER_REPO {
        return Err("repository index exceeds maximum source count".into());
    }
    let mut seen = std::collections::HashSet::new();
    for entry in &index.sources {
        validate_entry(entry, allow_loopback)?;
        if !seen.insert(entry.id.to_ascii_lowercase()) {
            return Err(format!(
                "duplicate source ID '{}' in repository index",
                entry.id
            ));
        }
    }
    Ok(index)
}

pub const MAX_ICON_BYTES: usize = 128 * 1024;

/// Keep pins out of the v1 source literal and the installed registry.
#[derive(Clone, PartialEq, Eq)]
pub struct RepositoryIcon {
    pub module_sha256: String,
    pub url: String,
    pub sha256: Option<String>,
    pub size: Option<usize>,
}

fn optional_icon_url<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    let value = serde_json::Value::deserialize(d)?;
    Ok(value
        .as_str()
        .filter(|raw| {
            !raw.contains('\\')
                && !raw.contains(char::is_control)
                && !raw.contains(char::is_whitespace)
                && validate_public_https_url(raw).is_ok_and(|url| url.query().is_none())
        })
        .map(str::to_owned))
}

#[derive(Deserialize)]
struct IconPins {
    #[serde(default, alias = "iconSha256", deserialize_with = "supplied")]
    icon_sha256: Option<serde_json::Value>,
    #[serde(default, alias = "iconSize", deserialize_with = "supplied")]
    icon_size: Option<serde_json::Value>,
}

// A malformed or null pin must never turn a pinned request into an unpinned one.
fn supplied<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<serde_json::Value>, D::Error> {
    serde_json::Value::deserialize(d).map(Some)
}

impl IconPins {
    fn review(&self, entry: &RepoSourceEntry, origin: &url::Origin) -> Option<RepositoryIcon> {
        let raw = entry.icon_url.as_ref()?;
        if &validate_public_https_url(raw).ok()?.origin() != origin {
            return None;
        }
        let sha256 = match &self.icon_sha256 {
            None => None,
            Some(digest) => Some(digest.as_str().filter(|s| is_valid_sha256(s))?.to_owned()),
        };
        let size = match &self.icon_size {
            None => None,
            Some(value) => Some(
                usize::try_from(value.as_u64()?)
                    .ok()
                    .filter(|bytes| (1..=MAX_ICON_BYTES).contains(bytes))?,
            ),
        };
        Some(RepositoryIcon {
            module_sha256: entry.sha256.clone(),
            url: raw.clone(),
            sha256,
            size,
        })
    }
}

/// Both projections use the same bounded input. Malformed optional pin data
/// removes artwork without granting an alternate origin or rejecting a module.
pub fn parse_repository_with_icons(
    raw: &[u8],
    index_url: &str,
) -> Result<(RepositoryIndex, BTreeMap<String, RepositoryIcon>), String> {
    #[derive(Deserialize)]
    struct Pins {
        sources: Vec<IconPins>,
    }
    let origin = validate_public_https_url(index_url)?.origin();
    let mut index = parse_repository_index(raw, false)?;
    let pins = serde_json::from_slice::<Pins>(raw).ok();
    let mut icons = BTreeMap::new();
    for (n, entry) in index.sources.iter_mut().enumerate() {
        match pins
            .as_ref()
            .and_then(|p| p.sources.get(n))
            .and_then(|p| p.review(entry, &origin))
        {
            Some(icon) => {
                icons.insert(entry.id.clone(), icon);
            }
            None => entry.icon_url = None,
        }
    }
    Ok((index, icons))
}

fn validate_entry(entry: &RepoSourceEntry, allow_loopback: bool) -> Result<(), String> {
    if !is_valid_source_id(&entry.id) {
        return Err(format!("invalid source ID '{}'", entry.id));
    }
    if entry.name.trim().is_empty() || entry.name.len() > 120 {
        return Err(format!("invalid source name for '{}'", entry.id));
    }
    if entry.abi != ABI_VERSION {
        return Err(format!(
            "source '{}' requires ABI {}, host supports {}",
            entry.id, entry.abi, ABI_VERSION
        ));
    }
    if !is_valid_sha256(&entry.sha256) {
        return Err(format!("invalid sha256 digest for '{}'", entry.id));
    }
    if entry.origins.is_empty() || entry.origins.len() > 32 {
        return Err(format!("invalid origins list for '{}'", entry.id));
    }
    for origin in &entry.origins {
        validate_origin_str(origin, allow_loopback)?;
    }
    for origin in &entry.cover_origins {
        validate_origin_str(origin, allow_loopback)?;
    }
    if !allow_loopback {
        let _ = validate_public_https_url(&entry.wasm_url)?;
    } else {
        let _ = url::Url::parse(&entry.wasm_url).map_err(|e| format!("invalid wasm_url: {e}"))?;
    }
    Ok(())
}

pub fn is_valid_source_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 120
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

pub(crate) fn is_valid_sha256(hex: &str) -> bool {
    hex.len() == 64 && hex.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Compare previously validated origin grants in the original order. Manifest
/// roots can include a slash, while saved grants use the bare origin. Never
/// normalize repository URLs, paths or the distinction between grant lists.
pub fn same_grants<'a>(
    left: impl IntoIterator<Item = &'a String>,
    right: impl IntoIterator<Item = &'a String>,
) -> bool {
    left.into_iter()
        .map(|s| s.trim_end_matches('/'))
        .eq(right.into_iter().map(|s| s.trim_end_matches('/')))
}

fn validate_origin_str(raw: &str, allow_loopback: bool) -> Result<String, String> {
    let url = if allow_loopback {
        url::Url::parse(raw).map_err(|e| format!("invalid origin '{raw}': {e}"))?
    } else {
        validate_public_https_url(raw)?
    };
    let canonical = NetworkPolicy::canonical_origin(&url)?;
    if canonical != raw.trim_end_matches('/') {
        return Err(format!(
            "origin must be canonical scheme://host[:port]: '{raw}'"
        ));
    }
    Ok(canonical)
}

/// Digest-only verification remains available for clients predating source selection.
/// A selected repository entry binds both fields to the same module.
#[derive(Clone, Copy)]
pub enum WasmVerification<'a> {
    Digest(&'a str),
    Repository {
        source_id: &'a str,
        sha256: &'a str,
        version: u32,
        abi: u32,
        nsfw: bool,
        lang: &'a str,
    },
}

/// Apply the same byte, identity, ABI, permission and capability rules used by
/// the installer to a candidate. No registry, file, grant or network changes.
pub fn verify_release(
    host: &WasmSourceHost,
    wasm_bytes: &[u8],
    entry: &RepoSourceEntry,
) -> Result<(), String> {
    verify_release_requirements(host, wasm_bytes, entry, &[])
}

/// Match the index to the offline guest declaration. This does not resolve,
/// install or approve any dependencies.
pub fn verify_release_requirements(
    host: &WasmSourceHost,
    wasm_bytes: &[u8],
    entry: &RepoSourceEntry,
    requirements: &[Requirement],
) -> Result<(), String> {
    validate_entry(entry, false)?;
    let selection = WasmVerification::Repository {
        source_id: &entry.id,
        sha256: &entry.sha256,
        version: entry.version,
        abi: entry.abi,
        nsfw: entry.nsfw,
        lang: &entry.lang,
    };
    let prepared = preflight(
        host,
        wasm_bytes,
        Some(selection),
        &entry.origins,
        &entry.cover_origins,
        false,
    )?;
    if prepared.requirements != requirements {
        return Err(crate::capabilities::INCOMPATIBLE.into());
    }
    Ok(())
}

struct PendingInstall<'a> {
    prepared: Prepared,
    bytes: &'a [u8],
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
    repository_url: Option<String>,
}

struct Prepared {
    manifest: omnira_source_sdk::protocol::SourceManifest,
    actual_sha: String,
    hints: SourceFeatures,
    requirements: Vec<Requirement>,
}

fn preflight(
    host: &WasmSourceHost,
    wasm_bytes: &[u8],
    verification: Option<WasmVerification<'_>>,
    approved_origins: &[String],
    cover_origins: &[String],
    allow_loopback: bool,
) -> Result<Prepared, String> {
    if wasm_bytes.is_empty() || wasm_bytes.len() as u64 > WASM_LIMIT {
        return Err("registry.limit".into());
    }
    if approved_origins.is_empty() {
        return Err("at least one approved origin is required".into());
    }
    for origin in approved_origins {
        validate_origin_str(origin, allow_loopback)?;
    }
    for origin in cover_origins {
        validate_origin_str(origin, allow_loopback)?;
    }

    let expected_sha256 = verification.map(|check| match check {
        WasmVerification::Repository { sha256, .. } | WasmVerification::Digest(sha256) => sha256,
    });
    let actual_sha = sha256_hex(wasm_bytes);
    if let Some(expected) = expected_sha256
        && expected != actual_sha
    {
        return Err(format!(
            "SHA-256 verification failed (expected {expected}, got {actual_sha})"
        ));
    }

    // A repository choice is one ID, even if several rows share a module.
    // Local bundle installs must supply a pinned host after explicit review.
    let selected = match verification {
        Some(WasmVerification::Repository { source_id, .. }) => Some(host.for_source(source_id)?),
        _ => None,
    };
    let host = selected.as_ref().unwrap_or(host);
    let installation = host
        .installation_review(wasm_bytes)
        .map_err(|(_, error)| error)?;
    let hints = SourceFeatures::from_installation(&installation);
    let manifest = installation.review.manifest;
    if installation.bundled {
        check_bundle_grants(&manifest.base_urls, approved_origins, allow_loopback)?;
    }
    if let Some(WasmVerification::Repository {
        source_id,
        version,
        abi,
        nsfw,
        lang,
        ..
    }) = verification
    {
        if source_id != manifest.id {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        if version != manifest.version
            || abi != ABI_VERSION
            || nsfw != manifest.nsfw
            || !lang.eq_ignore_ascii_case(&manifest.lang)
        {
            return Err("source.metadata_mismatch".into());
        }
    }
    if !is_valid_source_id(&manifest.id) {
        return Err(format!("invalid manifest source ID '{}'", manifest.id));
    }

    Ok(Prepared {
        manifest,
        actual_sha,
        hints,
        requirements: installation.dependencies,
    })
}

/// Manages externally installed `.wasm` sources, user-added repositories, per-source
/// settings, and per-source cookie jars inside a single app data directory.
pub struct SourceInstaller {
    root: PathBuf,
    allow_loopback: bool,
}

impl SourceInstaller {
    pub fn new(root: impl Into<PathBuf>) -> Self {
        Self {
            root: root.into(),
            allow_loopback: false,
        }
    }

    pub fn for_local_test(root: impl Into<PathBuf>) -> Self {
        Self {
            root: root.into(),
            allow_loopback: true,
        }
    }

    fn registry_path(&self) -> PathBuf {
        self.root.join("registry.json")
    }

    fn wasm_dir(&self) -> PathBuf {
        self.root.join("wasm")
    }

    fn state_dir(&self) -> PathBuf {
        self.root.join("state")
    }

    fn load_registry(&self) -> Result<RegistryFile, String> {
        let path = self.registry_path();
        if matches!(path.symlink_metadata(),Err(ref e) if e.kind()==std::io::ErrorKind::NotFound) {
            return Ok(RegistryFile {
                version: REPO_SCHEMA_VERSION,
                ..RegistryFile::default()
            });
        }
        let bytes = read_limited(&path, REGISTRY_LIMIT)?;
        let registry: RegistryFile =
            serde_json::from_slice(&bytes).map_err(|_| "registry.invalid")?;
        let mut ids = std::collections::HashMap::new();
        let mut saved = std::collections::HashSet::new();
        if registry.version != REPO_SCHEMA_VERSION
            || registry.sources.iter().any(|source| {
                ids.insert(source.id.to_ascii_lowercase(), source.id.as_str())
                    .is_some()
                    || self.binary_path(source).is_err()
            })
            || registry.previous.iter().any(|source| {
                ids.get(&source.id.to_ascii_lowercase()).copied() != Some(source.id.as_str())
                    || !saved.insert(&source.id)
                    || self.binary_path(source).is_err()
            })
        {
            return Err("registry.invalid".into());
        }
        Ok(registry)
    }

    fn save_registry(&self, reg: &RegistryFile) -> Result<(), String> {
        reg.validate_dependencies()?;
        fs::create_dir_all(&self.root).map_err(|e| format!("create source dir: {e}"))?;
        let tmp = self.root.join("registry.json.tmp");
        let bytes = serde_json::to_vec_pretty(reg).map_err(|e| format!("encode registry: {e}"))?;
        if bytes.len() as u64 > REGISTRY_LIMIT {
            return Err("registry.limit".into());
        }
        publish_install_file(&self.registry_path(), &tmp, &bytes)
            .map_err(|_| "registry.unavailable".into())
    }

    pub fn list_repositories(&self) -> Result<Vec<String>, String> {
        Ok(self.load_registry()?.repositories)
    }

    pub fn add_repository(&self, url: &str) -> Result<(), String> {
        let normalized = if self.allow_loopback {
            url::Url::parse(url)
                .map_err(|e| format!("invalid repository URL: {e}"))?
                .to_string()
        } else {
            validate_public_https_url(url)?.to_string()
        };
        let mut reg = self.load_registry()?;
        if reg.repositories.iter().any(|r| r == &normalized) {
            return Err("repository is already saved".into());
        }
        if reg.repositories.len() >= 64 {
            return Err("maximum number of repositories reached".into());
        }
        reg.repositories.push(normalized);
        self.save_registry(&reg)
    }

    pub fn remove_repository(&self, url: &str) -> Result<(), String> {
        let mut reg = self.load_registry()?;
        let before = reg.repositories.len();
        reg.repositories.retain(|r| r != url);
        if reg.repositories.len() == before {
            return Err("repository not found".into());
        }
        self.save_registry(&reg)
    }

    pub fn list_sources(&self) -> Result<Vec<InstalledWasmSource>, String> {
        Ok(self.load_registry()?.sources)
    }

    pub fn list_extensions(
        &self,
    ) -> Result<Vec<(InstalledWasmSource, Option<SourceFeatures>)>, String> {
        let registry = self.load_registry()?;
        let host = InstalledFeatures::contracts();
        Ok(registry
            .sources
            .into_iter()
            .map(|source| {
                let hints = registry
                    .profiles
                    .get(&source.id)
                    .filter(|stored| stored.digest == source.sha256)
                    .map(|stored| {
                        let mut hints = stored.hints.clone();
                        // A newer host may understand previously skipped capabilities.
                        // Keep the installed role, but allow all live probes again.
                        if stored.host != host {
                            hints.content = true;
                            hints.playback = true;
                            hints.discovery = true;
                        }
                        hints
                    });
                (source, hints)
            })
            .collect())
    }

    /// Resolve exactly one installation from a bounded metadata snapshot.
    /// No module, user settings or session files are touched.
    pub fn installed_source_bounded(
        &self,
        source_id: &str,
        max_bytes: u64,
    ) -> Result<Option<InstalledWasmSource>, String> {
        if !is_valid_source_id(source_id) {
            return Ok(None);
        }
        let bytes = read_limited(&self.registry_path(), max_bytes)?;
        let registry: RegistryFile =
            serde_json::from_slice(&bytes).map_err(|_| "registry.invalid")?;
        if registry.version != REPO_SCHEMA_VERSION {
            return Err("registry.invalid".into());
        }
        let mut matches = registry
            .sources
            .into_iter()
            .filter(|row| row.id.eq_ignore_ascii_case(source_id));
        let installed = matches.next().filter(|row| row.id == source_id);
        if matches.next().is_some() {
            return Err("registry.invalid".into());
        }
        Ok(installed)
    }

    fn binary_path(&self, entry: &InstalledWasmSource) -> Result<PathBuf, String> {
        if !is_valid_source_id(&entry.id)
            || !is_valid_sha256(&entry.sha256)
            || entry.wasm_filename != format!("{}-{}.wasm", entry.id, &entry.sha256[..12])
        {
            return Err("registry.invalid".into());
        }
        Ok(self.wasm_dir().join(&entry.wasm_filename))
    }

    pub fn read_wasm(&self, source_id: &str) -> Result<Vec<u8>, String> {
        let entry = self
            .installed_source_bounded(source_id, REGISTRY_LIMIT)?
            .ok_or("source.not_found")?;
        let bytes = read_module(&self.binary_path(&entry)?)?;
        if sha256_hex(&bytes) != entry.sha256 {
            return Err(format!("WASM digest mismatch for '{source_id}'"));
        }
        Ok(bytes)
    }

    /// Local files and historical clients do not supply a selected source ID.
    pub fn install_wasm(
        &self,
        host: &WasmSourceHost,
        wasm_bytes: &[u8],
        expected_sha256: Option<&str>,
        approved_origins: Vec<String>,
        cover_origins: Vec<String>,
        repository_url: Option<String>,
    ) -> Result<InstalledWasmSource, String> {
        self.install_wasm_verified(
            host,
            wasm_bytes,
            expected_sha256.map(WasmVerification::Digest),
            approved_origins,
            cover_origins,
            repository_url,
        )
    }

    /// Verify the selected identity before touching the registry or staging a binary.
    pub fn install_wasm_verified(
        &self,
        host: &WasmSourceHost,
        wasm_bytes: &[u8],
        verification: Option<WasmVerification<'_>>,
        approved_origins: Vec<String>,
        cover_origins: Vec<String>,
        repository_url: Option<String>,
    ) -> Result<InstalledWasmSource, String> {
        let prepared = preflight(
            host,
            wasm_bytes,
            verification,
            &approved_origins,
            &cover_origins,
            self.allow_loopback,
        )?;
        if !prepared.requirements.is_empty() {
            // An older client cannot approve an unseen installation plan.
            return Err(crate::capabilities::INCOMPATIBLE.into());
        }
        let pending = PendingInstall {
            prepared,
            bytes: wasm_bytes,
            approved_origins,
            cover_origins,
            repository_url,
        };
        self.commit_modules(host, vec![pending], None)?
            .pop()
            .ok_or_else(|| "source.conflict".into())
    }

    /// Build the complete prospective registry without publishing any files.
    fn apply_candidate(
        &self,
        host: &WasmSourceHost,
        reg: &mut RegistryFile,
        pending: PendingInstall<'_>,
        strict: bool,
    ) -> Result<(InstalledWasmSource, Option<InstalledWasmSource>), String> {
        let PendingInstall {
            prepared,
            mut approved_origins,
            mut cover_origins,
            repository_url,
            ..
        } = pending;
        let Prepared {
            manifest,
            actual_sha,
            hints,
            requirements,
        } = prepared;
        // State and binary paths are keyed by ID, including on filesystems
        // with case-insensitive names. Never let a sibling alias those files.
        if reg
            .sources
            .iter()
            .any(|old| old.id != manifest.id && old.id.eq_ignore_ascii_case(&manifest.id))
        {
            return Err("source.conflict".into());
        }
        let prior = reg.sources.iter().find(|s| s.id == manifest.id).cloned();
        if let Some(existing) = &prior
            && existing.version > manifest.version
        {
            return Err(format!(
                "refusing downgrade of '{}' from v{} to v{}",
                manifest.id, existing.version, manifest.version
            ));
        }

        let filename = format!("{}-{}.wasm", manifest.id, &actual_sha[..12]);
        // Never overwrite a live or retained binary on a filename-prefix collision.
        if reg
            .sources
            .iter()
            .chain(&reg.previous)
            .any(|source| source.wasm_filename == filename && source.sha256 != actual_sha)
        {
            return Err("source.conflict".into());
        }
        let was_enabled = prior.as_ref().is_none_or(|old| old.enabled);
        let retained = if let Some(old) = prior.filter(|old| old.sha256 != actual_sha) {
            match self.validate_activation(host, &old) {
                // A service must never inherit a catalog identity or vice versa.
                Ok((before, _)) if before.extractor_only != hints.extractor_only => {
                    return Err(crate::capabilities::INCOMPATIBLE.into());
                }
                Ok(_) => Some(old),
                Err(_)
                    if strict
                        || hints.extractor_only
                        || reg
                            .profiles
                            .get(&old.id)
                            .is_some_and(|p| p.digest == old.sha256 && p.hints.extractor_only) =>
                {
                    return Err(crate::capabilities::INCOMPATIBLE.into());
                }
                Err(_) => None,
            }
        } else {
            None
        };
        let retired = reg
            .previous
            .iter()
            .position(|old| {
                old.id == manifest.id && (retained.is_some() || old.sha256 == actual_sha)
            })
            .map(|i| reg.previous.remove(i));
        if let Some(previous) = retained {
            reg.previous.push(previous);
        }
        // Preflight checked these exact strings with validate_origin_str.
        // Store the bare origins NetworkPolicy compares, keeping each grant separate.
        for origin in approved_origins.iter_mut().chain(&mut cover_origins) {
            origin.truncate(origin.trim_end_matches('/').len());
        }
        let installed = InstalledWasmSource {
            id: manifest.id.clone(),
            name: manifest.name,
            lang: manifest.lang,
            version: manifest.version,
            abi: ABI_VERSION,
            nsfw: manifest.nsfw,
            enabled: was_enabled,
            sha256: actual_sha,
            approved_origins,
            cover_origins,
            repository_url,
            wasm_filename: filename.clone(),
            description: manifest.description,
        };

        reg.sources.retain(|s| s.id != installed.id);
        reg.sources.push(installed.clone());
        reg.remember(&installed, hints);
        reg.set_requirements(&installed.id, requirements);
        Ok((installed, retired))
    }

    pub fn set_enabled(&self, source_id: &str, enabled: bool) -> Result<(), String> {
        let mut reg = self.load_registry()?;
        let entry = reg
            .sources
            .iter_mut()
            .find(|s| s.id == source_id)
            .ok_or_else(|| format!("source '{source_id}' not found"))?;
        if enabled && !entry.enabled {
            let host = WasmSourceHost::default();
            let (hints, requirements) = self.validate_activation(&host, entry)?;
            reg.profiles
                .insert(entry.id.clone(), InstalledFeatures::new(entry, hints));
            entry.enabled = true;
            reg.set_requirements(source_id, requirements);
            self.validate_required_modules(&host, &reg, &[source_id])?;
        } else {
            entry.enabled = enabled;
        }
        self.save_registry(&reg)
    }

    /// Removes the installed `.wasm` binary, cookies, and settings.
    /// Never modifies or deletes saved books/chapters in the user's SQLite library.
    pub fn uninstall(&self, source_id: &str) -> Result<(), String> {
        let mut reg = self.load_registry()?;
        let pos = reg
            .sources
            .iter()
            .position(|s| s.id == source_id)
            .ok_or_else(|| format!("source '{source_id}' not found"))?;
        let removed = reg.sources.remove(pos);
        reg.profiles.remove(source_id);
        reg.requirements.remove(source_id);
        let retired = reg.retire_groups(&[source_id]);
        let previous = reg
            .previous
            .iter()
            .position(|s| s.id == source_id)
            .map(|i| reg.previous.remove(i));
        self.save_registry(&reg)?;
        self.remove_retired(&reg, retired);
        let _ = fs::remove_file(self.wasm_dir().join(removed.wasm_filename));
        if let Some(old) = previous {
            let _ = fs::remove_file(self.wasm_dir().join(old.wasm_filename));
        }
        let _ = fs::remove_file(self.cookie_path(source_id));
        let _ = fs::remove_file(self.settings_path(source_id));
        let _ = fs::remove_file(self.http_cache_path(source_id));
        self.clear_book_cache(source_id);
        self.clear_source_user_agent(source_id);
        Ok(())
    }

    fn cookie_path(&self, source_id: &str) -> PathBuf {
        self.state_dir().join(format!("{source_id}.cookies.json"))
    }

    fn settings_path(&self, source_id: &str) -> PathBuf {
        self.state_dir().join(format!("{source_id}.settings.json"))
    }

    fn http_cache_path(&self, source_id: &str) -> PathBuf {
        self.state_dir()
            .join(format!("{source_id}.http_cache.json"))
    }

    pub fn load_cookies(&self, source_id: &str) -> CookieJar {
        if !is_valid_source_id(source_id) {
            return CookieJar::new();
        }
        let mut jar: CookieJar = fs::read(self.cookie_path(source_id))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        jar.prune_expired();
        jar
    }

    pub fn save_cookies(&self, source_id: &str, jar: &CookieJar) -> Result<(), String> {
        if !is_valid_source_id(source_id) {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        fs::create_dir_all(self.state_dir()).map_err(|e| format!("create state dir: {e}"))?;
        let mut clean = jar.clone();
        clean.prune_expired();
        let bytes = serde_json::to_vec(&clean).map_err(|e| format!("encode cookies: {e}"))?;
        atomic_write(&self.cookie_path(source_id), &bytes)
    }

    pub fn load_http_cache(&self, source_id: &str) -> HttpCache {
        self.cached_context(source_id)
            .map(|context| context.http_cache)
            .unwrap_or_default()
    }

    pub fn save_http_cache(&self, source_id: &str, cache: &HttpCache) -> Result<(), String> {
        if !is_valid_source_id(source_id) || cache.owner().is_some_and(|(id, _)| id != source_id) {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        fs::create_dir_all(self.state_dir()).map_err(|e| format!("create state dir: {e}"))?;
        let mut clean = cache.clone();
        clean.prune_expired();
        let bytes = serde_json::to_vec(&clean).map_err(|e| format!("encode http cache: {e}"))?;
        atomic_write(&self.http_cache_path(source_id), &bytes)
    }

    pub fn load_settings(&self, source_id: &str) -> BTreeMap<String, String> {
        if !is_valid_source_id(source_id) {
            return BTreeMap::new();
        }
        fs::read(self.settings_path(source_id))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    pub fn save_settings(
        &self,
        source_id: &str,
        settings: &BTreeMap<String, String>,
    ) -> Result<(), String> {
        if !is_valid_source_id(source_id) {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        fs::create_dir_all(self.state_dir()).map_err(|e| format!("create state dir: {e}"))?;
        let bytes = serde_json::to_vec(settings).map_err(|e| format!("encode settings: {e}"))?;
        atomic_write(&self.settings_path(source_id), &bytes)
    }
}

fn atomic_write(path: &Path, bytes: &[u8]) -> Result<(), String> {
    let tmp = path.with_extension("tmp");
    fs::write(&tmp, bytes).map_err(|e| format!("write temp file: {e}"))?;
    fs::rename(&tmp, path).map_err(|e| format!("rename temp file: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn terminal_approval_is_an_explicit_subset_of_reviewed_public_origins() {
        let bases = [
            "https://fixture.example.test/path?q=hidden".to_owned(),
            "https://cdn.example.test".to_owned(),
        ];
        let selected = ["https://fixture.example.test".to_owned()];
        approve_manifest_origins(&bases, &selected).expect("subset");
        for denied in [
            vec![],
            vec!["https://other.invalid".to_owned()],
            vec![selected[0].clone(); 2],
        ] {
            assert_eq!(
                approve_manifest_origins(&bases, &denied),
                Err("source.permission".to_owned())
            );
        }
        for raw in [
            "https://[::1]",
            "http://fixture.example.test",
            "https://user:private@example.test",
            "https://localhost",
        ] {
            assert!(manifest_origins(&[raw.to_owned()]).is_err());
        }
        assert_eq!(manifest_origins(&bases).expect("origins")[0], selected[0]);
    }

    fn fixture_novel_wasm() -> Vec<u8> {
        fs::read(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm"
        ))
        .expect("compiled fixture")
    }

    #[test]
    fn rendered_fetch_cannot_replace_the_session_or_drop_an_earlier_page() {
        use crate::cookies::StoredCookie;
        use omnira_source_sdk::protocol::{HostHttpResponse, SourceRequest};
        use std::time::Duration;

        let profile = tempfile::tempdir().expect("isolated profile");
        let installer = SourceInstaller::new(profile.path());
        let origin = "https://fixture.example.test";
        let bytes = fixture_novel_wasm();
        let installed = installer
            .install_wasm(
                &WasmSourceHost::default(),
                &bytes,
                None,
                vec![origin.into()],
                vec![],
                None,
            )
            .expect("fixture");
        let id = &installed.id;
        let first = format!("{origin}/catalog?page=1");
        let second = format!("{origin}/catalog?page=2");
        let response = |url: &str, body: &str| HostHttpResponse {
            status: 200,
            headers: BTreeMap::new(),
            final_url: url.into(),
            body: body.into(),
        };
        let search = SourceRequest::Search {
            query: "sea".into(),
            page: 2,
            filters: vec![],
        };
        let mut cache = installer.load_http_cache(id);
        cache.put_url(
            &first,
            &response(&first, "previous"),
            Duration::from_secs(90),
        );
        cache.wait_for_page(&search, &second).expect("interrupt");
        installer
            .save_http_cache(id, &cache)
            .expect("persist selection");
        let unexpected = StoredCookie {
            name: "session".into(),
            value: "synthetic".into(),
            domain: "fixture.example.test".into(),
            path: "/".into(),
            secure: true,
            expires_at_unix: None,
        };
        installer
            .store_verified_page(
                id,
                &second,
                &response(&second, "selected"),
                vec![unexpected],
                || Ok(()),
            )
            .expect("document only");
        assert!(installer.load_cookies(id).is_empty());
        let mut reopened = installer.load_http_cache(id);
        assert_eq!(
            reopened.get_url(&first).expect("earlier page").body,
            "previous"
        );
        assert!(reopened.get_url(&second).is_none());
        reopened.start_read(&search).expect("same selection");
        assert_eq!(
            reopened.get_url(&second).expect("selected page").body,
            "selected"
        );
    }

    #[test]
    fn reviewed_set_update_accepts_only_the_same_primary_origin_with_a_root_slash() {
        let tmp = tempfile::tempdir().expect("temporary profile");
        let installer = SourceInstaller::new(tmp.path());
        let host = WasmSourceHost::default();
        let mut bytes = fixture_novel_wasm();
        let repo = "https://repository.example.test/index.json";
        let old = installer
            .install_wasm(
                &host,
                &bytes,
                None,
                vec!["https://fixture.example.test".into()],
                Vec::new(),
                Some(repo.into()),
            )
            .expect("existing installation");

        // Exercise the registry boundary with a synthetic next release. The
        // empty custom section gives the candidate its own digest and file.
        bytes.extend_from_slice(&[0, 1, 0]);
        let update = |origin: &str| {
            let approved_origins = vec![origin.to_owned()];
            let mut prepared = preflight(&host, &bytes, None, &approved_origins, &[], false)
                .expect("valid candidate grants");
            prepared.manifest.version = old.version + 1;
            let pending = PendingInstall {
                prepared,
                bytes: &bytes,
                approved_origins,
                cover_origins: Vec::new(),
                repository_url: Some(repo.into()),
            };
            installer.commit_modules(&host, vec![pending], Some(&[]))
        };
        assert_eq!(
            update("https://other.example.test/").expect_err("changed primary"),
            "source.dependency_conflict"
        );
        assert_eq!(
            installer.list_sources().expect("unchanged"),
            std::slice::from_ref(&old)
        );
        let saved = update("https://fixture.example.test/").expect("equivalent primary");
        assert_eq!(saved[0].approved_origins, old.approved_origins);
        assert_eq!(installer.release_history().expect("retained").1, [old]);
    }
}
