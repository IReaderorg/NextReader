//! Browser verification crosses a user interaction. Keep only a random
//! receipt, opaque revisions, issue time and a weak session link while open.
use super::access::browser::{Ticket, session_digest};
use super::{WasmCookie, cover_preview, source_guard, source_write_guard};
use nextreader_source_host::{cookies::StoredCookie, repository::SourceInstaller};
use nextreader_source_sdk::protocol::HostHttpResponse;
use std::collections::{BTreeMap, VecDeque};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};
use zeroize::Zeroize;

#[cfg(test)]
mod receipt_tests;
mod session;

// Desktop waits up to 300 seconds plus ten seconds for delivery. Native
// defaults to 180 seconds. A late submission always needs a new handoff.
const TTL: Duration = Duration::from_secs(6 * 60);
const CAPACITY: usize = 64;
const CONFLICT: &str = "source.conflict";

struct Pending {
    revision: String,
    session: Option<Ticket>,
    issued: Instant,
}

impl Pending {
    fn valid(&self, now: Instant) -> bool {
        now.saturating_duration_since(self.issued) < TTL
    }

    fn matches(&self, current: &str, now: Instant) -> bool {
        self.valid(now) && current == self.revision
    }
}

#[derive(Default)]
struct Receipts(VecDeque<(String, Pending)>);

impl Receipts {
    fn issue(
        &mut self,
        revision: String,
        session: Option<Ticket>,
        now: Instant,
    ) -> Result<String, String> {
        self.0.retain(|(_, pending)| pending.valid(now));
        let mut bytes = [0; 16];
        getrandom::fill(&mut bytes).map_err(|_| "catalog.verification")?;
        // A host-issued prefix selects the isolated, manual consent screen.
        // Keep all 128 random bits. Registry membership alone grants delivery.
        let kind = if session.is_some() { "session1." } else { "" };
        let key = format!("{kind}{:032x}", u128::from_be_bytes(bytes));
        if self.0.iter().any(|(token, _)| token == &key) {
            return Err(CONFLICT.into());
        }
        // A cancelled or closed browser need not call back. If all slots
        // are occupied, retire the oldest handle instead of growing the list.
        if self.0.len() >= CAPACITY {
            self.0.pop_front();
        }
        self.0.push_back((
            key.clone(),
            Pending {
                revision,
                session,
                issued: now,
            },
        ));
        Ok(key)
    }

    fn take(&mut self, receipt: &str, now: Instant) -> Result<Pending, String> {
        self.0.retain(|(_, pending)| pending.valid(now));
        let index = self
            .0
            .iter()
            .position(|(key, _)| key == receipt)
            .ok_or(CONFLICT)?;
        self.0
            .remove(index)
            .map(|(_, pending)| pending)
            .ok_or_else(|| CONFLICT.to_owned())
    }
}

fn registry() -> Result<MutexGuard<'static, Receipts>, String> {
    static RECEIPTS: Mutex<Receipts> = Mutex::new(Receipts(VecDeque::new()));
    RECEIPTS.lock().map_err(|_| CONFLICT.to_owned())
}

/// The unbound compatibility operation is only for legacy browser state.
pub(super) fn require_legacy_merge(
    installer: &SourceInstaller,
    source_id: &str,
) -> Result<(), String> {
    if session_digest(installer, source_id)?.is_some() {
        return Err("source.permission".into());
    }
    Ok(())
}

pub fn source_begin_webview(dir: &str, source_id: &str, url: &str) -> Result<String, String> {
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    let (revision, ticket) = match session_digest(&installer, source_id)? {
        Some(digest) => {
            let revision = installer.session_webview_revision(source_id, url, &digest)?;
            let ticket = Ticket::begin(dir, source_id, digest, &session::origin(url)?)?;
            (revision, Some(ticket))
        }
        None => (installer.webview_revision(source_id, url)?, None),
    };
    registry()?.issue(revision, ticket, Instant::now())
}

/// A reviewed session receives only checked cookies in RAM. A legacy
/// verification may instead satisfy the source's webview_fetch import.
pub fn source_cache_webview_checked(
    dir: &str,
    source_id: &str,
    url: &str,
    final_url: &str,
    mut body: String,
    cookies: Vec<WasmCookie>,
    receipt: &str,
) -> Result<(), String> {
    // Consume on the first attempt, even if a caller swaps the source or URL.
    let pending = registry()?.take(receipt, Instant::now())?;
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    if let Some(ticket) = &pending.session {
        let bytes = body.len();
        body.zeroize();
        let current = installer
            .session_webview_revision(source_id, url, ticket.digest())
            .map_err(|_| CONFLICT)?;
        if !pending.matches(&current, Instant::now()) {
            return Err(CONFLICT.into());
        }
        if bytes > nextreader_source_host::cache::MAX_CACHED_ENTRY_BYTES {
            return Err("catalog.limit".into());
        }
        let (origin, replacement) = session::capture(url, final_url, cookies)?;
        return ticket.deliver(dir, source_id, &origin, replacement, || {
            pending.valid(Instant::now())
        });
    }
    let verify = || {
        let current = installer
            .webview_revision(source_id, url)
            .map_err(|_| CONFLICT)?;
        if pending.matches(&current, Instant::now()) {
            Ok(())
        } else {
            Err(CONFLICT.to_owned())
        }
    };
    verify()?;
    require_legacy_merge(&installer, source_id).map_err(|_| CONFLICT)?;
    let stored: Vec<StoredCookie> = cookies
        .into_iter()
        .filter(|c| !c.name.is_empty() && !c.domain.is_empty())
        .map(|c| StoredCookie {
            name: c.name,
            value: c.value,
            domain: c.domain,
            path: if c.path.is_empty() {
                "/".into()
            } else {
                c.path
            },
            secure: c.secure,
            expires_at_unix: None,
        })
        .collect();
    let mut headers = BTreeMap::new();
    headers.insert(
        "content-type".to_string(),
        "text/html; charset=utf-8".to_string(),
    );
    let response = HostHttpResponse {
        status: 200,
        final_url: if final_url.trim().is_empty() {
            url.to_string()
        } else {
            final_url.to_string()
        },
        headers,
        body,
    };
    let changed = !stored.is_empty();
    installer.store_verified_page(source_id, url, &response, stored, verify)?;
    if changed {
        cover_preview::invalidate(dir, source_id);
    }
    Ok(())
}
