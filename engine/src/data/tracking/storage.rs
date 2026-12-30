//! Small, expiring SQLite reservations serialize changes across processes.
//! An operation performs at most two fifteen-second HTTP calls. No connection
//! is held while a provider or the user is responding.
use super::{Result, snapshot::Snapshot};
use crate::{
    data::{credentials, sqlite::SqliteLibrary},
    domain::tracking::{TrackIssue, Tracker},
};
use TrackIssue::{Busy, Stale, Storage};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::collections::{HashMap, HashSet};
use zeroize::Zeroizing;

fn library(db: &str) -> Result<SqliteLibrary> {
    SqliteLibrary::open(db).map_err(|_| Storage)
}

pub(super) struct Row {
    pub revision: String,
    pub snapshot: Result<Option<Snapshot>>,
    /// The original vault entry is still authoritative until a valid import
    /// or an explicit disconnect. Never replace a damaged ciphertext on retry.
    retry_import: bool,
}

fn read_sealed(conn: &Connection, tracker: Tracker) -> Result<Row> {
    let value = conn
        .query_row(
            "SELECT revision, CASE WHEN sealed IS NULL THEN NULL
                 WHEN typeof(sealed)!='blob' OR length(sealed)>3211264 THEN x'' ELSE sealed END, unreadable
         FROM tracker_accounts WHERE provider=?",
            [tracker.key()],
            |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, Option<Vec<u8>>>(1)?,
                    row.get::<_, bool>(2)?,
                ))
            },
        )
        .optional()
        .map_err(|_| Storage)?;
    let Some((revision, raw, retry_import)) = value else {
        return Ok(Row {
            revision: String::new(),
            snapshot: Ok(None),
            retry_import: false,
        });
    };
    let snapshot = if retry_import {
        Err(Storage)
    } else {
        raw.map(|bytes| {
            let text = credentials::open_tracker(conn, tracker.key(), &revision, &bytes)
                .map_err(|_| Storage)?;
            Snapshot::decode(tracker, &text)
        })
        .transpose()
    };
    Ok(Row {
        revision,
        snapshot,
        retry_import,
    })
}

fn book_ids(state: &Snapshot) -> Result<String> {
    serde_json::to_string(&state.linked_ids().collect::<Vec<_>>()).map_err(|_| Storage)
}

fn missing_books(conn: &Connection, state: &Snapshot) -> Result<HashSet<u32>> {
    if state.linked_ids().next().is_none() {
        return Ok(HashSet::new());
    }
    conn.prepare_cached(
        "SELECT wanted.value FROM json_each(?1) wanted WHERE NOT EXISTS
             (SELECT 1 FROM books WHERE books.id=wanted.value)",
    )
    .map_err(|_| Storage)?
    .query_map([book_ids(state)?], |r| r.get::<_, u32>(0))
    .map_err(|_| Storage)?
    .collect::<rusqlite::Result<HashSet<_>>>()
    .map_err(|_| Storage)
}

// Older sealed snapshots may have been migrated before absent links were
// separated. Persist the first observed absence under the same revision and
// reservation checks as a manifest update. No title or ID guessing on retry.
pub(super) fn read_in(conn: &Connection, tracker: Tracker) -> Result<Row> {
    let mut row = read_sealed(conn, tracker)?;
    let Ok(Some(state)) = &mut row.snapshot else {
        return Ok(row);
    };
    let missing = missing_books(conn, state)?;
    if !missing.is_empty() {
        state.detach(&missing);
        let tx = conn
            .is_autocommit()
            .then(|| conn.unchecked_transaction())
            .transpose()
            .map_err(|_| Storage)?;
        append_manifest(conn, state, &row.revision)?;
        row.revision = revision(conn, tracker)?;
        if let Some(tx) = tx {
            tx.commit().map_err(|_| Storage)?;
        }
    }
    Ok(row)
}

/// The caller owns the transaction covering the entire manifest. A pending
/// interactive operation keeps its reservation and wins over an import.
pub(super) fn append_manifest(conn: &Connection, state: &Snapshot, expected: &str) -> Result<()> {
    if conn.is_autocommit() {
        return Err(Stale);
    }
    let provider = state.provider.key();
    let next: String = conn
        .query_row("SELECT hex(randomblob(16))", [], |row| row.get(0))
        .map_err(|_| Storage)?;
    let raw = state.encode()?;
    let sealed = credentials::seal_tracker(conn, provider, &next, &raw).map_err(|_| Storage)?;
    let changed = conn.execute(
        "UPDATE tracker_accounts SET revision=?2,sealed=?3
         WHERE provider=?1 AND revision=?4 AND unreadable=0 AND sealed IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM tracker_operations WHERE provider=?1 AND deadline>unixepoch())",
        params![provider, next, sealed, expected],
    ).map_err(|_| Storage)?;
    if changed != 1 {
        return Err(Stale);
    }
    let saved = read_sealed(conn, state.provider)?;
    if saved.revision != next || saved.snapshot?.as_ref() != Some(state) {
        return Err(Storage);
    }
    Ok(())
}

// The platform vault may arrive after one or more imports. Remember the last
// eligible original book key once in the profile-only import ledger. SQLite
// assigns strictly greater AUTOINCREMENT IDs to all subsequent additions.
// Neither the archive nor a tracker-supplied number can move this boundary.
const LEGACY_BOOK_KEYS: &str = "tracking.legacyBookKeys.v1";

fn last_legacy_book(conn: &Connection) -> Result<Option<u32>> {
    let mut stmt = conn
        .prepare_cached(
            "SELECT CASE WHEN octet_length(original_key) BETWEEN 1 AND 10 THEN original_key END
         FROM feature_imports WHERE name=?1 LIMIT 2",
        )
        .map_err(|_| Storage)?;
    let mut rows = stmt.query([LEGACY_BOOK_KEYS]).map_err(|_| Storage)?;
    let Some(row) = rows.next().map_err(|_| Storage)? else {
        return Ok(None);
    };
    let key: String = row.get(0).map_err(|_| Storage)?;
    let id: u32 = key.parse().map_err(|_| Storage)?;
    if key != id.to_string() || rows.next().map_err(|_| Storage)?.is_some() {
        return Err(Storage);
    }
    Ok(Some(id))
}

/// Called once per restore that actually allocates books, in the same write
/// transaction. A preview, a duplicate or a rolled-back import owns no IDs.
pub(in crate::data) fn before_book_restore(conn: &Connection) -> Result<(), String> {
    if conn.is_autocommit() {
        return Err("profile.storage".into());
    }
    if last_legacy_book(conn)
        .map_err(|_| "profile.storage")?
        .is_none()
    {
        let last: u32 = conn
            .query_row("SELECT coalesce(max(id),0) FROM books", [], |r| r.get(0))
            .map_err(|_| "profile.storage")?;
        conn.execute(
            "INSERT INTO feature_imports(name,original_key) VALUES(?1,?2)",
            params![LEGACY_BOOK_KEYS, last],
        )
        .map_err(|_| "profile.storage")?;
    }
    for tracker in Tracker::ALL {
        // read_in seals absent bindings as held. A pending vault retry has
        // no ciphertext yet and will instead use the original book limit.
        let row = read_in(conn, tracker).map_err(|err| match err {
            Busy | Stale => "profile.busy",
            _ => "profile.storage",
        })?;
        if !row.retry_import && row.snapshot.is_err() {
            return Err("profile.storage".into());
        }
    }
    Ok(())
}

/// A library archive never exports tracker credentials or their book IDs.
/// An unreadable account cannot prove that all of its links are detached.
pub(in crate::data) fn has_links(conn: &Connection) -> std::result::Result<bool, String> {
    credentials::require_unlocked(conn).map_err(|_| "tracking.storage")?;
    for tracker in Tracker::ALL {
        let account = read_sealed(conn, tracker)
            .and_then(|row| row.snapshot)
            .map_err(TrackIssue::public)?;
        if account.is_some_and(|snapshot| snapshot.count() != 0) {
            return Ok(true);
        }
    }
    Ok(false)
}

pub(super) fn read(db: &str, tracker: Tracker) -> Result<Row> {
    let mut library = library(db)?;
    let conn = library.connection();
    credentials::require_unlocked(conn).map_err(|_| Storage)?;
    read_in(conn, tracker)
}

/// Reuse one connection while projecting each snapshot. A view of the five
/// trackers never needs to hold all five decrypted link lists in memory.
pub(super) fn scan<T>(
    db: &str,
    mut select: impl FnMut(Tracker, Row) -> Option<T>,
) -> Result<Vec<T>> {
    let mut library = library(db)?;
    let conn = library.connection();
    credentials::require_unlocked(conn).map_err(|_| Storage)?;
    let mut results = Vec::with_capacity(Tracker::ALL.len());
    for tracker in Tracker::ALL {
        if let Some(value) = select(tracker, read_in(conn, tracker)?) {
            results.push(value);
        }
    }
    Ok(results)
}

// The legacy vault has only local numbers. Keep the observed editions in
// memory until commit, without putting digests in the private wire format.
type Editions = HashMap<u32, (Vec<u8>, i64)>;

fn editions(conn: &Connection, state: &Snapshot) -> Result<Editions> {
    conn.prepare_cached(
        "SELECT b.id, CASE WHEN octet_length(b.digest)=32 THEN b.digest END, b.link_revision
         FROM json_each(?1) wanted JOIN books b ON b.id=wanted.value",
    )
    .map_err(|_| Storage)?
    .query_map([book_ids(state)?], |row| {
        Ok((row.get(0)?, (row.get(1)?, row.get(2)?)))
    })
    .map_err(|_| Storage)?
    .collect::<rusqlite::Result<Editions>>()
    .map_err(|_| Storage)
}

enum Approval<'a> {
    Automatic(u32, &'a str),
    Import(&'a Editions),
}

pub(super) struct Operation<'a> {
    db: &'a str,
    tracker: Tracker,
    owner: String,
    pub revision: String,
}

impl<'a> Operation<'a> {
    pub fn begin(db: &'a str, tracker: Tracker, expected: Option<&str>) -> Result<(Self, Row)> {
        Self::reserve(db, tracker, expected, None).map(|(op, row, _)| (op, row))
    }

    fn reserve(
        db: &'a str,
        tracker: Tracker,
        expected: Option<&str>,
        incoming: Option<&Snapshot>,
    ) -> Result<(Self, Row, Editions)> {
        let mut library = library(db)?;
        let conn = library.connection();
        credentials::require_unlocked(conn).map_err(|_| Storage)?;
        // Finish any private legacy repair before taking the reservation it
        // must respect. Recheck the observed revision under the write lock.
        let row = read_in(conn, tracker)?;
        let mut observed = match incoming {
            Some(state) if row.revision.is_empty() || row.retry_import => editions(conn, state)?,
            _ => Editions::new(),
        };
        let tx = conn
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| Storage)?;
        // An approved restore can commit between observing editions and
        // reserving the provider. Read the boundary under the writer lock.
        if !observed.is_empty()
            && let Some(last) = last_legacy_book(&tx)?
        {
            observed.retain(|&id, _| id <= last);
        }
        let owner = tx
            .query_row(
                "INSERT INTO tracker_operations(provider,owner,deadline)
             VALUES(?1,hex(randomblob(16)),unixepoch()+60)
             ON CONFLICT(provider) DO UPDATE SET owner=excluded.owner,deadline=excluded.deadline
             WHERE deadline<=unixepoch() OR deadline>unixepoch()+60 RETURNING owner",
                [tracker.key()],
                |row| row.get(0),
            )
            .optional()
            .map_err(|_| Storage)?
            .ok_or(Busy)?;
        credentials::require_unlocked(&tx).map_err(|_| Storage)?;
        let revision = revision(&tx, tracker)?;
        if row.revision != revision || expected.is_some_and(|id| id != revision) {
            return Err(Stale);
        }
        tx.commit().map_err(|_| Storage)?;
        let operation = Self {
            db,
            tracker,
            owner,
            revision,
        };
        Ok((operation, row, observed))
    }

    pub(super) fn check(&self, conn: &Connection) -> Result<()> {
        let active:bool=conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM tracker_operations WHERE provider=?1 AND owner=?2 AND deadline>unixepoch())",
            params![self.tracker.key(),self.owner],|row|row.get(0)).map_err(|_|Storage)?;
        if !active || revision(conn, self.tracker)? != self.revision {
            return Err(Stale);
        }
        Ok(())
    }

    pub fn current(&self) -> Result<()> {
        self.check(library(self.db)?.connection())
    }

    pub fn save(&self, state: Option<&Snapshot>) -> Result<()> {
        self.write(state, false, None).map(drop)
    }

    pub(super) fn save_revision(&self, state: &Snapshot) -> Result<String> {
        self.write(Some(state), false, None)
    }

    pub(super) fn save_reviewed_automatic(
        &self,
        state: &Snapshot,
        book: u32,
        key: &str,
    ) -> Result<()> {
        self.write(Some(state), false, Some(Approval::Automatic(book, key)))
            .map(drop)
    }

    fn write(
        &self,
        state: Option<&Snapshot>,
        unreadable: bool,
        approval: Option<Approval<'_>>,
    ) -> Result<String> {
        let mut library = library(self.db)?;
        let conn = library.connection();
        let next: String = conn
            .query_row("SELECT hex(randomblob(16))", [], |row| row.get(0))
            .map_err(|_| Storage)?;
        let sealed = state
            .map(|s| {
                let raw = s.encode()?;
                credentials::seal_tracker(conn, self.tracker.key(), &next, &raw)
                    .map_err(|_| Storage)
            })
            .transpose()?;
        let tx = conn
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| Storage)?;
        self.check(&tx)?;
        tx.execute(
            "INSERT INTO tracker_accounts(provider,revision,sealed,unreadable) VALUES(?1,?2,?3,?4)
             ON CONFLICT(provider) DO UPDATE SET revision=excluded.revision,sealed=excluded.sealed,unreadable=excluded.unreadable",
            params![self.tracker.key(),next,sealed,unreadable]).map_err(|_|Storage)?;
        let saved = read_sealed(&tx, self.tracker)?;
        if saved.revision != next
            || saved.retry_import != unreadable
            || (!unreadable && saved.snapshot?.as_ref() != state)
        {
            return Err(Storage);
        }
        // The provider reservation does not exclude an edition change or a
        // local progress edit while sealing the account. Bind consent to the
        // book in the same transaction that makes the grant durable.
        if let Some(approval) = approval {
            credentials::require_unlocked(&tx).map_err(|_| Storage)?;
            match approval {
                Approval::Automatic(book, key) => {
                    let current = super::sync::send_book_in(&tx, book)?;
                    if current.review_key.as_deref() != Some(key) {
                        return Err(Stale);
                    }
                }
                Approval::Import(observed) => {
                    if editions(&tx, state.ok_or(Stale)?)? != *observed {
                        return Err(Stale);
                    }
                }
            }
        }
        tx.commit().map_err(|_| Storage)?;
        Ok(next)
    }
}

fn revision(conn: &Connection, tracker: Tracker) -> Result<String> {
    conn.query_row(
        "SELECT revision FROM tracker_accounts WHERE provider=?",
        [tracker.key()],
        |row| row.get(0),
    )
    .optional()
    .map(|value| value.unwrap_or_default())
    .map_err(|_| Storage)
}

impl Drop for Operation<'_> {
    fn drop(&mut self) {
        if let Ok(mut library) = library(self.db) {
            let _ = library.connection().execute(
                "DELETE FROM tracker_operations WHERE provider=?1 AND owner=?2",
                params![self.tracker.key(), self.owner],
            );
        }
    }
}

pub(super) fn import(db: &str, tracker: Tracker, legacy: String) -> Result<bool> {
    let legacy = Zeroizing::new(legacy);
    let incoming = Snapshot::decode_legacy(tracker, &legacy);
    let (operation, row, observed) = Operation::reserve(db, tracker, None, incoming.as_ref().ok())?;
    if !row.revision.is_empty() && !row.retry_import {
        return Ok(match row.snapshot {
            Ok(None) => true,
            Ok(Some(saved)) => incoming.is_ok_and(|value| saved.matches_legacy(value)),
            Err(_) => false,
        });
    }
    let Ok(mut state) = incoming else {
        if !row.retry_import {
            operation.write(None, true, None)?;
        }
        return Ok(false);
    };
    let missing = state
        .linked_ids()
        .filter(|id| !observed.contains_key(id))
        .collect();
    state.detach(&missing);
    operation.write(Some(&state), false, Some(Approval::Import(&observed)))?;
    Ok(true)
}
