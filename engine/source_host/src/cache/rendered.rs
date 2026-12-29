//! A verified DOM can only satisfy the exact ABI 1 read that asked for it.
//! The normal GET cache must not expose it to a different command at that URL.
use super::{CachedHttpEntry, HttpCache, normalize_cache_url, now_unix_secs};
use crate::runtime::sha256_hex;
use omnira_source_sdk::protocol::{HostHttpResponse, SourceRequest};
use serde::{Deserialize, Serialize};

const WAIT_SECS: u64 = 6 * 60;
const MAX_PENDING: usize = 32;
const PREFIX: &str = "rendered:";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct PendingPage {
    command: String,
    when: u64,
}

fn command(request: &SourceRequest) -> Result<String, String> {
    let bytes = serde_json::to_vec(request).map_err(|_| "source.invalid")?;
    Ok(sha256_hex(&bytes))
}

fn page_key(command: &str, url: &str) -> String {
    format!("{PREFIX}{command}:{}", sha256_hex(url.as_bytes()))
}

impl HttpCache {
    pub(crate) fn start_read(&mut self, request: &SourceRequest) -> Result<(), String> {
        // The common non-interactive path does not serialize or hash the request.
        self.active_read = if self.entries.range(PREFIX.to_owned()..).next()
            .is_some_and(|(key, _)| key.starts_with(PREFIX)) {
            Some(command(request)?)
        } else { None };
        Ok(())
    }

    pub(crate) fn end_read(&mut self) {
        self.active_read = None;
    }

    pub(crate) fn wait_for_page(&mut self, request: &SourceRequest, url: &str) -> Result<(), String> {
        let when = now_unix_secs();
        self.pending_pages.retain(|_, v| when.saturating_sub(v.when) < WAIT_SECS);
        let key = sha256_hex(normalize_cache_url(url).as_bytes());
        let command = command(request)?;
        // A newer operation supersedes an abandoned prompt. The previous
        // browser receipt includes the old command and can no longer publish.
        if !self.pending_pages.contains_key(&key) && self.pending_pages.len() >= MAX_PENDING {
            return Err("source.limit".into());
        }
        self.pending_pages.insert(key, PendingPage { command, when });
        Ok(())
    }

    pub(crate) fn pending_read(&self, url: &str) -> Result<Option<String>, String> {
        if self.pending_pages.is_empty() { return Ok(None); }
        let Some(pending) = self.pending_pages.get(&sha256_hex(normalize_cache_url(url).as_bytes())) else {
            return Ok(None);
        };
        if now_unix_secs().saturating_sub(pending.when) >= WAIT_SECS
            || pending.command.len() != 64 || !pending.command.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return Err("source.conflict".into());
        }
        Ok(Some(pending.command.clone()))
    }

    pub(super) fn cancel_rendered(&mut self, normalized: &str) {
        self.pending_pages.remove(&sha256_hex(normalized.as_bytes()));
    }

    pub(crate) fn put_rendered(&mut self, command: &str, url: &str, response: &HostHttpResponse) -> bool {
        let key = page_key(command, &normalize_cache_url(url));
        let now = now_unix_secs();
        self.prune_expired();
        self.entries.insert(key.clone(), CachedHttpEntry {
            url: key.clone(),
            response: response.clone(),
            stored_at_unix: now,
            ttl_secs: 90,
        });
        self.enforce_bounds();
        self.entries.contains_key(&key)
    }

    pub(super) fn rendered_page(&self, normalized: &str, now: u64) -> Option<HostHttpResponse> {
        let key = page_key(self.active_read.as_deref()?, normalized);
        self.entries.get(&key).filter(|entry| !entry.is_expired(now)).map(|v| v.response.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interrupted_page_is_only_visible_to_the_exact_read() {
        let query = |page| SourceRequest::Search { query: "winter".to_owned(), page, filters: vec![] };
        let mut cache = HttpCache::new();
        let url = "https://example.test/catalog";
        cache.wait_for_page(&query(3), url).unwrap();
        let command = cache.pending_read(url).unwrap().unwrap();
        assert!(cache.pending_read("https://example.test/catalog?other").unwrap().is_none());
        cache.invalidate_page(url, url);
        assert!(cache.put_rendered(&command, url, &HostHttpResponse {
            status: 200, final_url: url.into(), headers: Default::default(), body: "winter chapter".into(),
        }));
        let bytes = serde_json::to_vec(&cache).unwrap();
        let mut opened = serde_json::from_slice::<HttpCache>(&bytes).unwrap();
        assert!(opened.get_url(url).is_none());
        opened.start_read(&query(1)).unwrap();
        assert!(opened.get_url(url).is_none());
        opened.start_read(&query(3)).unwrap();
        assert_eq!(opened.get_url(url).unwrap().body, "winter chapter");
        opened.end_read();
        assert!(opened.get_url(url).is_none());
        opened.start_read(&query(3)).unwrap();
        opened.invalidate_page(url, url);
        assert!(opened.get_url(url).is_none());
    }
}
