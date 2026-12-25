//! In-memory source account grants. Neither the registry, guest settings,
//! backup, catalog requests nor diagnostics contain any account credentials.
use super::{SourceContext, SourceInstaller, WasmRequestAccess, WasmRequestApproval,
    WasmSourceHost, WasmSourceSelection, host, source_guard};
use nextreader_source_host::{cookies::CookieJar, http::Access, policy::NetworkPolicy};
use std::{
    collections::HashMap,
    sync::{Arc, LazyLock, Mutex},
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const LIFETIME: Duration = Duration::from_secs(30 * 60);
const DENIED: &str = "source.permission";
const STALE: &str = "source.conflict";

#[derive(PartialEq, Eq, Hash)]
struct Website {
    profile: String,
    id: String,
    digest: String,
    origin: String,
}

struct Grant {
    since: Instant,
    writes: bool,
    jar: Option<Arc<Mutex<CookieJar>>>,
    bearer: Zeroizing<String>,
    replacement: Zeroizing<String>,
}

static GRANTS: LazyLock<Mutex<HashMap<Website, Grant>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn grants() -> std::sync::MutexGuard<'static, HashMap<Website, Grant>> {
    let mut grants = GRANTS.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    grants.retain(|_, entry| entry.since.elapsed() < LIFETIME);
    grants
}

pub fn revoke(dir: &str, id: Option<&str>) {
    grants().retain(|key, _| key.profile != dir || id.is_some_and(|id| id != key.id));
}

fn website(dir: &str, id: &str, digest: &str, origin: &str) -> Website {
    Website {
        profile: dir.to_owned(),
        id: id.to_owned(),
        digest: digest.to_owned(),
        origin: origin.to_owned(),
    }
}

fn valid_bearer(token: &str) -> bool {
    let body = token.trim_end_matches('=');
    token.is_empty() || (token.len() <= 4096 && !body.is_empty()
        && body.bytes().all(|c| c.is_ascii_alphanumeric() || b"-._~+/".contains(&c)))
}

/// The caller must take a fresh snapshot after approval. Even a reinstallation
/// with the same id but altered origins cannot inherit this permission.
pub fn review(
    dir: &str,
    selection: &WasmSourceSelection,
    approval: Option<WasmRequestApproval>,
) -> Result<Vec<WasmRequestAccess>, String> {
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    let row = installer.installed_source_bounded(&selection.source_id, 8 * 1024 * 1024)?
        .filter(|row| row.enabled && row.abi == 1
            && row.sha256 == selection.expected_sha256
            && row.approved_origins == selection.expected_origins
            && row.cover_origins == selection.expected_cover_origins)
        .ok_or(STALE)?;
    let wasm = installer.read_wasm(&row.id)?;
    let (review, features) = host().for_source(&selection.source_id)?.inspect_contract(
        &wasm, &SourceContext::new(NetworkPolicy::strict(Vec::new())),
    )?;
    if review.manifest.id != row.id || review.manifest.nsfw != row.nsfw {
        return Err(STALE.into());
    }
    let supports = |id: &str, version: u32| {
        features.enabled.iter().any(|entry| entry.id == id && entry.version == version)
    };
    let can_write = supports("host.http.write", 1);
    let can_use_cookies = supports("host.http.cookies", 1);
    let can_use_token = supports("host.http.bearer", 1);
    if !supports("host.http", 2) || !(can_write || can_use_cookies || can_use_token) {
        return if approval.is_none() { Ok(Vec::new()) } else { Err(DENIED.into()) };
    }
    let key = |origin: &str| website(dir, &row.id, &row.sha256, origin);
    let mut grants = grants();
    if let Some(input) = approval {
        let bearer = Zeroizing::new(input.bearer);
        let replacement = Zeroizing::new(input.refresh_bearer);
        if !input.consent || !row.approved_origins.contains(&input.origin)
            || input.writes && !can_write || input.cookies && !can_use_cookies
            || !bearer.is_empty() && !can_use_token
            || !replacement.is_empty() && bearer.is_empty()
            || !valid_bearer(&bearer) || !valid_bearer(&replacement)
        {
            return Err(DENIED.into());
        }
        let target = key(&input.origin);
        if input.writes || input.cookies || !bearer.is_empty() {
            if grants.len() >= 64 && !grants.contains_key(&target) {
                return Err("source.limit".into());
            }
            let jar = input.cookies.then(|| {
                grants.get(&target).and_then(|grant| grant.jar.clone())
                    .unwrap_or_else(|| Arc::new(Mutex::new(CookieJar::new())))
            });
            grants.insert(target, Grant {
                since: Instant::now(),
                writes: input.writes,
                jar,
                bearer,
                replacement,
            });
        } else {
            grants.remove(&target);
        }
    }
    Ok(row.approved_origins.iter().map(|origin| {
        let approved = grants.get(&key(origin));
        WasmRequestAccess {
            origin: origin.clone(),
            can_write,
            can_use_cookies,
            can_use_token,
            writes: approved.is_some_and(|entry| entry.writes),
            cookies: approved.is_some_and(|entry| entry.jar.is_some()),
            has_token: approved.is_some_and(|entry| !entry.bearer.is_empty()),
        }
    }).collect())
}

struct Profile(String);

impl Access for Profile {
    fn foreground(&self) -> bool { true }

    fn allow_write(&self, id: &str, sha: &str, origin: &str, method: &str) -> bool {
        matches!(method, "POST" | "PUT" | "PATCH" | "DELETE")
            && grants().get(&website(&self.0, id, sha, origin)).is_some_and(|entry| entry.writes)
    }

    fn cookies(&self, id: &str, sha: &str, origin: &str) -> Option<Arc<Mutex<CookieJar>>> {
        grants().get(&website(&self.0, id, sha, origin))?.jar.clone()
    }

    fn bearer(&self, id: &str, sha: &str, origin: &str, refresh: bool) -> Option<String> {
        let mut grants = grants();
        let entry = grants.get_mut(&website(&self.0, id, sha, origin))?;
        if refresh {
            if entry.replacement.is_empty() { return None; }
            entry.bearer = std::mem::take(&mut entry.replacement);
        }
        (!entry.bearer.is_empty()).then(|| entry.bearer.to_string())
    }
}

/// Session access is never attached to inspection, background indexing,
/// external CLI runs, supplied page parsing, previews or backup restoration.
pub(super) fn foreground(dir: &str) -> WasmSourceHost {
    host().scoped_http_access(Arc::new(Profile(dir.to_owned())))
}
