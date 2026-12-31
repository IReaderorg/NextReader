use super::super::{
    MAX_WASM_DOWNLOAD_BYTES, download_package, download_public_https, map_installed, source_changed,
};
use super::sets::{Candidate, MAX_DOWNLOAD, Member, Resolver};
use super::{
    DENIED, INCOMPATIBLE, INVALID, InstalledWasmSource, LIMIT, NETWORK, Release, RepositoryRelease,
    RepositoryReview, STALE, STORAGE, SourceInstaller, WasmInstalledSource, WasmRepoIndex,
    WasmVerification, channel_level, fetch, host, icons, preferences, releases, sha256_hex,
    source_guard, source_write_guard,
};
use crate::data::cover;
use omnira_source_host::repository::{
    DependencySnapshot, RepoSourceEntry, ReviewedModule, parse_repository_index, same_grants,
};
use omnira_source_sdk::protocol::ABI_VERSION;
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
    managed: bool,
    plan: Vec<Member<'a>>,
}

impl Offer<'_> {
    fn view(&self, child_url: Option<&str>) -> RepositoryRelease {
        let entry = &self.row.entry;
        let explicit_empty_types = self.row.supported_types.as_ref().is_some_and(|types| {
            omnira_source_host::media::SourceTypes::labels(Some(types), None).is_empty()
        });
        let extractor_only = (self.row.extractor_only || explicit_empty_types).then_some(true);
        RepositoryRelease {
            release: self.token.clone(),
            cached_only: false,
            child_index_url: child_url.map(str::to_owned),
            id: entry.id.clone(),
            name: entry.name.clone(),
            lang: entry.lang.clone(),
            supported_types: Some(omnira_source_host::media::SourceTypes::labels(
                self.row.supported_types.as_ref(),
                None,
            )),
            extractor_only,
            version: entry.version,
            abi: entry.abi,
            nsfw: entry.nsfw,
            origins: entry.origins.clone(),
            cover_origins: entry.cover_origins.clone(),
            sha256: entry.sha256.clone(),
            icon_url: if self.previous {
                None
            } else {
                entry.icon_url.clone()
            },
            description: entry.description.clone(),
            channel: self.row.channel.clone(),
            size: self.row.size,
            dependencies: self.row.dependencies.clone(),
            dependency_plan: self.plan.iter().map(|member| member.view.clone()).collect(),
            maintenance: self.row.maintenance.clone(),
            replacements: self.row.replacements.clone(),
            changelog: self.row.changelog.clone(),
            screenshots: self.row.screenshots.iter().map(|s| s.url.clone()).collect(),
            previous: self.previous,
            held: self.held,
            compatible: self.compatible,
        }
    }

    fn eligible(&self, dir: &str, primary: &str) -> Result<(), String> {
        if self.held {
            return Err(DENIED.into());
        }
        if !self.compatible {
            return Err(INCOMPATIBLE.into());
        }
        preferences::check_owners(
            dir,
            Some(primary),
            std::iter::once(self.row.entry.id.as_str())
                .chain(self.plan.iter().map(|m| m.view.id.as_str())),
        )
    }
}

fn matches_previous(old: &InstalledWasmSource, entry: &RepoSourceEntry, url: &str) -> bool {
    old.id == entry.id
        && old.sha256 == entry.sha256
        && old.version == entry.version
        && old.abi == entry.abi
        && old.nsfw == entry.nsfw
        && old.lang.eq_ignore_ascii_case(&entry.lang)
        && same_grants(&old.approved_origins, &entry.origins)
        && same_grants(&old.cover_origins, &entry.cover_origins)
        && old.repository_url.as_deref() == Some(url)
}

fn offers<'a>(
    index: &'a fetch::Index,
    rows: &'a [Release],
    registry: &'a DependencySnapshot,
) -> Result<Vec<Offer<'a>>, String> {
    let current = &registry.active;
    let retained = &registry.previous;
    let policy = &index.policy.policy;
    let preferences: BTreeMap<_, _> = policy.packages.iter().map(|p| (p.id.as_str(), p)).collect();
    let active: BTreeMap<_, _> = current.iter().map(|s| (s.id.as_str(), s)).collect();
    let history: BTreeMap<_, _> = retained.iter().map(|s| (s.id.as_str(), s)).collect();
    let mut visible: Vec<_> = rows
        .iter()
        .enumerate()
        .filter(|(_, row)| {
            let channel = preferences
                .get(row.entry.id.as_str())
                .and_then(|p| p.channel.as_deref())
                .unwrap_or(&policy.channel);
            channel_level(&row.channel) <= channel_level(channel)
        })
        .collect();
    visible.sort_by(|(_, a), (_, b)| {
        a.entry
            .id
            .cmp(&b.entry.id)
            .then_with(|| b.entry.version.cmp(&a.entry.version))
            .then_with(|| channel_level(&b.channel).cmp(&channel_level(&a.channel)))
    });
    let resolver = Resolver::new(index, &visible, registry);
    let mut plan_bytes = 0usize;
    let mut last_id = None;
    let mut result = Vec::with_capacity(visible.len());
    for (number, row) in visible {
        let entry = &row.entry;
        let id = entry.id.as_str();
        let current = active.get(id).copied();
        let older = current.is_some_and(|s| s.version > entry.version);
        let rollback = history.get(id).copied().filter(|old| {
            older
                && !registry.grouped.contains(id)
                && matches_previous(old, entry, &index.policy.url)
                && current.is_some_and(|s| s.nsfw == old.nsfw && s.sha256 != old.sha256)
        });
        let previous = last_id == Some(id) || older;
        last_id = Some(id);
        let held = current.is_some() && preferences.get(id).is_some_and(|p| p.updates == "hold");
        let dependencies: Vec<_> = row
            .dependencies
            .iter()
            .map(|id| {
                active
                    .get(id.as_str())
                    .filter(|s| s.enabled)
                    .map(|s| &s.sha256)
            })
            .collect();
        let legacy = row.requirements.is_empty();
        // The random index nonce scopes the exact reviewed row, policy and
        // browser session. Bind installation and dependency state as well.
        let token = sha256_hex(
            &serde_json::to_vec(&(&index.nonce, id, number, current, rollback, &dependencies))
                .map_err(|_| INVALID)?,
        );
        let plan = if legacy || held || older {
            Vec::new()
        } else {
            resolver.plan(&token, row).unwrap_or_default()
        };
        for member in &plan {
            plan_bytes = plan_bytes
                .saturating_add(serde_json::to_vec(&member.view).map_err(|_| INVALID)?.len());
            if plan_bytes > 2 * 1024 * 1024 {
                return Err(LIMIT.into());
            }
        }
        let compatible = entry.abi == ABI_VERSION
            && if legacy {
                dependencies.iter().all(Option::is_some) && (!older || rollback.is_some())
            } else {
                !plan.is_empty()
            };
        result.push(Offer {
            token,
            row,
            current,
            rollback,
            previous,
            held,
            compatible,
            managed: index.policy.managed() || index.policy.policy.mirror_url.is_some(),
            plan,
        });
    }
    Ok(result)
}

fn preview(
    dir: &str,
    index: &fetch::Index,
    legacy: bool,
) -> Result<(RepositoryReview, Vec<Vec<u8>>), String> {
    if !index.policy.managed() {
        let primary = super::validate_public_https_url(&index.policy.url).map_err(|_| INVALID)?;
        let v1 = parse_repository_index(&index.bytes, false).map_err(|_| INVALID)?;
        if primary.query().is_some()
            || v1.sources.iter().any(|entry| {
                super::validate_public_https_url(&entry.wasm_url)
                    .is_ok_and(|url| url.origin() != primary.origin() || url.query().is_some())
            })
        {
            // Only v1 previews expose cross-origin module locations for the
            // user's explicit approval. Managed indexes may never fall back.
            return Err("repository.legacy".into());
        }
    }
    let registry = SourceInstaller::new(dir)
        .dependency_snapshot()
        .map_err(|_| STORAGE)?;
    let mut review = RepositoryReview {
        name: String::new(),
        channel: index.policy.policy.channel.clone(),
        signed: index.sequence.is_some(),
        unchanged: index.unchanged,
        index_count: index.index_count(),
        partial: index.partial(),
        sequence: index.sequence,
        releases: Vec::new(),
    };
    let mut projections = Vec::new();
    let mut seen = std::collections::BTreeSet::new();
    for page in index.pages() {
        let catalog = releases::parse(page.raw, &index.policy.url)?;
        if projections.is_empty() {
            review.name.clone_from(&catalog.name);
        }
        let choices = offers(index, &catalog.rows, &registry)?;
        if page.cached_only {
            // A moved identity may already have arrived from another page.
            // Never issue a receipt, dependency plan or artwork grant for a
            // stale row, even if an old package happens to be installed.
            for offer in choices {
                if offer.previous || !seen.insert(offer.row.entry.id.to_ascii_lowercase()) {
                    continue;
                }
                let mut row = offer.view(page.child_url);
                row.release.clear();
                // Removing a stale plan must not remove its age restriction.
                row.nsfw |= row.dependency_plan.iter().any(|member| member.nsfw);
                row.dependency_plan.clear();
                row.screenshots.clear();
                row.icon_url = None;
                row.compatible = false;
                row.cached_only = true;
                review.releases.push(row);
            }
            continue;
        }
        seen.extend(
            catalog
                .rows
                .iter()
                .map(|row| row.entry.id.to_ascii_lowercase()),
        );
        let mut sources = Vec::new();
        for offer in choices {
            if !offer.previous
                && offer.row.entry.abi == ABI_VERSION
                && (!legacy || (offer.compatible && !offer.held && offer.plan.is_empty()))
            {
                sources.push(offer.row.preview_entry()?);
            }
            review.releases.push(offer.view(page.child_url));
        }
        projections.push(
            serde_json::to_vec(&serde_json::json!({
                "repo_version": 1, "name": catalog.name, "sources": sources,
            }))
            .map_err(|_| INVALID)?,
        );
    }
    Ok((review, projections))
}

/// Existing v1 clients keep their original index rules unless the user has
/// configured a policy. Managed installations require explicit release review.
pub fn catalog(dir: &str, url: &str) -> Result<WasmRepoIndex, String> {
    catalog_pending(dir, fetch::for_review(dir, url)?)
}

pub fn catalog_cached(dir: &str, url: &str) -> Result<WasmRepoIndex, String> {
    catalog_pending(dir, fetch::for_review_cached(dir, url)?)
}

fn catalog_pending(dir: &str, pending: fetch::Pending) -> Result<WasmRepoIndex, String> {
    pending.review(dir, |index| {
        if !index.policy.managed() {
            return Ok(index
                .pages()
                .filter(|page| !page.cached_only)
                .map(|page| page.raw.to_vec())
                .collect());
        }
        let _guard = source_guard();
        preview(dir, index, true).map(|(_, bytes)| bytes)
    })
}

pub fn review(dir: &str, url: &str) -> Result<RepositoryReview, String> {
    review_pending(dir, fetch::for_review(dir, url)?)
}

pub fn review_cached(dir: &str, url: &str) -> Result<RepositoryReview, String> {
    review_pending(dir, fetch::for_review_cached(dir, url)?)
}

pub(super) fn review_pending(
    dir: &str,
    pending: fetch::Pending,
) -> Result<RepositoryReview, String> {
    let mut result = None;
    pending.review(dir, |index| {
        let _guard = source_guard();
        let (review, projection) = preview(dir, index, false)?;
        result = Some(review);
        Ok(projection)
    })?;
    result.ok_or_else(|| STALE.into())
}

// Always called under a source guard. No external I/O occurs while resolving
// a ticket, and no caller-provided package URL is accepted.
fn selected<T>(
    dir: &str,
    url: &str,
    release: &str,
    apply: impl FnOnce(&Offer<'_>, &str) -> Result<T, String>,
) -> Result<T, String> {
    if release.len() != 64 {
        return Err(STALE.into());
    }
    let index = fetch::current(dir, url)?;
    let registry = SourceInstaller::new(dir)
        .dependency_snapshot()
        .map_err(|_| STORAGE)?;
    for page in index.pages() {
        if page.cached_only {
            continue;
        }
        let catalog = releases::parse(page.raw, &index.policy.url)?;
        let choices = offers(&index, &catalog.rows, &registry)?;
        if let Some(offer) = choices.iter().find(|o| o.token == release) {
            return apply(offer, &index.policy.url);
        }
    }
    Err(STALE.into())
}

#[cfg(test)]
pub(super) fn selected_id(dir: &str, url: &str, token: &str) -> Result<(String, String), String> {
    selected(dir, url, token, |offer, primary| {
        Ok((offer.row.entry.id.clone(), primary.to_owned()))
    })
}

pub fn screenshot(dir: &str, url: &str, release: &str, index: u32) -> Result<Vec<u8>, String> {
    let _slot = IMAGES
        .iter()
        .find_map(|slot| slot.try_lock().ok())
        .ok_or("repository.busy")?;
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

fn download(entry: &RepoSourceEntry, size: Option<u32>, managed: bool) -> Result<Vec<u8>, String> {
    let limit = size.map_or(MAX_WASM_DOWNLOAD_BYTES, |n| n as usize);
    let fresh = if managed {
        None
    } else {
        super::branch_request(&entry.wasm_url)
    };
    let address = fresh.as_deref().unwrap_or(&entry.wasm_url);
    let bytes = download_public_https(address, limit, &*icons::TRANSPORT).map_err(|_| NETWORK)?;
    if size.is_some_and(|n| n as usize != bytes.len()) || sha256_hex(&bytes) != entry.sha256 {
        return Err(INTEGRITY.into());
    }
    Ok(bytes)
}

impl<'a> Offer<'a> {
    fn approved_modules(&self, tokens: &[String]) -> Result<Vec<&'a Release>, String> {
        if self.row.requirements.is_empty()
            || self.plan.is_empty()
            || !self.plan.iter().map(|m| &m.view.token).eq(tokens.iter())
        {
            return Err(STALE.into());
        }
        let mut modules = vec![self.row];
        for member in &self.plan {
            if let Candidate::Fetch(row) = member.candidate {
                modules.push(row);
            }
        }
        Ok(modules)
    }
}

/// One bounded download at a time and no registry lock during network I/O.
/// Recompute the exact approved solution under the write guard before activation.
pub fn install_set(
    dir: &str,
    url: &str,
    release: &str,
    members: &[String],
    _approved: bool,
) -> Result<WasmInstalledSource, String> {
    static INSTALLING: Mutex<()> = Mutex::new(());
    if !(1..32).contains(&members.len()) || members.iter().any(|id| id.len() != 64) {
        return Err(DENIED.into());
    }
    let _slot = INSTALLING.try_lock().map_err(|_| "repository.busy")?;
    let (nonce, requests, managed) = {
        let _guard = source_guard();
        let nonce = fetch::current(dir, url)?.nonce.clone();
        selected(dir, url, release, |offer, primary| {
            offer.eligible(dir, primary)?;
            let requests = offer
                .approved_modules(members)?
                .into_iter()
                .map(|row| (row.entry.clone(), row.size))
                .collect::<Vec<_>>();
            Ok((nonce, requests, offer.managed))
        })?
    };
    let mut blobs = BTreeMap::<String, Vec<u8>>::new();
    let mut total = 0usize;
    for (entry, size) in &requests {
        {
            let _guard = source_guard();
            if fetch::current(dir, url)?.nonce != nonce {
                return Err(STALE.into());
            }
        }
        if let Some(existing) = blobs.get(&entry.sha256) {
            if size.is_some_and(|n| n as usize != existing.len()) {
                return Err(INTEGRITY.into());
            }
            continue;
        }
        let bytes = download(entry, *size, managed)?;
        total = total.saturating_add(bytes.len());
        if total > MAX_DOWNLOAD {
            return Err(LIMIT.into());
        }
        blobs.insert(entry.sha256.clone(), bytes);
    }
    let root = &requests[0].0;
    let art = root.icon_url.as_deref().and_then(|icon| {
        icons::prepare(dir, url, &root.id, &root.sha256, icon, &*icons::TRANSPORT)
    });
    let _guard = source_write_guard();
    selected(dir, url, release, |offer, primary| {
        offer.eligible(dir, primary)?;
        let modules = offer
            .approved_modules(members)?
            .into_iter()
            .map(|row| {
                Ok(ReviewedModule {
                    entry: &row.entry,
                    requirements: &row.requirements,
                    bytes: blobs.get(&row.entry.sha256).ok_or(STALE)?.as_slice(),
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        let reuse: Vec<_> = offer
            .plan
            .iter()
            .filter_map(|member| match member.candidate {
                Candidate::Reuse(row) => Some(row.clone()),
                Candidate::Fetch(_) => None,
            })
            .collect();
        let saved =
            SourceInstaller::new(dir).install_reviewed_set(host(), primary, &modules, &reuse)?;
        let root = saved.first().ok_or(STALE)?;
        icons::replace(dir, root, art);
        for row in &saved {
            if row.id != root.id {
                icons::remove(dir, &row.id);
            }
            source_changed(dir, &row.id);
        }
        Ok(map_installed(root.clone()))
    })
}

pub fn install(
    dir: &str,
    url: &str,
    release: &str,
    _approved: bool,
) -> Result<WasmInstalledSource, String> {
    let (entry, size, rollback, managed) = {
        let _guard = source_guard();
        selected(dir, url, release, |offer, primary| {
            offer.eligible(dir, primary)?;
            if !offer.row.requirements.is_empty() {
                return Err(DENIED.into());
            }
            Ok((
                offer.row.entry.clone(),
                offer.row.size,
                offer.rollback.is_some(),
                offer.managed,
            ))
        })?
    };
    let bytes = if rollback {
        None
    } else {
        Some(download(&entry, size, managed)?)
    };
    let art = entry
        .icon_url
        .as_deref()
        .filter(|_| !rollback)
        .and_then(|icon| {
            icons::prepare(dir, url, &entry.id, &entry.sha256, icon, &*icons::TRANSPORT)
        });
    let _guard = source_write_guard();
    selected(dir, url, release, |offer, primary| {
        offer.eligible(dir, primary)?;
        if !offer.row.requirements.is_empty() {
            return Err(DENIED.into());
        }
        let installer = SourceInstaller::new(dir);
        let row = &offer.row.entry;
        let saved = match (&bytes, offer.current, offer.rollback) {
            (None, Some(active), Some(retained)) => installer
                .rollback(&host().for_source(&row.id)?, active, retained)
                .map_err(|_| STALE)?,
            (Some(module), _, None) => installer
                .install_wasm_verified(
                    host(),
                    module,
                    Some(WasmVerification::Repository {
                        source_id: &row.id,
                        sha256: &row.sha256,
                        version: row.version,
                        abi: row.abi,
                        nsfw: row.nsfw,
                        lang: &row.lang,
                    }),
                    row.origins.clone(),
                    row.cover_origins.clone(),
                    Some(primary.to_owned()),
                )
                .map_err(|_| INCOMPATIBLE)?,
            _ => return Err(STALE.into()),
        };
        icons::replace(dir, &saved, art);
        source_changed(dir, &saved.id);
        Ok(map_installed(saved))
    })
}

#[test]
fn invalid_preview_scope_precedes_index_admission_without_changing_raw_errors() {
    let profile = tempfile::tempdir().expect("empty profile");
    let dir = profile.path().to_str().expect("profile path");
    for url in [
        "file:///not-an-index",
        "https://repo.example.test/index#fragment",
    ] {
        assert_eq!(catalog(dir, url).err().as_deref(), Some("source.conflict"));
        assert_eq!(review(dir, url).err().as_deref(), Some("source.conflict"));
        assert_eq!(fetch::index_bytes(dir, url).err().as_deref(), Some(INVALID));
    }
    assert_eq!(profile.path().read_dir().expect("no writes").count(), 0);
}

#[test]
fn root_slashes_preserve_dependency_updates_and_exact_rollback_grants() {
    use serde_json::json;

    let tmp = tempfile::tempdir().expect("temporary profile");
    let url = "https://repository.example.test/index.json";
    let release = |version: u32, hash: &str| {
        json!({
            "id": "test.fixture.novel", "name": "Fixture", "lang": "en",
            "abi": ABI_VERSION, "version": version, "sha256": hash.repeat(64),
            "origins": ["https://fixture.example.test/", "https://cdn.example.test/"],
            "cover_origins": ["https://covers.example.test/"],
            "wasm_url": "https://repository.example.test/fixture.wasm"
        })
    };
    let mut upgrade = release(3, "c");
    upgrade["dependencies"] = json!(["test.fixture.helper"]);
    upgrade["requirements"] = json!([{"id": "test.fixture.helper", "min_version": 1}]);
    upgrade["supportedTypes"] = json!(["movie", "series", "audio"]);
    let mut previous = release(1, "a");
    previous["supported_types"] = json!(["manhwa", "manhua"]);
    let bytes = serde_json::to_vec(&json!({
        "repo_version": 1, "sources": [upgrade], "releases": [previous]
    }))
    .expect("index");
    let index = fetch::offline_index(tmp.path().to_str().expect("path"), url, bytes);
    let mut rows = releases::parse(&index.bytes, url)
        .expect("valid index")
        .rows;
    // A selected release enters the ordinary catalog through its preview.
    // Preserve the version's own labels across that projection.
    let head = rows[0].preview_entry().expect("project current release");
    assert_eq!(head["supportedTypes"], json!(["movie", "series", "audio"]));
    let installed = |id: &str, version, hash: &str| InstalledWasmSource {
        id: id.into(),
        name: "Fixture".into(),
        lang: "en".into(),
        version,
        abi: ABI_VERSION,
        nsfw: false,
        enabled: true,
        sha256: hash.repeat(64),
        approved_origins: vec![
            "https://fixture.example.test".into(),
            "https://cdn.example.test".into(),
        ],
        cover_origins: vec!["https://covers.example.test".into()],
        repository_url: Some(url.into()),
        wasm_filename: format!("{id}-{}.wasm", hash.repeat(12)),
        description: String::new(),
    };
    let snapshot = DependencySnapshot {
        active: vec![
            installed("test.fixture.novel", 2, "b"),
            installed("test.fixture.helper", 1, "d"),
        ],
        previous: vec![installed("test.fixture.novel", 1, "a")],
        requirements: BTreeMap::new(),
        grouped: Default::default(),
    };
    let offers_for = |rows: &[Release]| {
        let choices = offers(&index, rows, &snapshot).expect("review");
        assert_eq!(choices.len(), 2);
        let update = choices[0].view(None);
        let rollback = choices[1].view(None);
        assert_eq!((update.version, update.previous), (3, false));
        assert_eq!((rollback.version, rollback.previous), (1, true));
        assert_eq!(
            update.supported_types.as_deref().expect("update labels"),
            ["movie", "series", "audio"]
        );
        assert_eq!(
            rollback
                .supported_types
                .as_deref()
                .expect("rollback labels"),
            ["manhwa", "manhua"]
        );
        for (reviewed, row) in [update, rollback].iter().zip(rows) {
            assert_eq!(reviewed.origins, row.entry.origins);
            assert_eq!(reviewed.cover_origins, row.entry.cover_origins);
        }
        (choices[0].compatible, choices[1].rollback.is_some())
    };
    assert_eq!(offers_for(&rows), (true, true));
    let retained = &snapshot.previous[0];
    let different_path = format!("{url}/");
    assert!(!matches_previous(retained, &rows[1].entry, &different_path));
    rows[0].entry.origins.swap(0, 1);
    rows[1].entry.origins.swap(0, 1);
    assert_eq!(offers_for(&rows), (false, false));
    rows[1].entry.origins.swap(0, 1);
    rows[1].entry.cover_origins.clear();
    assert_eq!(offers_for(&rows), (false, false));
}
