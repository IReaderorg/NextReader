//! Selection reads the current registry, never a second copy of the installed
//! packages. The caller still verifies the exact binary, role and manifest.
use super::{ABI_VERSION, InstalledWasmSource, RegistryFile, SourceInstaller};
use crate::dependencies::ExtractorTarget;
use std::collections::{HashMap, HashSet, hash_map::Entry};

const MISSING: &str = "source.unavailable";

/// One menu's non-authorizing view of the currently eligible installations.
/// The selected module and its grants are opened again at dispatch time.
#[derive(Default)]
pub struct ExtractorDirectory {
    sites: HashMap<String, Vec<String>>,
    by_id: HashMap<String, InstalledWasmSource>,
}

impl ExtractorDirectory {
    /// Only the highest priority group is eligible. The caller must present
    /// tied installs separately and bind a user choice before dispatch.
    pub fn candidates(&self, target: &ExtractorTarget<'_>) -> Vec<&InstalledWasmSource> {
        match target {
            ExtractorTarget::Origin(origin) => self
                .sites
                .get(origin)
                .into_iter()
                .flatten()
                .filter_map(|id| self.by_id.get(id))
                .collect(),
            ExtractorTarget::Id(id) => self.by_id.get(*id).into_iter().collect(),
        }
    }

    pub fn find(&self, target: &ExtractorTarget<'_>) -> Option<&InstalledWasmSource> {
        match self.candidates(target).as_slice() {
            [only] => Some(*only),
            _ => None,
        }
    }
}

impl SourceInstaller {
    pub fn extractor_directory(&self, owner: &str) -> Result<ExtractorDirectory, String> {
        self.load_registry()?.into_directory(owner)
    }

    pub fn registered_extractor(
        &self,
        owner: &str,
        target: &ExtractorTarget<'_>,
    ) -> Result<InstalledWasmSource, String> {
        self.load_registry()?.extractor(owner, target).cloned()
    }

    /// Resolve one bounded menu from the same registry snapshot. Missing,
    /// disabled and ambiguous destinations cannot displace a working sibling.
    /// This returns public install records only, never a module or permission.
    pub fn registered_extractor_choices(
        &self,
        owner: &str,
        references: &[&str],
    ) -> Result<HashMap<String, InstalledWasmSource>, String> {
        if references.len() > 64 {
            return Err("source.limit".into());
        }
        let directory = self.extractor_directory(owner)?;
        let mut matches = HashMap::new();
        for &reference in references {
            let (target, _) = crate::dependencies::extractor_reference(reference)?;
            if let Some(source) = directory.find(&target) {
                matches.insert(reference.to_owned(), source.clone());
            }
        }
        Ok(matches)
    }

    /// Listing hint only. Selection always reopens the registry, validates
    /// the module and takes a fresh snapshot of its own grants.
    pub fn registered_extractor_origins(&self, owner: &str) -> Result<HashSet<String>, String> {
        self.load_registry()?.extractor_origins(owner)
    }
}

struct Route<'a> {
    priority: (bool, bool, bool, u32),
    // No winner on a tie. A later, higher-ranked registration can resolve it.
    best: Vec<&'a InstalledWasmSource>,
}

impl<'a> Route<'a> {
    fn winner(&self) -> Option<&'a InstalledWasmSource> {
        match self.best.as_slice() {
            [only] => Some(*only),
            _ => None,
        }
    }
}

fn eligible(owner: &str, candidate: &InstalledWasmSource) -> bool {
    candidate.enabled
        && !candidate.nsfw
        && candidate.abi == ABI_VERSION
        && !candidate.id.eq_ignore_ascii_case(owner)
}

impl RegistryFile {
    fn into_directory(self, owner: &str) -> Result<ExtractorDirectory, String> {
        self.extractor_owner(owner)?;
        let sites = self
            .routes(owner, None)
            .into_iter()
            .map(|(site, route)| {
                let mut ids = route
                    .best
                    .iter()
                    .map(|row| row.id.clone())
                    .collect::<Vec<_>>();
                ids.sort_unstable();
                (site.to_owned(), ids)
            })
            .collect();
        // Preserve exact-ID compatibility for installations predating hints.
        // A known incompatible or obsolete profile cannot advertise a choice.
        let by_id = self
            .sources
            .into_iter()
            .filter(|source| {
                eligible(owner, source)
                    && !source.approved_origins.is_empty()
                    && self.profiles.get(&source.id).is_none_or(|profile| {
                        profile.digest == source.sha256
                            && profile.hints.content
                            && profile.hints.extractor
                    })
            })
            .map(|source| (source.id.clone(), source))
            .collect();
        Ok(ExtractorDirectory { sites, by_id })
    }

    fn extractor_owner(&self, owner: &str) -> Result<(), String> {
        self.validate_dependencies()?;
        if !self
            .sources
            .iter()
            .any(|s| s.id == owner && s.enabled && s.abi == ABI_VERSION)
        {
            return Err(MISSING.into());
        }
        Ok(())
    }

    fn extractor(
        &self,
        owner: &str,
        target: &ExtractorTarget<'_>,
    ) -> Result<&InstalledWasmSource, String> {
        self.extractor_owner(owner)?;
        match target {
            // Mixed-role and pre-hint packages remain addressable by exact ID.
            ExtractorTarget::Id(id) => self
                .sources
                .iter()
                .find(|s| s.id == *id && eligible(owner, s))
                .ok_or_else(|| MISSING.into()),
            ExtractorTarget::Origin(origin) => self
                .routes(owner, Some(origin))
                .get(origin.as_str())
                .ok_or(MISSING)?
                .winner()
                .ok_or_else(|| "source.conflict".into()),
        }
    }

    fn extractor_origins(&self, owner: &str) -> Result<HashSet<String>, String> {
        self.extractor_owner(owner)?;
        Ok(self
            .routes(owner, None)
            .into_iter()
            .filter(|(_, route)| route.winner().is_some())
            .map(|(origin, _)| origin.to_owned())
            .collect())
    }

    // Keep discovery and selection on the same ordering rules. Do not load
    // or scan the registry once per link on a long season index.
    fn routes(&self, owner: &str, site: Option<&str>) -> HashMap<&str, Route<'_>> {
        let required = self.requirements.get(owner);
        let owner_repo = self
            .sources
            .iter()
            .find(|s| s.id == owner)
            .and_then(|s| s.repository_url.as_deref());
        let mut routes = HashMap::new();
        for candidate in self.sources.iter().filter(|s| eligible(owner, s)) {
            // Losing a pinned role cannot open routing to an unrelated module.
            if required.is_some_and(|deps| !deps.iter().any(|dep| dep.id == candidate.id)) {
                continue;
            }
            let Some(profile) = self
                .profiles
                .get(&candidate.id)
                .filter(|p| p.digest == candidate.sha256 && p.hints.extractor && p.hints.content)
            else {
                continue;
            };
            let same_repo = owner_repo.is_some()
                && candidate.repository_url.as_deref() == owner_repo;
            for (index, origin) in candidate.approved_origins.iter().enumerate() {
                if site.is_some_and(|s| s != origin) {
                    continue;
                }
                // Primary origin > dedicated extractor > same repository > newer version.
                let priority = (
                    index == 0,
                    profile.hints.extractor_only,
                    same_repo,
                    candidate.version,
                );
                match routes.entry(origin.as_str()) {
                    Entry::Vacant(entry) => {
                        entry.insert(Route {
                            priority,
                            best: vec![candidate],
                        });
                    }
                    Entry::Occupied(mut entry) => {
                        let current = entry.get_mut();
                        if priority > current.priority {
                            current.priority = priority;
                            current.best.clear();
                        }
                        if priority == current.priority {
                            current.best.push(candidate);
                        }
                    }
                }
            }
        }
        routes
    }
}

#[cfg(test)]
mod tests;
