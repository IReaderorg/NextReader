//! Continuation handles stay local to the current process.
//! Keep only bounded identifiers. Never store a user's query or book URL.
use super::{INVALID, STALE, WasmSourceSelection, sha256_hex};
use nextreader_source_host::discovery::Query;
use std::{
    collections::VecDeque,
    sync::Mutex,
    time::{Duration, Instant},
};

const LIMIT: &str = "source.limit";

struct Cursor {
    id: String,
    binding: String,
    revision: String,
    value: String,
    visited: Vec<String>,
    issued: Instant,
}

static CURSORS: Mutex<VecDeque<Cursor>> = Mutex::new(VecDeque::new());

pub(super) struct Continuation {
    binding: String,
    visited: Vec<String>,
}

impl Continuation {
    /// Resolve a UI receipt only after validating the query's fields against
    /// the current schema. A change to filters, work or profile starts over.
    pub fn begin(
        dir: &str,
        selection: &WasmSourceSelection,
        query: &mut Query,
        revision: impl FnOnce() -> Result<String, String>,
    ) -> Result<Self, String> {
        let token = query.cursor.take();
        let binding =
            sha256_hex(&serde_json::to_vec(&(dir, selection, &*query)).map_err(|_| INVALID)?);
        let mut visited = Vec::new();
        if let Some(id) = token {
            let revision = revision()?;
            let mut cursors = CURSORS.lock().map_err(|_| STALE)?;
            cursors.retain(|c| c.issued.elapsed() < Duration::from_secs(600));
            let cursor = cursors
                .iter()
                .find(|c| c.id == id && c.binding == binding && c.revision == revision)
                .ok_or(STALE)?;
            query.cursor = Some(cursor.value.clone());
            visited.clone_from(&cursor.visited);
        }
        Ok(Self { binding, visited })
    }

    pub fn issue(mut self, value: String, revision: String) -> Result<String, String> {
        if self.visited.len() >= 32 {
            return Err(LIMIT.into());
        }
        let fingerprint = sha256_hex(value.as_bytes());
        if self.visited.contains(&fingerprint) {
            return Err("source.invalid_response".into());
        }
        self.visited.push(fingerprint);
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).map_err(|_| STALE)?;
        let id = sha256_hex(&nonce);
        let mut cursors = CURSORS.lock().map_err(|_| STALE)?;
        if cursors.len() >= 64 {
            cursors.pop_front();
        }
        cursors.push_back(Cursor {
            id: id.clone(),
            binding: self.binding,
            revision,
            value,
            visited: self.visited,
            issued: Instant::now(),
        });
        Ok(id)
    }
}
