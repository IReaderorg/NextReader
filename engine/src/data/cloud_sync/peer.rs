//! Capture and review locally available progress without touching the
//! Supabase queue, local history, book files or source permissions.
use super::{STALE, STORAGE, changes, peer_transport as transport, transaction};
use crate::data::wasm_sources::jobs::{self, Job};
use crate::domain::peer_sync::{PeerOffer, PeerPosition, PeerPreview, PeerReceiveProgress};
use nextreader_source_host::runtime::sha256_hex;
use rusqlite::{
    Connection, OptionalExtension,
    TransactionBehavior::{Deferred, Immediate},
    params,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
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

type ChapterKey = fn(&Connection, u32, u32) -> Result<String>;

fn chapter_keys(conn: &Connection) -> Result<ChapterKey> {
    if crate::data::restore::table_exists(conn, "legacy_books").map_err(|_| STORAGE)? {
        Ok(imported_chapter_key)
    } else {
        Ok(changes::chapter_key)
    }
}

// A legacy digest identifies the source and book, not its chapter order.
// Never authorize a position by heading alone, even for an older peer.
fn imported_chapter_key(conn: &Connection, book: u32, index: u32) -> Result<String> {
    let legacy = conn
        .prepare_cached(
            "SELECT CASE WHEN live.book_id IS NULL AND c.available THEN old.chapter_key END
             FROM legacy_books b LEFT JOIN linked_books live USING(book_id)
             LEFT JOIN legacy_chapters old ON old.book_id=b.book_id AND old.ordinal=?2
             LEFT JOIN chapters c ON c.book_id=old.book_id AND c.ordinal=old.ordinal
             WHERE b.book_id=?1 AND NOT EXISTS(
                SELECT 1 FROM linked_chapters WHERE book_id=?1 AND ordinal=?2)",
        )
        .map_err(|_| STORAGE)?
        .query_row([book, index], |r| r.get::<_, Option<String>>(0))
        .optional()
        .map_err(|_| STORAGE)?;
    let Some(key) = legacy else {
        return changes::chapter_key(conn, book, index);
    };
    let key = key.filter(|s| !s.is_empty()).ok_or("cloud.unavailable")?;
    let digest = Sha256::new()
        .chain_update(b"nextreader/peer/legacy-chapter/v1\0")
        .chain_update(key)
        .finalize();
    Ok(format!("nr1-{index}-{}", super::hex_digest(&digest)))
}

pub fn start(db: &str, approved: bool) -> Result<PeerOffer> {
    if !approved {
        return Err(DENIED.into());
    }
    transaction(db, Deferred, |conn| {
        let (port, _) = settings(conn)?;
        let identify = chapter_keys(conn)?;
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
            let book = row.map_err(|_| STORAGE)?;
            let (key, local) = match changes::position_with(conn, book, identify) {
                Err(error) if error == "cloud.unavailable" => continue,
                result => result?,
            };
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
    let identify = chapter_keys(conn)?;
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
        let Ok((key, local)) = changes::position_with(conn, book, identify) else {
            continue;
        };
        if key != remote.key
            || (local.summary == remote.chapter_key && local.progress == Some(remote.progress))
            || identify(conn, book, remote.chapter).as_ref() != Ok(&remote.chapter_key)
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
        let identify = chapter_keys(conn)?;
        for item in selected {
            let change = review.changes.get(&item).ok_or(INVALID)?;
            let remote = &change.incoming;
            let (key, local) =
                changes::position_with(conn, change.book, identify).map_err(|_| STALE)?;
            if key != remote.key
                || local != change.local
                || identify(conn, change.book, remote.chapter).map_err(|_| STALE)?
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::restore::{LEGACY_SCHEMA, legacy_digest};

    // The real peer handoff holds one pending review per process.
    static REVIEWS: Mutex<()> = Mutex::new(());

    fn matched_review(
        db: &str,
        conn: &Connection,
        id: &str,
        incoming: HashMap<String, Entry>,
    ) -> (Vec<PeerPosition>, Review) {
        let request = Incoming {
            db: db.to_owned(),
            operation: None,
            receiver: transport::Receiver::default(),
        };
        let mut review = Review {
            db: db.to_owned(),
            id: id.into(),
            operation: None,
            config: settings(conn).expect("enabled"),
            until: Instant::now() + Duration::from_secs(60),
            changes: HashMap::new(),
        };
        let rows = match_positions(conn, incoming, &mut review, &request).expect("match");
        (rows, review)
    }

    #[test]
    fn stale_selected_position_requires_fresh_review_and_preserves_the_other_book() {
        use crate::{
            api,
            domain::{Chapter, annotations::AnnotationDraft},
        };

        let _serial = REVIEWS.lock().expect("peer reviews");
        let (_dir, db, book) = super::super::tests::library();
        let other = api::save_book(
            db.clone(),
            "Harbour".into(),
            "Author".into(),
            vec![Chapter {
                title: "Opening".into(),
                text: "Tide rising.".into(),
            }],
        )
        .expect("other book")
        .id;
        let note = api::create_annotation(
            db.clone(),
            AnnotationDraft {
                book_id: other,
                index: 0,
                start_utf16: 0,
                end_utf16: 4,
                quote: "Tide".into(),
                note: "Keep this note.".into(),
                color: 2,
            },
        )
        .expect("local note");
        // The fixture's Story was read at 42. A later edit will reorder the review.
        let conn = Connection::open(&db).expect("fixture");
        conn.execute("UPDATE sync_configuration SET wifi_sync_enabled=1", [])
            .expect("enable review");
        conn.execute(
            "UPDATE books SET progress=0.125,last_read=55 WHERE id=?1",
            [other],
        )
        .expect("other visit");
        drop(conn);
        let position = |id| api::reader_position(db.clone(), id).expect("position");
        let excluded = || {
            let notes = api::list_annotations(db.clone(), other, None, 0, 10).expect("notes");
            let visits = api::library_activity(db.clone(), true, 0, 10)
                .expect("history")
                .into_iter()
                .filter(|row| row.book_id == other)
                .collect::<Vec<_>>();
            (position(other), notes, visits)
        };
        let before = excluded();
        assert_eq!(before.1, [note]);
        assert_eq!(before.2.len(), 1);

        let preview = |id: &str, expected: f64| {
            let conn = Connection::open(&db).expect("review");
            let identify = chapter_keys(&conn).expect("chapter keys");
            let mut incoming = HashMap::new();
            for (target, chapter) in [(book, 1), (other, 0)] {
                let (key, _) = changes::position_with(&conn, target, identify).expect("book key");
                let entry = Entry {
                    key: key.clone(),
                    chapter_key: identify(&conn, target, chapter).expect("chapter key"),
                    chapter,
                    progress: 0.75,
                    time: 60_000,
                };
                incoming.insert(key, entry);
            }
            let (rows, review) = matched_review(&db, &conn, id, incoming);
            assert_eq!(rows.len(), 2);
            let selected = rows.iter().find(|row| row.title == "Story").expect("Story");
            assert_eq!(selected.local_progress, expected);
            INBOX.lock().expect("inbox").review = Some(review);
            selected.id.clone()
        };

        let first = preview("initial", 0.25);
        api::set_position(db.clone(), book, 0, 0.5).expect("read after preview");
        let edited = position(book);
        assert_eq!(
            api::peer_finish(db.clone(), "initial".into(), vec![first.clone()]),
            Err(STALE.into())
        );
        assert_eq!(position(book), edited);
        assert_eq!(excluded(), before);
        api::release_idle_library(db.clone());
        assert_eq!(position(book), edited);
        let next = preview("fresh", 0.5);
        assert_ne!(first, next);
        api::peer_finish(db.clone(), "fresh".into(), vec![next]).expect("reviewed retry");
        api::release_idle_library(db.clone());
        let saved = position(book);
        assert_eq!((saved.chapter, saved.progress), (1, 0.75));
        assert_eq!(excluded(), before);
        api::release_idle_library(db);
    }

    #[test]
    fn peer_review_requires_the_same_imported_chapter_through_apply() {
        let _serial = REVIEWS.lock().expect("peer reviews");
        let (_dir, db, book) = super::super::tests::library();
        let conn = Connection::open(&db).expect("fixture");
        conn.execute_batch(LEGACY_SCHEMA).expect("legacy schema");
        conn.execute_batch(
            "UPDATE sync_configuration SET wifi_sync_enabled=1;
             INSERT INTO legacy_books VALUES(7,'/book',(SELECT id FROM books),
                 'Story','Author','','','',0,0,NULL);
             INSERT INTO legacy_chapters SELECT id,0,'/one',0,NULL,0,0,0 FROM books;",
        )
        .expect("legacy keys");
        conn.execute(
            "UPDATE books SET digest=?1",
            [&legacy_digest(7, "/book")[..]],
        )
        .expect("book identity");
        let identify = chapter_keys(&conn).expect("chapter keys");
        let position = || changes::position_with(&conn, book, identify).expect("position");
        let (key, local) = position();
        assert!(identify(&conn, book, 1).is_err());
        let preview = |chapter_key: &str| {
            let entry = Entry {
                key: key.clone(),
                chapter_key: chapter_key.to_owned(),
                chapter: 0,
                progress: 0.75,
                time: 60_000,
            };
            let incoming = HashMap::from([(key.clone(), entry)]);
            matched_review(&db, &conn, "local-review", incoming)
        };
        let change_key = |value: &str| {
            conn.execute("UPDATE legacy_chapters SET chapter_key=?1", [value])
                .expect("change chapter identity");
        };
        let title_only = changes::chapter_key(&conn, book, 0).expect("old offer");
        assert!(preview(&title_only).0.is_empty());
        change_key("/different");
        assert!(preview(&local.summary).0.is_empty());
        change_key("/one");
        let (rows, review) = preview(&local.summary);
        assert_eq!(rows.len(), 1);
        change_key("/different");
        INBOX.lock().expect("inbox").review = Some(review);
        assert_eq!(
            finish(&db, "local-review", vec![rows[0].id.clone()]).expect_err("stale key"),
            STALE
        );
        change_key("/one");
        assert_eq!(position().1.progress, Some(0.25));
        let (rows, review) = preview(&local.summary);
        INBOX.lock().expect("inbox").review = Some(review);
        finish(&db, "local-review", vec![rows[0].id.clone()]).expect("matched apply");
        assert_eq!(position().1.progress, Some(0.75));
    }
}
