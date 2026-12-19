//! A source catalog runs several independent guest calls against one selection.
//! Keep the guest's session private until the owner revalidates it under its
//! installation write guard. None of these methods execute the guest or use HTTP.
use super::{
    ABI_VERSION, CookieJar, HttpCache, InstalledWasmSource, NetworkPolicy, REGISTRY_LIMIT,
    SourceContext, SourceInstaller, WASM_LIMIT, read_limited, read_module, sha256_hex,
};
use serde::de::DeserializeOwned;
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::time::SystemTime;

const STALE: &str = "catalog.stale";
const STORAGE: &str = "catalog.storage";
const SETTINGS_LIMIT: u64 = 4 * 1024 * 1024;
const COOKIES_LIMIT: u64 = 1024 * 1024;
// JSON escaping can expand a body byte into six bytes. Allow separately for
// metadata, without trusting a file size read before the file was opened.
const CACHE_LIMIT: u64 = crate::cache::MAX_CACHE_TOTAL_BYTES as u64 * 6 + 4 * 1024 * 1024;

type Revision = Option<(SystemTime, u64)>;

fn revision(path: &Path, limit: u64) -> Result<Revision, String> {
    match fs::symlink_metadata(path) {
        Ok(info) if info.is_file() && info.len() <= limit => {
            Ok(Some((info.modified().map_err(|_| STORAGE)?, info.len())))
        }
        Ok(info) if info.len() > limit => Err("catalog.limit".into()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        _ => Err(STORAGE.into()),
    }
}

fn read_state<T: Default + DeserializeOwned>(path: &Path, limit: u64) -> Result<T, String> {
    if revision(path, limit)?.is_none() {
        return Ok(T::default());
    }
    let bytes = read_limited(path, limit).map_err(|_| STORAGE)?;
    serde_json::from_slice(&bytes).map_err(|_| STORAGE.into())
}

fn cookie_identity(cookies: &CookieJar) -> Result<String, String> {
    let bytes = serde_json::to_vec(cookies).map_err(|_| STORAGE)?;
    if bytes.len() as u64 > COOKIES_LIMIT {
        return Err("catalog.limit".into());
    }
    Ok(sha256_hex(&bytes))
}

fn read_browser_state(
    installer: &SourceInstaller,
    id: &str,
    context: &mut SourceContext,
) -> Result<(String, Revision), String> {
    context.cookies = read_state(&installer.cookie_path(id), COOKIES_LIMIT)?;
    let cookies = cookie_identity(&context.cookies)?;
    context.cookies.prune_expired();
    let cache = revision(&installer.http_cache_path(id), CACHE_LIMIT)?;
    context.http_cache = read_state::<HttpCache>(&installer.http_cache_path(id), CACHE_LIMIT)?;
    context.http_cache.prune_expired();
    Ok((cookies, cache))
}

pub struct CatalogSession {
    source: InstalledWasmSource,
    binary: Revision,
    settings: BTreeMap<String, String>,
    cookies: String,
    cache: Revision,
}

impl SourceInstaller {
    pub fn catalog_session(
        &self,
        id: &str,
        expected_sha256: Option<&str>,
        allow_adult: bool,
    ) -> Result<(CatalogSession, Vec<u8>, SourceContext), String> {
        let source = self
            .installed_source_bounded(id, REGISTRY_LIMIT)
            .map_err(|_| STALE)?
            .ok_or(STALE)?;
        if !source.enabled && expected_sha256.is_none() {
            return Err("source.disabled".into());
        }
        if !source.enabled
            || source.abi != ABI_VERSION
            || (!allow_adult && source.nsfw)
            || expected_sha256.is_some_and(|digest| source.sha256 != digest)
            || source.approved_origins.is_empty()
        {
            return Err(STALE.into());
        }
        let path = self.binary_path(&source).map_err(|_| STALE)?;
        let binary = revision(&path, WASM_LIMIT)?;
        let bytes = read_module(&path).map_err(|_| STALE)?;
        if sha256_hex(&bytes) != source.sha256 {
            return Err(STALE.into());
        }
        let policy = NetworkPolicy::strict(source.approved_origins.clone())
            .with_cover_origins(source.cover_origins.clone());
        let mut context = SourceContext::new(policy);
        context.settings = read_state(&self.settings_path(id), SETTINGS_LIMIT)?;
        let (cookies, cache) = read_browser_state(self, id, &mut context)?;
        let session = CatalogSession {
            source,
            binary,
            settings: context.settings.clone(),
            cookies,
            cache,
        };
        Ok((session, bytes, context))
    }
}

impl CatalogSession {
    pub fn origins(&self) -> &[String] {
        &self.source.approved_origins
    }

    /// Check only this installation. A change to a different source is harmless.
    /// The compiled guest cannot change mid-call. Rehash its file on publication.
    fn verify_selection(
        &self,
        installer: &SourceInstaller,
        publishing: bool,
    ) -> Result<(), String> {
        let id = &self.source.id;
        let installed = installer
            .installed_source_bounded(id, REGISTRY_LIMIT)
            .map_err(|_| STALE)?;
        let path = installer.binary_path(&self.source).map_err(|_| STALE)?;
        if installed.as_ref() != Some(&self.source)
            || revision(&path, WASM_LIMIT)? != self.binary
            || publishing
                && sha256_hex(&read_module(&path).map_err(|_| STALE)?) != self.source.sha256
            || read_state::<BTreeMap<String, String>>(&installer.settings_path(id), SETTINGS_LIMIT)?
                != self.settings
        {
            return Err(STALE.into());
        }
        Ok(())
    }

    pub fn verify(&self, installer: &SourceInstaller, publishing: bool) -> Result<(), String> {
        self.verify_selection(installer, publishing)?;
        let stored = read_state(&installer.cookie_path(&self.source.id), COOKIES_LIMIT)?;
        if cookie_identity(&stored)? != self.cookies {
            return Err(STALE.into());
        }
        Ok(())
    }

    /// Only the explicit, accepted WebView handoff may change authentication
    /// mid-operation. The installation and settings still have to match.
    pub fn after_verification(
        &mut self,
        installer: &SourceInstaller,
        context: &mut SourceContext,
    ) -> Result<(), String> {
        self.verify_selection(installer, false)?;
        (self.cookies, self.cache) = read_browser_state(installer, &self.source.id, context)?;
        Ok(())
    }

    /// Must run under the same exclusive guard as final publication. Persist
    /// only guest changes. A competing browser/cache clear wins the cache race.
    pub fn finish(
        &mut self,
        installer: &SourceInstaller,
        context: &SourceContext,
    ) -> Result<(), String> {
        self.verify(installer, true)?;
        let id = &self.source.id;
        let cookies = cookie_identity(&context.cookies)?;
        if context.settings != self.settings {
            if serde_json::to_vec(&context.settings)
                .map_err(|_| STORAGE)?
                .len() as u64
                > SETTINGS_LIMIT
            {
                return Err("catalog.limit".into());
            }
            installer
                .save_settings(id, &context.settings)
                .map_err(|_| STORAGE)?;
            self.settings.clone_from(&context.settings);
        }
        if cookies != self.cookies {
            installer
                .save_cookies(id, &context.cookies)
                .map_err(|_| STORAGE)?;
            self.cookies = cookies;
        }
        if revision(&installer.http_cache_path(id), CACHE_LIMIT)? == self.cache
            && installer.save_http_cache(id, &context.http_cache).is_ok()
        {
            self.cache = revision(&installer.http_cache_path(id), CACHE_LIMIT)?;
        }
        Ok(())
    }
}
