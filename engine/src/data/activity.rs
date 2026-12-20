use super::sqlite::{SqliteLibrary, db_error, set_flags};
use crate::domain::activity::{Activity, ActivityQuery, ActivityRepository, ActivityScope};

fn map_activity(row: &rusqlite::Row<'_>) -> rusqlite::Result<Activity> {
    Ok(Activity {
        book_id: row.get(0)?,
        index: row.get(1)?,
        title: row.get(2)?,
        time: row.get(3)?,
        available: row.get(4)?,
        was_read: row.get(5)?,
    })
}

impl ActivityRepository for SqliteLibrary {
    fn page(&mut self, history: bool, offset: u32, limit: u32) -> Result<Vec<Activity>, String> {
        self.query(&ActivityQuery {
            history,
            offset,
            limit,
            scope: ActivityScope::All,
            category_id: None,
        })
    }
    fn query(&mut self, query: &ActivityQuery) -> Result<Vec<Activity>, String> {
        let when = if query.history {
            "visited_at"
        } else {
            "added_at"
        };
        let conn = self.connection();
        match query.scope {
            ActivityScope::All => {
                let sql = format!(
                    "SELECT book_id,ordinal,title,{when},available,was_read FROM chapters
                    WHERE {when}>0 ORDER BY {when} DESC,book_id DESC,ordinal DESC LIMIT ?1 OFFSET ?2"
                );
                conn.prepare(&sql)
                    .map_err(db_error)?
                    .query_map([query.limit, query.offset], map_activity)
                    .map_err(db_error)?
                    .collect::<Result<_, _>>()
                    .map_err(db_error)
            }
            ActivityScope::Uncategorized => {
                let sql = format!(
                    "SELECT c.book_id,c.ordinal,c.title,c.{when},c.available,c.was_read FROM chapters c
                    WHERE c.{when}>0 AND NOT EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id)
                    ORDER BY c.{when} DESC,c.book_id DESC,c.ordinal DESC LIMIT ?1 OFFSET ?2"
                );
                conn.prepare(&sql)
                    .map_err(db_error)?
                    .query_map([query.limit, query.offset], map_activity)
                    .map_err(db_error)?
                    .collect::<Result<_, _>>()
                    .map_err(db_error)
            }
            ActivityScope::Category => {
                let category_id = query
                    .category_id
                    .ok_or_else(|| "collection.invalid".to_string())?;
                let sql = format!(
                    "SELECT c.book_id,c.ordinal,c.title,c.{when},c.available,c.was_read FROM chapters c
                    WHERE c.{when}>0 AND EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id AND m.category_id=?1)
                    ORDER BY c.{when} DESC,c.book_id DESC,c.ordinal DESC LIMIT ?2 OFFSET ?3"
                );
                conn.prepare(&sql)
                    .map_err(db_error)?
                    .query_map([category_id, query.limit, query.offset], map_activity)
                    .map_err(db_error)?
                    .collect::<Result<_, _>>()
                    .map_err(db_error)
            }
        }
    }
    fn clear_history(&mut self, id: Option<u32>) -> Result<(), String> {
        self.connection().execute("UPDATE chapters SET visited_at=0 WHERE visited_at>0 AND (?1 IS NULL OR book_id=?1)", [id]).map_err(db_error)?;
        Ok(())
    }
    fn mark_as_read(&mut self, id: u32, index: u32, value: bool) -> Result<(), String> {
        set_flags(self.connection(), id, index, Some(value), None)
    }
}
