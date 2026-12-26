//! Capture and review locally available progress without touching the
//! Supabase queue, local history, book files or source permissions.
use super::{STALE, STORAGE, changes, peer_transport as transport, transaction};
use crate::data::wasm_sources::jobs::{self, Job};
use crate::domain::peer_sync::{PeerOffer, PeerPosition, PeerPreview, PeerReceiveProgress};
use nextreader_source_host::runtime::sha256_hex;
use rusqlite::{
    Connection,
    TransactionBehavior::{Deferred, Immediate},
    params,
};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, Weak};
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

pub(super) type Result<T> = std::result::Result<T, String>;
pub(super) const INVALID: &str = "cloud.peerInvalid";
pub(super) const DENIED: &str = "cloud.peerDenied";
pub(super) const IO: &str = "cloud.peerNetwork";
pub(super) const LIMIT: &str = "cloud.limit";
const MAX: usize = 500;

fn settings(conn: &Connection) -> Result<(u16, i64)> {
    conn.query_row(
        "SELECT wifi_sync_port,revision FROM sync_configuration WHERE singleton=1 AND wifi_sync_enabled=1",
        [], |row| Ok((row.get(0)?, row.get(1)?)),
    ).map_err(|_| DENIED.into())
}

pub fn addresses(db: &str, address: Option<String>, save: bool) -> Result<Vec<String>> {
    let mode = if address.is_some() {
        Immediate
    } else {
        Deferred
    };
    transaction(db, mode, |conn| {
        if let Some(value) = address {
            transport::private(&value)?;
            if save {
                settings(conn)?;
                conn.execute(
                    "INSERT OR IGNORE INTO peer_addresses(address) VALUES(?1)",
                    [value],
                )
            } else {
                conn.execute("DELETE FROM peer_addresses WHERE address=?1", [value])
            }
            .map_err(|_| STORAGE)?;
        }
        let mut query = conn
            .prepare("SELECT address FROM peer_addresses ORDER BY address LIMIT 33")
            .map_err(|_| STORAGE)?;
        let rows = query
            .query_map([], |row| row.get::<_, String>(0))
            .map_err(|_| STORAGE)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(|_| STORAGE)?;
        if rows.len() > 32 {
            return Err(LIMIT.into());
        }
        Ok(rows)
    })
}

pub fn discover(db: &str, approved: bool) -> Result<Vec<String>> {
    if !approved {
        return Err(DENIED.into());
    }
    let (port, _) = transaction(db, Deferred, settings)?;
    transport::discover(port)
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    key: String,
    chapter_key: String,
    chapter: u32,
    progress: f64,
    time: i64,
}

pub fn start(db: &str, approved: bool) -> Result<PeerOffer> {
    if !approved {
        return Err(DENIED.into());
    }
    transaction(db, Deferred, |conn| {
        let (port, _) = settings(conn)?;
        let mut select = conn
            .prepare(
                "SELECT b.id FROM books b JOIN chapters c ON c.book_id=b.id AND c.ordinal=b.chapter
             WHERE b.last_read>0 AND c.available=1 ORDER BY b.last_read DESC,b.id LIMIT ?1",
            )
            .map_err(|_| STORAGE)?;
        let ids = select
            .query_map([MAX as u32], |r| r.get::<_, u32>(0))
            .map_err(|_| STORAGE)?;
        let mut entries = Vec::new();
        for row in ids {
            let (key, local) = changes::position(conn, row.map_err(|_| STORAGE)?)?;
            entries.push(Entry {
                key,
                chapter_key: local.summary,
                chapter: local.chapter.ok_or(STORAGE)?,
                progress: local.progress.ok_or(STORAGE)?,
                time: local.stamp,
            });
        }
        if entries.is_empty() {
            return Err("cloud.empty".into());
        }
        let data = Zeroizing::new(serde_json::to_vec(&entries).map_err(|_| STORAGE)?);
        transport::start(db, port, entries.len() as u32, data)
    })
}

pub fn status(db: &str, id: &str, stop: bool) -> Result<bool> {
    transport::status(db, id, stop)
}

struct Proposed {
    book: u32,
    local: changes::Version,
    incoming: Entry,
}

struct Review {
    id: String,
    db: String,
    operation: Option<String>,
    config: (u16, i64),
    until: Instant,
    changes: HashMap<String, Proposed>,
}

struct Incoming {
    db: String,
    operation: Option<String>,
    receiver: transport::Receiver,
}

impl Incoming {
    fn current(&self) -> Result<()> {
        if self.receiver.stopped() {
            return Err(STALE.into());
        }
        Ok(())
    }
}

// Register, cancel and publish under the same short lock. Only the worker
// owns the receive lifetime. Never hold it across reads or database work.
struct Inbox {
    active: Weak<Incoming>,
    review: Option<Review>,
}

static INBOX: Mutex<Inbox> = Mutex::new(Inbox {
    active: Weak::new(),
    review: None,
});

fn receive_key(db: &str, operation: &str) -> Result<String> {
    if !(16..=96).contains(&operation.len())
        || !operation
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
    {
        return Err(INVALID.into());
    }
    Ok(sha256_hex(
        format!("peer/receive/{db}/{operation}").as_bytes(),
    ))
}

pub fn receive_progress(
    db: &str,
    operation: &str,
    cancel: bool,
) -> Result<Option<PeerReceiveProgress>> {
    let key = receive_key(db, operation)?;
    let mut inbox = INBOX.lock().map_err(|_| STORAGE)?;
    let active = inbox
        .active
        .upgrade()
        .filter(|request| request.db == db && request.operation.as_ref() == Some(&key));
    if !cancel {
        return Ok(active
            .filter(|request| !request.receiver.stopped())
            .map(|request| request.receiver.progress()));
    }
    if let Some(request) = active {
        request.receiver.stop();
    } else if inbox
        .review
        .as_ref()
        .is_some_and(|review| review.db == db && review.operation.as_ref() == Some(&key))
    {
        // A stop can race the delivery of a complete preview to the UI.
        inbox.review = None;
    } else {
        // Reuse the bounded early-cancellation queue for a queued worker.
        jobs::cancel_scoped(key).map_err(|_| STORAGE)?;
    }
    Ok(None)
}

pub(crate) fn close(db: &str) {
    transport::close(db);
    if let Ok(mut inbox) = INBOX.lock() {
        if let Some(active) = inbox.active.upgrade().filter(|request| request.db == db) {
            active.receiver.stop();
        }
        if inbox.review.as_ref().is_some_and(|review| review.db == db) {
            inbox.review = None;
        }
    }
}

fn match_positions(
    conn: &Connection,
    mut incoming: HashMap<String, Entry>,
    review: &mut Review,
    request: &Incoming,
) -> Result<Vec<PeerPosition>> {
    request.current()?;
    if settings(conn)? != review.config {
        return Err(STALE.into());
    }
    let mut statement = conn
        .prepare(
            "SELECT b.id, lower(hex(b.digest)), b.title FROM books b
         WHERE NOT EXISTS (SELECT 1 FROM cloud_changes q WHERE q.book_id=b.id)
         ORDER BY b.last_read DESC,b.id",
        )
        .map_err(|_| STORAGE)?;
    let mut rows = statement.query([]).map_err(|_| STORAGE)?;
    let mut result = Vec::new();
    while !incoming.is_empty() {
        request.current()?;
        let Some(row) = rows.next().map_err(|_| STORAGE)? else {
            break;
        };
        let hash: String = row.get(1).map_err(|_| STORAGE)?;
        let Some(remote) = incoming.remove(&format!("nr1-{hash}")) else {
            continue;
        };
        let book: u32 = row.get(0).map_err(|_| STORAGE)?;
        let Ok((key, local)) = changes::position(conn, book) else {
            continue;
        };
        if key != remote.key
            || (local.summary == remote.chapter_key && local.progress == Some(remote.progress))
            || changes::chapter_key(conn, book, remote.chapter).as_ref() != Ok(&remote.chapter_key)
        {
            continue;
        }
        let id = result.len().to_string();
        result.push(PeerPosition {
            id: id.clone(),
            title: row.get(2).map_err(|_| STORAGE)?,
            local_chapter: local.chapter.ok_or(STORAGE)?,
            local_progress: local.progress.ok_or(STORAGE)?,
            local_time_ms: local.stamp,
            peer_chapter: remote.chapter,
            peer_progress: remote.progress,
            peer_time_ms: remote.time,
        });
        review.changes.insert(
            id,
            Proposed {
                book,
                local,
                incoming: remote,
            },
        );
    }
    Ok(result)
}

pub fn receive(db: &str, address: &str, code: String, approved: bool) -> Result<PeerPreview> {
    receive_scoped(db, address, code, approved, None)?.ok_or_else(|| STALE.into())
}

pub fn receive_request(
    db: &str,
    address: &str,
    code: String,
    approved: bool,
    operation: &str,
) -> Result<Option<PeerPreview>> {
    receive_scoped(db, address, code, approved, Some(operation))
}

fn receive_scoped(
    db: &str,
    address: &str,
    code: String,
    approved: bool,
    operation: Option<&str>,
) -> Result<Option<PeerPreview>> {
    let mut code = Zeroizing::new(code);
    if !approved {
        return Err(DENIED.into());
    }
    let request = Arc::new(Incoming {
        db: db.to_owned(),
        operation: operation.map(|id| receive_key(db, id)).transpose()?,
        receiver: transport::Receiver::default(),
    });
    let registration = {
        let mut inbox = INBOX.lock().map_err(|_| STORAGE)?;
        let job = match &request.operation {
            None => None,
            Some(key) => match Job::start_scoped(key.clone()) {
                Ok(job) => Some(job),
                Err(error) if error == "source.cancelled" => return Ok(None),
                Err(_) => return Err("cloud.peerBusy".into()),
            },
        };
        if inbox.active.upgrade().is_some()
            || request.operation.is_some()
                && inbox.review.as_ref().is_some_and(|review| {
                    review.operation == request.operation && review.until > Instant::now()
                })
        {
            return Err("cloud.peerBusy".into());
        }
        inbox.active = Arc::downgrade(&request);
        job
    };

    let result = prepare_review(db, address, &mut code, &request);
    let mut inbox = INBOX.lock().map_err(|_| STORAGE)?;
    inbox.active = Weak::new();
    drop(registration);
    if request.receiver.stopped() {
        return Ok(None);
    }
    let (preview, review) = result?;
    if !preview.positions.is_empty() {
        if inbox
            .review
            .as_ref()
            .is_some_and(|r| r.db != db && r.until > Instant::now())
        {
            return Err("cloud.peerBusy".into());
        }
        inbox.review = Some(review);
    }
    Ok(Some(preview))
}

fn prepare_review(
    db: &str,
    address: &str,
    code: &mut String,
    request: &Incoming,
) -> Result<(PeerPreview, Review)> {
    request.current()?;
    let ip = transport::private(address)?;
    let config = transaction(db, Deferred, settings)?;
    request.current()?;
    let packet = transport::receive(ip, config.0, std::mem::take(code), &request.receiver)?;
    request.current()?;
    let entries: Vec<Entry> = serde_json::from_slice(&packet).map_err(|_| INVALID)?;
    let count = entries.len();
    if !(1..=MAX).contains(&count) {
        return Err(INVALID.into());
    }
    let mut incoming = HashMap::new();
    let latest = super::now()?.saturating_add(5 * 60 * 1000);
    for entry in entries {
        if !(1..=latest).contains(&entry.time)
            || !(0.0..=1.0).contains(&entry.progress)
            || entry.key.len() != 68
            || !entry.key.starts_with("nr1-")
            || entry.chapter_key.len() > 84
            || incoming.insert(entry.key.clone(), entry).is_some()
        {
            return Err(INVALID.into());
        }
    }
    let id = super::hex_digest(&transport::random::<16>()?);
    let mut review = Review {
        id: id.clone(),
        db: db.to_owned(),
        operation: request.operation.clone(),
        config,
        until: Instant::now() + Duration::from_secs(300),
        changes: HashMap::new(),
    };
    request.current()?;
    let positions = transaction(db, Deferred, |conn| {
        match_positions(conn, incoming, &mut review, request)
    })?;
    let skipped = (count - positions.len()) as u32;
    Ok((
        PeerPreview {
            id,
            positions,
            skipped,
        },
        review,
    ))
}

pub fn finish(db: &str, id: &str, selected: Vec<String>) -> Result<()> {
    let review = {
        let mut inbox = INBOX.lock().map_err(|_| STORAGE)?;
        let slot = &mut inbox.review;
        if !slot.as_ref().is_some_and(|r| r.db == db && r.id == id) {
            return Err(STALE.into());
        }
        slot.take().ok_or(STALE)?
    };
    if selected.is_empty() {
        return Ok(());
    }
    if selected.len() > review.changes.len()
        || selected.iter().collect::<HashSet<_>>().len() != selected.len()
    {
        return Err(INVALID.into());
    }
    transaction(db, Immediate, |conn| {
        if Instant::now() > review.until || settings(conn)? != review.config {
            return Err(STALE.into());
        }
        for item in selected {
            let change = review.changes.get(&item).ok_or(INVALID)?;
            let remote = &change.incoming;
            let (key, local) = changes::position(conn, change.book).map_err(|_| STALE)?;
            if key != remote.key
                || local != change.local
                || changes::chapter_key(conn, change.book, remote.chapter).map_err(|_| STALE)?
                    != remote.chapter_key
            {
                return Err(STALE.into());
            }
            let changed = conn
                .execute(
                    "UPDATE books SET chapter=?1,progress=?2,last_read=?3 WHERE id=?4
                 AND NOT EXISTS (SELECT 1 FROM cloud_changes WHERE book_id=?4)",
                    params![
                        remote.chapter,
                        remote.progress,
                        remote.time as f64 / 1000.0,
                        change.book
                    ],
                )
                .map_err(|_| STORAGE)?;
            if changed != 1 {
                return Err(STALE.into());
            }
        }
        Ok(())
    })
}
