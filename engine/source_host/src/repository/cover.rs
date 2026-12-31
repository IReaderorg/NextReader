//! Read-only snapshots for remote covers and interactive WebView handoffs.
//! Neither operation executes a guest or loads the page cache.
use super::{
    CookieJar, NetworkPolicy, REGISTRY_LIMIT, SourceContext, SourceInstaller, WASM_LIMIT,
    is_valid_sha256, is_valid_source_id, read_limited, read_module, sha256_hex,
};
use std::fs;
use std::path::Path;
use std::time::SystemTime;

const STATE_LIMIT: u64 = 1024 * 1024;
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

struct RequestSession {
    context: SourceContext,
    // The complete registry revision fences in-flight operations. Picker
    // identities use only the selected installation and its own session.
    revision: String,
    selection: String,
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
        self.request_session(source_id, expected_sha256, image, verify_binary, true)
            .map(|request| (request.revision, request.context))
            .map_err(|_| UNAVAILABLE.into())
    }

    /// Return a strict execution guard and a source-scoped picker identity.
    /// Neither is permission to fetch media. Recheck the grant on selection.
    pub fn media_revisions(
        &self,
        source_id: &str,
        url: &str,
        digest: &str,
    ) -> Result<(String, String), String> {
        let request = self.request_session(source_id, Some(digest), url, true, true)?;
        request.context.policy.validate_cached_response(url, "")?;
        Ok((request.revision, request.selection))
    }

    /// The browser can receive only a website origin. A cover-only grant
    /// does not authorize loading a page or merging its cookies.
    pub fn webview_revision(&self, source_id: &str, url: &str) -> Result<String, String> {
        self.webview_binding(source_id, url)
            .map(|(revision, _)| revision)
    }

    /// Read the revision and any pending challenge together. A subsequent
    /// challenge at the same URL must invalidate a previously issued receipt.
    pub fn webview_binding(
        &self,
        source_id: &str,
        url: &str,
    ) -> Result<(String, Option<String>), String> {
        self.browser_revision(source_id, url, None)
    }

    /// Only an origin observed by the host and still approved for this exact
    /// installation can be a candidate for a user-reviewed API retry.
    pub fn verified_request_origin(
        &self,
        source_id: &str,
        url: &str,
    ) -> Result<Option<String>, String> {
        let context = self.cached_context(source_id)?;
        let Some(digest) = context.http_cache.verification_requester(url)? else {
            return Ok(None);
        };
        let origin = context
            .policy
            .approved_origins
            .iter()
            .find(|origin| sha256_hex(origin.as_bytes()) == digest)
            .ok_or("source.permission")?;
        Ok(Some(origin.clone()))
    }

    /// Interactive HTTP v2 sessions have a separate in-memory cookie owner.
    /// A legacy cookie file must neither seed nor veto this receipt.
    pub fn session_webview_revision(
        &self,
        source_id: &str,
        url: &str,
        expected_sha256: &str,
    ) -> Result<String, String> {
        self.browser_revision(source_id, url, Some(expected_sha256))
            .map(|(revision, _)| revision)
    }

    fn browser_revision(
        &self,
        source_id: &str,
        url: &str,
        session_digest: Option<&str>,
    ) -> Result<(String, Option<String>), String> {
        const DENIED: &str = "source.permission";
        let RequestSession {
            revision, context, ..
        } = self
            .request_session(
                source_id,
                session_digest,
                url,
                true,
                session_digest.is_none(),
            )
            .map_err(|_| DENIED)?;
        context
            .policy
            .validate_cached_response(url, "")
            .map_err(|_| DENIED)?;
        // Bind to the exact profile and requested URL, including its query.
        // None of these inputs leaves the engine or enters the receipt store.
        let interrupted = if session_digest.is_none() {
            let cache = self.cached_context(source_id)?.http_cache;
            let requester = cache.verification_requester(url)?;
            cache
                .pending_binding(url)?
                .map(|(command, scope)| (command, scope, requester.map(str::to_owned)))
        } else {
            None
        };
        let identity = serde_json::to_vec(&(
            self.root.as_os_str().as_encoded_bytes(),
            url,
            revision,
            &interrupted,
        ))
        .map_err(|_| DENIED)?;
        let scope = interrupted
            .map(|(_, scope, _)| scope)
            .filter(|scope| !scope.is_empty());
        Ok((sha256_hex(&identity), scope))
    }

    fn request_session(
        &self,
        source_id: &str,
        expected_sha256: Option<&str>,
        url: &str,
        verify_binary: bool,
        legacy_cookies: bool,
    ) -> Result<RequestSession, String> {
        if !is_valid_source_id(source_id) {
            return Err(UNAVAILABLE.into());
        }
        let registry = revision(&self.registry_path(), REGISTRY_LIMIT)?;
        let source = self
            .installed_source_bounded(source_id, REGISTRY_LIMIT)?
            .filter(|s| {
                s.enabled
                    && s.abi == super::ABI_VERSION
                    && is_valid_sha256(&s.sha256)
                    && expected_sha256.is_none_or(|value| value == s.sha256)
            })
            .ok_or(UNAVAILABLE)?;
        let path = self.binary_path(&source).map_err(|_| UNAVAILABLE)?;
        let policy = NetworkPolicy::strict(source.approved_origins.clone())
            .with_cover_origins(source.cover_origins.clone());
        // Only parse the URL here. HttpBroker enforces approved origins and
        // resolves DNS after the caller has released its installation guard.
        #[cfg(not(test))]
        let upgraded;
        #[cfg(not(test))]
        let normalized_url = if url
            .get(..7)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
        {
            upgraded = format!("https://{}", &url[7..]);
            upgraded.as_str()
        } else {
            url
        };
        #[cfg(test)]
        let normalized_url = url;
        let approved =
            crate::policy::validate_public_https_url(normalized_url).map_err(|_| UNAVAILABLE)?;
        let module = revision(&path, WASM_LIMIT)?;
        if verify_binary && sha256_hex(&read_module(&path)?) != source.sha256 {
            return Err(UNAVAILABLE.into());
        }
        let mut cookies: CookieJar = if legacy_cookies {
            state(&self.cookie_path(source_id))?
                .map(|bytes| serde_json::from_slice(&bytes))
                .transpose()
                .map_err(|_| UNAVAILABLE)?
                .unwrap_or_default()
        } else {
            CookieJar::new()
        };
        cookies.prune_expired();
        let settings = state(&self.settings_path(source_id))?.map(|bytes| sha256_hex(&bytes));
        let identity = serde_json::to_vec(&(
            self.root.as_os_str().as_encoded_bytes(),
            module,
            self.session_generation(source_id)?,
            &source,
            approved.as_str(),
            &cookies,
            settings,
        ))
        .map_err(|_| UNAVAILABLE)?;
        let mut context = SourceContext::new(policy);
        context.cookies = cookies;
        context.user_agent = self.custom_user_agent(Some(source_id));
        let selection = sha256_hex(&identity);
        let guarded = serde_json::to_vec(&(registry, &selection)).map_err(|_| UNAVAILABLE)?;
        Ok(RequestSession {
            context,
            revision: sha256_hex(&guarded),
            selection,
        })
    }
}
