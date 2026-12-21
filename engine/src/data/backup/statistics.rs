//! Portable statistics share the same transaction, checks and replay rules as live sessions.
use super::{BackupHeader, Entry, Frames, INVALID, LIMIT, MIB, Record, RestoreReport};
use crate::data::{
    restore::{RestoreNotice, RestoreNoticeKind, table_exists},
    sqlite::db_error,
    statistics::{self as store, CONFLICT, SavedSession, pending as chapters},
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
    // v13 only. active_digest names the owner, not a local chapter slot.
    #[prost(bytes = "vec", optional, tag = "10")]
    pending: Option<Vec<u8>>,
    #[prost(uint32, optional, tag = "11")]
    local_hour: Option<u32>,
}
impl Record for BackupSession {
    const MAX_BYTES: usize = 256;
}

// Scope both kinds of evidence once per book. A native linked duplicate
// may know only the current provider of a reconnected legacy edition.
fn identities(entry: &Entry) -> impl Fn(&super::BackupChapter) -> [Option<chapters::Token>; 2] {
    let original = entry
        .book
        .source
        .as_ref()
        .map(|s| super::legacy_digest(s.id, &s.key));
    let active = entry
        .book
        .link
        .as_ref()
        .map(|l| super::linked_digest(&l.source_id, &l.book_url));
    move |chapter| {
        [
            original
                .zip(chapter.source.as_ref())
                .map(|(owner, c)| chapters::token(owner, &c.key)),
            active
                .zip(chapter.link_url.as_deref())
                .map(|(owner, url)| chapters::token(owner, url)),
        ]
    }
}

struct PendingSession {
    record: BackupSession,
    unmatched: bool,
    // Undo can retain a chapter added by a replacement source without
    // either a historical key or a current link. Only an exact replay of
    // an attached visit to this same local book is safe in that case.
    keyless_book: Option<u32>,
}

pub(super) struct Log {
    goals: Option<ReadingGoals>,
    sessions: Vec<PendingSession>,
    pub(super) linked: bool,
    pub(super) legacy: bool,
}

impl Log {
    pub(super) fn has_pending(&self) -> bool {
        self.sessions.iter().any(|s| s.record.pending.is_some())
    }

    /// Only duplicate books can have different ordinals. Resolve them before
    /// consuming the archive or testing a checkpoint against an earlier visit.
    pub(super) fn remap(&mut self, conn: &Connection, books: &[Entry]) -> rusqlite::Result<()> {
        if !(self.linked || self.legacy) || !table_exists(conn, "books")? {
            return Ok(());
        }
        let has_sources = self.legacy && table_exists(conn, "legacy_books")?;
        let mut attached = HashMap::<_, Vec<_>>::new();
        for entry in books {
            if entry.book.link.is_some() || entry.book.source.is_some() {
                attached.insert(entry.book.digest.as_slice(), Vec::new());
            }
        }
        for session in &mut self.sessions {
            if let Some(digest) = session.record.active_digest.as_deref()
                && let Some(group) = attached.get_mut(digest)
            {
                group.push(session);
            }
        }
        for entry in books {
            let book = &entry.book;
            let Some(sessions) = attached.remove(book.digest.as_slice()) else {
                continue;
            };
            if sessions.is_empty() {
                continue;
            }
            let Some(id) = super::existing_book(conn, book, has_sources, true)? else {
                continue;
            };
            // Reconnected IReader books can match by their original identity
            // even though the destination has a different active provider.
            let digest: Vec<u8> = if book.source.is_some() {
                conn.prepare_cached("SELECT digest FROM books WHERE id=?")?
                    .query_row([id], |row| row.get(0))?
            } else {
                book.digest.clone()
            };
            let available = if sessions.iter().any(|s| s.record.pending.is_some()) {
                chapters::index(conn, id)?
            } else {
                HashMap::new()
            };
            let mut mapped = HashMap::new();
            let mut missing = HashMap::new();
            let keys = identities(entry);
            let original_matches = if has_sources
                && book.link.is_some()
                && let Some(source) = &book.source
            {
                conn.prepare_cached(
                    "SELECT EXISTS(SELECT 1 FROM legacy_books
                     WHERE book_id=? AND source_id=? AND book_key=?)",
                )?
                .query_row(rusqlite::params![id, source.id, source.key], |r| {
                    r.get::<_, bool>(0)
                })?
            } else {
                false
            };
            for pending in sessions {
                let session = &mut pending.record;
                let ordinal = if let Some(token) = session.pending.as_deref() {
                    available.get(token).copied()
                } else {
                    match mapped.entry(session.index) {
                        Slot::Occupied(value) => *value.get(),
                        Slot::Vacant(slot) => {
                            let chapter = entry.chapters.get(session.index as usize);
                            let target = match chapter {
                                Some(c) => {
                                    super::matched_ordinal(conn, id, book, c, session.index)?
                                }
                                None => None,
                            };
                            *slot.insert(target)
                        }
                    }
                };
                if let Some(index) = ordinal {
                    session.index = index;
                    session.pending = None;
                } else {
                    pending.unmatched = true;
                    if session.pending.is_none() {
                        let identity = missing.entry(session.index).or_insert_with(|| {
                            let [original, active] =
                                keys(entry.chapters.get(session.index as usize)?);
                            if original_matches {
                                original.or(active)
                            } else {
                                active.or(original)
                            }
                        });
                        session.pending = identity.map(|key| key.to_vec());
                    }
                    if session.pending.is_none() {
                        session.active_digest = None;
                        pending.keyless_book = Some(id);
                        continue;
                    }
                }
                if digest != book.digest {
                    session.active_digest = Some(digest.clone());
                }
            }
        }
        Ok(())
    }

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
            guard.scan(
                conn,
                "reading_pending_chapters",
                "SELECT * FROM reading_pending_chapters ORDER BY session_id",
            )?;
        }
        Ok(())
    }
}

pub(super) fn write(conn: &Connection, out: &mut Frames<impl Write>) -> Result<(), String> {
    let mut stmt = conn
        .prepare(
            "SELECT session_id,book_key,digest,ordinal,day,elapsed_ms,listening,words,terminal,p.identity,s.local_hour
         FROM reading_sessions s LEFT JOIN reading_pending_chapters p USING(session_id)
         LEFT JOIN books b ON b.id=coalesce(s.book_id,p.book_id) ORDER BY session_id",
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
                pending: r.get(9)?,
                local_hour: r.get(10)?,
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
            || s.local_hour.is_some_and(|hour| hour >= 24)
            || s.elapsed < MIN_SESSION_MS
            || s.words > 48 * MIB as u32
            || (s.terminal && s.words == 0)
            || s.active_digest.as_deref().is_some_and(|d| {
                counts
                    .get(d)
                    .is_none_or(|&count| s.pending.is_none() && s.index >= count)
            })
            || s.pending
                .as_ref()
                .is_some_and(|token| token.len() != 32 || s.active_digest.is_none())
        {
            return Err(INVALID.into());
        }
        totals.reserve(None, s.day, s.elapsed, s.words)?;
        sessions.push(PendingSession {
            record: s,
            unmatched: false,
            keyless_book: None,
        });
    }
    let mut keys = HashMap::new();
    let mut ids = HashSet::new();
    let mut unresolved: HashMap<&[u8], HashSet<&[u8]>> = HashMap::new();
    for pending in &sessions {
        let s = &pending.record;
        if let (Some(owner), Some(token)) = (s.active_digest.as_deref(), s.pending.as_deref()) {
            unresolved.entry(owner).or_default().insert(token);
        }
        if !ids.insert(&s.id)
            || s.active_digest.as_ref().is_some_and(|d| {
                keys.insert(d.as_slice(), &s.key)
                    .is_some_and(|key| key != &s.key)
            })
        {
            return Err(INVALID.into());
        }
    }
    // A pending record must reference a keyed owner lacking that exact chapter.
    for entry in books {
        let Some(tokens) = unresolved.get(entry.book.digest.as_slice()) else {
            continue;
        };
        if (entry.book.source.is_none() && entry.book.link.is_none())
            || entry
                .chapters
                .iter()
                .flat_map(identities(entry))
                .flatten()
                .any(|token| tokens.contains(token.as_slice()))
        {
            return Err(INVALID.into());
        }
    }
    let linked = books
        .iter()
        .any(|entry| entry.book.link.is_some() && keys.contains_key(entry.book.digest.as_slice()));
    let legacy = books.iter().any(|entry| {
        entry.book.source.is_some() && keys.contains_key(entry.book.digest.as_slice())
    });
    Ok(Log {
        goals,
        sessions,
        linked,
        legacy,
    })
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
    let supports_pending =
        active && table_exists(conn, "reading_pending_chapters").map_err(db_error)?;
    let mut changed = 0;
    for pending in log.sessions {
        let s = pending.record;
        let mut key = s.key;
        let mut book_id = None;
        let mut pending_owner = None;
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
                if s.pending.is_some() {
                    pending_owner = Some(local.id);
                } else if s.index < local.chapter_count {
                    book_id = Some(local.id);
                }
                if let Some(previous) = &local.key {
                    key.clone_from(previous);
                }
            }
        }
        let mut elapsed = s.elapsed;
        let mut words = s.words;
        let mut insert_pending = s.pending.is_some();
        if active && let Some(old) = SavedSession::find(conn, &s.id).map_err(db_error)? {
            // Only a scoped key on both sides can prove that a detached
            // chapter moved. Never promote anonymous or deleted history.
            let previous = if old.book_id.is_none() && supports_pending {
                chapters::find(conn, &s.id).map_err(db_error)?
            } else {
                None
            };
            let same_pending = match (previous, s.pending.as_ref()) {
                (Some((owner, token)), Some(incoming))
                    if Some(owner) == pending_owner && token.as_slice() == incoming.as_slice() =>
                {
                    true
                }
                (None, None) => false,
                _ => return Err(CONFLICT.into()),
            };
            insert_pending = false;
            let unchanged = pending.keyless_book == old.book_id
                && old.elapsed == s.elapsed
                && old.words == s.words
                && old.terminal == s.terminal;
            if (pending.unmatched && old.book_id.is_some() && !unchanged)
                || old.key != key
                || old.day != s.day
                || (!same_pending && old.index != s.index)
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
            let saved = SavedSession {
                id: s.id,
                book_id,
                key,
                index: s.index,
                day: s.day,
                local_hour: s.local_hour,
                elapsed: s.elapsed,
                listening: s.listening,
                words: s.words,
                terminal: s.terminal,
            };
            saved.store(conn).map_err(db_error)?;
            if insert_pending {
                let owner = pending_owner.ok_or(INVALID)?;
                conn.prepare_cached(
                    "INSERT INTO reading_pending_chapters(session_id,book_id,identity) VALUES(?,?,?)",
                )
                .map_err(db_error)?
                .execute(rusqlite::params![saved.id, owner, s.pending])
                .map_err(db_error)?;
            }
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
