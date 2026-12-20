//! Browser verification crosses a user interaction. Keep only a random
//! receipt, an opaque revision and an issue time while the WebView is open.
use super::{WasmCookie, cover_preview, source_guard, source_write_guard};
use nextreader_source_host::{cookies::StoredCookie, repository::SourceInstaller};
use nextreader_source_sdk::protocol::HostHttpResponse;
use std::collections::{BTreeMap, VecDeque};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};

#[cfg(test)]
mod receipt_tests;

// Desktop waits up to 300 seconds plus ten seconds for delivery. Native
// defaults to 180 seconds. A late submission always needs a new handoff.
const TTL: Duration = Duration::from_secs(6 * 60);
const CAPACITY: usize = 64;
const CONFLICT: &str = "source.conflict";

struct Pending {
    revision: String,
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
    fn issue(&mut self, revision: String, now: Instant) -> Result<String, String> {
        self.0.retain(|(_, pending)| pending.valid(now));
        let mut bytes = [0; 16];
        getrandom::fill(&mut bytes).map_err(|_| "catalog.verification")?;
        let key = format!("{:032x}", u128::from_be_bytes(bytes));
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

pub fn source_begin_webview(dir: &str, source_id: &str, url: &str) -> Result<String, String> {
    let _guard = source_guard();
    let revision = SourceInstaller::new(dir).webview_revision(source_id, url)?;
    registry()?.issue(revision, Instant::now())
}

/// Stores a page rendered/verified in a native WebView so a retried WASM source
/// operation can consume it through its `webview_fetch` host import, and merges the
/// cookies harvested from that WebView session into the source's cookie jar.
pub fn source_cache_webview_checked(
    dir: &str,
    source_id: &str,
    url: &str,
    final_url: &str,
    body: String,
    cookies: Vec<WasmCookie>,
    receipt: &str,
) -> Result<(), String> {
    // Consume on the first attempt, even if a caller swaps the source or URL.
    let pending = registry()?.take(receipt, Instant::now())?;
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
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
