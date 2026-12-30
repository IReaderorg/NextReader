//! A verified DOM can only satisfy the exact ABI 1 read that asked for it.
//! The normal GET cache must not expose it to a different command at that URL.
use super::{CachedHttpEntry, HttpCache, normalize_cache_url, now_unix_secs};
use crate::runtime::sha256_hex;
use omnira_source_sdk::protocol::HostHttpResponse;
use ring::rand::{SecureRandom, SystemRandom};
use serde::{Deserialize, Serialize};

const WAIT_SECS: u64 = 6 * 60;
const MAX_PENDING: usize = 32;
const PREFIX: &str = "rendered:";

#[derive(Clone)]
pub(crate) struct VerificationRedirect {
    pub page: String,
    pub requester: String,
}

impl std::fmt::Debug for VerificationRedirect {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("VerificationRedirect")
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct PendingPage {
    command: String,
    // Older files have no challenge identity. They cannot satisfy a new
    // automatic handoff until the host issues another marker.
    #[serde(default)]
    scope: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    requester_digest: Option<String>,
    when: u64,
}

fn command(request: &impl Serialize) -> Result<String, String> {
    let bytes = serde_json::to_vec(request).map_err(|_| "source.invalid")?;
    Ok(sha256_hex(&bytes))
}

fn page_key(command: &str, url: &str) -> String {
    format!("{PREFIX}{command}:{}", sha256_hex(url.as_bytes()))
}

impl HttpCache {
    pub(crate) fn start_read(&mut self, request: &impl Serialize) -> Result<(), String> {
        self.issued_page = false;
        self.verification_redirect = None;
        self.browser_request = None;
        // The common non-interactive path does not serialize or hash the request.
        self.active_read = if self
            .entries
            .range(PREFIX.to_owned()..)
            .next()
            .is_some_and(|(key, _)| key.starts_with(PREFIX))
        {
            Some(command(request)?)
        } else {
            None
        };
        Ok(())
    }

    pub(crate) fn end_read(&mut self) {
        self.active_read = None;
    }

    pub(crate) fn wait_for_page(
        &mut self,
        request: &impl Serialize,
        url: &str,
    ) -> Result<String, String> {
        self.wait_for_browser(request, url, None)
    }

    pub(crate) fn wait_for_browser(
        &mut self,
        request: &impl Serialize,
        url: &str,
        requester: Option<&str>,
    ) -> Result<String, String> {
        let when = now_unix_secs();
        self.pending_pages
            .retain(|_, v| when.saturating_sub(v.when) < WAIT_SECS);
        let key = sha256_hex(normalize_cache_url(url).as_bytes());
        let command = command(request)?;
        // A newer operation supersedes an abandoned prompt. The previous
        // browser receipt includes the old command and can no longer publish.
        if !self.pending_pages.contains_key(&key) && self.pending_pages.len() >= MAX_PENDING {
            return Err("source.limit".into());
        }
        let mut random = [0; 16];
        SystemRandom::new()
            .fill(&mut random)
            .map_err(|_| "source.verification")?;
        let scope = format!("{:032x}", u128::from_be_bytes(random));
        self.pending_pages.insert(
            key,
            PendingPage {
                command,
                when,
                scope: scope.clone(),
                requester_digest: requester.map(|origin| sha256_hex(origin.as_bytes())),
            },
        );
        self.issued_page = true;
        Ok(scope)
    }

    pub(crate) fn pending_binding(&self, url: &str) -> Result<Option<(String, String)>, String> {
        if self.pending_pages.is_empty() {
            return Ok(None);
        }
        let Some(pending) = self
            .pending_pages
            .get(&sha256_hex(normalize_cache_url(url).as_bytes()))
        else {
            return Ok(None);
        };
        if now_unix_secs().saturating_sub(pending.when) >= WAIT_SECS
            || pending.command.len() != 64
            || !pending.command.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return Err("source.conflict".into());
        }
        if !pending.scope.is_empty() && !crate::webview::valid_read_scope(&pending.scope) {
            return Err("source.conflict".into());
        }
        Ok(Some((pending.command.clone(), pending.scope.clone())))
    }

    pub(crate) fn pending_read(&self, url: &str) -> Result<Option<String>, String> {
        if self.verification_requester(url)?.is_some() {
            // A browser session must never satisfy a rendered-page import.
            return Err("source.permission".into());
        }
        Ok(self.pending_binding(url)?.map(|(command, _)| command))
    }

    pub(crate) fn verification_requester(&self, url: &str) -> Result<Option<&str>, String> {
        if self.pending_binding(url)?.is_none() {
            return Ok(None);
        }
        Ok(self
            .pending_pages
            .get(&sha256_hex(normalize_cache_url(url).as_bytes()))
            .and_then(|pending| pending.requester_digest.as_deref()))
    }

    pub(crate) fn remember_verification(&mut self, page: String, requester: String) {
        self.verification_redirect = Some(VerificationRedirect { page, requester });
    }

    pub(super) fn cancel_rendered(&mut self, normalized: &str) {
        self.pending_pages
            .remove(&sha256_hex(normalized.as_bytes()));
    }

    pub(crate) fn put_rendered(
        &mut self,
        command: &str,
        url: &str,
        response: &HostHttpResponse,
    ) -> bool {
        let key = page_key(command, &normalize_cache_url(url));
        let now = now_unix_secs();
        self.prune_expired();
        self.entries.insert(
            key.clone(),
            CachedHttpEntry {
                url: key.clone(),
                response: response.clone(),
                stored_at_unix: now,
                ttl_secs: 90,
            },
        );
        self.enforce_bounds();
        self.entries.contains_key(&key)
    }

    pub(super) fn rendered_page(&self, normalized: &str, now: u64) -> Option<HostHttpResponse> {
        let key = page_key(self.active_read.as_deref()?, normalized);
        self.entries
            .get(&key)
            .filter(|entry| entry.usable(now))
            .map(|v| v.response.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use omnira_source_sdk::protocol::SourceRequest;

    #[test]
    fn discovery_and_normal_search_do_not_share_a_rendered_result() {
        let plain = SourceRequest::Search {
            query: "title".into(),
            page: 1,
            filters: vec![],
        };
        let discovery = serde_json::json!({
            "op": "discovery", "operation": "query", "version": 1, "query": {"search": "title"}
        });
        let url = "https://example.test/catalog";
        let mut cache = HttpCache::new();
        let scope = cache.wait_for_page(&discovery, url).expect("bound");
        let (key, saved) = cache
            .pending_binding(url)
            .expect("binding")
            .expect("pending");
        assert_eq!(scope, saved);
        assert!(cache.issued_page);
        let mut next: HttpCache =
            serde_json::from_slice(&serde_json::to_vec(&cache).expect("save")).expect("open");
        assert!(!next.issued_page);
        next.invalidate_page(url, url);
        assert!(next.put_rendered(
            &key,
            url,
            &HostHttpResponse {
                status: 200,
                final_url: url.into(),
                headers: Default::default(),
                body: "discovery".into()
            }
        ));
        next.start_read(&plain).expect("plain");
        assert!(next.get_url(url).is_none());
        next.end_read();
        next.start_read(&discovery).expect("same query");
        assert_eq!(
            next.get_url(url).expect("rendered response").body,
            "discovery"
        );
        next.end_read();
    }

    #[test]
    fn interrupted_page_is_only_visible_to_the_exact_read() {
        let query = |page| SourceRequest::Search {
            query: "winter".to_owned(),
            page,
            filters: vec![],
        };
        let mut cache = HttpCache::new();
        let url = "https://example.test/catalog";
        cache
            .wait_for_page(&query(3), url)
            .expect("bind search page");
        let command = cache
            .pending_read(url)
            .expect("read binding")
            .expect("pending command");
        assert!(
            cache
                .pending_read("https://example.test/catalog?other")
                .expect("other document")
                .is_none()
        );
        cache.invalidate_page(url, url);
        assert!(cache.put_rendered(
            &command,
            url,
            &HostHttpResponse {
                status: 200,
                final_url: url.into(),
                headers: Default::default(),
                body: "winter chapter".into(),
            }
        ));
        let bytes = serde_json::to_vec(&cache).expect("encode session");
        let mut opened = serde_json::from_slice::<HttpCache>(&bytes).expect("reopen session");
        assert!(opened.get_url(url).is_none());
        opened.start_read(&query(1)).expect("other page");
        assert!(opened.get_url(url).is_none());
        opened
            .start_read(&SourceRequest::Search {
                query: "summer".into(),
                page: 3,
                filters: vec![],
            })
            .expect("same page, different query");
        assert!(opened.get_url(url).is_none());
        opened.start_read(&query(3)).expect("resume selected page");
        assert_eq!(
            opened.get_url(url).expect("rendered result").body,
            "winter chapter"
        );
        let mut replaced = opened.clone();
        replaced.bind_installation("replacement".into());
        replaced.start_read(&query(3)).expect("new installation");
        assert!(replaced.get_url(url).is_none());
        let mut partial = opened.clone();
        partial
            .entries
            .get_mut(&page_key(&command, url))
            .expect("rendered entry")
            .response
            .headers
            .insert("content-range".into(), "bytes 0-13/80".into());
        assert!(partial.get_url(url).is_none());
        opened.end_read();
        assert!(opened.get_url(url).is_none());
        opened.start_read(&query(3)).expect("begin another read");
        opened.invalidate_page(url, url);
        assert!(opened.get_url(url).is_none());
    }
}
