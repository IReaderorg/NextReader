use super::sqlite::{SqliteLibrary, changed, db_error};
use crate::domain::activity::{Activity, ActivityRepository};

impl ActivityRepository for SqliteLibrary {
    fn page(&mut self, history: bool, offset: u32, limit: u32) -> Result<Vec<Activity>, String> {
        let when = if history { "visited_at" } else { "added_at" };
        let sql = format!(
            "SELECT book_id,ordinal,title,{when},available,was_read FROM chapters
            WHERE {when}>0 ORDER BY {when} DESC,book_id DESC,ordinal DESC LIMIT ? OFFSET ?"
        );
        self.connection()
            .prepare(&sql)
            .map_err(db_error)?
            .query_map([limit, offset], |row| {
                Ok(Activity {
                    book_id: row.get(0)?,
                    index: row.get(1)?,
                    title: row.get(2)?,
                    time: row.get(3)?,
                    available: row.get(4)?,
                    was_read: row.get(5)?,
                })
            })
            .map_err(db_error)?
            .collect::<Result<_, _>>()
            .map_err(db_error)
    }
    fn clear_history(&mut self, id: Option<u32>) -> Result<(), String> {
        self.connection().execute("UPDATE chapters SET visited_at=0 WHERE visited_at>0 AND (?1 IS NULL OR book_id=?1)", [id]).map_err(db_error)?;
        Ok(())
    }
    fn mark_as_read(&mut self, id: u32, index: u32, value: bool) -> Result<(), String> {
        changed(self.connection().execute(
            "UPDATE chapters SET was_read=? WHERE book_id=? AND ordinal=?",
            rusqlite::params![value, id, index],
        ))
    }
}
