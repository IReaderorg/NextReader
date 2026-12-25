use super::{
    DENIED, INCOMPATIBLE, INVALID, InstalledWasmSource, LIMIT, NETWORK, Release,
    RepositoryRelease, RepositoryReview, STALE, STORAGE, SourceInstaller, WasmInstalledSource,
    WasmRepoIndex, WasmVerification, channel_level, fetch, host, icons, preferences, releases,
    sha256_hex, source_guard, source_write_guard,
};
use super::super::{
    MAX_WASM_DOWNLOAD_BYTES, download_package, download_public_https, map_index,
    map_installed, source_changed,
};
use crate::data::cover;
use nextreader_source_host::repository::{RepoSourceEntry, parse_repository_index};
use nextreader_source_sdk::protocol::ABI_VERSION;
use std::collections::BTreeMap;
use std::sync::Mutex;

const INTEGRITY: &str = "repository.integrity";
static IMAGES: [Mutex<()>; 2] = [const { Mutex::new(()) }; 2];

struct Offer<'a> {
    token: String,
    row: &'a Release,
    current: Option<&'a InstalledWasmSource>,
    rollback: Option<&'a InstalledWasmSource>,
    previous: bool,
    held: bool,
    compatible: bool,
}

impl Offer<'_> {
    fn view(&self) -> RepositoryRelease {
        let entry = &self.row.entry;
        RepositoryRelease {
            release: self.token.clone(), id: entry.id.clone(), name: entry.name.clone(),
            lang: entry.lang.clone(), version: entry.version, abi: entry.abi, nsfw: entry.nsfw,
            origins: entry.origins.clone(), cover_origins: entry.cover_origins.clone(),
            sha256: entry.sha256.clone(),
            icon_url: if self.previous { None } else { entry.icon_url.clone() },
            description: entry.description.clone(), channel: self.row.channel.clone(),
            size: self.row.size, dependencies: self.row.dependencies.clone(),
            maintenance: self.row.maintenance.clone(), replacements: self.row.replacements.clone(),
            changelog: self.row.changelog.clone(),
            screenshots: self.row.screenshots.iter().map(|s| s.url.clone()).collect(),
            previous: self.previous, held: self.held, compatible: self.compatible,
        }
    }

    fn eligible(&self, dir: &str, primary: &str) -> Result<(), String> {
        if self.held {
            return Err(DENIED.into());
        }
        if !self.compatible {
            return Err(INCOMPATIBLE.into());
        }
        preferences::check_owner(dir, Some(primary), &self.row.entry.id)
    }
}

fn matches_previous(old: &InstalledWasmSource, entry: &RepoSourceEntry, url: &str) -> bool {
    old.id == entry.id && old.sha256 == entry.sha256 && old.version == entry.version
        && old.abi == entry.abi && old.nsfw == entry.nsfw
        && old.lang.eq_ignore_ascii_case(&entry.lang)
        && old.approved_origins == entry.origins && old.cover_origins == entry.cover_origins
        && old.repository_url.as_deref() == Some(url)
}

fn offers<'a>(
    index: &fetch::Index, rows: &'a [Release],
    current: &'a [InstalledWasmSource], retained: &'a [InstalledWasmSource],
) -> Result<Vec<Offer<'a>>, String> {
    let policy = &index.policy.policy;
    let preferences: BTreeMap<_, _> = policy.packages.iter().map(|p| (p.id.as_str(), p)).collect();
    let active: BTreeMap<_, _> = current.iter().map(|s| (s.id.as_str(), s)).collect();
    let history: BTreeMap<_, _> = retained.iter().map(|s| (s.id.as_str(), s)).collect();
    let mut visible: Vec<_> = rows.iter().enumerate().filter(|(_, row)| {
        let channel = preferences.get(row.entry.id.as_str()).and_then(|p| p.channel.as_deref())
            .unwrap_or(&policy.channel);
        channel_level(&row.channel) <= channel_level(channel)
    }).collect();
    visible.sort_by(|(_, a), (_, b)| {
        a.entry.id.cmp(&b.entry.id)
            .then_with(|| b.entry.version.cmp(&a.entry.version))
            .then_with(|| channel_level(&b.channel).cmp(&channel_level(&a.channel)))
    });
    let mut last_id = None;
    let mut result = Vec::with_capacity(visible.len());
    for (number, row) in visible {
        let entry = &row.entry;
        let id = entry.id.as_str();
        let current = active.get(id).copied();
        let older = current.is_some_and(|s| s.version > entry.version);
        let rollback = history.get(id).copied().filter(|old| {
            older && matches_previous(old, entry, &index.policy.url)
                && current.is_some_and(|s| s.nsfw == old.nsfw && s.sha256 != old.sha256)
        });
        let previous = last_id == Some(id) || older;
        last_id = Some(id);
        let held = current.is_some() && preferences.get(id).is_some_and(|p| p.updates == "hold");
        let dependencies: Vec<_> = row.dependencies.iter().map(|id| {
            active.get(id.as_str()).filter(|s| s.enabled).map(|s| &s.sha256)
        }).collect();
        let compatible = entry.abi == ABI_VERSION && dependencies.iter().all(Option::is_some)
            && (!older || rollback.is_some());
        // The random index nonce scopes the exact reviewed row, policy and
        // browser session. Bind installation and dependency state as well.
        let token = sha256_hex(&serde_json::to_vec(&(
            &index.nonce, number, current, rollback, dependencies,
        )).map_err(|_| INVALID)?);
        result.push(Offer { token, row, current, rollback, previous, held, compatible });
    }
    Ok(result)
}

fn preview(
    dir: &str, index: &fetch::Index, legacy: bool,
) -> Result<(RepositoryReview, Vec<u8>), String> {
    if !index.policy.managed() {
        let primary = super::validate_public_https_url(&index.policy.url).map_err(|_| INVALID)?;
        let v1 = parse_repository_index(&index.bytes, false).map_err(|_| INVALID)?;
        if primary.query().is_some() || v1.sources.iter().any(|entry| {
            super::validate_public_https_url(&entry.wasm_url).is_ok_and(|url| {
                url.origin() != primary.origin() || url.query().is_some()
            })
        }) {
            // Only v1 previews expose cross-origin module locations for the
            // user's explicit approval. Managed indexes may never fall back.
            return Err("repository.legacy".into());
        }
    }
    let catalog = releases::parse(&index.bytes, &index.policy.url)?;
    let (active, retained) = SourceInstaller::new(dir).release_history().map_err(|_| STORAGE)?;
    let offers = offers(index, &catalog.rows, &active, &retained)?;
    let mut sources = Vec::new();
    for offer in &offers {
        if !offer.previous && offer.row.entry.abi == ABI_VERSION
            && (!legacy || (offer.compatible && !offer.held))
        {
            sources.push(offer.row.preview_entry()?);
        }
    }
    let projection = serde_json::to_vec(&serde_json::json!({
        "repo_version": 1, "name": catalog.name, "sources": sources,
    })).map_err(|_| INVALID)?;
    let review = RepositoryReview {
        name: catalog.name, channel: index.policy.policy.channel.clone(),
        signed: index.sequence.is_some(), unchanged: index.unchanged, sequence: index.sequence,
        releases: offers.iter().map(Offer::view).collect(),
    };
    Ok((review, projection))
}

/// Existing v1 clients keep their original index rules unless the user has
/// configured a policy. Managed installations require explicit release review.
pub fn catalog(dir: &str, url: &str) -> Result<WasmRepoIndex, String> {
    icons::review(dir, url, || {
        let index = fetch::fetch(dir, url)?;
        if !index.policy.managed() {
            return Ok(index.bytes.to_vec());
        }
        let _guard = source_guard();
        preview(dir, &index, true).map(|(_, bytes)| bytes)
    }).map(map_index)
}

pub fn review(dir: &str, url: &str) -> Result<RepositoryReview, String> {
    let mut result = None;
    icons::review(dir, url, || {
        let index = fetch::fetch(dir, url)?;
        let _guard = source_guard();
        let (review, projection) = preview(dir, &index, false)?;
        result = Some(review);
        Ok(projection)
    })?;
    result.ok_or_else(|| STALE.into())
}

// Always called under a source guard. No external I/O occurs while resolving
// a ticket, and no caller-provided package URL is accepted.
fn selected<T>(
    dir: &str, url: &str, release: &str,
    apply: impl FnOnce(&Offer<'_>, &str) -> Result<T, String>,
) -> Result<T, String> {
    if release.len() != 64 {
        return Err(STALE.into());
    }
    let index = fetch::current(dir, url)?;
    let catalog = releases::parse(&index.bytes, &index.policy.url)?;
    let (active, retained) = SourceInstaller::new(dir).release_history().map_err(|_| STORAGE)?;
    let offers = offers(&index, &catalog.rows, &active, &retained)?;
    let offer = offers.iter().find(|o| o.token == release).ok_or(STALE)?;
    apply(offer, &index.policy.url)
}

pub fn screenshot(dir: &str, url: &str, release: &str, index: u32) -> Result<Vec<u8>, String> {
    let _slot = IMAGES.iter().find_map(|slot| slot.try_lock().ok()).ok_or("repository.busy")?;
    let (address, digest, size) = {
        let _guard = source_guard();
        selected(dir, url, release, |offer, _| {
            let image = offer.row.screenshots.get(index as usize).ok_or(INVALID)?;
            Ok((image.url.clone(), image.sha256.clone(), image.size as usize))
        })?
    };
    let bytes = download_package(&address, size).map_err(|_| NETWORK)?;
    if bytes.len() != size || sha256_hex(&bytes) != digest {
        return Err(INTEGRITY.into());
    }
    let thumbnail = cover::thumbnail(&bytes).map_err(|_| INVALID)?;
    if thumbnail.len() > 1024 * 1024 {
        return Err(LIMIT.into());
    }
    let _guard = source_guard();
    selected(dir, url, release, |_, _| Ok(thumbnail))
}

pub fn install(
    dir: &str, url: &str, release: &str, approved: bool,
) -> Result<WasmInstalledSource, String> {
    if !approved {
        return Err(DENIED.into());
    }
    let (entry, size, rollback) = {
        let _guard = source_guard();
        selected(dir, url, release, |offer, primary| {
            offer.eligible(dir, primary)?;
            Ok((offer.row.entry.clone(), offer.row.size, offer.rollback.is_some()))
        })?
    };
    let bytes = if rollback {
        None
    } else {
        let limit = size.map_or(MAX_WASM_DOWNLOAD_BYTES, |n| n as usize);
        let bytes = download_public_https(&entry.wasm_url, limit, &*icons::TRANSPORT)
            .map_err(|_| NETWORK)?;
        if size.is_some_and(|n| n as usize != bytes.len()) || sha256_hex(&bytes) != entry.sha256 {
            return Err(INTEGRITY.into());
        }
        Some(bytes)
    };
    let art = entry.icon_url.as_deref().filter(|_| !rollback).and_then(|icon| {
        icons::prepare(dir, url, &entry.id, &entry.sha256, icon, &*icons::TRANSPORT)
    });
    let _guard = source_write_guard();
    selected(dir, url, release, |offer, primary| {
        offer.eligible(dir, primary)?;
        let installer = SourceInstaller::new(dir);
        let row = &offer.row.entry;
        let saved = match (&bytes, offer.current, offer.rollback) {
            (None, Some(active), Some(retained)) => installer.rollback(
                &host().for_source(&row.id)?, active, retained,
            ).map_err(|_| STALE)?,
            (Some(module), _, None) => installer.install_wasm_verified(
                host(), module,
                Some(WasmVerification::Repository {
                    source_id: &row.id, sha256: &row.sha256, version: row.version,
                    abi: row.abi, nsfw: row.nsfw, lang: &row.lang,
                }),
                row.origins.clone(), row.cover_origins.clone(), Some(primary.to_owned()),
            ).map_err(|_| INCOMPATIBLE)?,
            _ => return Err(STALE.into()),
        };
        icons::replace(dir, &saved, art);
        source_changed(dir, &saved.id);
        Ok(map_installed(saved))
    })
}
