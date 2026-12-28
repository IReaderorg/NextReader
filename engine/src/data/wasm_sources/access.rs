//! In-memory source account grants. Neither the registry, guest settings,
//! backup, catalog requests nor diagnostics contain any account credentials.
pub mod accounts;
pub(super) mod browser;
#[cfg(test)]
mod session_tests;

use super::{
    SourceContext, SourceInstaller, WasmRequestAccess, WasmRequestApproval, WasmSourceHost,
    WasmSourceSelection, host, source_guard,
};
use omnira_source_host::{
    capabilities::Negotiation, cookies::CookieJar, http::Access, policy::NetworkPolicy,
    repository::InstalledWasmSource,
};
use std::{
    collections::HashMap,
    sync::{Arc, LazyLock, Mutex},
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const LIFETIME: Duration = Duration::from_secs(30 * 60);
const DENIED: &str = "source.permission";
const STALE: &str = "source.conflict";

#[derive(Clone, PartialEq, Eq, Hash)]
struct Website {
    profile: String,
    id: String,
    digest: String,
    origin: String,
}

struct Grant {
    since: Instant,
    writes: bool,
    events: bool,
    sockets: bool,
    jar: Option<Arc<Mutex<CookieJar>>>,
    interactive: bool,
    bearer: Zeroizing<String>,
    replacement: Zeroizing<String>,
    account: Option<accounts::Session>,
}

impl Grant {
    fn retire_browser_session(&mut self) {
        if self.interactive {
            self.jar = Some(Arc::new(Mutex::new(CookieJar::new())));
        }
    }
}

static GRANTS: LazyLock<Mutex<HashMap<Website, Grant>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn grants() -> std::sync::MutexGuard<'static, HashMap<Website, Grant>> {
    let mut grants = GRANTS
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    grants.retain(|_, entry| entry.since.elapsed() < LIFETIME);
    grants
}

pub fn revoke(dir: &str, id: Option<&str>) {
    // Targeted changes already hold the source write guard. Profile locks
    // must also exclude registration of a lease from an older snapshot.
    let _guard = id.is_none().then(super::source_write_guard);
    accounts::cancel_for(dir, id, false);
    crate::data::video_playback::revoke(dir, id);
    clear(dir, id);
}

/// While a protected app is covered by its external browser, discard active
/// grants. Only an unclaimed, short-lived device prompt may survive.
pub fn pause(dir: &str) {
    let _guard = super::source_write_guard();
    accounts::cancel_for(dir, None, true);
    clear(dir, None);
}

fn clear(dir: &str, id: Option<&str>) {
    if id.is_none() {
        super::repositories::clear_reviews(dir);
    }
    super::jobs::cancel_for(dir, id);
    super::illustrated::revoke(dir, id);
    super::attachments::revoke(dir, id);
    super::video::clear_lookups(dir);
    // Keep the same grants -> pages order as begin_pages.
    let mut grants = grants();
    super::pagination::clear(dir, id);
    grants.retain(|key, _| key.profile != dir || id.is_some_and(|id| id != key.id));
}

fn website(dir: &str, id: &str, digest: &str, origin: &str) -> Website {
    Website {
        profile: dir.to_owned(),
        id: id.to_owned(),
        digest: digest.to_owned(),
        origin: origin.to_owned(),
    }
}

pub(super) enum PlaybackPermission {
    TemporaryCookies,
    Exchange,
}

/// Pin the live review without sharing its account, jar, token or a later
/// approval for the same site. A selection cannot grant itself HTTP writes.
pub(super) fn playback_approval(
    dir: &str,
    id: &str,
    digest: &str,
    origin: &str,
    permission: PlaybackPermission,
) -> Option<Arc<dyn Fn() -> bool + Send + Sync>> {
    let allows = move |g: &Grant| match permission {
        PlaybackPermission::TemporaryCookies => g.jar.is_some(),
        PlaybackPermission::Exchange => g.writes,
    };
    let key = website(dir, id, digest, origin);
    let since = grants().get(&key).filter(|g| allows(g))?.since;
    Some(Arc::new(move || {
        grants()
            .get(&key)
            .is_some_and(|grant| grant.since == since && allows(grant))
    }))
}

fn valid_bearer(token: &str) -> bool {
    let body = token.trim_end_matches('=');
    token.is_empty()
        || (token.len() <= 4096
            && !body.is_empty()
            && body
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"-._~+/".contains(&c)))
}

fn contract(
    installer: &SourceInstaller,
    row: &InstalledWasmSource,
) -> Result<(Vec<u8>, Negotiation), String> {
    let wasm = installer.read_wasm(&row.id)?;
    let (review, features) = host().for_source(&row.id)?.inspect_contract(
        &wasm,
        &SourceContext::new(NetworkPolicy::strict(Vec::new())),
    )?;
    if review.manifest.id != row.id || review.manifest.nsfw != row.nsfw {
        return Err(STALE.into());
    }
    Ok((wasm, features))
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
    let row = installer
        .installed_source_bounded(&selection.source_id, 8 * 1024 * 1024)?
        .filter(|row| {
            row.enabled
                && row.abi == 1
                && row.sha256 == selection.expected_sha256
                && row.approved_origins == selection.expected_origins
                && row.cover_origins == selection.expected_cover_origins
        })
        .ok_or(STALE)?;
    let (wasm, features) = contract(&installer, &row)?;
    let supports = |id: &str, version: u32| {
        features
            .enabled
            .iter()
            .any(|entry| entry.id == id && entry.version == version)
    };
    let can_write = supports("host.http.write", 1);
    let can_use_cookies = supports("host.http.cookies", 1);
    let can_use_token = supports("host.http.bearer", 1);
    let can_read_events = supports("host.http.sse", 1);
    let can_read_sockets = supports("host.http.websocket", 1);
    if !supports("host.http", 2)
        || !(can_write || can_use_cookies || can_use_token || can_read_events || can_read_sockets)
    {
        return if approval.is_none() {
            Ok(Vec::new())
        } else {
            Err(DENIED.into())
        };
    }
    let key = |origin: &str| website(dir, &row.id, &row.sha256, origin);
    let mut account_options = HashMap::new();
    if supports("source.accounts", 1) {
        let ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
        for site in host().for_source(&row.id)?.accounts(&wasm, &ctx)? {
            if row.approved_origins.contains(&site.origin) {
                let info = accounts::info(&installer, &row.id, &site)?;
                account_options.insert(site.origin, info);
            }
        }
    }
    if let Some(input) = &approval
        && input.consent
        && row.approved_origins.contains(&input.origin)
    {
        accounts::changed(&key(&input.origin));
    }
    let mut grants = grants();
    if let Some(input) = approval {
        let bearer = Zeroizing::new(input.bearer);
        let replacement = Zeroizing::new(input.refresh_bearer);
        if !input.consent
            || !row.approved_origins.contains(&input.origin)
            || input.writes && !can_write
            || input.cookies && !can_use_cookies
            || input.events && !can_read_events
            || input.sockets && !can_read_sockets
            || !bearer.is_empty() && !can_use_token
            || !replacement.is_empty() && bearer.is_empty()
            || !valid_bearer(&bearer)
            || !valid_bearer(&replacement)
        {
            return Err(DENIED.into());
        }
        let target = key(&input.origin);
        if input.keep_account
            && (!bearer.is_empty()
                || !account_options.contains_key(&input.origin)
                || !grants
                    .get(&target)
                    .is_some_and(|entry| entry.account.is_some()))
        {
            return Err(DENIED.into());
        }
        if input.writes
            || input.cookies
            || input.events
            || input.sockets
            || input.keep_account
            || !bearer.is_empty()
        {
            if grants.len() >= 64 && !grants.contains_key(&target) {
                return Err("source.limit".into());
            }
            // Renewing an interactive grant retires the previous jar, even
            // for the same profile, digest, origin and approval options.
            let interactive = input.cookies && browser::supported(&features);
            let jar = input.cookies.then(|| {
                grants
                    .get(&target)
                    .filter(|entry| !interactive && !entry.interactive)
                    .and_then(|grant| grant.jar.clone())
                    .unwrap_or_else(|| Arc::new(Mutex::new(CookieJar::new())))
            });
            let account = if input.keep_account {
                grants
                    .get_mut(&target)
                    .and_then(|entry| entry.account.take())
            } else {
                None
            };
            grants.insert(
                target,
                Grant {
                    account,
                    since: Instant::now(),
                    writes: input.writes,
                    events: input.events,
                    sockets: input.sockets,
                    jar,
                    interactive,
                    bearer,
                    replacement,
                },
            );
        } else {
            grants.remove(&target);
        }
        super::pagination::clear(dir, Some(&row.id));
    }
    Ok(row
        .approved_origins
        .iter()
        .map(|origin| {
            let approved = grants.get(&key(origin));
            let session = approved.and_then(|entry| entry.account.as_ref());
            let account = account_options.remove(origin).map(|mut info| {
                if let Some(session) = session {
                    info.connected = session.valid();
                    info.can_renew = session.renewable();
                }
                info
            });
            WasmRequestAccess {
                account,
                origin: origin.clone(),
                can_write,
                can_use_cookies,
                can_use_token,
                can_read_events,
                can_read_sockets,
                sockets: approved.is_some_and(|entry| entry.sockets),
                events: approved.is_some_and(|entry| entry.events),
                writes: approved.is_some_and(|entry| entry.writes),
                cookies: approved.is_some_and(|entry| entry.jar.is_some()),
                has_token: session.is_some_and(accounts::Session::valid)
                    || approved.is_some_and(|entry| !entry.bearer.is_empty()),
            }
        })
        .collect())
}

/// Temporary account changes have an independent lifetime. Only anonymous
/// catalog sessions may reuse opaque continuation tokens between calls.
pub(super) fn begin_pages(
    dir: &str,
    session: &super::CatalogSession,
    context: &mut SourceContext,
) -> Option<super::pagination::Lease> {
    let grants = grants();
    if grants
        .keys()
        .any(|key| key.profile == dir && key.id == session.source_id())
    {
        super::pagination::clear(dir, Some(session.source_id()));
        return None;
    }
    super::pagination::start(dir, session, context)
}

struct Profile(String);

impl Access for Profile {
    fn session_prompt(&self, id: &str, sha: &str, origin: &str) -> bool {
        grants()
            .get(&website(&self.0, id, sha, origin))
            .is_some_and(|entry| entry.interactive && entry.jar.is_some())
    }

    fn foreground(&self) -> bool {
        true
    }

    fn allow_websocket(&self, id: &str, sha: &str, origin: &str) -> bool {
        grants()
            .get(&website(&self.0, id, sha, origin))
            .is_some_and(|entry| entry.sockets)
    }

    fn allow_sse(&self, id: &str, sha: &str, origin: &str) -> bool {
        grants()
            .get(&website(&self.0, id, sha, origin))
            .is_some_and(|entry| entry.events)
    }

    fn allow_write(&self, id: &str, sha: &str, origin: &str, method: &str) -> bool {
        matches!(method, "POST" | "PUT" | "PATCH" | "DELETE")
            && grants()
                .get(&website(&self.0, id, sha, origin))
                .is_some_and(|entry| entry.writes)
    }

    fn cookies(&self, id: &str, sha: &str, origin: &str) -> Option<Arc<Mutex<CookieJar>>> {
        grants()
            .get(&website(&self.0, id, sha, origin))?
            .jar
            .clone()
    }

    fn bearer(&self, id: &str, sha: &str, origin: &str, refresh: bool) -> Option<String> {
        let mut grants = grants();
        let entry = grants.get_mut(&website(&self.0, id, sha, origin))?;
        if let Some(account) = &entry.account {
            // Renewal is a separate, explicit reader action. A guest cannot
            // turn an unauthorized response into a refresh-token request.
            return if refresh { None } else { account.bearer() };
        }
        if refresh {
            if entry.replacement.is_empty() {
                return None;
            }
            entry.bearer = std::mem::take(&mut entry.replacement);
            entry.retire_browser_session();
        }
        (!entry.bearer.is_empty()).then(|| entry.bearer.to_string())
    }
}

/// Session access is never attached to inspection, background indexing,
/// external CLI runs, supplied page parsing, previews or backup restoration.
pub(super) fn foreground(dir: &str) -> WasmSourceHost {
    host().scoped_http_access(Arc::new(Profile(dir.to_owned())))
}
