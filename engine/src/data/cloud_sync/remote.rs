//! Supabase REST adapter. No SQLite transaction spans HTTP. Every request
//! and the final atomic merge recheck the caller's revision and credential.
mod progress;
use super::{
    CloudSyncState, LIMIT, MAX_CHANGES, MAX_DATA, REMOTE, STORAGE, account::Account, db_error,
    edit, now, transaction, valid_text,
};
use crate::data::{service_http, sqlite::SqliteLibrary};
use rusqlite::{Connection, TransactionBehavior, params};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::{Mutex, OnceLock},
    time::{Duration, Instant},
};
use url::Url;

const PAGE: usize = 200;
const NETWORK: &str = "cloud.network";
const REJECTED: &str = "cloud.rejected";
const BATCH: usize = 100;

fn active() -> &'static Mutex<HashSet<PathBuf>> {
    static ACTIVE: OnceLock<Mutex<HashSet<PathBuf>>> = OnceLock::new();
    ACTIVE.get_or_init(Mutex::default)
}

struct Lease(PathBuf);
impl Lease {
    fn enter(db: &str) -> Result<Self, String> {
        let key = std::fs::canonicalize(db).map_err(|_| STORAGE)?;
        let mut running = active().lock().map_err(|_| STORAGE)?;
        if running.len() >= 4 || !running.insert(key.clone()) {
            return Err("cloud.busy".into());
        }
        Ok(Self(key))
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
        self.account
            .check(SqliteLibrary::open(self.db)?.connection(), self.revision)?;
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

    fn upsert(&self, table: &str, keys: &str, value: &Value) -> Result<(), String> {
        let mut url = self.url(table)?;
        url.query_pairs_mut().append_pair("on_conflict", keys);
        let bytes = serde_json::to_vec(value).map_err(|_| LIMIT)?;
        self.send(
            "POST",
            &url,
            "resolution=merge-duplicates,return=minimal",
            Some(bytes),
            64 * 1024,
        )?
        .success()
    }

    fn finish(
        &self,
        operation: &str,
        pushed: u32,
        pulled: u32,
        failed: u32,
        apply: impl FnOnce(&Connection) -> Result<(), String>,
    ) -> Result<CloudSyncState, String> {
        edit(self.db, self.revision, |conn| {
            self.account.check(conn, self.revision)?;
            apply(conn)?;
            let time = now()?;
            conn.execute(
                "UPDATE cloud_devices SET last_active_at=?1 WHERE is_current=1",
                [time],
            )
            .map_err(db_error)?;
            conn.execute(
                "UPDATE cloud_state SET synced_at=?1,operation=?2,pushed=?3,pulled=?4,failed=?5",
                params![time, operation, pushed, pulled, failed],
            )
            .map_err(db_error)?;
            Ok(())
        })
    }

    fn library(&self, include_manifest: bool) -> Result<CloudSyncState, String> {
        let mut books = transaction(self.db, TransactionBehavior::Deferred, |conn| {
            self.account.check(conn, self.revision)?;
            let mut query=conn.prepare(
                "SELECT id,lower(hex(digest)),title,author,favorite,CAST(round(last_read*1000) AS INTEGER)
                 FROM books ORDER BY id LIMIT ?1"
            ).map_err(db_error)?;
            let mut rows = query.query([(MAX_CHANGES + 1) as u32]).map_err(db_error)?;
            let mut size = 0;
            let mut payload = Vec::new();
            while let Some(row) = rows.next().map_err(db_error)? {
                let id: u32 = row.get(0).map_err(db_error)?;
                let digest: String = row.get(1).map_err(db_error)?;
                let title: String = row.get(2).map_err(db_error)?;
                let author: String = row.get(3).map_err(db_error)?;
                let favorite: bool = row.get(4).map_err(db_error)?;
                let read: i64 = row.get(5).map_err(db_error)?;
                if digest.len() != 64
                    || title.trim().is_empty()
                    || !valid_text(&title, 4096)
                    || !valid_text(&author, 4096)
                    || read < 0
                {
                    return Err(STORAGE.into());
                }
                size += title.len() + author.len() + 512;
                if payload.len() == MAX_CHANGES || size > MAX_DATA {
                    return Err(LIMIT.into());
                }
                payload.push(json!({
                    "user_id":self.account.user,"book_id":format!("nr1-{digest}"),"source_id":0,
                    "title":title,"book_url":format!("nextreader://book/{id}"),"last_read":read,
                    "author":author,"favorite":favorite
                }));
            }
            Ok(payload)
        })?;
        let count = books.len();
        let manifest = include_manifest.then(|| {
            books
                .iter()
                .map(|b| b["book_id"].clone())
                .collect::<Vec<_>>()
        });
        for chunk in books.chunks_mut(BATCH) {
            let body = if chunk.len() == 1 {
                chunk[0].take()
            } else {
                Value::Array(chunk.iter_mut().map(Value::take).collect())
            };
            self.upsert("synced_books", "user_id,book_id", &body)?;
        }
        if let Some(ids) = manifest {
            self.upsert(
                "sync_manifest",
                "user_id",
                &json!({"user_id":self.account.user,
                "manifest":{"version":1,"books":ids},"updated_at":now()?}),
            )?;
        }
        let pulled = self.pull(true)?.len();
        self.finish("library", count as u32, pulled as u32, 0, |_| Ok(()))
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
