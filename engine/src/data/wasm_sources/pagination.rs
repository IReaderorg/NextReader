//! Foreground catalog pagination only. One volatile window per exact source
//! session, never saved in HTTP files, account settings, backups or logs.
use super::{CatalogSession, SourceContext, sha256_hex};
use nextreader_source_host::cache::Continuations;
use std::collections::VecDeque;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};

struct Window {
    key: String,
    binding: String,
    revision: u64,
    opened: Instant,
    tokens: Continuations,
}

#[derive(Default)]
struct Store {
    next: u64,
    windows: VecDeque<Window>,
}

static PAGES: LazyLock<Mutex<Store>> = LazyLock::new(Default::default);

pub(super) struct Lease {
    key: String,
    revision: u64,
}

fn profile(dir: &str) -> String {
    sha256_hex(dir.as_bytes())
}

pub(super) fn clear(dir: &str, id: Option<&str>) {
    let prefix = format!("{}/", profile(dir));
    if let Ok(mut store) = PAGES.lock() {
        store.windows.retain(|w| {
            !w.key
                .strip_prefix(&prefix)
                .is_some_and(|s| id.is_none_or(|id| id == s))
        });
    }
}

pub(super) fn start(
    dir: &str,
    session: &CatalogSession,
    context: &mut SourceContext,
) -> Option<Lease> {
    let key = format!("{}/{}", profile(dir), session.source_id());
    let binding = session.update_binding(false).ok()?;
    let mut store = PAGES.lock().ok()?;
    store
        .windows
        .retain(|w| w.opened.elapsed() < Duration::from_secs(10 * 60));
    store.next = store.next.checked_add(1)?;
    let revision = store.next;
    let tokens = store
        .windows
        .iter()
        .position(|w| w.key == key)
        .and_then(|i| store.windows.remove(i))
        .filter(|w| w.binding == binding)
        .map(|w| w.tokens)
        .unwrap_or_default();
    context.http_cache.continuations = tokens.clone();
    if store.windows.len() >= 32 {
        store.windows.pop_front();
    }
    store.windows.push_back(Window {
        key: key.clone(),
        revision,
        binding,
        opened: Instant::now(),
        tokens,
    });
    Some(Lease { key, revision })
}

/// Only publish a successful, revalidated operation. A late reply cannot
/// recreate a revoked window or replace tokens from a newer request.
pub(super) fn finish(lease: Option<Lease>, context: &mut SourceContext) {
    let Some(lease) = lease else { return };
    let Ok(mut store) = PAGES.lock() else { return };
    if let Some(window) = store
        .windows
        .iter_mut()
        .find(|w| w.revision == lease.revision && w.key == lease.key)
    {
        window.tokens = std::mem::take(&mut context.http_cache.continuations);
    }
}
