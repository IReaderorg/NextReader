//! A source catalog runs several independent guest calls against one selection.
//! Keep the guest's session private until the owner revalidates it under its
//! installation write guard. None of these methods execute the guest or use HTTP.
use super::{
    ABI_VERSION, CookieJar, HttpCache, InstalledWasmSource, NetworkPolicy, REGISTRY_LIMIT,
    SourceContext, SourceInstaller, WASM_LIMIT, read_limited, read_module, sha256_hex,
};
use crate::cache::{DEFAULT_HTTP_CACHE_TTL_SECS, MAX_CACHED_ENTRY_BYTES, is_cacheable_response};
use crate::cookies::{COOKIES_LIMIT, StoredCookie};
use nextreader_source_sdk::protocol::HostHttpResponse;
use serde::de::DeserializeOwned;
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;
use std::time::{Duration, SystemTime};

const STALE: &str = "catalog.stale";
const STORAGE: &str = "catalog.storage";
const SETTINGS_LIMIT: u64 = 4 * 1024 * 1024;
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

fn read_browser_state(
    installer: &SourceInstaller,
    source: &InstalledWasmSource,
    binary: Revision,
    context: &mut SourceContext,
) -> Result<(String, Revision), String> {
    let id = &source.id;
    context.cookies = read_state(&installer.cookie_path(id), COOKIES_LIMIT)?;
    let cookies = context.cookies.identity()?;
    let cache = revision(&installer.http_cache_path(id), CACHE_LIMIT)?;
    context.http_cache = read_state::<HttpCache>(&installer.http_cache_path(id), CACHE_LIMIT)?;
    let binding = serde_json::to_vec(&(source, binary, &context.settings)).map_err(|_| STORAGE)?;
    context.http_cache.bind_installation(sha256_hex(&binding));
    context.http_cache.bind_cookies(&mut context.cookies)?;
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
    /// Recover the same bounded browser state as catalog execution without
    /// compiling a guest or reading the binary while holding a write guard.
    pub(super) fn cached_context(&self, id: &str) -> Result<SourceContext, String> {
        let source = self
            .installed_source_bounded(id, REGISTRY_LIMIT)
            .map_err(|_| STORAGE)?
            .filter(|s| s.enabled && s.abi == ABI_VERSION)
            .ok_or("source.permission")?;
        let binary = revision(&self.binary_path(&source).map_err(|_| STALE)?, WASM_LIMIT)?;
        if binary.is_none() {
            return Err(STALE.into());
        }
        let mut context =
            SourceContext::new(NetworkPolicy::strict(source.approved_origins.clone()));
        context.settings = read_state(&self.settings_path(id), SETTINGS_LIMIT)?;
        read_browser_state(self, &source, binary, &mut context)?;
        Ok(context)
    }

    /// The caller serializes this operation against installation and account
    /// changes. A retry can only consume a rendered page from this installation.
    pub fn store_verified_page(
        &self,
        id: &str,
        url: &str,
        response: &HostHttpResponse,
        cookies: Vec<StoredCookie>,
        verify: impl FnOnce() -> Result<(), String>,
    ) -> Result<(), String> {
        let mut context = self.cached_context(id)?;
        context
            .policy
            .validate_cached_response(url, &response.final_url)
            .map_err(|_| "source.permission")?;
        let cache = &mut context.http_cache;
        cache.invalidate_page(url, &response.final_url);
        if !is_cacheable_response(response) {
            // A failed new handoff must not silently serve an earlier success.
            verify()?;
            self.save_http_cache(id, cache).map_err(|_| STORAGE)?;
            return Err(if response.body.len() > MAX_CACHED_ENTRY_BYTES {
                "catalog.limit"
            } else {
                "catalog.verification"
            }
            .into());
        }
        for cookie in cookies {
            context.cookies.insert(cookie);
        }
        let changed = cache.bind_cookies(&mut context.cookies)?;
        cache.put_url(
            url,
            response,
            Duration::from_secs(DEFAULT_HTTP_CACHE_TTL_SECS),
        );
        // Recheck the selection and time budget after loading and validating
        // the page, immediately before the first persistent change.
        verify()?;
        self.save_http_cache(id, cache).map_err(|_| STORAGE)?;
        if !cache.contains_url(url) {
            return Err("catalog.limit".into());
        }
        // Persist the session last. An interrupted handoff leaves a cache
        // fingerprint that the previous cookie jar cannot open.
        if changed {
            self.save_cookies(id, &context.cookies)
                .map_err(|_| STORAGE)?;
        }
        Ok(())
    }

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
        let (cookies, cache) = read_browser_state(self, &source, binary, &mut context)?;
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
        let stored: CookieJar = read_state(&installer.cookie_path(&self.source.id), COOKIES_LIMIT)?;
        if stored.identity()? != self.cookies {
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
        (self.cookies, self.cache) =
            read_browser_state(installer, &self.source, self.binary, context)?;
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
        let cookies = context.cookies.identity()?;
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
