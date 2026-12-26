//! One local predecessor per source. Only an explicit, reviewed rollback may
//! select an older version. No repository fetch or source session is involved.
use super::{
    ABI_VERSION, InstalledWasmSource, SourceInstaller, WasmSourceHost, read_module, sha256_hex,
    validate_origin_str,
};

const INVALID: &str = "source.rollback_invalid";
const UNAVAILABLE: &str = "source.rollback_unavailable";
const CONFLICT: &str = "source.conflict";

impl SourceInstaller {
    pub(super) fn reviewed_bytes(&self, source: &InstalledWasmSource) -> Result<Vec<u8>, String> {
        if source.abi != ABI_VERSION || source.approved_origins.is_empty() {
            return Err(INVALID.into());
        }
        for origin in source.approved_origins.iter().chain(&source.cover_origins) {
            validate_origin_str(origin, self.allow_loopback).map_err(|_| INVALID)?;
        }
        let path = self.binary_path(source).map_err(|_| INVALID)?;
        let bytes = read_module(&path).map_err(|_| INVALID)?;
        if sha256_hex(&bytes) != source.sha256 {
            return Err(INVALID.into());
        }
        Ok(bytes)
    }

    pub(super) fn validate_activation(
        &self,
        host: &WasmSourceHost,
        source: &InstalledWasmSource,
    ) -> Result<(super::SourceFeatures, Vec<super::Requirement>), String> {
        let bytes = self.reviewed_bytes(source)?;
        let installation = host
            .for_source(&source.id)?
            .installation_review(&bytes)
            .map_err(|(_, error)| error)?;
        let manifest = &installation.review.manifest;
        if installation.bundled {
            super::check_bundle_grants(
                &manifest.base_urls,
                &source.approved_origins,
                self.allow_loopback,
            )?;
        }
        if manifest.id != source.id
            || manifest.version != source.version
            || manifest.nsfw != source.nsfw
            || manifest.lang != source.lang
            || manifest.name != source.name
            || manifest.description != source.description
        {
            return Err(INVALID.into());
        }
        Ok((
            super::SourceFeatures::from_installation(&installation),
            installation.dependencies,
        ))
    }

    /// Return the exact metadata and grants for review, never a partial row
    /// when the retained file is missing, redirected or no longer intact.
    pub fn rollback_candidate(
        &self,
        source_id: &str,
    ) -> Result<Option<InstalledWasmSource>, String> {
        let registry = self.load_registry()?;
        if registry.group(source_id).is_some() {
            return Ok(None);
        }
        let candidate = registry
            .previous
            .into_iter()
            .find(|row| row.id == source_id);
        if let Some(previous) = &candidate {
            self.reviewed_bytes(previous)?;
        }
        Ok(candidate)
    }

    /// The installation owner holds its write guard. Require the exact pair
    /// reviewed by the user, including both origin lists and the adult flag.
    pub fn rollback(
        &self,
        host: &WasmSourceHost,
        current: &InstalledWasmSource,
        reviewed: &InstalledWasmSource,
    ) -> Result<InstalledWasmSource, String> {
        let mut registry = self.load_registry()?;
        if registry.group(&current.id).is_some() {
            return Err(CONFLICT.into());
        }
        let active = registry
            .sources
            .iter_mut()
            .find(|s| s.id == current.id)
            .ok_or(CONFLICT)?;
        let saved = registry
            .previous
            .iter()
            .position(|s| s.id == current.id)
            .ok_or(UNAVAILABLE)?;
        let mut restore = registry.previous.remove(saved);
        if active != current
            || &restore != reviewed
            || restore.wasm_filename == active.wasm_filename
        {
            return Err(CONFLICT.into());
        }
        let (hints, requirements) = self.validate_activation(host, &restore)?;
        restore.enabled = active.enabled;
        *active = restore.clone();
        registry.remember(&restore, hints);
        registry.set_requirements(&restore.id, requirements);
        self.validate_required_modules(host, &registry, &[restore.id.as_str()])?;
        self.save_registry(&registry)?;
        // The restored binary already exists. Only retire the displaced one
        // after the registry commit, leaving all reader and source state alone.
        let _ = std::fs::remove_file(self.wasm_dir().join(&current.wasm_filename));
        Ok(restore)
    }
}
