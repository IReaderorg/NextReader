//! Supabase REST adapter. No SQLite transaction spans HTTP. Every request
//! and the final atomic merge recheck the caller's revision and credential.
mod library;
mod progress;
use super::{
    CloudSyncState, LIMIT, MAX_CHANGES, MAX_DATA, REMOTE, STORAGE, account::Account, db_error,
    edit_with, now, transaction, valid_text,
};
use crate::data::service_http;
use rusqlite::{Connection, TransactionBehavior, params};
use std::{
    collections::HashMap,
    path::PathBuf,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use url::Url;

const PAGE: usize = 200;
const NETWORK: &str = "cloud.network";
const REJECTED: &str = "cloud.rejected";
const BATCH: usize = 100;

type Requests = Mutex<HashMap<PathBuf, Arc<AtomicBool>>>;
fn active() -> &'static Requests {
    static ACTIVE: OnceLock<Requests> = OnceLock::new();
    ACTIVE.get_or_init(Mutex::default)
}

pub(super) struct Lease(PathBuf, Arc<AtomicBool>);
impl Lease {
    pub(super) fn enter(db: &str) -> Result<Self, String> {
        let key = std::fs::canonicalize(db).map_err(|_| STORAGE)?;
        let mut running = active().lock().map_err(|_| STORAGE)?;
        if running.len() >= 4 || running.contains_key(&key) {
            return Err("cloud.busy".into());
        }
        let cancel = Arc::new(AtomicBool::new(false));
        running.insert(key.clone(), Arc::clone(&cancel));
        Ok(Self(key, cancel))
    }

    pub(super) fn check(&self) -> Result<(), String> {
        if self.1.load(Ordering::Acquire) {
            return Err("personal.cancelled".into());
        }
        Ok(())
    }

    pub(super) fn cancel(db: &str) {
        if let Ok(key) = std::fs::canonicalize(db)
            && let Ok(running) = active().lock()
            && let Some(stop) = running.get(&key)
        {
            stop.store(true, Ordering::Release);
        }
    }
}
impl Drop for Lease {
    fn drop(&mut self) {
        if let Ok(mut running) = active().lock() {
            running.remove(&self.0);
        }
    }
}

struct Client<'a> {
    db: &'a str,
    account: Account,
    revision: i64,
    started: Instant,
}

struct Reply {
    status: u16,
    bytes: Vec<u8>,
}

impl Reply {
    fn success(&self) -> Result<(), String> {
        if (200..300).contains(&self.status) {
            Ok(())
        } else {
            Err(REJECTED.into())
        }
    }
}

impl Client<'_> {
    fn url(&self, table: &str) -> Result<Url, String> {
        Url::parse(&format!("{}/rest/v1/{table}", self.account.project))
            .map_err(|_| "cloud.config".into())
    }

    fn send(
        &self,
        method: &str,
        url: &Url,
        prefer: &str,
        body: Option<Vec<u8>>,
        limit: usize,
    ) -> Result<Reply, String> {
        self.send_checked(method, url, prefer, body, limit, |_| Ok(()))
    }

    fn send_checked(
        &self,
        method: &str,
        url: &Url,
        prefer: &str,
        body: Option<Vec<u8>>,
        limit: usize,
        verify: impl FnOnce(&Connection) -> Result<(), String>,
    ) -> Result<Reply, String> {
        // Check the account and the exact outgoing selection in one snapshot.
        // Release the database before any request can reach the provider.
        transaction(self.db, TransactionBehavior::Deferred, |conn| {
            self.account.check(conn, self.revision)?;
            verify(conn)
        })?;
        if self.started.elapsed() > Duration::from_secs(120) {
            return Err(NETWORK.into());
        }
        if body.as_ref().is_some_and(|b| b.len() > MAX_DATA) {
            return Err(LIMIT.into());
        }
        let mut headers = vec![
            ("apikey", self.account.key.as_str()),
            ("Authorization", self.account.authorization.as_str()),
            ("Content-Type", "application/json"),
            ("Accept", "application/json"),
        ];
        if !prefer.is_empty() {
            headers.push(("Prefer", prefer));
        }
        let (status, bytes) = service_http::send_project_bytes(
            method,
            url.as_str(),
            &headers,
            body,
            limit,
            std::time::Duration::from_secs(45),
        )
        .map_err(|e| match e.as_str() {
            "service.invalid" => "cloud.config",
            "service.limit" => LIMIT,
            _ => NETWORK,
        })?;
        Ok(Reply { status, bytes })
    }

    fn pull(&self, library: bool) -> Result<HashMap<String, progress::Record>, String> {
        let (table, fields) = if library {
            ("synced_books", "user_id,book_id")
        } else {
            (
                "reading_progress",
                "user_id,book_id,last_chapter_slug,last_scroll_position,updated_at",
            )
        };
        let mut records = HashMap::new();
        let mut remaining = MAX_DATA;
        loop {
            let mut url = self.url(table)?;
            url.query_pairs_mut()
                .append_pair("user_id", &format!("eq.{}", self.account.user))
                .append_pair("select", fields)
                .append_pair("order", "book_id.asc")
                .append_pair("limit", &PAGE.to_string())
                .append_pair("offset", &records.len().to_string());
            let reply = self.send("GET", &url, "", None, remaining.min(1024 * 1024))?;
            reply.success()?;
            remaining = remaining.checked_sub(reply.bytes.len()).ok_or(LIMIT)?;
            let page = progress::decode(&reply.bytes, &self.account.user, library)?;
            let count = page.len();
            if count > PAGE || records.len() + count > MAX_CHANGES {
                return Err(LIMIT.into());
            }
            for (id, record) in page {
                if records.insert(id, record).is_some() {
                    return Err(REMOTE.into());
                }
            }
            if count < PAGE {
                break;
            }
        }
        Ok(records)
    }

    fn finish(
        &self,
        operation: &str,
        pushed: u32,
        pulled: u32,
        failed: u32,
        apply: impl FnOnce(&Connection) -> Result<(), String>,
    ) -> Result<CloudSyncState, String> {
        // Library validation may scan 10,000 rows. Keep this phase read-only.
        // If a writer changes the snapshot before promotion, report a conflict.
        let mode = if operation == "library" {
            TransactionBehavior::Deferred
        } else {
            TransactionBehavior::Immediate
        };
        edit_with(self.db, self.revision, mode, |conn| {
            self.account.check(conn, self.revision)?;
            apply(conn)?;
            let time = now()?;
            conn.execute(
                "UPDATE cloud_devices SET last_active_at=?1 WHERE is_current=1",
                [time],
            )
            .map_err(|error| {
                if operation == "library"
                    && error.sqlite_error_code() == Some(rusqlite::ErrorCode::DatabaseBusy)
                {
                    super::STALE.to_owned()
                } else {
                    db_error(error)
                }
            })?;
            conn.execute(
                "UPDATE cloud_state SET synced_at=?1,operation=?2,pushed=?3,pulled=?4,failed=?5",
                params![time, operation, pushed, pulled, failed],
            )
            .map_err(db_error)?;
            Ok(())
        })
    }
}

pub(super) fn run(
    db: &str,
    url: String,
    key: String,
    revision: i64,
    library: Option<bool>,
) -> Result<CloudSyncState, String> {
    let _lease = Lease::enter(db)?;
    let account = Account::open(db, &url, key, library.is_some())?;
    let client = Client {
        db,
        account,
        revision,
        started: Instant::now(),
    };
    match library {
        Some(manifest) => client.library(manifest),
        None => client.queue(),
    }
}
