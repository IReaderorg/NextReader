//! Resolve declarations from the reviewed repository only. Installed package
//! bytes are authoritative offline; the catalog is never a permission grant.
use super::*;
use crate::domain::plugins::{PluginDependency, PluginInstallEntry, PluginInstallReview};
use std::{
    collections::{BTreeMap, VecDeque},
    sync::Mutex,
    time::{Duration, Instant},
};

const DISABLED: &str = "plugin.disabledDependency";
const MAX_DIRECT: usize = 16;
const MAX_SET: usize = 32;
const MAX_PENDING: usize = 4;
const REVIEW_TTL: Duration = Duration::from_secs(300);

pub(super) fn validate(id: &str, required: &[PluginDependency]) -> Result<(), String> {
    if required.len() > MAX_DIRECT {
        return Err(LIMIT.into());
    }
    let mut ids = BTreeSet::new();
    for dep in required {
        if dep.id == id {
            return Err(CONFLICT.into());
        }
        if !is_valid_source_id(&dep.id)
            || !dep.id.as_bytes()[0].is_ascii_alphanumeric()
            || !ids.insert(&dep.id)
            || !(1..=i32::MAX as u32).contains(&dep.min_version)
            || dep
                .max_version
                .is_some_and(|max| max < dep.min_version || max > i32::MAX as u32)
            || dep.sha256.as_deref().is_some_and(|hash| !digest(hash))
        {
            return Err(INVALID.into());
        }
    }
    Ok(())
}

fn accepts(dep: &PluginDependency, offer: &PluginOffer) -> bool {
    dep.id == offer.id
        && dep.min_version <= offer.version
        && dep.max_version.is_none_or(|max| offer.version <= max)
        && dep.sha256.as_ref().is_none_or(|pin| pin == &offer.sha256)
}

/// Used for the prospective graph and again on the actual transaction rows.
/// This also checks consumers outside the requested installation set.
pub(super) fn validate_library(
    library: &PluginLibrary,
    requirements: &BTreeMap<String, Vec<PluginDependency>>,
) -> Result<(), String> {
    if library.installed.len() > MAX_ITEMS {
        return Err(LIMIT.into());
    }
    if requirements.values().all(Vec::is_empty) {
        return Ok(());
    }
    let installed: BTreeMap<_, _> = library
        .installed
        .iter()
        .map(|item| (item.info.id.as_str(), item))
        .collect();
    for owner in &library.installed {
        for dep in requirements.get(&owner.info.id).ok_or(STORAGE)? {
            let item = installed.get(dep.id.as_str()).ok_or(CONFLICT)?;
            if owner.repository_url.is_none()
                || item.repository_url != owner.repository_url
                || !accepts(dep, &item.info)
            {
                return Err(CONFLICT.into());
            }
            if owner.enabled && !item.enabled {
                return Err(DISABLED.into());
            }
        }
    }
    // Remove leaves iteratively. A remaining component with no leaf is a
    // dependency cycle, even if a member is currently disabled.
    let mut remaining: BTreeSet<_> = installed.keys().copied().collect();
    while !remaining.is_empty() {
        let leaf = remaining
            .iter()
            .copied()
            .find(|id| {
                requirements[*id]
                    .iter()
                    .all(|dep| !remaining.contains(dep.id.as_str()))
            })
            .ok_or(CONFLICT)?;
        remaining.remove(leaf);
    }
    Ok(())
}

struct Package {
    item: PluginItem,
    dependencies: Vec<PluginDependency>,
    bytes: Vec<u8>,
}

struct Selection {
    members: BTreeSet<String>,
    changes: BTreeMap<String, Package>,
}

fn upgradeable(current: &PluginItem, channel: &str, offer: &PluginOffer) -> bool {
    current.repository_url.as_deref() == Some(channel)
        && current.info.kind == offer.kind
        && current.info.version < offer.version
}

/// A v1 index publishes one version per ID. Prefer the installed version
/// whenever it satisfies every incoming edge. Recompute the reachable set
/// after each replacement, because its new manifest can drop an old edge.
fn resolve(
    catalog_rows: Vec<PluginOffer>,
    snapshot: &registry::Snapshot,
    channel: &str,
    root: &str,
    digest: &str,
) -> Result<Selection, String> {
    let started = Instant::now();
    let offers: BTreeMap<_, _> = catalog_rows
        .into_iter()
        .map(|offer| (offer.id.clone(), offer))
        .collect();
    let installed: BTreeMap<_, _> = snapshot
        .library
        .installed
        .iter()
        .map(|item| (item.info.id.as_str(), item))
        .collect();
    let primary = offers
        .get(root)
        .filter(|item| item.sha256 == digest)
        .ok_or(STALE)?;
    if installed
        .get(root)
        .is_some_and(|old| !upgradeable(old, channel, primary))
    {
        return Err(CONFLICT.into());
    }
    let mut fetch = BTreeSet::from([root.to_owned()]);
    let mut downloaded = BTreeMap::new();
    for _ in 0..MAX_SET {
        for id in &fetch {
            if downloaded.contains_key(id) {
                continue;
            }
            if downloaded.len() >= MAX_SET {
                return Err(LIMIT.into());
            }
            if started.elapsed() >= Duration::from_secs(60) {
                return Err(NETWORK.into());
            }
            let offer = offers.get(id).ok_or(STALE)?;
            let bytes = download_package(&offer.package_url, MAX_BYTES).map_err(|_| NETWORK)?;
            let (item, dependencies) = reviewed_package(channel, offer, &bytes)?;
            downloaded.insert(
                id.clone(),
                Package {
                    item,
                    dependencies,
                    bytes,
                },
            );
        }

        let mut members = BTreeSet::new();
        let mut pending = vec![root.to_owned()];
        let mut demands = BTreeMap::<String, Vec<&PluginDependency>>::new();
        while let Some(id) = pending.pop() {
            if !members.insert(id.clone()) {
                continue;
            }
            if members.len() > MAX_SET {
                return Err(LIMIT.into());
            }
            let edges = if fetch.contains(&id) {
                &downloaded[&id].dependencies
            } else if let Some(edges) = snapshot.requirements.get(&id) {
                edges
            } else {
                continue;
            };
            for dep in edges {
                demands.entry(dep.id.clone()).or_default().push(dep);
                if fetch.contains(&dep.id)
                    || installed
                        .get(dep.id.as_str())
                        .is_some_and(|old| accepts(dep, &old.info))
                {
                    pending.push(dep.id.clone());
                }
            }
        }
        if demands.len() > MAX_SET {
            return Err(LIMIT.into());
        }
        let mut next = BTreeSet::from([root.to_owned()]);
        let mut issue = None;
        for (id, edges) in demands {
            let current = installed.get(id.as_str()).copied();
            if id == root
                || current.is_some_and(|old| old.repository_url.as_deref() != Some(channel))
            {
                issue.get_or_insert(CONFLICT);
                continue;
            }
            if current.is_some_and(|old| !old.enabled) {
                issue = Some(DISABLED);
                continue;
            }
            if current.is_some_and(|old| edges.iter().all(|dep| accepts(dep, &old.info))) {
                continue;
            }
            if offers.get(&id).is_some_and(|offer| {
                edges.iter().all(|dep| accepts(dep, offer))
                    && current.is_none_or(|old| upgradeable(old, channel, offer))
            }) {
                next.insert(id);
            } else {
                issue.get_or_insert(CONFLICT);
            }
        }
        if next.len() > MAX_SET {
            return Err(LIMIT.into());
        }
        if fetch != next {
            fetch = next;
            continue;
        }
        if let Some(issue) = issue {
            return Err(issue.into());
        }
        downloaded.retain(|id, _| fetch.contains(id));
        return Ok(Selection {
            members,
            changes: downloaded,
        });
    }
    Err(CONFLICT.into())
}

type Changes = Vec<(PluginItem, Vec<u8>)>;

fn describe(
    snapshot: &registry::Snapshot,
    mut selected: Selection,
    root: &str,
) -> Result<(Vec<PluginInstallEntry>, Changes), String> {
    let mut library = snapshot.library.clone();
    let mut requirements = snapshot.requirements.clone();
    let mut packages = Vec::new();
    let mut changes = Vec::new();
    selected.members.remove(root);
    for id in std::iter::once(root.to_owned()).chain(selected.members) {
        let previous = library.installed.iter().position(|item| item.info.id == id);
        let prior_version = previous.map(|index| library.installed[index].info.version);
        let (action, origin, offer) = if let Some(package) = selected.changes.remove(&id) {
            let origin = super::tools::origin(&package.bytes)?;
            let mut item = package.item;
            let action = if let Some(index) = previous {
                // Upgrading must not silently enable a disabled root.
                item.enabled = library.installed[index].enabled;
                library.installed[index] = item.clone();
                "upgrade"
            } else {
                library.installed.push(item.clone());
                "install"
            };
            let offer = item.info.clone();
            requirements.insert(id.clone(), package.dependencies);
            changes.push((item, package.bytes));
            (action, origin, offer)
        } else {
            let old = &library.installed[previous.ok_or(STALE)?];
            let bytes = snapshot.packages.get(&id).ok_or(STALE)?;
            ("reuse", super::tools::origin(bytes)?, old.info.clone())
        };
        packages.push(PluginInstallEntry {
            offer,
            dependencies: requirements.get(&id).ok_or(STORAGE)?.clone(),
            action: action.to_owned(),
            prior_version,
            origin,
        });
    }
    validate_library(&library, &requirements)?;
    Ok((packages, changes))
}

// A preview is not an install. Keep a few bounded, verified sets in process
// only. Approval cannot download new bytes or follow a changed repository.
struct Pending {
    created: Instant,
    request: String,
    token: String,
    stamp: String,
    index: String,
    changes: Changes,
}
static PENDING: Mutex<VecDeque<Pending>> = Mutex::new(VecDeque::new());

fn request_key(
    dir: &str,
    url: &str,
    id: &str,
    sha256: &str,
    revision: u32,
) -> Result<String, String> {
    if dir.is_empty() || !is_valid_source_id(id) || !digest(sha256) {
        return Err(INVALID.into());
    }
    repository(url)?;
    let data = serde_json::to_vec(&(dir, url, id, sha256, revision)).map_err(|_| INVALID)?;
    Ok(sha256_hex(&data))
}

pub fn preview_install(
    dir: &str,
    url: &str,
    id: &str,
    sha256: &str,
    revision: u32,
) -> Result<PluginInstallReview, String> {
    let request = request_key(dir, url, id, sha256, revision)?;
    let snapshot = registry::snapshot(dir, |_| true)?;
    if snapshot.library.revision != revision {
        return Err(STALE.into());
    }
    let stamp = snapshot.stamp()?;
    let (catalog_rows, index) = profile_index(dir, url)?;
    let selected = resolve(catalog_rows, &snapshot, url, id, sha256)?;
    let (packages, changes) = describe(&snapshot, selected, id)?;
    let data = serde_json::to_vec(&(&request, &stamp, &index, &packages)).map_err(|_| INVALID)?;
    let token = sha256_hex(&data);
    let mut pending = PENDING.lock().map_err(|_| STORAGE)?;
    pending.retain(|p| p.created.elapsed() < REVIEW_TTL && p.request != request);
    while pending.len() >= MAX_PENDING {
        pending.pop_front();
    }
    pending.push_back(Pending {
        created: Instant::now(),
        request,
        token: token.clone(),
        stamp,
        index,
        changes,
    });
    Ok(PluginInstallReview {
        token,
        root_id: id.into(),
        revision,
        packages,
    })
}

pub fn install_reviewed(
    dir: &str,
    url: &str,
    id: &str,
    sha256: &str,
    revision: u32,
    token: &str,
) -> Result<PluginLibrary, String> {
    let request = request_key(dir, url, id, sha256, revision)?;
    if !digest(token) {
        return Err(STALE.into());
    }
    let staged = {
        let mut pending = PENDING.lock().map_err(|_| STORAGE)?;
        pending.retain(|p| p.created.elapsed() < REVIEW_TTL);
        let index = pending
            .iter()
            .position(|p| p.request == request && p.token == token)
            .ok_or(STALE)?;
        pending.remove(index).ok_or(STALE)?
    };
    let _guard = source_guard();
    repositories::current_index(dir, url, &staged.index).map_err(|_| STALE)?;
    registry::install_set(dir, &staged.changes, revision, &staged.stamp)
}
