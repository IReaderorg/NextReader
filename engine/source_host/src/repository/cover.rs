//! Read-only authorization for remote covers. A cover never runs a module,
//! writes a session, or imports a source's page cache.
use super::{
    CookieJar, NetworkPolicy, SourceContext, SourceInstaller, is_valid_sha256, is_valid_source_id,
    read_limited, sha256_hex,
};
use std::fs;
use std::path::Path;
use std::time::SystemTime;

const REGISTRY_LIMIT: u64 = 8 * 1024 * 1024;
const STATE_LIMIT: u64 = 1024 * 1024;
const WASM_LIMIT: u64 = 8 * 1024 * 1024;
const UNAVAILABLE: &str = "cover.unavailable";

fn state(path: &Path) -> Result<Option<Vec<u8>>, String> {
    match fs::symlink_metadata(path) {
        Ok(info) if info.is_file() => read_limited(path, STATE_LIMIT).map(Some),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        _ => Err(UNAVAILABLE.into()),
    }
}

fn revision(path: &Path, limit: u64) -> Result<(SystemTime, u64), String> {
    let info = fs::symlink_metadata(path).map_err(|_| UNAVAILABLE)?;
    if !info.is_file() || info.len() == 0 || info.len() > limit {
        return Err(UNAVAILABLE.into());
    }
    Ok((info.modified().map_err(|_| UNAVAILABLE)?, info.len()))
}

impl SourceInstaller {
    /// Returns an opaque fingerprint of the currently approved request and a
    /// short-lived context. Recheck the binary content before network access.
    pub fn cover_session(
        &self,
        source_id: &str,
        expected_sha256: Option<&str>,
        image: &str,
        verify_binary: bool,
    ) -> Result<(String, SourceContext), String> {
        if !is_valid_source_id(source_id) {
            return Err(UNAVAILABLE.into());
        }
        let registry = revision(&self.registry_path(), REGISTRY_LIMIT)?;
        let source = self
            .installed_source_bounded(source_id, REGISTRY_LIMIT)?
            .filter(|s| {
                s.enabled
                    && is_valid_sha256(&s.sha256)
                    && expected_sha256.is_none_or(|value| value == s.sha256)
            })
            .ok_or(UNAVAILABLE)?;
        if source.wasm_filename != format!("{}-{}.wasm", source_id, &source.sha256[..12]) {
            return Err(UNAVAILABLE.into());
        }
        let policy = NetworkPolicy::strict(source.approved_origins.clone())
            .with_cover_origins(source.cover_origins.clone());
        // Only parse the URL here. HttpBroker enforces approved origins and
        // resolves DNS after the caller has released its installation guard.
        let approved = crate::policy::validate_public_https_url(image).map_err(|_| UNAVAILABLE)?;
        let path = self.wasm_dir().join(&source.wasm_filename);
        let module = revision(&path, WASM_LIMIT)?;
        if verify_binary && sha256_hex(&read_limited(&path, WASM_LIMIT)?) != source.sha256 {
            return Err(UNAVAILABLE.into());
        }
        let mut cookies: CookieJar = state(&self.cookie_path(source_id))?
            .map(|bytes| serde_json::from_slice(&bytes))
            .transpose()
            .map_err(|_| UNAVAILABLE)?
            .unwrap_or_default();
        cookies.prune_expired();
        let settings = state(&self.settings_path(source_id))?.map(|bytes| sha256_hex(&bytes));
        let identity = serde_json::to_vec(&(
            registry,
            module,
            &source,
            approved.as_str(),
            &cookies,
            settings,
        ))
        .map_err(|_| UNAVAILABLE)?;
        let mut context = SourceContext::new(policy);
        context.cookies = cookies;
        Ok((sha256_hex(&identity), context))
    }
}
