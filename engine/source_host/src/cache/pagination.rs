//! Volatile continuation tokens. A guest may only retrieve a token it supplied
//! for the same source, module, request namespace and numeric page.
use crate::runtime::sha256_hex;
use serde::Deserialize;
use std::{
    collections::VecDeque,
    fmt,
    time::{Duration, Instant},
};

const INVALID: &str = "source.invalid_response";

#[derive(Clone)]
struct Entry {
    path: String,
    page: u32,
    token: String,
    start: Instant,
}

#[derive(Clone, Default)]
pub struct Continuations {
    entries: VecDeque<Entry>,
}

impl fmt::Debug for Continuations {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("Continuations")
            .field("count", &self.entries.len())
            .finish()
    }
}

impl Continuations {
    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub(crate) fn exchange(
        &mut self,
        source: &str,
        digest: &str,
        bytes: &[u8],
    ) -> Result<Option<String>, String> {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Request {
            op: String,
            version: u8,
            path: String,
            page: u32,
            cursor: Option<String>,
        }
        if bytes.len() > 16 * 1024 {
            return Err("source.limit".into());
        }
        let request: Request = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        if request.op != "pagination"
            || request.version != 1
            || !(1..=10_000).contains(&request.page)
            || request.path.is_empty()
            || request.path.len() > 4096
            || request.path.chars().any(char::is_control)
        {
            return Err(INVALID.into());
        }
        let path =
            sha256_hex(&serde_json::to_vec(&(source, digest, request.path)).map_err(|_| INVALID)?);
        self.entries
            .retain(|entry| entry.start.elapsed() < Duration::from_secs(10 * 60));
        let page = request.page;
        let Some(token) = request.cursor else {
            if page == 1 {
                self.entries.retain(|entry| entry.path != path);
                return Ok(None);
            }
            return Ok(self
                .entries
                .iter()
                .find(|e| e.page == page && e.path == path)
                .map(|e| e.token.clone()));
        };
        if page == 1 || !(1..=2048).contains(&token.len()) || token.chars().any(char::is_control) {
            return Err(INVALID.into());
        }
        if self
            .entries
            .iter()
            .any(|e| e.path == path && e.token == token && e.page < page)
        {
            return Err(INVALID.into());
        }
        // Re-reading an earlier page invalidates the rest of that chain.
        self.entries
            .retain(|entry| entry.path != path || entry.page < page);
        while self.entries.len() >= 32 {
            self.entries.pop_front();
        }
        self.entries.push_back(Entry {
            path,
            page,
            token,
            start: Instant::now(),
        });
        Ok(None)
    }
}
