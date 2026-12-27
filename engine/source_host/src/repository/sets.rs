//! Offline dependency safety for source packages. All new binaries are staged
//! before one registry replacement. A dependency never inherits its parent's
//! origins, cookies, settings, execution budget or authority.
use super::{
    ABI_VERSION, InstalledWasmSource, PendingInstall, RegistryFile, RepoSourceEntry, Requirement,
    SourceInstaller, WasmSourceHost, WasmVerification, preflight, publish_install_file,
    validate_entry,
};
use std::collections::{BTreeMap, BTreeSet};
use std::fs;

const CONFLICT: &str = "source.dependency_conflict";
const STALE: &str = "source.conflict";
const INVALID: &str = "source.rollback_invalid";
const STORAGE: &str = "registry.unavailable";
pub(super) const MAX_SET: usize = 32;
const MAX_BYTES: usize = 64 * 1024 * 1024;

/// Selected root first, followed by new or upgraded dependencies only.
pub struct ReviewedModule<'a> {
    pub entry: &'a RepoSourceEntry,
    pub requirements: &'a [Requirement],
    pub bytes: &'a [u8],
}

pub struct DependencySnapshot {
    pub active: Vec<InstalledWasmSource>,
    pub previous: Vec<InstalledWasmSource>,
    pub requirements: BTreeMap<String, Vec<Requirement>>,
    pub grouped: BTreeSet<String>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SourceRecovery {
    pub current: InstalledWasmSource,
    /// Absent for a package first installed as part of this update.
    pub previous: Option<InstalledWasmSource>,
}

impl RegistryFile {
    pub(super) fn group(&self, id: &str) -> Option<&[String]> {
        self.groups
            .iter()
            .find(|members| members.iter().any(|m| m == id))
            .map(Vec::as_slice)
    }

    pub(super) fn set_requirements(&mut self, id: &str, required: Vec<Requirement>) {
        if required.is_empty() {
            self.requirements.remove(id);
        } else {
            self.requirements.insert(id.to_owned(), required);
        }
    }

    /// Keep a single coherent predecessor. A later replacement supersedes
    /// intersecting sets and must never leave a partial group rollback.
    pub(super) fn retire_groups(&mut self, changed: &[&str]) -> Vec<InstalledWasmSource> {
        let mut retired = BTreeSet::new();
        self.groups.retain(|group| {
            if group.iter().any(|id| changed.contains(&id.as_str())) {
                retired.extend(group.iter().cloned());
                return false;
            }
            true
        });
        if retired.is_empty() {
            return Vec::new();
        }
        let (old, keep) = std::mem::take(&mut self.previous)
            .into_iter()
            .partition(|s| retired.contains(&s.id));
        self.previous = keep;
        old
    }

    /// Validate the prospective state including consumers *outside* a batch.
    /// Missing, disabled or out-of-range requirements block a mutation.
    pub(super) fn validate_dependencies(&self) -> Result<(), String> {
        if self.requirements.is_empty() && self.groups.is_empty() {
            return Ok(());
        }
        let active: BTreeMap<_, _> = self.sources.iter().map(|s| (s.id.as_str(), s)).collect();
        let mut members = BTreeSet::new();
        for group in &self.groups {
            if !(2..=MAX_SET).contains(&group.len())
                || group
                    .iter()
                    .any(|id| !active.contains_key(id.as_str()) || !members.insert(id))
            {
                return Err(CONFLICT.into());
            }
        }
        for (id, deps) in &self.requirements {
            let owner = active.get(id.as_str()).ok_or(CONFLICT)?;
            crate::dependencies::validate(id, deps)?;
            if deps.is_empty() || owner.repository_url.is_none() {
                return Err(CONFLICT.into());
            }
            for dep in deps {
                let item = active.get(dep.id.as_str()).ok_or(CONFLICT)?;
                if item.repository_url != owner.repository_url
                    || !dep.accepts(&item.id, item.version, &item.sha256)
                    || item.abi != ABI_VERSION
                    || (item.nsfw && !owner.nsfw)
                    || (owner.enabled && !item.enabled)
                {
                    return Err(CONFLICT.into());
                }
            }
            self.reachable(id)?;
        }
        Ok(())
    }

    fn reachable<'a>(&'a self, root: &'a str) -> Result<BTreeSet<&'a str>, String> {
        fn visit<'a>(
            reg: &'a RegistryFile,
            id: &'a str,
            pending: &mut BTreeSet<&'a str>,
            done: &mut BTreeSet<&'a str>,
        ) -> Result<(), String> {
            if done.contains(id) {
                return Ok(());
            }
            if pending.len() + done.len() >= MAX_SET || !pending.insert(id) {
                return Err(CONFLICT.into());
            }
            if let Some(deps) = reg.requirements.get(id) {
                for dep in deps {
                    visit(reg, &dep.id, pending, done)?;
                }
            }
            pending.remove(id);
            done.insert(id);
            Ok(())
        }

        let mut done = BTreeSet::new();
        visit(self, root, &mut BTreeSet::new(), &mut done)?;
        Ok(done)
    }
}

impl SourceInstaller {
    pub fn dependency_snapshot(&self) -> Result<DependencySnapshot, String> {
        let registry = self.load_registry()?;
        Ok(DependencySnapshot {
            active: registry.sources,
            previous: registry.previous,
            requirements: registry.requirements,
            grouped: registry.groups.into_iter().flatten().collect(),
        })
    }

    pub fn install_reviewed_set(
        &self,
        host: &WasmSourceHost,
        primary: &str,
        modules: &[ReviewedModule<'_>],
        reused: &[InstalledWasmSource],
    ) -> Result<Vec<InstalledWasmSource>, String> {
        if modules.is_empty()
            || modules[0].requirements.is_empty()
            || modules.len().saturating_add(reused.len()) > MAX_SET
        {
            return Err(CONFLICT.into());
        }
        let mut total = 0usize;
        let mut pending = Vec::with_capacity(modules.len());
        for item in modules {
            total = total.saturating_add(item.bytes.len());
            if total > MAX_BYTES {
                return Err("registry.limit".into());
            }
            let entry = item.entry;
            validate_entry(entry, false)?;
            let prepared = preflight(
                host,
                item.bytes,
                Some(WasmVerification::Repository {
                    source_id: &entry.id,
                    sha256: &entry.sha256,
                    version: entry.version,
                    nsfw: entry.nsfw,
                    abi: entry.abi,
                    lang: &entry.lang,
                }),
                &entry.origins,
                &entry.cover_origins,
                false,
            )?;
            if prepared.requirements != item.requirements {
                return Err(CONFLICT.into());
            }
            pending.push(PendingInstall {
                prepared,
                bytes: item.bytes,
                approved_origins: entry.origins.clone(),
                cover_origins: entry.cover_origins.clone(),
                repository_url: Some(primary.to_owned()),
            });
        }
        self.commit_modules(host, pending, Some(reused))
    }

    /// The caller holds the profile's write guard from selection through commit.
    pub(super) fn commit_modules(
        &self,
        host: &WasmSourceHost,
        pending: Vec<PendingInstall<'_>>,
        reuse: Option<&[InstalledWasmSource]>,
    ) -> Result<Vec<InstalledWasmSource>, String> {
        let mut reg = self.load_registry()?;
        let existing: BTreeMap<_, _> = reg
            .sources
            .iter()
            .chain(&reg.previous)
            .map(|s| (s.wasm_filename.clone(), s.sha256.clone()))
            .collect();
        let mut changed = Vec::new();
        let mut reviewed = BTreeSet::new();
        let mut replaces = false;
        for (index, item) in pending.iter().enumerate() {
            let id = &item.prepared.manifest.id;
            if !reviewed.insert(id.clone()) {
                return Err(CONFLICT.into());
            }
            if let Some(old) = reg.sources.iter().find(|row| row.id == *id) {
                if reuse.is_some()
                    && (old.repository_url != item.repository_url
                        || old.nsfw != item.prepared.manifest.nsfw
                        || !super::same_grants(
                            old.approved_origins.first(),
                            item.approved_origins.first(),
                        )
                        || old.version >= item.prepared.manifest.version
                        || old.sha256 == item.prepared.actual_sha
                        || (index != 0 && !old.enabled))
                {
                    return Err(CONFLICT.into());
                }
                // Single-module installs must not reclassify an existing ID either.
                if reuse.is_none() && old.nsfw != item.prepared.manifest.nsfw {
                    return Err(STALE.into());
                }
                if old.sha256 == item.prepared.actual_sha {
                    continue;
                }
                replaces = true;
            }
            changed.push(id.clone());
        }
        let mut retired =
            reg.retire_groups(&changed.iter().map(String::as_str).collect::<Vec<_>>());
        let mut rows = Vec::with_capacity(pending.len());
        let mut blobs = Vec::with_capacity(pending.len());
        for item in pending {
            blobs.push(item.bytes);
            let (installed, old) = self.apply_candidate(host, &mut reg, item, reuse.is_some())?;
            if existing
                .get(&installed.wasm_filename)
                .is_some_and(|sha| sha != &installed.sha256)
            {
                return Err(STALE.into());
            }
            retired.extend(old);
            rows.push(installed);
        }
        if let Some(reuse) = reuse {
            for source in reuse {
                if !source.enabled
                    || !reviewed.insert(source.id.clone())
                    || !reg.sources.contains(source)
                {
                    return Err(STALE.into());
                }
                self.validate_dependency(host, &reg, source)?;
            }
            let required = reg.reachable(&rows[0].id)?;
            if required.len() != reviewed.len() || required.iter().any(|id| !reviewed.contains(*id))
            {
                return Err(CONFLICT.into());
            }
            if replaces && changed.len() > 1 {
                reg.groups.push(changed);
            }
        }
        reg.validate_dependencies()?;
        fs::create_dir_all(self.wasm_dir()).map_err(|_| STORAGE)?;
        let mut fresh = Vec::new();
        let publish = (|| {
            for (row, bytes) in rows.iter().zip(blobs) {
                let target = self.binary_path(row)?;
                // A failed registry write must not invalidate an active browser
                // revision. Still repair a missing or damaged registered file.
                if existing.contains_key(&row.wasm_filename)
                    && super::read_module(&target).is_ok_and(|saved| saved.as_slice() == bytes)
                {
                    continue;
                }
                let stage = target.with_extension("wasm.stage");
                publish_install_file(&target, &stage, bytes).map_err(|_| STORAGE)?;
                if !existing.contains_key(&row.wasm_filename) {
                    fresh.push(target);
                }
            }
            self.save_registry(&reg)
        })();
        if let Err(issue) = publish {
            for path in fresh {
                let _ = fs::remove_file(path);
            }
            return Err(issue);
        }
        self.remove_retired(&reg, retired);
        Ok(rows)
    }

    pub(super) fn remove_retired(&self, reg: &RegistryFile, retired: Vec<InstalledWasmSource>) {
        for old in retired {
            if !reg
                .sources
                .iter()
                .chain(&reg.previous)
                .any(|s| s.wasm_filename == old.wasm_filename)
                && let Ok(path) = self.binary_path(&old)
            {
                let _ = fs::remove_file(path);
            }
        }
    }

    fn validate_dependency(
        &self,
        host: &WasmSourceHost,
        reg: &RegistryFile,
        row: &InstalledWasmSource,
    ) -> Result<(), String> {
        let (_, declared) = self.validate_activation(host, row)?;
        if declared
            != reg
                .requirements
                .get(&row.id)
                .map(Vec::as_slice)
                .unwrap_or_default()
        {
            return Err(CONFLICT.into());
        }
        Ok(())
    }

    pub(super) fn validate_required_modules(
        &self,
        host: &WasmSourceHost,
        reg: &RegistryFile,
        roots: &[&str],
    ) -> Result<(), String> {
        reg.validate_dependencies()?;
        let mut visited = BTreeSet::new();
        for root in roots {
            for id in reg.reachable(root)? {
                if roots.contains(&id) || !visited.insert(id) {
                    continue;
                }
                let dependency = reg
                    .sources
                    .iter()
                    .find(|row| row.id == id)
                    .ok_or(CONFLICT)?;
                self.validate_dependency(host, reg, dependency)?;
            }
        }
        Ok(())
    }

    /// The same projection is used for preview and application. No network
    /// request or unreviewed download is part of recovery.
    fn restoration(
        &self,
        host: &WasmSourceHost,
        reg: &mut RegistryFile,
        id: &str,
    ) -> Result<Vec<SourceRecovery>, String> {
        let Some(index) = reg
            .groups
            .iter()
            .position(|g| g.iter().any(|key| key == id))
        else {
            return Ok(Vec::new());
        };
        let members = reg.groups.remove(index);
        if !(2..=MAX_SET).contains(&members.len()) {
            return Err(INVALID.into());
        }
        let mut plan = Vec::with_capacity(members.len());
        let mut restored = Vec::new();
        for key in &members {
            let at = reg
                .sources
                .iter()
                .position(|s| s.id == *key)
                .ok_or(INVALID)?;
            let current = reg.sources.remove(at);
            reg.profiles.remove(key);
            reg.requirements.remove(key);
            let previous = if let Some(at) = reg.previous.iter().position(|s| s.id == *key) {
                let mut old = reg.previous.remove(at);
                if old.wasm_filename == current.wasm_filename
                    || old.nsfw != current.nsfw
                    || old.repository_url != current.repository_url
                {
                    return Err(INVALID.into());
                }
                let (hints, requirements) = self.validate_activation(host, &old)?;
                old.enabled = current.enabled;
                reg.sources.push(old.clone());
                reg.remember(&old, hints);
                reg.set_requirements(key, requirements);
                restored.push(key.as_str());
                Some(old)
            } else {
                None
            };
            plan.push(SourceRecovery { current, previous });
        }
        if restored.is_empty() {
            return Err(INVALID.into());
        }
        self.validate_required_modules(host, reg, &restored)?;
        Ok(plan)
    }

    pub fn recovery_set(
        &self,
        host: &WasmSourceHost,
        id: &str,
    ) -> Result<Vec<SourceRecovery>, String> {
        self.restoration(host, &mut self.load_registry()?, id)
    }

    pub fn rollback_set(
        &self,
        host: &WasmSourceHost,
        id: &str,
        approved: impl FnOnce(&[SourceRecovery]) -> bool,
    ) -> Result<(), String> {
        let mut reg = self.load_registry()?;
        let actual = self.restoration(host, &mut reg, id)?;
        if actual.is_empty() || !approved(&actual) {
            return Err(STALE.into());
        }
        self.save_registry(&reg)?;
        for item in &actual {
            if item.previous.is_none() {
                // A detached dependency cannot keep an active login. Source
                // preferences and local reading data are left untouched.
                let _ = fs::remove_file(self.cookie_path(&item.current.id));
            }
        }
        self.remove_retired(&reg, actual.into_iter().map(|item| item.current).collect());
        Ok(())
    }
}
