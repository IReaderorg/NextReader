//! Persistent per-source parsed book snapshot cache and User-Agent overrides.
use super::{SOURCE_ID_MISMATCH, SourceInstaller, atomic_write, is_valid_source_id};
use crate::http::{DEFAULT_USER_AGENT, sanitize_user_agent};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

const BOOK_CACHE_TTL_SECS: u64 = 24 * 60 * 60;
const MAX_CACHED_BOOKS: usize = 64;
const MAX_BOOK_CACHE_BYTES: usize = 16 * 1024 * 1024;
const USER_AGENTS_LIMIT: u64 = 256 * 1024;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct UserAgentStore {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub global: Option<String>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub sources: BTreeMap<String, String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CachedChapterEntry {
    pub url: String,
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CachedBookEntry {
    pub book_url: String,
    pub title: String,
    pub author: String,
    pub summary: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cover_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub genres: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub publication_status: Option<u32>,
    pub chapters: Vec<CachedChapterEntry>,
    #[serde(default)]
    pub stored_at_unix: u64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct BookCacheFile {
    #[serde(default)]
    sha256: String,
    #[serde(default)]
    entries: Vec<CachedBookEntry>,
}

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

impl SourceInstaller {
    fn user_agents_path(&self) -> PathBuf {
        self.state_dir().join("user_agents.json")
    }

    fn book_cache_dir(&self) -> PathBuf {
        self.state_dir().join("book_cache")
    }

    fn book_cache_path(&self, source_id: &str) -> PathBuf {
        self.book_cache_dir().join(format!("{source_id}.json"))
    }

    pub fn load_user_agents(&self) -> UserAgentStore {
        let path = self.user_agents_path();
        let Ok(meta) = fs::symlink_metadata(&path) else {
            return UserAgentStore::default();
        };
        if !meta.file_type().is_file() || meta.len() > USER_AGENTS_LIMIT {
            return UserAgentStore::default();
        }
        let mut store: UserAgentStore = fs::read(&path)
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        store.global = store.global.as_deref().and_then(sanitize_user_agent);
        store.sources = store
            .sources
            .into_iter()
            .filter_map(|(id, ua)| {
                if !is_valid_source_id(&id) {
                    return None;
                }
                sanitize_user_agent(&ua).map(|clean| (id, clean))
            })
            .collect();
        store
    }

    /// Returns the custom override (per-source taking priority over global),
    /// or `None` when using the built-in default User-Agent.
    pub fn custom_user_agent(&self, source_id: Option<&str>) -> Option<String> {
        let store = self.load_user_agents();
        if let Some(id) = source_id
            && is_valid_source_id(id)
            && let Some(ua) = store.sources.get(id)
        {
            return Some(ua.clone());
        }
        store.global
    }

    /// Returns the effective User-Agent string (source override → global override → default).
    pub fn effective_user_agent(&self, source_id: Option<&str>) -> String {
        self.custom_user_agent(source_id)
            .unwrap_or_else(|| DEFAULT_USER_AGENT.to_owned())
    }

    /// Sets or clears (`None` or empty) a per-source or global User-Agent override.
    pub fn set_user_agent(
        &self,
        source_id: Option<&str>,
        user_agent: Option<&str>,
    ) -> Result<UserAgentStore, String> {
        if let Some(id) = source_id
            && !is_valid_source_id(id)
        {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        let cleaned = match user_agent {
            None => None,
            Some(raw) if raw.trim().is_empty() => None,
            Some(raw) => Some(sanitize_user_agent(raw).ok_or("source.preference.invalid")?),
        };
        let mut store = self.load_user_agents();
        match (source_id, cleaned) {
            (Some(id), Some(ua)) => {
                store.sources.insert(id.to_owned(), ua);
            }
            (Some(id), None) => {
                store.sources.remove(id);
            }
            (None, value) => {
                store.global = value;
            }
        }
        fs::create_dir_all(self.state_dir()).map_err(|e| format!("create state dir: {e}"))?;
        let bytes = serde_json::to_vec(&store).map_err(|e| format!("encode user agents: {e}"))?;
        atomic_write(&self.user_agents_path(), &bytes)?;
        Ok(store)
    }

    pub fn clear_source_user_agent(&self, source_id: &str) {
        if !is_valid_source_id(source_id) {
            return;
        }
        let mut store = self.load_user_agents();
        if store.sources.remove(source_id).is_some()
            && let Ok(bytes) = serde_json::to_vec(&store)
        {
            let _ = atomic_write(&self.user_agents_path(), &bytes);
        }
    }

    fn load_book_cache_file(&self, source_id: &str, expected_sha256: &str) -> BookCacheFile {
        if !is_valid_source_id(source_id) || expected_sha256.is_empty() {
            return BookCacheFile::default();
        }
        let path = self.book_cache_path(source_id);
        let Ok(meta) = fs::symlink_metadata(&path) else {
            return BookCacheFile::default();
        };
        if !meta.file_type().is_file() || meta.len() > MAX_BOOK_CACHE_BYTES as u64 {
            return BookCacheFile::default();
        }
        let Ok(bytes) = fs::read(&path) else {
            return BookCacheFile::default();
        };
        let Ok(mut file) = serde_json::from_slice::<BookCacheFile>(&bytes) else {
            return BookCacheFile::default();
        };
        if file.sha256 != expected_sha256 {
            return BookCacheFile::default();
        }
        let now = now_unix();
        file.entries
            .retain(|entry| now.saturating_sub(entry.stored_at_unix) < BOOK_CACHE_TTL_SECS);
        file
    }

    pub fn load_cached_book(
        &self,
        source_id: &str,
        expected_sha256: &str,
        book_url: &str,
    ) -> Option<CachedBookEntry> {
        let file = self.load_book_cache_file(source_id, expected_sha256);
        file.entries.into_iter().find(|e| e.book_url == book_url)
    }

    pub fn store_cached_book(
        &self,
        source_id: &str,
        expected_sha256: &str,
        mut entry: CachedBookEntry,
    ) -> Result<(), String> {
        if !is_valid_source_id(source_id) || expected_sha256.is_empty() {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        if entry.book_url.trim().is_empty() || entry.book_url.len() > 4096 {
            return Err("catalog.invalid".into());
        }
        entry.stored_at_unix = now_unix();
        let mut file = self.load_book_cache_file(source_id, expected_sha256);
        file.sha256 = expected_sha256.to_owned();
        file.entries.retain(|e| e.book_url != entry.book_url);
        file.entries.push(entry);
        while file.entries.len() > MAX_CACHED_BOOKS {
            file.entries.remove(0);
        }
        let mut bytes = serde_json::to_vec(&file).map_err(|e| format!("encode book cache: {e}"))?;
        while bytes.len() > MAX_BOOK_CACHE_BYTES && file.entries.len() > 1 {
            file.entries.remove(0);
            bytes = serde_json::to_vec(&file).map_err(|e| format!("encode book cache: {e}"))?;
        }
        if bytes.len() > MAX_BOOK_CACHE_BYTES {
            return Ok(());
        }
        fs::create_dir_all(self.book_cache_dir())
            .map_err(|e| format!("create book cache dir: {e}"))?;
        atomic_write(&self.book_cache_path(source_id), &bytes)
    }

    pub fn invalidate_cached_book(&self, source_id: &str, book_url: &str) -> Result<(), String> {
        if !is_valid_source_id(source_id) {
            return Err(SOURCE_ID_MISMATCH.into());
        }
        let path = self.book_cache_path(source_id);
        let Ok(bytes) = fs::read(&path) else {
            return Ok(());
        };
        let Ok(mut file) = serde_json::from_slice::<BookCacheFile>(&bytes) else {
            let _ = fs::remove_file(&path);
            return Ok(());
        };
        let before = file.entries.len();
        file.entries.retain(|e| e.book_url != book_url);
        if file.entries.len() == before {
            return Ok(());
        }
        if file.entries.is_empty() {
            let _ = fs::remove_file(&path);
            return Ok(());
        }
        let encoded = serde_json::to_vec(&file).map_err(|e| format!("encode book cache: {e}"))?;
        atomic_write(&path, &encoded)
    }

    pub fn clear_book_cache(&self, source_id: &str) {
        if !is_valid_source_id(source_id) {
            return;
        }
        let path = self.book_cache_path(source_id);
        let _ = fs::remove_file(path.with_extension("tmp"));
        let _ = fs::remove_file(path);
    }

    /// Inspect or clear persisted streamed book snapshots across all sources
    /// without touching login cookies, HTTP sessions, or saved library books.
    pub fn book_cache_stats(&self, clear: bool) -> (u32, u64) {
        let dir = self.book_cache_dir();
        let Ok(entries) = fs::read_dir(&dir) else {
            return (0, 0);
        };
        if clear {
            for entry in entries.flatten() {
                let path = entry.path();
                if path.is_file() {
                    let _ = fs::remove_file(path);
                }
            }
            return (0, 0);
        }
        let now = now_unix();
        let mut books: u32 = 0;
        let mut total_bytes: u64 = 0;
        for entry in entries.flatten() {
            let path = entry.path();
            let Ok(meta) = fs::symlink_metadata(&path) else {
                continue;
            };
            if !meta.file_type().is_file()
                || path.extension().and_then(|e| e.to_str()) != Some("json")
                || meta.len() > MAX_BOOK_CACHE_BYTES as u64
            {
                continue;
            }
            total_bytes = total_bytes.saturating_add(meta.len());
            if let Ok(bytes) = fs::read(&path)
                && let Ok(file) = serde_json::from_slice::<BookCacheFile>(&bytes)
            {
                let active = file
                    .entries
                    .iter()
                    .filter(|e| now.saturating_sub(e.stored_at_unix) < BOOK_CACHE_TTL_SECS)
                    .count();
                books = books.saturating_add(active as u32);
            }
        }
        (books, total_bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cookies::CookieJar;
    use crate::http::{HttpBroker, HttpTransport, RawHttpResponse};
    use crate::policy::NetworkPolicy;
    use omnira_source_sdk::protocol::HostHttpRequest;
    use std::sync::Mutex;
    use url::Url;

    struct CaptureTransport(Mutex<Vec<(String, String)>>);

    impl HttpTransport for CaptureTransport {
        fn send_once(
            &self,
            _url: &Url,
            _method: &str,
            headers: &[(String, String)],
            _body: Option<&[u8]>,
            _timeout: std::time::Duration,
            _max_bytes: usize,
        ) -> Result<RawHttpResponse, String> {
            *self.0.lock().expect("capture transport lock") = headers.to_vec();
            Ok(RawHttpResponse {
                status: 200,
                headers: vec![],
                body: b"ok".to_vec(),
            })
        }

        fn offline_replay(&self) -> bool {
            true
        }
    }

    #[test]
    fn user_agent_precedence_sanitization_and_restart_persistence() {
        let dir = tempfile::tempdir().expect("tempdir");
        let installer = SourceInstaller::new(dir.path());
        assert_eq!(
            installer.effective_user_agent(Some("novel")),
            DEFAULT_USER_AGENT
        );
        assert!(installer.custom_user_agent(Some("novel")).is_none());

        // Reject header-injection control characters.
        assert!(
            installer
                .set_user_agent(None, Some("Bad\r\nHeader: 1"))
                .is_err()
        );

        installer
            .set_user_agent(None, Some("GlobalAgent/2.0"))
            .expect("set global user agent");
        // Reload from a fresh installer instance (simulating app restart).
        let reopened = SourceInstaller::new(dir.path());
        assert_eq!(reopened.effective_user_agent(None), "GlobalAgent/2.0");
        assert_eq!(
            reopened.effective_user_agent(Some("novel")),
            "GlobalAgent/2.0"
        );

        reopened
            .set_user_agent(Some("novel"), Some("SourceAgent/3.0"))
            .expect("set source user agent");
        assert_eq!(
            reopened.effective_user_agent(Some("novel")),
            "SourceAgent/3.0"
        );
        assert_eq!(
            reopened.effective_user_agent(Some("other")),
            "GlobalAgent/2.0"
        );

        // Clearing per-source falls back to global.
        reopened
            .set_user_agent(Some("novel"), Some(""))
            .expect("clear source user agent");
        assert_eq!(
            reopened.effective_user_agent(Some("novel")),
            "GlobalAgent/2.0"
        );

        // Clearing global falls back to default.
        reopened
            .set_user_agent(None, None)
            .expect("clear global user agent");
        assert_eq!(
            reopened.effective_user_agent(Some("novel")),
            DEFAULT_USER_AGENT
        );
    }

    #[test]
    fn http_broker_applies_custom_user_agent_override() {
        let transport = CaptureTransport(Mutex::new(Vec::new()));
        let policy = NetworkPolicy::strict(vec!["https://example.test".into()]);
        let mut cookies = CookieJar::new();
        let mut broker = HttpBroker::new(&transport, &policy, &mut cookies)
            .with_user_agent(Some("CustomReader/9.9"));
        let mut headers = BTreeMap::new();
        headers.insert("User-Agent".into(), "GuestHardcoded/1.0".into());
        let req = HostHttpRequest {
            url: "https://example.test/book".into(),
            method: "GET".into(),
            headers,
            body: None,
            allow_redirects: true,
            use_cookies: false,
        };
        broker.execute(&req).expect("execute request");
        let sent = transport.0.lock().expect("read captured headers");
        let ua = sent
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("user-agent"))
            .map(|(_, v)| v.as_str());
        assert_eq!(ua, Some("CustomReader/9.9"));
    }

    #[test]
    fn persistent_book_cache_survives_restart_and_invalidates_on_sha_or_refresh() {
        let dir = tempfile::tempdir().expect("tempdir");
        let installer = SourceInstaller::new(dir.path());
        let entry = CachedBookEntry {
            book_url: "https://example.test/novel/1".into(),
            title: "Huge Novel".into(),
            author: "Author".into(),
            summary: "Summary".into(),
            cover_url: None,
            genres: Some(vec!["Fantasy".into()]),
            publication_status: Some(1),
            chapters: vec![
                CachedChapterEntry {
                    url: "https://example.test/novel/1/ch-1".into(),
                    title: "Chapter 1".into(),
                },
                CachedChapterEntry {
                    url: "https://example.test/novel/1/ch-2".into(),
                    title: "Chapter 2".into(),
                },
            ],
            stored_at_unix: 0,
        };
        installer
            .store_cached_book("novel", "sha-v1", entry)
            .expect("store cached book");

        // Fresh installer simulates app cold start.
        let reopened = SourceInstaller::new(dir.path());
        let loaded = reopened
            .load_cached_book("novel", "sha-v1", "https://example.test/novel/1")
            .expect("cached book");
        assert_eq!(loaded.title, "Huge Novel");
        assert_eq!(loaded.chapters.len(), 2);

        // Source upgrade/reinstall with new SHA-256 invalidates old snapshot.
        assert!(
            reopened
                .load_cached_book("novel", "sha-v2", "https://example.test/novel/1")
                .is_none()
        );

        // Stats report 1 cached book and non-zero bytes, and clear removes it
        // without touching other state files like user_agents.json.
        reopened
            .set_user_agent(None, Some("KeepMe/1.0"))
            .expect("set global user agent");
        let (count, bytes) = reopened.book_cache_stats(false);
        assert_eq!(count, 1);
        assert!(bytes > 0);
        let (after_count, after_bytes) = reopened.book_cache_stats(true);
        assert_eq!((after_count, after_bytes), (0, 0));
        assert_eq!(reopened.effective_user_agent(None), "KeepMe/1.0");
        assert!(
            reopened
                .load_cached_book("novel", "sha-v1", "https://example.test/novel/1")
                .is_none()
        );
    }
}
