//! Selection reads the current registry, never a second copy of the installed
//! packages. The caller still verifies the exact binary, role and manifest.
use super::{ABI_VERSION, InstalledWasmSource, RegistryFile, SourceInstaller};
use crate::dependencies::ExtractorTarget;
use std::collections::{HashMap, HashSet, hash_map::Entry};

const MISSING: &str = "source.unavailable";

impl SourceInstaller {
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
        if references.len() > 16 {
            return Err("source.limit".into());
        }
        let registry = self.load_registry()?;
        registry.extractor_owner(owner)?;
        let routes = registry.routes(owner, None);
        let mut matches = HashMap::new();
        for &reference in references {
            let (target, _) = crate::dependencies::extractor_reference(reference)?;
            let selected = match target {
                ExtractorTarget::Origin(origin) => routes
                    .get(origin.as_str())
                    .and_then(|route| route.source),
                ExtractorTarget::Id(id) => registry.sources.iter().find(|source| {
                    source.id == id && eligible(owner, source)
                        && registry.profiles.get(id).is_none_or(|profile| {
                            profile.digest == source.sha256
                                && profile.hints.content && profile.hints.extractor
                        })
                }),
            };
            if let Some(source) = selected {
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
    priority: (bool, bool),
    // No winner on a tie. A later, higher-ranked registration can resolve it.
    source: Option<&'a InstalledWasmSource>,
}

fn eligible(owner: &str, candidate: &InstalledWasmSource) -> bool {
    candidate.enabled
        && !candidate.nsfw
        && candidate.abi == ABI_VERSION
        && !candidate.id.eq_ignore_ascii_case(owner)
}

impl RegistryFile {
    fn extractor_owner(&self, owner: &str) -> Result<(), String> {
        self.validate_dependencies()?;
        if !self.sources.iter().any(|s| s.id == owner && s.enabled && s.abi == ABI_VERSION) {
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
            ExtractorTarget::Id(id) => self.sources.iter()
                .find(|s| s.id == *id && eligible(owner, s))
                .ok_or_else(|| MISSING.into()),
            ExtractorTarget::Origin(origin) => self.routes(owner, Some(origin))
                .get(origin.as_str())
                .ok_or(MISSING)?
                .source
                .ok_or_else(|| "source.conflict".into()),
        }
    }

    fn extractor_origins(&self, owner: &str) -> Result<HashSet<String>, String> {
        self.extractor_owner(owner)?;
        Ok(self.routes(owner, None).into_iter()
            .filter(|(_, route)| route.source.is_some())
            .map(|(origin, _)| origin.to_owned())
            .collect())
    }

    // Keep discovery and selection on the same ordering rules. Do not load
    // or scan the registry once per link on a long season index.
    fn routes(&self, owner: &str, site: Option<&str>) -> HashMap<&str, Route<'_>> {
        let required = self.requirements.get(owner);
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
            for (index, origin) in candidate.approved_origins.iter().enumerate() {
                if site.is_some_and(|s| s != origin) {
                    continue;
                }
                // No suffix, cover grant, previous version or install order.
                let priority = (index == 0, profile.hints.extractor_only);
                let winner = Route { priority, source: Some(candidate) };
                match routes.entry(origin.as_str()) {
                    Entry::Vacant(entry) => { entry.insert(winner); }
                    Entry::Occupied(mut entry) => {
                        let current = entry.get_mut();
                        if priority > current.priority {
                            *current = winner;
                        } else if priority == current.priority
                            && !current.source.is_some_and(|s| s.id == candidate.id)
                        {
                            current.source = None;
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
