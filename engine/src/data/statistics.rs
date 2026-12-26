//! The latest cumulative checkpoint for a session is its single source of truth.
mod hours;
pub(super) mod pending;
mod reset;
pub use hours::reading_hours;
pub use reset::{apply_reset, review_reset};
use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::statistics::{
    COMPLETION_THRESHOLD, DayTotals, MAX_SESSION_MS, ReadingGoals, ReadingSession, ReadingSnapshot,
    StatisticsRepository, completed_words,
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

pub(super) fn upgrade_local_hour(conn: &Connection) -> Result<(), String> {
    let present = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('reading_sessions')
             WHERE name='local_hour' AND upper(type)='INTEGER' AND [notnull]=0
             AND dflt_value IS NULL)",
            [],
            |row| row.get::<_, bool>(0),
        )
        .map_err(db_error)?;
    if !present {
        conn.execute_batch(
            "ALTER TABLE reading_sessions ADD COLUMN local_hour INTEGER
             CHECK(local_hour IS NULL OR local_hour BETWEEN 0 AND 23);",
        )
        .map_err(db_error)?;
    }
    Ok(())
}

pub fn open(db: &str) -> Result<impl StatisticsRepository + use<>, String> {
    SqliteLibrary::open(db)
}

pub(super) const CONFLICT: &str =
    "This session identifier already belongs to another reading session.";

pub(super) fn goals(conn: &Connection) -> rusqlite::Result<Option<ReadingGoals>> {
    conn.query_row(
        "SELECT daily,weekly,monthly FROM reading_goals WHERE id=1",
        [],
        |r| {
            Ok(ReadingGoals {
                daily_minutes: r.get(0)?,
                weekly_minutes: r.get(1)?,
                monthly_minutes: r.get(2)?,
            })
        },
    )
    .optional()
}

pub(super) fn set_goals(conn: &Connection, goals: &ReadingGoals) -> rusqlite::Result<()> {
    conn.execute(
        "INSERT INTO reading_goals(id,daily,weekly,monthly) VALUES(1,?,?,?)
         ON CONFLICT(id) DO UPDATE SET daily=excluded.daily,
         weekly=excluded.weekly,monthly=excluded.monthly",
        params![
            goals.daily_minutes,
            goals.weekly_minutes,
            goals.monthly_minutes
        ],
    )?;
    Ok(())
}

pub(super) struct SavedSession {
    pub id: String,
    pub book_id: Option<u32>,
    pub key: Vec<u8>,
    pub index: u32,
    pub day: u32,
    pub elapsed: u32,
    pub listening: bool,
    pub words: u32,
    pub terminal: bool,
    pub local_hour: Option<u32>,
}

impl SavedSession {
    fn read(r: &rusqlite::Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            id: r.get(0)?,
            book_id: r.get(1)?,
            key: r.get(2)?,
            index: r.get(3)?,
            day: r.get(4)?,
            elapsed: r.get(5)?,
            listening: r.get(6)?,
            words: r.get(7)?,
            terminal: r.get(8)?,
            // Merge previews also read pre-hour schemas. Updates preserve
            // the stored start hour in SQL and never need to fetch it here.
            local_hour: None,
        })
    }
    pub(super) fn find(conn: &Connection, id: &str) -> rusqlite::Result<Option<Self>> {
        conn.prepare_cached(
            "SELECT session_id,book_id,book_key,ordinal,day,elapsed_ms,listening,words,terminal
         FROM reading_sessions WHERE session_id=?",
        )?
        .query_row([id], Self::read)
        .optional()
    }
    pub(super) fn store(&self, conn: &Connection) -> rusqlite::Result<()> {
        conn.prepare_cached(
            "INSERT INTO reading_sessions(session_id,book_id,book_key,ordinal,day,
                 elapsed_ms,listening,words,terminal,local_hour) VALUES(?,?,?,?,?,?,?,?,?,?)
             ON CONFLICT(session_id) DO UPDATE SET elapsed_ms=excluded.elapsed_ms,
                 words=CASE WHEN words=0 THEN excluded.words ELSE words END,
                 local_hour=coalesce(local_hour,excluded.local_hour),
                 terminal=max(terminal,excluded.terminal)
             WHERE elapsed_ms<excluded.elapsed_ms",
        )?
        .execute(params![
            self.id,
            self.book_id,
            self.key,
            self.index,
            self.day,
            self.elapsed,
            self.listening,
            self.words,
            self.terminal,
            self.local_hour
        ])?;
        Ok(())
    }
}

pub(super) fn day_total(conn: &Connection, day: u32) -> rusqlite::Result<u32> {
    conn.prepare_cached("SELECT coalesce(sum(elapsed_ms),0) FROM reading_sessions WHERE day=?")?
        .query_row([day], |r| r.get(0))
}

/// Use the original reading identity across source replacements. A book
/// removed from the library leaves only opaque keys and numeric activity.
pub(super) fn reading_key(conn: &Connection, id: u32) -> rusqlite::Result<Option<Vec<u8>>> {
    let active = conn
        .prepare_cached("SELECT book_key FROM reading_sessions WHERE book_id=? LIMIT 1")?
        .query_row([id], |r| r.get(0))
        .optional()?;
    if active.is_some() || !super::restore::table_exists(conn, "reading_pending_chapters")? {
        return Ok(active);
    }
    conn.prepare_cached(
        "SELECT s.book_key FROM reading_pending_chapters p
         JOIN reading_sessions s USING(session_id) WHERE p.book_id=? LIMIT 1",
    )?
    .query_row([id], |r| r.get(0))
    .optional()
}

fn delete_sessions(conn: &Connection) -> rusqlite::Result<usize> {
    conn.execute("DELETE FROM reading_sessions", [])
}

impl StatisticsRepository for SqliteLibrary {
    fn checkpoint(&mut self, session: &ReadingSession) -> Result<bool, String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        let previous = SavedSession::find(&tx, &session.session_id).map_err(db_error)?;
        let mut prior = 0;
        if let Some(old) = &previous {
            if old.book_id != Some(session.book_id)
                || old.index != session.index
                || old.day != session.day
                || old.listening != session.listening
            {
                return Err(CONFLICT.into());
            }
            if old.elapsed >= session.elapsed_ms {
                return Ok(false);
            }
            prior = old.elapsed;
        }
        let (digest, total): (Vec<u8>, u32) = tx
            .query_row(
                "SELECT digest,chapter_count FROM books JOIN chapters ON id=book_id
             WHERE id=? AND ordinal=? AND available=1",
                params![session.book_id, session.index],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(db_error)?
            .ok_or("This chapter is unavailable for tracking.")?;
        let key = reading_key(&tx, session.book_id)
            .map_err(db_error)?
            .unwrap_or(digest);
        if day_total(&tx, session.day).map_err(db_error)? + (session.elapsed_ms - prior)
            > MAX_SESSION_MS
        {
            return Err("Recorded time exceeds one local day.".into());
        }
        let mut words = previous.as_ref().map_or(0, |old| old.words);
        if session.progress >= COMPLETION_THRESHOLD && words == 0 {
            let done: bool = tx
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM reading_sessions
                    WHERE book_key=? AND ordinal=? AND day<=? AND words>0
                    AND NOT EXISTS (SELECT 1 FROM reading_pending_chapters p
                        WHERE p.session_id=reading_sessions.session_id))",
                    params![key, session.index, session.day],
                    |r| r.get(0),
                )
                .map_err(db_error)?;
            if !done {
                let body: String = tx
                    .query_row(
                        "SELECT body FROM chapters WHERE book_id=? AND ordinal=?",
                        params![session.book_id, session.index],
                        |r| r.get(0),
                    )
                    .map_err(db_error)?;
                words = completed_words(&body, session.progress);
            }
        }
        let saved = SavedSession {
            id: session.session_id.clone(),
            local_hour: session.local_hour,
            book_id: Some(session.book_id),
            key,
            index: session.index,
            day: session.day,
            elapsed: session.elapsed_ms,
            listening: session.listening,
            words,
            terminal: words > 0 && session.index + 1 == total,
        };
        saved.store(&tx).map_err(db_error)?;
        tx.commit().map_err(db_error)?;
        Ok(true)
    }

    fn snapshot(&mut self, today: u32) -> Result<ReadingSnapshot, String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        let goals = goals(&tx).map_err(db_error)?.unwrap_or_default();
        let month_start = tx
            .query_row(
                "SELECT unixepoch(?1*86400,'unixepoch','start of month')/86400",
                [today],
                |r| r.get(0),
            )
            .map_err(db_error)?;
        let activity = tx
            .prepare(include_str!("statistics/daily.sql"))
            .map_err(db_error)?
            .query_map([today], |r| {
                Ok(DayTotals {
                    day: r.get(0)?,
                    elapsed_ms: u64::from(r.get::<_, u32>(1)?),
                    listening_ms: u64::from(r.get::<_, u32>(2)?),
                    sessions: r.get(3)?,
                    chapters: r.get(4)?,
                    books: r.get(5)?,
                    words: u64::from(r.get::<_, u32>(6)?),
                    longest_session_ms: r.get(7)?,
                    night_owl: r.get(8)?,
                    early_bird: r.get(9)?,
                })
            })
            .map_err(db_error)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(db_error)?;
        let quotes = super::quotes::count_in(&tx)?;
        let currently_reading = tx
            .query_row(
                "SELECT count(*) FROM books WHERE last_read>0 AND chapter+progress<chapter_count",
                [],
                |row| row.get(0),
            )
            .map_err(db_error)?;
        // Session replays, listening and repeated genre labels must not give
        // a single book more than one vote for each genre.
        let favorite_genres = tx
            .prepare(
                "WITH active AS (
                     SELECT DISTINCT book_id FROM reading_sessions
                     WHERE day<=?1 AND book_id IS NOT NULL
                 ), tags(book_id,genres) AS (
                     SELECT a.book_id, CASE
                         WHEN l.book_id IS NOT NULL THEN l.genres_json
                         WHEN octet_length(d.data)<=49152 AND json_valid(d.data)
                         THEN json_extract(d.data,'$.genres') END
                     FROM active a
                     LEFT JOIN linked_books l ON l.book_id=a.book_id
                     LEFT JOIN imported_book_details d ON d.book_id=a.book_id AND l.book_id IS NULL
                 )
                 SELECT min(trim(g.value)) AS label
                 FROM tags t, json_each(CASE WHEN json_valid(t.genres) THEN t.genres END) g
                 WHERE g.type='text' AND length(trim(g.value)) BETWEEN 1 AND 64
                 GROUP BY trim(g.value) COLLATE NOCASE
                 ORDER BY count(DISTINCT t.book_id) DESC, label COLLATE NOCASE
                 LIMIT 8",
            )
            .map_err(db_error)?
            .query_map([today], |row| row.get::<_, String>(0))
            .map_err(db_error)?
            .collect::<rusqlite::Result<Vec<_>>>()
            .map_err(db_error)?;
        tx.commit().map_err(db_error)?;
        Ok(ReadingSnapshot {
            milestones: crate::domain::statistics::ReadingMilestones {
                quotes,
                currently_reading,
                favorite_genres,
                ..Default::default()
            },
            goals,
            month_start,
            activity,
        })
    }

    fn set_goals(&mut self, value: &ReadingGoals) -> Result<(), String> {
        set_goals(self.connection(), value).map_err(db_error)
    }

    fn replace_goals(
        &mut self,
        expected: &ReadingGoals,
        value: &ReadingGoals,
    ) -> Result<bool, String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        if goals(&tx).map_err(db_error)?.unwrap_or_default() != *expected {
            return Ok(false);
        }
        set_goals(&tx, value).map_err(db_error)?;
        tx.commit().map_err(db_error)?;
        Ok(true)
    }

    fn reset_sessions(&mut self) -> Result<(), String> {
        delete_sessions(self.connection()).map_err(db_error)?;
        Ok(())
    }
}
