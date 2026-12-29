//! Foreground verification and interactive HTTP v2 grants use separate jars.
use super::{
    CookieJar, DENIED, LIFETIME, Negotiation, Registry, STALE, SourceInstaller, Website, contract,
    grants, website,
};
use omnira_source_host::policy::validate_public_https_url;
use std::{
    sync::{Arc, Mutex, Weak},
    time::Instant,
};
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

fn bounded_bytes(jar: &CookieJar) -> Result<Zeroizing<Vec<u8>>, String> {
    let bytes = Zeroizing::new(serde_json::to_vec(jar).map_err(|_| STALE)?);
    if bytes.len() > 1024 * 1024 {
        return Err("source.limit".into());
    }
    Ok(bytes)
}

fn stamp(jar: &CookieJar) -> Result<String, String> {
    Ok(super::super::sha256_hex(bounded_bytes(jar)?.as_slice()))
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
        grants.forget_verification(dir, Some(id));
        Ok(())
    }
}

/// A verification window does not give a guest an account or HTTP v2 access.
/// Weak identities pin the original approval even if a different origin of the
/// same installation handles sign-in. No account credentials are retained.
pub(super) struct Verification {
    expires: Instant,
    window: Weak<()>,
    owners: Vec<(Weak<()>, bool)>,
    pub(super) jar: Option<Arc<Mutex<CookieJar>>>,
}

impl Verification {
    pub(super) fn live(&self) -> bool {
        Instant::now() < self.expires && (self.jar.is_some() || self.window.strong_count() != 0)
    }
}

impl Registry {
    fn owners(&self, key: &Website) -> impl Iterator<Item = (Weak<()>, bool)> {
        self.permissions
            .iter()
            .filter(move |(site, _)| {
                site.profile == key.profile && site.id == key.id && site.digest == key.digest
            })
            .map(|(_, grant)| {
                (
                    Arc::downgrade(&grant.bearer_generation),
                    grant
                        .account
                        .as_ref()
                        .is_some_and(|account| account.valid()),
                )
            })
    }

    pub(super) fn verification_for(&mut self, key: &Website) -> Option<&mut Verification> {
        let lease = self.verification.get(key)?;
        let mut count = 0;
        let same = self.owners(key).all(|(generation, connected)| {
            count += 1;
            lease
                .owners
                .iter()
                .any(|(prior, active)| prior.ptr_eq(&generation) && *active == connected)
        });
        if !same || count != lease.owners.len() {
            self.verification.remove(key);
            return None;
        }
        self.verification.get_mut(key)
    }
}

/// Only the latest pending window for this exact request origin may publish.
/// A dropped ticket abandons a reservation without touching any cookie lock.
pub(crate) struct VerificationTicket {
    site: Website,
    window: Arc<()>,
}

impl VerificationTicket {
    pub(crate) fn begin(dir: &str, id: &str, digest: &str, origin: &str) -> Result<Self, String> {
        let url = validate_public_https_url(origin).map_err(|_| DENIED)?;
        if dir.is_empty()
            || dir.len() > 32 * 1024
            || id.is_empty()
            || id.len() > 256
            || digest.len() != 64
            || !digest.bytes().all(|b| b.is_ascii_hexdigit())
            || url.origin().ascii_serialization() != origin
        {
            return Err(DENIED.into());
        }
        let site = website(dir, id, digest, origin);
        let window = Arc::new(());
        let mut grants = grants();
        if let Some(lease) = grants.verification_for(&site) {
            // A second window cannot extend the previous approval.
            lease.window = Arc::downgrade(&window);
        } else {
            if grants.verification.len() >= 64 {
                return Err("source.limit".into());
            }
            let owners = grants.owners(&site).collect();
            grants.verification.insert(
                site.clone(),
                Verification {
                    expires: Instant::now() + LIFETIME,
                    window: Arc::downgrade(&window),
                    owners,
                    jar: None,
                },
            );
        }
        Ok(Self { site, window })
    }

    pub(crate) fn deliver(
        &self,
        mut replacement: CookieJar,
        valid: impl FnOnce() -> bool,
    ) -> Result<(), String> {
        replacement.prune_expired();
        if replacement.is_empty() {
            return Err(DENIED.into());
        }
        bounded_bytes(&replacement)?;
        let mut grants = grants();
        let lease = grants.verification_for(&self.site).ok_or(STALE)?;
        if !lease.window.ptr_eq(&Arc::downgrade(&self.window)) {
            return Err(STALE.into());
        }
        lease.window = Weak::new();
        if !valid() || Instant::now() >= lease.expires {
            return Err(STALE.into());
        }
        lease.jar = Some(Arc::new(Mutex::new(replacement)));
        lease.expires = Instant::now() + LIFETIME;
        super::super::pagination::clear(&self.site.profile, Some(&self.site.id));
        Ok(())
    }
}

#[cfg(test)]
mod verification_cases {
    use super::super::{Access, Profile, revoke};
    use super::*;

    const ID: &str = "example";
    const ORIGIN: &str = "https://publisher.test";
    const SHA: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

    fn cookies() -> CookieJar {
        let mut jar = CookieJar::new();
        let url = url::Url::parse(ORIGIN).expect("fixture origin");
        jar.store_set_cookie("verified=fixture; Secure; Path=/", &url);
        jar
    }

    #[test]
    fn newest_window_only_and_replacement_never_reuses_an_in_flight_jar() {
        let profile = Profile("synthetic-verification-identity".into());
        let begin = || VerificationTicket::begin(&profile.0, ID, SHA, ORIGIN).expect("ticket");
        let live = || profile.verification_jar(ID, SHA, ORIGIN);
        let stale = begin();
        let current = begin();
        assert!(stale.deliver(cookies(), || true).is_err());
        assert!(live().is_none());
        current.deliver(cookies(), || true).expect("approved");
        let first = live().expect("temporary");
        assert!(profile.cookies(ID, SHA, ORIGIN).is_none());
        assert!(!profile.session_prompt(ID, SHA, ORIGIN));
        assert!(!profile.allow_write(ID, SHA, ORIGIN, "POST"));
        assert!(profile.verification_jar("other", SHA, ORIGIN).is_none());
        assert!(
            profile
                .verification_jar(ID, &"b".repeat(64), ORIGIN)
                .is_none()
        );
        assert!(
            profile
                .verification_jar(ID, SHA, "https://cdn.test")
                .is_none()
        );
        assert!(
            Profile("other".into())
                .verification_jar(ID, SHA, ORIGIN)
                .is_none()
        );

        assert!(current.deliver(cookies(), || true).is_err());
        let cancelled = begin();
        assert!(cancelled.deliver(cookies(), || false).is_err());
        assert!(cancelled.deliver(cookies(), || true).is_err());
        assert!(Arc::ptr_eq(&first, &live().expect("preserved")));
        begin().deliver(cookies(), || true).expect("re-approved");
        assert!(!Arc::ptr_eq(&first, &live().expect("new identity")));
        revoke(&profile.0, Some(ID));
        assert!(live().is_none());
    }

    #[test]
    fn expired_and_revoked_windows_cannot_deliver_after_same_key_reapproval() {
        let profile = Profile("synthetic-verification-expiry".into());
        let begin = || VerificationTicket::begin(&profile.0, ID, SHA, ORIGIN).expect("ticket");
        let live = || profile.verification_jar(ID, SHA, ORIGIN);
        let key = website(&profile.0, ID, SHA, ORIGIN);
        begin().deliver(cookies(), || true).expect("approved");
        let expired = begin();
        grants().verification.get_mut(&key).expect("lease").expires = Instant::now();
        assert!(live().is_none());
        let withdrawn = begin();
        revoke(&profile.0, Some(ID));
        let current = begin();
        assert!(expired.deliver(cookies(), || true).is_err());
        assert!(withdrawn.deliver(cookies(), || true).is_err());
        assert!(live().is_none());
        current.deliver(cookies(), || true).expect("new approval");
        assert!(live().is_some());
        revoke(&profile.0, None);
        assert!(live().is_none());
    }
}
