//! Interactive cookies are a foreground HTTP v2 grant, never browser cache state.
use super::{CookieJar, DENIED, Negotiation, STALE, SourceInstaller, contract, grants, website};
use std::sync::{Arc, Mutex, Weak};
use zeroize::Zeroizing;

const CSRF: &str = "host.http.csrf";

pub(super) fn supported(features: &Negotiation) -> bool {
    [(CSRF, 1), ("host.http", 2), ("host.http.cookies", 1)]
        .iter()
        .all(|(id, version)| {
            features
                .enabled
                .iter()
                .any(|entry| entry.id == *id && entry.version == *version)
        })
}

/// A skipped or incomplete declaration must not fall back to a disk-backed
/// browser handoff. Inspect without an account, settings or network access.
pub(crate) fn session_digest(
    installer: &SourceInstaller,
    id: &str,
) -> Result<Option<String>, String> {
    let row = installer
        .installed_source_bounded(id, 8 * 1024 * 1024)
        .map_err(|_| DENIED)?
        .filter(|row| row.enabled && row.abi == 1)
        .ok_or(DENIED)?;
    let (_, features) = contract(installer, &row).map_err(|_| DENIED)?;
    if supported(&features) {
        return Ok(Some(row.sha256));
    }
    if features
        .enabled
        .iter()
        .chain(&features.skipped)
        .any(|entry| entry.id == CSRF)
    {
        return Err(DENIED.into());
    }
    Ok(None)
}

// A window must not keep a revoked account alive or overwrite a newer
// Set-Cookie response that arrived in the same jar while it was open.
pub(crate) struct Ticket {
    digest: String,
    jar: Weak<Mutex<CookieJar>>,
    stamp: String,
}

fn stamp(jar: &CookieJar) -> Result<String, String> {
    let bytes = Zeroizing::new(serde_json::to_vec(jar).map_err(|_| STALE)?);
    if bytes.len() > 1024 * 1024 {
        return Err("source.limit".into());
    }
    Ok(super::super::sha256_hex(bytes.as_slice()))
}

impl Ticket {
    pub(crate) fn begin(dir: &str, id: &str, digest: String, origin: &str) -> Result<Self, String> {
        let key = website(dir, id, &digest, origin);
        let jar = grants()
            .get(&key)
            .filter(|entry| entry.interactive)
            .and_then(|entry| entry.jar.clone())
            .ok_or(DENIED)?;
        // Never wait for a cookie writer while holding the grant registry.
        let stamp = {
            let current = jar.lock().map_err(|_| STALE)?;
            stamp(&current)?
        };
        if !grants()
            .get(&key)
            .and_then(|entry| entry.jar.as_ref())
            .is_some_and(|live| Arc::ptr_eq(live, &jar))
        {
            return Err(STALE.into());
        }
        Ok(Self {
            digest,
            jar: Arc::downgrade(&jar),
            stamp,
        })
    }

    pub(crate) fn digest(&self) -> &str {
        &self.digest
    }

    pub(crate) fn deliver(
        &self,
        dir: &str,
        id: &str,
        origin: &str,
        replacement: CookieJar,
        valid: impl FnOnce() -> bool,
    ) -> Result<(), String> {
        let jar = self.jar.upgrade().ok_or(STALE)?;
        let current = jar.lock().map_err(|_| STALE)?;
        if stamp(&current)? != self.stamp {
            return Err(STALE.into());
        }
        let key = website(dir, id, &self.digest, origin);
        let mut grants = grants();
        let live = grants
            .get_mut(&key)
            .filter(|entry| entry.interactive)
            .and_then(|entry| entry.jar.as_mut())
            .ok_or(STALE)?;
        if !Arc::ptr_eq(live, &jar) || !valid() {
            return Err(STALE.into());
        }
        // Publish once, retaining the grant's original deadline. Other
        // outstanding windows and in-flight requests keep the retired jar.
        *live = Arc::new(Mutex::new(replacement));
        Ok(())
    }
}
