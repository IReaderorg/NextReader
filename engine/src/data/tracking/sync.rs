//! Tracker limits only narrow existing encrypted, per-title grants. No
//! account, title, credential or book ID is kept in the preferences log.
use super::{Operation, Rejected, Stale, Storage, TrackIssue, Tracker, storage};
use crate::{
    data::{credentials, sqlite::SqliteLibrary},
    domain::tracking::{TrackingLinkedBook, TrackingSyncEvent, TrackingSyncPolicy},
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use sha2::{Digest, Sha256};

const KEY: &str = "tracking.syncLimits.v1";
const LAST: &str = "tracking.lastAutomaticAttempt.v1";
const EVENTS: usize = 32;

pub fn linked(
    db: &str,
    tracker: Tracker,
    revision: &str,
) -> Result<Vec<TrackingLinkedBook>, String> {
    let row = storage::read(db, tracker).map_err(|e| e.public())?;
    if row.revision != revision {
        return Err(Stale.public());
    }
    let account = row
        .snapshot
        .map_err(|e| e.public())?
        .ok_or_else(|| Stale.public())?;
    let mut library = SqliteLibrary::open(db).map_err(|_| Storage.public())?;
    let mut items = local_books(library.connection(), account.linked_ids(), false)
        .map_err(TrackIssue::public)?;
    items.sort_by(|a, b| a.title.cmp(&b.title).then(a.book_id.cmp(&b.book_id)));
    Ok(items)
}

pub(super) fn local_books(
    conn: &Connection,
    ids: impl IntoIterator<Item = u32>,
    review: bool,
) -> Result<Vec<TrackingLinkedBook>, TrackIssue> {
    let mut query = conn
        .prepare(
            "SELECT substr(title,1,512),
            COALESCE((SELECT MAX(ordinal)+1 FROM chapters WHERE book_id=books.id AND was_read=1),0),
            (SELECT COUNT(*) FROM chapters WHERE book_id=books.id),
            CASE WHEN ?2 AND octet_length(digest)=32 THEN digest END, link_revision
         FROM books WHERE id=?1",
        )
        .map_err(|_| Storage)?;
    let mut items = Vec::new();
    for book_id in ids {
        let book = query
            .query_row(params![book_id, review], |r| {
                let mut book = TrackingLinkedBook {
                    book_id,
                    title: r.get(0)?,
                    chapter: r.get(1)?,
                    chapter_count: r.get(2)?,
                    review_key: None,
                };
                if review {
                    // A replacement or undo may leave every visible field
                    // unchanged. Bind consent to the local edition and reading,
                    // without sending the document digest across the bridge.
                    let digest: Vec<u8> = r.get(3)?;
                    let revision: u32 = r.get(4)?;
                    let key = Sha256::new()
                        .chain_update(b"tracking-review-v1")
                        .chain_update(book_id.to_le_bytes())
                        .chain_update(digest)
                        .chain_update(revision.to_le_bytes())
                        .chain_update(book.chapter.to_le_bytes())
                        .chain_update(book.chapter_count.to_le_bytes())
                        .chain_update(book.title.as_bytes())
                        .finalize();
                    book.review_key = Some(format!("{key:x}"));
                }
                Ok(book)
            })
            .optional()
            .map_err(|_| Storage)?;
        if let Some(book) = book {
            items.push(book);
        }
    }
    Ok(items)
}

fn send_book_in(conn: &Connection, id: u32) -> Result<TrackingLinkedBook, TrackIssue> {
    local_books(conn, [id], true)?.pop().ok_or(Stale)
}

// Each call releases its read transaction before the next provider request.
pub(super) fn current_book(
    db: &str,
    operation: &Operation<'_>,
    id: u32,
) -> Result<TrackingLinkedBook, TrackIssue> {
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| Storage)?;
    let tx = library.connection().transaction().map_err(|_| Storage)?;
    let book = send_book_in(&tx, id)?;
    credentials::require_unlocked(&tx).map_err(|_| Storage)?;
    operation.check(&tx)?;
    Ok(book)
}

fn read(conn: &Connection) -> Result<TrackingSyncPolicy, String> {
    let stored: Option<String> = conn
        .query_row(
            "SELECT substr(value_json,1,16384) FROM app_kv WHERE key=?1",
            [KEY],
            |row| row.get(0),
        )
        .optional()
        .map_err(|_| Storage.public())?;
    let Some(value) = stored else {
        // Existing users already approved specific links. Never enable a link
        // simply because the global limit permits automatic updates.
        return Ok(TrackingSyncPolicy {
            enabled: true,
            minutes: 0,
            wifi: false,
            history: Vec::new(),
        });
    };
    let json: String = serde_json::from_str(&value).map_err(|_| Storage.public())?;
    let policy: TrackingSyncPolicy = serde_json::from_str(&json).map_err(|_| Storage.public())?;
    if !matches!(policy.minutes, 0 | 15 | 30 | 60 | 180 | 360 | 720 | 1440)
        || policy.history.len() > EVENTS
    {
        return Err(Storage.public());
    }
    Ok(policy)
}

fn update(
    db: &str,
    edit: impl FnOnce(&mut TrackingSyncPolicy) -> Result<(), String>,
) -> Result<TrackingSyncPolicy, String> {
    let mut library = SqliteLibrary::open(db).map_err(|_| Storage.public())?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| Storage.public())?;
    let mut policy = read(&tx)?;
    edit(&mut policy)?;
    let encoded = serde_json::to_string(&policy).map_err(|_| Storage.public())?;
    let value = serde_json::to_string(&encoded).map_err(|_| Storage.public())?;
    tx.execute(
        "INSERT INTO app_kv(key,value_type,value_json,updated_at)
         VALUES (?1,'String',?2,unixepoch('subsec'))
         ON CONFLICT(key) DO UPDATE SET value_type='String',value_json=excluded.value_json,
         updated_at=excluded.updated_at",
        params![KEY, value],
    )
    .map_err(|_| Storage.public())?;
    tx.commit().map_err(|_| Storage.public())?;
    Ok(policy)
}

pub fn sync_policy(
    db: &str,
    action: &str,
    enabled: bool,
    minutes: u32,
    wifi: bool,
) -> Result<TrackingSyncPolicy, String> {
    change_policy(db, action, None, enabled, minutes, wifi)
}

/// Compare only the values the action is going to replace. New history
/// must survive an edit to the scheduler and the reverse holds for clear.
pub fn sync_reviewed(
    db: &str,
    action: &str,
    expected: &TrackingSyncPolicy,
    enabled: bool,
    minutes: u32,
    wifi: bool,
) -> Result<TrackingSyncPolicy, String> {
    if !matches!(action, "save" | "clear") || expected.history.len() > EVENTS {
        return Err(Rejected.public());
    }
    change_policy(db, action, Some(expected), enabled, minutes, wifi)
}

fn change_policy(
    db: &str,
    action: &str,
    expected: Option<&TrackingSyncPolicy>,
    enabled: bool,
    minutes: u32,
    wifi: bool,
) -> Result<TrackingSyncPolicy, String> {
    match action {
        "load" => {
            let mut library = SqliteLibrary::open(db).map_err(|_| Storage.public())?;
            read(library.connection())
        }
        "save" if matches!(minutes, 0 | 15 | 30 | 60 | 180 | 360 | 720 | 1440) => {
            update(db, |policy| {
                if expected.is_some_and(|old| {
                    (old.enabled, old.minutes, old.wifi)
                        != (policy.enabled, policy.minutes, policy.wifi)
                }) {
                    return Err(Stale.public());
                }
                policy.enabled = enabled;
                policy.minutes = minutes;
                policy.wifi = wifi;
                Ok(())
            })
        }
        "clear" => update(db, |policy| {
            if expected.is_some_and(|old| old.history != policy.history) {
                return Err(Stale.public());
            }
            policy.history.clear();
            Ok(())
        }),
        _ => Err(Rejected.public()),
    }
}

fn now() -> u32 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |time| time.as_secs().min(u64::from(u32::MAX)) as u32)
}

pub(super) fn allowed(db: &str, wifi_connected: bool) -> bool {
    reserve(db, wifi_connected).unwrap_or(false)
}

fn permits_automatic(policy: &TrackingSyncPolicy, wifi_connected: bool) -> bool {
    policy.enabled && (!policy.wifi || wifi_connected)
}

// The provider lookup can outlive consent. Recheck the account and policy
// together, without consuming another interval or holding SQLite across HTTP.
pub(super) fn can_push_automatic(
    db: &str,
    operation: &Operation<'_>,
    wifi_connected: bool,
    reviewed: &TrackingLinkedBook,
    chapter: i32,
) -> Result<bool, TrackIssue> {
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| Storage)?;
    let tx = library.connection().transaction().map_err(|_| Storage)?;
    let id = reviewed.book_id;
    if send_book_in(&tx, id)? != *reviewed {
        return Err(Stale);
    }
    // A later chapter can keep the maximum unchanged after marking this
    // particular chapter unread.
    let complete: bool = tx
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM chapters
             WHERE book_id=?1 AND ordinal=?2-1 AND was_read=1)",
            params![id, chapter],
            |row| row.get(0),
        )
        .map_err(|_| Storage)?;
    credentials::require_unlocked(&tx).map_err(|_| Storage)?;
    operation.check(&tx)?;
    let policy = read(&tx).map_err(|_| Storage)?;
    Ok(complete && permits_automatic(&policy, wifi_connected))
}

// Keep the gate separate from visible history. Clearing old entries or a
// burst of manual refreshes cannot accidentally permit a new automatic send.
fn reserve(db: &str, wifi_connected: bool) -> Result<bool, String> {
    let mut library = SqliteLibrary::open(db).map_err(|_| Storage.public())?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| Storage.public())?;
    let policy = read(&tx)?;
    if !permits_automatic(&policy, wifi_connected) {
        return Ok(false);
    }
    let stamp = now();
    let last: Option<u32> = tx
        .query_row(
            "SELECT CAST(value_json AS INTEGER) FROM app_kv WHERE key=?1",
            [LAST],
            |row| row.get(0),
        )
        .optional()
        .map_err(|_| Storage.public())?;
    if last.is_some_and(|t| stamp.saturating_sub(t) < policy.minutes * 60) {
        return Ok(false);
    }
    tx.execute(
        "INSERT INTO app_kv(key,value_type,value_json,updated_at)
         VALUES (?1,'int',?2,unixepoch('subsec'))
         ON CONFLICT(key) DO UPDATE SET value_type='int',value_json=excluded.value_json,
         updated_at=excluded.updated_at",
        params![LAST, stamp.to_string()],
    )
    .map_err(|_| Storage.public())?;
    tx.commit().map_err(|_| Storage.public())?;
    Ok(true)
}

pub(super) fn log(db: &str, automatic: bool, success: bool) {
    // Recording a result must never turn a completed remote write into a
    // retry, including when a local disk is full.
    let _ = update(db, |policy| {
        policy.history.insert(
            0,
            TrackingSyncEvent {
                at_seconds: now(),
                automatic,
                success,
            },
        );
        policy.history.truncate(EVENTS);
        Ok(())
    });
}
