use super::{SqliteLibrary, db_error};
use crate::domain::statistics::{ReadingHour, check_day};

/// Each checkpoint belongs to its recorded start hour, even across midnight.
/// A null hour is retained for sessions recorded before local hours were saved.
pub fn reading_hours(db: &str, day: u32) -> Result<Vec<ReadingHour>, String> {
    check_day(day)?;
    let mut library = SqliteLibrary::open_existing(db)?;
    let mut query = library
        .connection()
        .prepare_cached(
            "SELECT local_hour, count(*),
                    sum(CASE WHEN listening THEN 0 ELSE elapsed_ms END),
                    sum(CASE WHEN listening THEN elapsed_ms ELSE 0 END)
             FROM reading_sessions INDEXED BY sessions_by_day
             WHERE day = ?1
             GROUP BY local_hour
             ORDER BY local_hour IS NULL, local_hour",
        )
        .map_err(db_error)?;
    query
        .query_map([day], |row| {
            let local_hour = row.get::<_, Option<u32>>(0)?;
            if local_hour.is_some_and(|hour| hour > 23) {
                return Err(rusqlite::Error::InvalidQuery);
            }
            Ok(ReadingHour {
                local_hour,
                sessions: row.get(1)?,
                reading_ms: row.get(2)?,
                listening_ms: row.get(3)?,
            })
        })
        .map_err(db_error)?
        .collect::<rusqlite::Result<Vec<_>>>()
        .map_err(db_error)
}
