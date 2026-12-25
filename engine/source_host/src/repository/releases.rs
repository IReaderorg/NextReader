//! Additional release metadata is kept out of ABI 1 guest and index literals.
//! The caller supplies the approved primary index URL. No origin, trust key,
//! mirror or installation permission is acquired by parsing a catalog.
use super::{
    ABI_VERSION, IconPins, MAX_INDEX_BYTES, MAX_SOURCES_PER_REPO, REPO_SCHEMA_VERSION,
    InstalledWasmSource, RepoSourceEntry, RepositoryIcon, SourceInstaller, WASM_LIMIT,
    is_valid_sha256, is_valid_source_id,
    validate_entry, validate_public_https_url,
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

fn stable() -> String { "stable".into() }
fn unknown() -> String { "unknown".into() }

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
    ids.len() <= 16 && ids.iter().all(|id| {
        is_valid_source_id(id) && !id.eq_ignore_ascii_case(owner) && seen.insert(id.to_ascii_lowercase())
    })
}

fn asset(raw: &str, origin: &url::Origin) -> bool {
    raw.len() <= 2048 && !raw.contains('\\')
        && !raw.chars().any(|c| c.is_control() || c.is_whitespace())
        && validate_public_https_url(raw).is_ok_and(|url| {
            &url.origin() == origin && url.query().is_none() && url.fragment().is_none()
        })
}

fn text(raw: &str, max_bytes: usize) -> bool {
    raw.len() <= max_bytes && raw.chars().all(|c| !c.is_control() || matches!(c, '\n' | '\r' | '\t'))
}

impl Release {
    fn validate(&mut self, origin: &url::Origin, stable_head: bool) -> Result<(), String> {
        let entry = &mut self.entry;
        if entry.version == 0 || entry.abi == 0 || !text(&entry.name, 120)
            || !text(&entry.lang, 48) || !text(&entry.description, 4096)
            || entry.cover_origins.len() > 32
            || !asset(&entry.wasm_url, origin)
            || channel_level(&self.channel).is_none()
            || (stable_head && (self.channel != "stable" || entry.abi != ABI_VERSION))
            || self.size.is_some_and(|size| !(1..=WASM_LIMIT).contains(&u64::from(size)))
            || !names(&self.dependencies, &entry.id) || !names(&self.replacements, &entry.id)
            || !matches!(self.maintenance.as_str(), "active" | "maintenance" | "deprecated" | "archived" | "unknown")
            || !text(&self.changelog, 4096)
            || self.screenshots.len() > 6
            || self.screenshots.iter().any(|image| {
                !(1..=512 * 1024).contains(&image.size)
                    || !is_valid_sha256(&image.sha256) || !asset(&image.url, origin)
            })
        {
            return Err(INVALID.into());
        }
        // Historical rows for newer ABIs remain viewable. Validate the rest
        // through the v1 validator without ever changing the real install ABI.
        if entry.abi == ABI_VERSION {
            validate_entry(entry, false).map_err(|_| INVALID)?;
        } else {
            let checked = RepoSourceEntry { abi: ABI_VERSION, ..entry.clone() };
            validate_entry(&checked, false).map_err(|_| INVALID)?;
        }
        self.icon = self.pins.review(entry, origin).filter(|icon| asset(&icon.url, origin));
        if self.icon.is_none() {
            entry.icon_url = None;
        }
        Ok(())
    }

    /// Project only the selected rows into the regular profile icon review.
    /// The original pins must survive channel selection.
    pub fn preview_entry(&self) -> Result<serde_json::Value, String> {
        let mut row = serde_json::to_value(&self.entry).map_err(|_| INVALID)?;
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
    let origin = validate_public_https_url(primary).map_err(|_| INVALID)?.origin();
    let mut catalog: Catalog = serde_json::from_slice(raw).map_err(|_| INVALID)?;
    let heads = catalog.rows.len();
    if catalog.repo_version != REPO_SCHEMA_VERSION || !text(&catalog.name, 256)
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
