//! Selection reads the current registry, never a second copy of the installed
//! packages. The caller still verifies the exact binary, role and manifest.
use super::{ABI_VERSION, InstalledWasmSource, RegistryFile, SourceInstaller};
use crate::dependencies::ExtractorTarget;

const MISSING: &str = "source.unavailable";

impl SourceInstaller {
    pub fn registered_extractor(
        &self,
        owner: &str,
        target: &ExtractorTarget<'_>,
    ) -> Result<InstalledWasmSource, String> {
        self.load_registry()?.extractor(owner, target).cloned()
    }
}

impl RegistryFile {
    fn extractor(
        &self,
        owner: &str,
        target: &ExtractorTarget<'_>,
    ) -> Result<&InstalledWasmSource, String> {
        // Check pins, active versions and repository boundaries before ranking.
        // Missing required modules must not fall back to an unrelated install.
        self.validate_dependencies()?;
        if !self
            .sources
            .iter()
            .any(|s| s.id == owner && s.enabled && s.abi == ABI_VERSION)
        {
            return Err(MISSING.into());
        }
        let mut eligible = self.sources.iter().filter(|s| {
            s.enabled && !s.nsfw && s.abi == ABI_VERSION && !s.id.eq_ignore_ascii_case(owner)
        });
        let origin = match target {
            // Preserve mixed-role and pre-hint modules addressed by exact ID.
            ExtractorTarget::Id(id) => {
                return eligible.find(|s| s.id == *id).ok_or_else(|| MISSING.into());
            }
            ExtractorTarget::Origin(origin) => origin,
        };
        // Bind hostname dispatch to the reviewed dependency IDs, not their
        // mutable role hints. Losing an extractor role must not open a route
        // to every unrelated service registered for the same origin.
        let required = self.requirements.get(owner);
        let mut best = None;
        let mut tied = false;
        for candidate in eligible {
            if required.is_some_and(|deps| !deps.iter().any(|dep| dep.id == candidate.id)) {
                continue;
            }
            let Some(site) = candidate.approved_origins.iter().position(|o| o == origin) else {
                continue;
            };
            let Some(profile) = self
                .profiles
                .get(&candidate.id)
                .filter(|p| p.digest == candidate.sha256 && p.hints.extractor && p.hints.content)
            else {
                continue;
            };
            // No wildcard/suffix, cover grant, previous version or install order.
            // Prefer the primary origin, then a dedicated extractor.
            let priority = (site == 0, profile.hints.extractor_only);
            match best {
                Some((rank, _)) if priority < rank => {}
                Some((rank, _)) if priority == rank => tied = true,
                _ => {
                    best = Some((priority, candidate));
                    tied = false;
                }
            }
        }
        if tied {
            return Err("source.conflict".into());
        }
        best.map(|(_, row)| row).ok_or_else(|| MISSING.into())
    }
}

#[cfg(test)]
mod tests;
