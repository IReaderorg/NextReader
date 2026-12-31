//! The latest cumulative checkpoint for a session is its single source of truth.
mod hours;
pub(super) mod pending;
mod reset;
use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::statistics::{
    COMPLETION_THRESHOLD, CloudReadingTotals, DayTotals, GenreCount, MAX_SESSION_MS, ReadingGoals,
    ReadingSession, ReadingSnapshot, StatisticsRepository, completed_words,
};
pub use hours::reading_hours;
pub use reset::{apply_reset, review_reset};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::collections::BTreeMap;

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

const CLOUD_TOTALS_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS cloud_reading_totals(
    id INTEGER PRIMARY KEY CHECK(id=1),
    total_minutes INTEGER NOT NULL DEFAULT 0,
    chapters INTEGER NOT NULL DEFAULT 0,
    books INTEGER NOT NULL DEFAULT 0,
    streak INTEGER NOT NULL DEFAULT 0,
    longest_streak INTEGER NOT NULL DEFAULT 0,
    level INTEGER NOT NULL DEFAULT 1,
    xp INTEGER NOT NULL DEFAULT 0
)";

fn load_cloud_totals(conn: &Connection) -> CloudReadingTotals {
    if !super::restore::table_exists(conn, "cloud_reading_totals").unwrap_or(false) {
        return CloudReadingTotals::default();
    }
    conn.query_row(
        "SELECT total_minutes,chapters,books,streak,longest_streak,level,xp
         FROM cloud_reading_totals WHERE id=1",
        [],
        |r| {
            let clamp_u32 = |v: i64| v.clamp(0, i64::from(u32::MAX)) as u32;
            Ok(CloudReadingTotals {
                total_minutes: clamp_u32(r.get(0)?),
                chapters: clamp_u32(r.get(1)?),
                books: clamp_u32(r.get(2)?),
                streak: clamp_u32(r.get(3)?),
                longest_streak: clamp_u32(r.get(4)?),
                level: clamp_u32(r.get::<_, i64>(5)?.max(1)),
                xp: r.get::<_, i64>(6)?.max(0),
            })
        },
    )
    .optional()
    .ok()
    .flatten()
    .unwrap_or_default()
}

pub(crate) fn read_cloud_totals(db: &str) -> CloudReadingTotals {
    let Ok(mut library) = SqliteLibrary::open(db) else {
        return CloudReadingTotals::default();
    };
    load_cloud_totals(library.connection())
}

/// Strictly monotonic high-water-mark merge of Supabase / IReader progression
/// totals into local SQLite. Never lowers or resets level, XP, reading time,
/// chapters, books, or streak.
pub(crate) fn merge_cloud_totals(db: &str, incoming: &CloudReadingTotals) -> Result<(), String> {
    if incoming.total_minutes == 0
        && incoming.chapters == 0
        && incoming.books == 0
        && incoming.streak == 0
        && incoming.longest_streak == 0
        && incoming.level <= 1
        && incoming.xp <= 0
    {
        return Ok(());
    }
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    tx.execute_batch(CLOUD_TOTALS_SCHEMA).map_err(db_error)?;
    tx.execute(
        "INSERT INTO cloud_reading_totals(
             id,total_minutes,chapters,books,streak,longest_streak,level,xp
         ) VALUES(1,?1,?2,?3,?4,?5,?6,?7)
         ON CONFLICT(id) DO UPDATE SET
             total_minutes=max(total_minutes,excluded.total_minutes),
             chapters=max(chapters,excluded.chapters),
             books=max(books,excluded.books),
             streak=max(streak,excluded.streak),
             longest_streak=max(longest_streak,excluded.longest_streak),
             level=max(level,excluded.level),
             xp=max(xp,excluded.xp)",
        params![
            i64::from(incoming.total_minutes),
            i64::from(incoming.chapters),
            i64::from(incoming.books),
            i64::from(incoming.streak),
            i64::from(incoming.longest_streak.max(incoming.streak)),
            i64::from(incoming.level.max(1)),
            incoming.xp.max(0),
        ],
    )
    .map_err(db_error)?;
    tx.commit().map_err(db_error)?;
    Ok(())
}

/// Profile and ranking consumers need daily totals without private library details.
pub(crate) fn activity_snapshot(db: &str, today: u32) -> Result<ReadingSnapshot, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let snapshot = activity_in(&tx, today)?;
    tx.commit().map_err(db_error)?;
    Ok(snapshot)
}

fn activity_in(conn: &Connection, today: u32) -> Result<ReadingSnapshot, String> {
    let goals = goals(conn).map_err(db_error)?.unwrap_or_default();
    let month_start = conn
        .query_row(
            "SELECT unixepoch(?1*86400,'unixepoch','start of month')/86400",
            [today],
            |r| r.get(0),
        )
        .map_err(db_error)?;
    let activity = conn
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
    let cloud = load_cloud_totals(conn);
    Ok(ReadingSnapshot {
        milestones: Default::default(),
        goals,
        month_start,
        activity,
        cloud,
    })
}

fn favorite_genre_counts(conn: &Connection) -> Result<Option<Vec<GenreCount>>, String> {
    // Tags come from external metadata. If almost every tag is unique, omit
    // this optional projection rather than returning a partial ranking.
    const MAX_DISTINCT_GENRES: usize = 16_384;
    let imported = super::similar_titles::imported_genres_sql(conn)?;
    let mut query = conn
        .prepare(&format!(
            "SELECT b.id, l.book_id IS NOT NULL,
                    CASE WHEN l.book_id IS NULL THEN {imported}
                         WHEN typeof(l.genres_json)='text' AND octet_length(l.genres_json)<=800000
                         THEN l.genres_json END
             FROM books b LEFT JOIN linked_books l ON l.book_id=b.id
             WHERE b.favorite=1 AND (l.book_id IS NULL OR l.genres_json IS NOT NULL)"
        ))
        .map_err(db_error)?;
    let mut rows = query.query([]).map_err(db_error)?;
    // Each book contributes a single row. Remember its ID to collapse repeated
    // tags without allocating a second set of labels for every book.
    let mut counts = BTreeMap::<String, (u32, GenreCount)>::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        let book: u32 = row.get(0).map_err(db_error)?;
        let Some(raw) = row.get::<_, Option<String>>(2).map_err(db_error)? else {
            continue;
        };
        let genres = if row.get::<_, bool>(1).map_err(db_error)? {
            super::similar_titles::decode(Some(raw)).ok().flatten()
        } else {
            super::local::details::legacy_genres(&raw).ok()
        };
        let Some(genres) = genres else { continue };
        for value in genres {
            let label = value.trim();
            if label.is_empty() || label.chars().any(char::is_control) {
                continue;
            }
            let (last, count) = counts.entry(label.to_lowercase()).or_insert_with(|| {
                (
                    book,
                    GenreCount {
                        genre: label.to_owned(),
                        book_count: 0,
                    },
                )
            });
            if count.book_count == 0 || *last != book {
                count.book_count += 1;
                *last = book;
            }
            if label < count.genre.as_str() {
                count.genre = label.to_owned();
            }
            if counts.len() > MAX_DISTINCT_GENRES {
                return Ok(None);
            }
        }
    }
    // Equal totals retain the map's case-insensitive alphabetical order.
    let mut top = Vec::with_capacity(6);
    for (_, count) in counts.into_values() {
        let at = top.partition_point(|item: &GenreCount| item.book_count >= count.book_count);
        if at < 5 {
            top.insert(at, count);
            top.truncate(5);
        }
    }
    Ok(Some(top))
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
        let mut snapshot = activity_in(&tx, today)?;
        snapshot.milestones.quotes = super::quotes::count_in(&tx)?;
        snapshot.milestones.currently_reading = tx
            .query_row(
                "SELECT count(*) FROM books WHERE last_read>0 AND chapter+progress<chapter_count",
                [],
                |row| row.get(0),
            )
            .map_err(db_error)?;
        // Keep the original reading-activity list for clients without library counts.
        snapshot.milestones.favorite_genres = tx
            .prepare(
                "WITH active AS (
                     SELECT DISTINCT book_id FROM reading_sessions
                     WHERE day<=?1 AND book_id IS NOT NULL
                 ), tags(book_id,genres) AS (
                     SELECT a.book_id, CASE
                         WHEN l.book_id IS NOT NULL THEN CASE
                             WHEN octet_length(l.genres_json)<=800000 THEN l.genres_json END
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
        snapshot.milestones.favorite_genre_counts = favorite_genre_counts(&tx)?;
        tx.commit().map_err(db_error)?;
        Ok(snapshot)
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
