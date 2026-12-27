//! Dependency resolution is local to one reviewed repository snapshot. Always
//! prefer a compatible installed copy. Backtrack within a fixed choice budget
//! rather than combining requirements from unrelated releases.
use super::{InstalledWasmSource, Release, fetch, sha256_hex};
use crate::domain::repositories::RepositoryMember;
use nextreader_source_host::{dependencies::Requirement, repository::DependencySnapshot};
use nextreader_source_sdk::protocol::ABI_VERSION;
use std::collections::{BTreeMap, BTreeSet};

const MAX_MEMBERS: usize = 32;
const MAX_CHOICES: usize = 128;
pub(super) const MAX_DOWNLOAD: usize = 64 * 1024 * 1024;

#[derive(Clone, Copy)]
pub(super) enum Candidate<'a> {
    Reuse(&'a InstalledWasmSource),
    Fetch(&'a Release),
}

pub(super) struct Member<'a> {
    pub candidate: Candidate<'a>,
    pub view: RepositoryMember,
}

struct Bounds<'a> {
    min: u32,
    max: Option<u32>,
    pin: Option<&'a str>,
    parents: Vec<&'a str>,
    adult: bool,
}

impl<'a> Bounds<'a> {
    fn new() -> Self {
        Self {
            min: 1,
            max: None,
            pin: None,
            parents: Vec::new(),
            adult: true,
        }
    }

    fn include(&mut self, parent: &'a str, adult: bool, dep: &'a Requirement) -> Option<()> {
        self.parents.push(parent);
        self.adult &= adult;
        self.min = self.min.max(dep.min_version);
        if let Some(max) = dep.max_version {
            self.max = Some(self.max.map_or(max, |prior| prior.min(max)));
        }
        if let Some(pin) = dep.sha256.as_deref() {
            if self.pin.is_some_and(|prior| prior != pin) {
                return None;
            }
            self.pin = Some(pin);
        }
        (!self.max.is_some_and(|max| max < self.min)).then_some(())
    }

    fn accepts(&self, candidate: Candidate<'_>) -> bool {
        let (version, sha, nsfw) = candidate.identity();
        version >= self.min
            && self.max.is_none_or(|max| version <= max)
            && self.pin.is_none_or(|pin| pin == sha)
            && (!nsfw || self.adult)
    }
}

impl<'a> Candidate<'a> {
    fn identity(self) -> (u32, &'a str, bool) {
        match self {
            Self::Reuse(old) => (old.version, &old.sha256, old.nsfw),
            Self::Fetch(row) => (row.entry.version, &row.entry.sha256, row.entry.nsfw),
        }
    }

    fn requires(self, snapshot: &'a DependencySnapshot) -> &'a [Requirement] {
        match self {
            Self::Reuse(old) => snapshot
                .requirements
                .get(&old.id)
                .map(Vec::as_slice)
                .unwrap_or_default(),
            Self::Fetch(row) => &row.requirements,
        }
    }
}

pub(super) struct Resolver<'a> {
    primary: &'a str,
    snapshot: &'a DependencySnapshot,
    rows: BTreeMap<&'a str, Vec<&'a Release>>,
    active: BTreeMap<&'a str, &'a InstalledWasmSource>,
    held: BTreeSet<&'a str>,
}

type Selection<'a> = BTreeMap<&'a str, Candidate<'a>>;
type Constraints<'a> = BTreeMap<&'a str, Bounds<'a>>;

impl<'a> Resolver<'a> {
    pub fn new(
        index: &'a fetch::Index,
        visible: &[(usize, &'a Release)],
        snapshot: &'a DependencySnapshot,
    ) -> Self {
        let mut rows = BTreeMap::<_, Vec<_>>::new();
        for &(_, row) in visible {
            rows.entry(row.entry.id.as_str()).or_default().push(row);
        }
        Self {
            primary: &index.policy.url,
            snapshot,
            rows,
            active: snapshot.active.iter().map(|s| (s.id.as_str(), s)).collect(),
            held: index
                .policy
                .policy
                .packages
                .iter()
                .filter(|p| p.updates == "hold")
                .map(|p| p.id.as_str())
                .collect(),
        }
    }

    fn can_install(&self, row: &Release, root: bool) -> bool {
        let entry = &row.entry;
        if entry.abi != ABI_VERSION {
            return false;
        }
        // Name-only legacy prerequisites remain installation preconditions.
        if row.requirements.is_empty()
            && row
                .dependencies
                .iter()
                .any(|id| self.active.get(id.as_str()).is_none_or(|s| !s.enabled))
        {
            return false;
        }
        self.active.get(entry.id.as_str()).is_none_or(|old| {
            (root || old.enabled)
                && old.repository_url.as_deref() == Some(self.primary)
                && old.nsfw == entry.nsfw
                && !self.held.contains(entry.id.as_str())
                && old.version < entry.version
                && old.sha256 != entry.sha256
                && nextreader_source_host::repository::same_grants(
                    old.approved_origins.first(),
                    entry.origins.first(),
                )
        })
    }

    fn compatible(&self, selected: &Selection<'a>) -> bool {
        // Do not strand consumers outside this plan.
        for (parent, deps) in &self.snapshot.requirements {
            if selected.contains_key(parent.as_str()) {
                continue;
            }
            for dep in deps {
                if let Some(new) = selected.get(dep.id.as_str()) {
                    let (version, digest, _) = new.identity();
                    if !dep.accepts(&dep.id, version, digest) {
                        return false;
                    }
                }
            }
        }
        let mut remaining: BTreeSet<_> = selected.keys().copied().collect();
        while !remaining.is_empty() {
            let Some(leaf) = remaining.iter().copied().find(|id| {
                selected[*id]
                    .requires(self.snapshot)
                    .iter()
                    .all(|dep| !remaining.contains(dep.id.as_str()))
            }) else {
                return false;
            };
            remaining.remove(leaf);
        }
        true
    }

    fn solve(
        &self,
        root: &str,
        selected: &mut Selection<'a>,
        attempts: &mut usize,
    ) -> Option<Constraints<'a>> {
        if *attempts == 0 {
            return None;
        }
        *attempts -= 1;
        let mut limits = Constraints::new();
        let mut download = 0usize;
        for (&parent, &row) in selected.iter() {
            if let Candidate::Fetch(release) = row {
                download = download.saturating_add(
                    release
                        .size
                        .map_or(super::super::MAX_WASM_DOWNLOAD_BYTES, |size| size as usize),
                );
                if download > MAX_DOWNLOAD {
                    return None;
                }
            }
            for dep in row.requires(self.snapshot) {
                if dep.id == root {
                    return None;
                }
                limits
                    .entry(dep.id.as_str())
                    .or_insert_with(Bounds::new)
                    .include(parent, row.identity().2, dep)?;
                if limits.len() >= MAX_MEMBERS {
                    return None;
                }
            }
        }
        let mut next = None;
        for (&id, range) in &limits {
            if let Some(&candidate) = selected.get(id) {
                if !range.accepts(candidate) {
                    return None;
                }
            } else if next.is_none() {
                next = Some((id, range));
            }
        }
        let Some((id, range)) = next else {
            return self.compatible(selected).then_some(limits);
        };
        let existing = self
            .active
            .get(id)
            .copied()
            .filter(|old| {
                old.enabled
                    && old.abi == ABI_VERSION
                    && old.repository_url.as_deref() == Some(self.primary)
            })
            .map(Candidate::Reuse);
        let available = self
            .rows
            .get(id)
            .into_iter()
            .flatten()
            .copied()
            .filter(|row| self.can_install(row, false))
            .map(Candidate::Fetch);
        for candidate in existing.into_iter().chain(available) {
            if *attempts == 0 {
                return None;
            }
            if !range.accepts(candidate) {
                continue;
            }
            selected.insert(id, candidate);
            if let Some(solution) = self.solve(root, selected, attempts) {
                return Some(solution);
            }
            selected.remove(id);
        }
        None
    }

    pub fn plan(&self, seed: &str, root: &'a Release) -> Option<Vec<Member<'a>>> {
        if root.requirements.is_empty() || !self.can_install(root, true) {
            return None;
        }
        let root_id = root.entry.id.as_str();
        let mut selected = Selection::from([(root_id, Candidate::Fetch(root))]);
        let mut budget = MAX_CHOICES;
        let constraints = self.solve(root_id, &mut selected, &mut budget)?;
        let mut plan = Vec::with_capacity(constraints.len());
        for (id, range) in constraints {
            let candidate = *selected.get(id)?;
            let old = self.active.get(id).copied();
            let (version, sha, nsfw) = candidate.identity();
            let (name, lang, channel, action, size, origins, covers) = match candidate {
                Candidate::Reuse(installed) => {
                    let channel = self
                        .rows
                        .get(id)
                        .into_iter()
                        .flatten()
                        .find(|row| row.entry.sha256 == sha && row.entry.version == version)
                        .map_or("", |row| row.channel.as_str());
                    (
                        &installed.name,
                        &installed.lang,
                        channel,
                        "reuse",
                        None,
                        &installed.approved_origins,
                        &installed.cover_origins,
                    )
                }
                Candidate::Fetch(row) => {
                    let entry = &row.entry;
                    (
                        &entry.name,
                        &entry.lang,
                        row.channel.as_str(),
                        if old.is_some() { "update" } else { "install" },
                        row.size,
                        &entry.origins,
                        &entry.cover_origins,
                    )
                }
            };
            let token = sha256_hex(
                &serde_json::to_vec(&(
                    seed,
                    id,
                    action,
                    old,
                    version,
                    sha,
                    channel,
                    origins,
                    covers,
                    range.min,
                    range.max,
                    range.pin,
                    &range.parents,
                ))
                .ok()?,
            );
            let view = RepositoryMember {
                token,
                id: id.into(),
                name: name.clone(),
                lang: lang.clone(),
                channel: channel.into(),
                sha256: sha.into(),
                action: action.into(),
                version,
                abi: ABI_VERSION,
                min_version: range.min,
                max_version: range.max,
                installed_version: old.map(|active| active.version),
                size,
                nsfw,
                origins: origins.clone(),
                cover_origins: covers.clone(),
                required_by: range.parents.into_iter().map(String::from).collect(),
            };
            plan.push(Member { candidate, view });
        }
        Some(plan)
    }
}
