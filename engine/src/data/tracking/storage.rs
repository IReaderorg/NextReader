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

pub(super) fn read_in(conn: &Connection, tracker: Tracker) -> Result<Row> {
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
    let saved = read_in(conn, state.provider)?;
    if saved.revision != next || saved.snapshot?.as_ref() != Some(state) {
        return Err(Storage);
    }
    Ok(())
}

/// A library archive never exports tracker credentials or their book IDs.
/// An unreadable account cannot prove that all of its links are detached.
pub(in crate::data) fn has_links(conn: &Connection) -> std::result::Result<bool, String> {
    credentials::require_unlocked(conn).map_err(|_| "tracking.storage")?;
    for tracker in Tracker::ALL {
        let account = read_in(conn, tracker)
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

pub(super) struct Operation<'a> {
    db: &'a str,
    tracker: Tracker,
    owner: String,
    pub revision: String,
}

impl<'a> Operation<'a> {
    pub fn begin(db: &'a str, tracker: Tracker, expected: Option<&str>) -> Result<(Self, Row)> {
        let mut library = library(db)?;
        let conn = library.connection();
        credentials::require_unlocked(conn).map_err(|_| Storage)?;
        let tx = conn
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| Storage)?;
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
        let revision = revision(&tx, tracker)?;
        if expected.is_some_and(|id| id != revision) {
            return Err(Stale);
        }
        tx.commit().map_err(|_| Storage)?;
        let operation = Self {
            db,
            tracker,
            owner,
            revision,
        };
        let row = read_in(conn, tracker)?;
        if row.revision != operation.revision {
            return Err(Stale);
        }
        Ok((operation, row))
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
        self.write(Some(state), false, Some((book, key))).map(drop)
    }

    fn write(
        &self,
        state: Option<&Snapshot>,
        unreadable: bool,
        automatic: Option<(u32, &str)>,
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
        let saved = read_in(&tx, self.tracker)?;
        if saved.revision != next
            || saved.retry_import != unreadable
            || (!unreadable && saved.snapshot?.as_ref() != state)
        {
            return Err(Storage);
        }
        // The provider reservation does not exclude an edition change or a
        // local progress edit while sealing the account. Bind consent to the
        // book in the same transaction that makes the grant durable.
        if let Some((book, key)) = automatic {
            credentials::require_unlocked(&tx).map_err(|_| Storage)?;
            let current = super::sync::send_book_in(&tx, book)?;
            if current.review_key.as_deref() != Some(key) {
                return Err(Stale);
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
    let (operation, row) = Operation::begin(db, tracker, None)?;
    if !row.revision.is_empty() && !row.retry_import {
        return Ok(match row.snapshot {
            Ok(None) => true,
            Ok(Some(saved)) => Snapshot::decode(tracker, &legacy).is_ok_and(|value| value == saved),
            Err(_) => false,
        });
    }
    let Ok(state) = Snapshot::decode(tracker, &legacy) else {
        if !row.retry_import {
            operation.write(None, true, None)?;
        }
        return Ok(false);
    };
    operation.save(Some(&state))?;
    Ok(true)
}
