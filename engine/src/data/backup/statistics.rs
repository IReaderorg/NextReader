//! Portable statistics share the same transaction, checks and replay rules as live sessions.
use super::{BackupHeader, Entry, Frames, INVALID, LIMIT, MIB, Record, RestoreReport};
use crate::data::{
    restore::{RestoreNotice, RestoreNoticeKind, table_exists},
    sqlite::db_error,
    statistics::{self as store, CONFLICT, SavedSession},
};
use crate::domain::statistics::{
    MAX_SESSION_MS, MIN_SESSION_MS, ReadingGoals, validate_goals, validate_session,
};
use prost::Message;
use rusqlite::{Connection, OptionalExtension};
use std::{
    collections::{HashMap, HashSet, hash_map::Entry as Slot},
    io::{Read, Write},
};

pub(super) const MAX_SESSIONS: u32 = 250_000;

#[derive(Message)]
pub(super) struct BackupGoals {
    #[prost(uint32, tag = "1")]
    daily: u32,
    #[prost(uint32, tag = "2")]
    weekly: u32,
    #[prost(uint32, tag = "3")]
    monthly: u32,
}
impl From<ReadingGoals> for BackupGoals {
    fn from(value: ReadingGoals) -> Self {
        Self {
            daily: value.daily_minutes,
            weekly: value.weekly_minutes,
            monthly: value.monthly_minutes,
        }
    }
}

#[derive(Message)]
struct BackupSession {
    #[prost(string, tag = "1")]
    id: String,
    #[prost(bytes = "vec", tag = "2")]
    key: Vec<u8>,
    #[prost(bytes = "vec", optional, tag = "3")]
    active_digest: Option<Vec<u8>>,
    #[prost(uint32, tag = "4")]
    index: u32,
    #[prost(uint32, tag = "5")]
    day: u32,
    #[prost(uint32, tag = "6")]
    elapsed: u32,
    #[prost(bool, tag = "7")]
    listening: bool,
    #[prost(uint32, tag = "8")]
    words: u32,
    #[prost(bool, tag = "9")]
    terminal: bool,
}
impl Record for BackupSession {
    const MAX_BYTES: usize = 256;
}

pub(super) struct Log {
    goals: Option<ReadingGoals>,
    sessions: Vec<BackupSession>,
}

impl Log {
    pub(super) fn bind(
        &self,
        conn: &Connection,
        guard: &mut crate::data::restore::Guard,
    ) -> Result<(), String> {
        if self.goals.is_some() {
            guard.scan(
                conn,
                "reading_goals",
                "SELECT * FROM reading_goals ORDER BY id",
            )?;
        }
        if !self.sessions.is_empty() {
            guard.scan(
                conn,
                "reading_sessions",
                "SELECT * FROM reading_sessions ORDER BY session_id",
            )?;
        }
        Ok(())
    }
}

pub(super) fn write(conn: &Connection, out: &mut Frames<impl Write>) -> Result<(), String> {
    let mut stmt = conn
        .prepare(
            "SELECT session_id,book_key,digest,ordinal,day,elapsed_ms,listening,words,terminal
         FROM reading_sessions s LEFT JOIN books b ON b.id=s.book_id ORDER BY session_id",
        )
        .map_err(db_error)?;
    let rows = stmt
        .query_map([], |r| {
            Ok(BackupSession {
                id: r.get(0)?,
                key: r.get(1)?,
                active_digest: r.get(2)?,
                index: r.get(3)?,
                day: r.get(4)?,
                elapsed: r.get(5)?,
                listening: r.get(6)?,
                words: r.get(7)?,
                terminal: r.get(8)?,
            })
        })
        .map_err(db_error)?;
    for row in rows {
        out.put(&row.map_err(db_error)?)?;
    }
    Ok(())
}

#[derive(Default)]
struct Totals {
    days: HashMap<u32, u32>,
    elapsed: i64,
    words: u32,
}

impl Totals {
    fn reserve(
        &mut self,
        conn: Option<&Connection>,
        day: u32,
        elapsed: u32,
        words: u32,
    ) -> Result<(), String> {
        let daily = match self.days.entry(day) {
            Slot::Occupied(entry) => entry.into_mut(),
            Slot::Vacant(entry) => entry.insert(match conn {
                Some(db) => store::day_total(db, day).map_err(db_error)?,
                None => 0,
            }),
        };
        *daily = daily
            .checked_add(elapsed)
            .filter(|value| *value <= MAX_SESSION_MS)
            .ok_or("Recorded time exceeds one local day.")?;
        self.elapsed += i64::from(elapsed);
        if self.elapsed / 1000 > i64::from(u32::MAX) {
            return Err(LIMIT.into());
        }
        self.words = self.words.checked_add(words).ok_or(LIMIT)?;
        Ok(())
    }
}

pub(super) fn read(
    frames: &mut Frames<impl Read>,
    header: BackupHeader,
    books: &[Entry],
) -> Result<Log, String> {
    let goals = header.goals.map(|g| ReadingGoals {
        daily_minutes: g.daily,
        weekly_minutes: g.weekly,
        monthly_minutes: g.monthly,
    });
    if let Some(g) = &goals {
        validate_goals(g)?;
    }
    let mut sessions = Vec::new();
    let counts: HashMap<_, _> = books
        .iter()
        .map(|e| (e.book.digest.as_slice(), e.book.count))
        .collect();
    let mut totals = Totals::default();
    for _ in 0..header.sessions {
        let s: BackupSession = frames.get()?;
        validate_session(&s.id, s.index, s.day, s.elapsed)?;
        if s.key.len() != 32
            || s.elapsed < MIN_SESSION_MS
            || s.words > 48 * MIB as u32
            || (s.terminal && s.words == 0)
            || s.active_digest
                .as_ref()
                .is_some_and(|d| s.index >= counts.get(d.as_slice()).copied().unwrap_or(0))
        {
            return Err(INVALID.into());
        }
        totals.reserve(None, s.day, s.elapsed, s.words)?;
        sessions.push(s);
    }
    let mut keys = HashMap::new();
    let mut ids = HashSet::new();
    for s in &sessions {
        if !ids.insert(&s.id)
            || s.active_digest
                .as_ref()
                .is_some_and(|d| keys.insert(d, &s.key).is_some_and(|key| key != &s.key))
        {
            return Err(INVALID.into());
        }
    }
    Ok(Log { goals, sessions })
}

struct Attachment {
    id: u32,
    chapter_count: u32,
    key: Option<Vec<u8>>,
}
fn attachment(conn: &Connection, digest: &[u8]) -> rusqlite::Result<Option<Attachment>> {
    let book = conn
        .prepare_cached("SELECT id,chapter_count FROM books WHERE digest=?")?
        .query_row([digest], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?;
    book.map(|(id, chapter_count)| {
        Ok(Attachment {
            id,
            chapter_count,
            key: store::reading_key(conn, id)?,
        })
    })
    .transpose()
}

// A preview may be reading a pre-v7 library or an empty, in-memory database.
pub(super) fn merge(
    conn: &Connection,
    log: Log,
    apply: bool,
    report: &mut RestoreReport,
) -> Result<(), String> {
    let active = table_exists(conn, "reading_sessions").map_err(db_error)?;
    if let Some(goals) = log.goals {
        if active && store::goals(conn).map_err(db_error)?.is_some() {
            report
                .warnings
                .push(RestoreNotice::new(RestoreNoticeKind::KeepGoals, 0));
        } else {
            report
                .warnings
                .push(RestoreNotice::new(RestoreNoticeKind::ImportGoals, 0));
            if apply {
                store::set_goals(conn, &goals).map_err(db_error)?;
            }
        }
    }
    if log.sessions.is_empty() {
        return Ok(());
    }
    let mut totals = if active {
        conn.query_row(
            "SELECT coalesce(sum(elapsed_ms),0), coalesce(sum(words),0) FROM reading_sessions",
            [],
            |r| {
                Ok(Totals {
                    elapsed: r.get(0)?,
                    words: r.get(1)?,
                    days: HashMap::new(),
                })
            },
        )
        .map_err(db_error)?
    } else {
        Totals::default()
    };
    let mut attachments = HashMap::new();
    let mut changed = 0;
    for s in log.sessions {
        let mut key = s.key;
        let mut book_id = None;
        if active && let Some(digest) = s.active_digest {
            let local = match attachments.entry(digest) {
                Slot::Occupied(entry) => entry.into_mut(),
                Slot::Vacant(entry) => {
                    let book = attachment(conn, entry.key()).map_err(db_error)?;
                    entry.insert(book)
                }
            };
            if let Some(local) = local {
                // A duplicate on the device can have an older table of contents.
                // Retain time without attaching it to a nonexistent local chapter.
                if s.index < local.chapter_count {
                    book_id = Some(local.id);
                }
                if let Some(previous) = &local.key {
                    key.clone_from(previous);
                }
            }
        }
        let mut elapsed = s.elapsed;
        let mut words = s.words;
        if active && let Some(old) = SavedSession::find(conn, &s.id).map_err(db_error)? {
            if old.key != key
                || old.day != s.day
                || old.index != s.index
                || old.listening != s.listening
            {
                return Err(CONFLICT.into());
            }
            if old.elapsed >= s.elapsed {
                continue;
            }
            elapsed -= old.elapsed;
            if old.words > 0 {
                words = 0;
            }
        }
        totals.reserve(active.then_some(conn), s.day, elapsed, words)?;
        changed += 1;
        if apply {
            SavedSession {
                id: s.id,
                book_id,
                key,
                index: s.index,
                day: s.day,
                elapsed: s.elapsed,
                listening: s.listening,
                words: s.words,
                terminal: s.terminal,
            }
            .store(conn)
            .map_err(db_error)?;
        }
    }
    if changed > 0 {
        report.warnings.push(RestoreNotice::new(
            RestoreNoticeKind::ReadingSessions,
            changed,
        ));
    }
    Ok(())
}
