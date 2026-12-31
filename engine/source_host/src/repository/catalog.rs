//! A source catalog runs several independent guest calls against one selection.
//! Keep the guest's session private until the owner revalidates it under its
//! installation write guard. None of these methods execute the guest or use HTTP.
use super::{
    ABI_VERSION, CookieJar, HttpCache, InstalledWasmSource, NetworkPolicy, REGISTRY_LIMIT,
    SourceContext, SourceInstaller, WASM_LIMIT, read_limited, read_module, sha256_hex,
};
use crate::cache::{DEFAULT_HTTP_CACHE_TTL_SECS, MAX_CACHED_ENTRY_BYTES, is_cacheable_response};
use crate::cookies::{COOKIES_LIMIT, StoredCookie};
use omnira_source_sdk::protocol::HostHttpResponse;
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
    context.http_cache.bind_owner(id, &source.sha256)?;
    let binding = serde_json::to_vec(&(source, binary, &context.settings)).map_err(|_| STORAGE)?;
    context.http_cache.bind_installation(sha256_hex(&binding));
    context.http_cache.bind_cookies(&mut context.cookies)?;
    context.http_cache.prune_expired();
    Ok((cookies, cache))
}

pub struct CatalogSession {
    source: InstalledWasmSource,
    binary: Revision,
    generation: u64,
    settings: BTreeMap<String, String>,
    cookies: String,
    cache: Revision,
}

impl SourceInstaller {
    fn generation_path(&self, id: &str) -> std::path::PathBuf {
        self.state_dir().join(format!("{id}.session.json"))
    }

    // Odd generations fence off both files after an interrupted clear. The
    // counter survives reinstall so an old empty session cannot become valid.
    pub(super) fn session_generation(&self, id: &str) -> Result<u64, String> {
        let value: u64 = read_state(&self.generation_path(id), 20)?;
        if !value.is_multiple_of(2) {
            return Err(STORAGE.into());
        }
        Ok(value)
    }

    /// Called only under the engine's exclusive source guard. Disabled sources
    /// can be signed out without enabling or executing their modules.
    pub fn clear_session(&self, id: &str, expected_sha256: &str) -> Result<(), String> {
        const CONFLICT: &str = "source.conflict";
        if !super::is_valid_source_id(id) || !super::is_valid_sha256(expected_sha256) {
            return Err(CONFLICT.into());
        }
        let source = self
            .installed_source_bounded(id, REGISTRY_LIMIT)
            .map_err(|_| CONFLICT)?
            .filter(|s| s.id == id && s.sha256 == expected_sha256)
            .ok_or(CONFLICT)?;
        let path = self.binary_path(&source).map_err(|_| CONFLICT)?;
        if sha256_hex(&read_module(&path).map_err(|_| CONFLICT)?) != expected_sha256 {
            return Err(CONFLICT.into());
        }
        fs::create_dir_all(self.state_dir()).map_err(|_| STORAGE)?;
        if !fs::symlink_metadata(self.state_dir())
            .map_err(|_| STORAGE)?
            .is_dir()
        {
            return Err(STORAGE.into());
        }
        let marker = self.generation_path(id);
        let generation: u64 = read_state(&marker, 20).map_err(|_| STORAGE)?;
        let clearing = generation | 1;
        let done = clearing.checked_add(1).ok_or(STORAGE)?;
        let remove = |path| match fs::remove_file(path) {
            Ok(()) => Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(_) => Err(STORAGE),
        };
        remove(marker.with_extension("tmp"))?;
        super::atomic_write(&marker, clearing.to_string().as_bytes()).map_err(|_| STORAGE)?;
        for path in [self.http_cache_path(id), self.cookie_path(id)] {
            remove(path.with_extension("tmp"))?;
            remove(path)?;
        }
        self.clear_book_cache(id);
        super::atomic_write(&marker, done.to_string().as_bytes()).map_err(|_| STORAGE.into())
    }

    /// Recover the same bounded browser state as catalog execution without
    /// compiling a guest or reading the binary while holding a write guard.
    pub(super) fn cached_context(&self, id: &str) -> Result<SourceContext, String> {
        if !super::is_valid_source_id(id) {
            return Err(STALE.into());
        }
        self.session_generation(id)?;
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
        context.limits.min_request_interval_ms =
            crate::runtime::parse_request_delay_ms(&context.settings);
        context.user_agent = self.custom_user_agent(Some(id));
        read_browser_state(self, &source, binary, &mut context)?;
        Ok(context)
    }

    /// A rejected page must not leave an older, successful handoff in place.
    /// Recheck its receipt before changing anything, even on this error path.
    pub fn reject_verified_page(
        &self,
        id: &str,
        url: &str,
        verify: impl FnOnce() -> Result<(), String>,
    ) -> Result<(), String> {
        let mut context = self.cached_context(id)?;
        context.http_cache.invalidate_page(url, url);
        verify()?;
        self.save_http_cache(id, &context.http_cache)
            .map_err(|_| STORAGE.into())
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
        let interrupted = cache.pending_read(url)?;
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
        // Fetch approves only a document for the interrupted command. A
        // browser return cannot upgrade that approval to a session change
        // or evict prior catalog pages by rotating the cookie fingerprint.
        if interrupted.is_none() {
            for cookie in cookies {
                context.cookies.insert(cookie);
            }
        }
        let changed = cache.bind_cookies(&mut context.cookies)?;
        let retained = if let Some(operation) = interrupted {
            cache.put_rendered(&operation, url, response)
        } else {
            // Preserve explicit legacy page imports without an interrupted call.
            cache.put_url(
                url,
                response,
                Duration::from_secs(DEFAULT_HTTP_CACHE_TTL_SECS),
            );
            cache.contains_url(url)
        };
        // Recheck the selection and time budget after loading and validating
        // the page, immediately before the first persistent change.
        verify()?;
        self.save_http_cache(id, cache).map_err(|_| STORAGE)?;
        if !retained {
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

    /// A damaged settings file must never be treated as an empty map on edit.
    pub fn checked_settings(&self, id: &str) -> Result<BTreeMap<String, String>, String> {
        if !super::is_valid_source_id(id) {
            return Err(STORAGE.into());
        }
        read_state(&self.settings_path(id), SETTINGS_LIMIT)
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
            .with_cover_origins(source.cover_origins.clone())
            .with_allow_public_https(!cfg!(test));
        let mut context = SourceContext::new(policy);
        context.settings = read_state(&self.settings_path(id), SETTINGS_LIMIT)?;
        context.limits.min_request_interval_ms =
            crate::runtime::parse_request_delay_ms(&context.settings);
        context.user_agent = self.custom_user_agent(Some(id));
        let generation = self.session_generation(id)?;
        let (cookies, cache) = read_browser_state(self, &source, binary, &mut context)?;
        let session = CatalogSession {
            source,
            binary,
            generation,
            settings: context.settings.clone(),
            cookies,
            cache,
        };
        Ok((session, bytes, context))
    }
}

impl CatalogSession {
    /// Separate anonymous scheduled refreshes from interactive cursors.
    /// No response body or account token is persisted in the binding.
    pub fn update_binding(&self, background: bool) -> Result<String, String> {
        let binding = (
            &self.source,
            self.binary,
            self.generation,
            background,
            (!background).then_some(&self.settings),
            (!background).then_some(&self.cookies),
        );
        Ok(sha256_hex(
            &serde_json::to_vec(&binding).map_err(|_| STORAGE)?,
        ))
    }

    pub fn sha256(&self) -> &str {
        &self.source.sha256
    }

    pub fn source_id(&self) -> &str {
        &self.source.id
    }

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
            || installer.session_generation(id)? != self.generation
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
        context
            .http_cache
            .bind_owner(&self.source.id, &self.source.sha256)?;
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
        if context.http_cache.owner()
            != Some((self.source.id.as_str(), self.source.sha256.as_str()))
        {
            return Err(STALE.into());
        }
        let id = &self.source.id;
        let cookies = context.cookies.identity()?;
        let save_cache = revision(&installer.http_cache_path(id), CACHE_LIMIT)? == self.cache;
        if !save_cache && context.http_cache.issued_page {
            return Err(STALE.into());
        }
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
        if save_cache {
            match installer.save_http_cache(id, &context.http_cache) {
                Ok(()) => self.cache = revision(&installer.http_cache_path(id), CACHE_LIMIT)?,
                Err(_) if context.http_cache.issued_page => return Err(STORAGE.into()),
                Err(_) => {} // An ordinary HTTP cache write remains best-effort.
            }
        }
        Ok(())
    }
}
