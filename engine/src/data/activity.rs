use super::sqlite::{SqliteLibrary, db_error, set_flags};
use crate::domain::activity::{Activity, ActivityQuery, ActivityRepository, ActivityScope};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

const UPDATES_AFTER_KEY: &str = "nextreader.updatesAfter.v1";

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

fn updates_after(conn: &Connection) -> Result<f64, String> {
    let raw: Option<String> = conn
        .query_row(
            "SELECT value_json FROM app_kv WHERE key=?1",
            [UPDATES_AFTER_KEY],
            |row| row.get(0),
        )
        .optional()
        .map_err(db_error)?;
    let parsed = raw.and_then(|s| serde_json::from_str::<f64>(&s).ok());
    Ok(parsed.filter(|v| v.is_finite() && *v >= 0.0).unwrap_or(0.0))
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
        let conn = self.connection();
        if query.history {
            match query.scope {
                ActivityScope::All => {
                    let sql = "SELECT book_id,ordinal,title,visited_at,available,was_read FROM chapters
                        WHERE visited_at>0 ORDER BY visited_at DESC,book_id DESC,ordinal DESC LIMIT ?1 OFFSET ?2";
                    conn.prepare(sql)
                        .map_err(db_error)?
                        .query_map([query.limit, query.offset], map_activity)
                        .map_err(db_error)?
                        .collect::<Result<_, _>>()
                        .map_err(db_error)
                }
                ActivityScope::Uncategorized => {
                    let sql = "SELECT c.book_id,c.ordinal,c.title,c.visited_at,c.available,c.was_read FROM chapters c
                        WHERE c.visited_at>0 AND NOT EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id)
                        ORDER BY c.visited_at DESC,c.book_id DESC,c.ordinal DESC LIMIT ?1 OFFSET ?2";
                    conn.prepare(sql)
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
                    let sql = "SELECT c.book_id,c.ordinal,c.title,c.visited_at,c.available,c.was_read FROM chapters c
                        WHERE c.visited_at>0 AND EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id AND m.category_id=?1)
                        ORDER BY c.visited_at DESC,c.book_id DESC,c.ordinal DESC LIMIT ?2 OFFSET ?3";
                    conn.prepare(sql)
                        .map_err(db_error)?
                        .query_map([category_id, query.limit, query.offset], map_activity)
                        .map_err(db_error)?
                        .collect::<Result<_, _>>()
                        .map_err(db_error)
                }
            }
        } else {
            let after = updates_after(conn)?;
            match query.scope {
                ActivityScope::All => {
                    let sql =
                        "SELECT book_id,ordinal,title,added_at,available,was_read FROM chapters
                        WHERE added_at>0 AND added_at>?1
                        ORDER BY added_at DESC,book_id DESC,ordinal DESC LIMIT ?2 OFFSET ?3";
                    conn.prepare(sql)
                        .map_err(db_error)?
                        .query_map(params![after, query.limit, query.offset], map_activity)
                        .map_err(db_error)?
                        .collect::<Result<_, _>>()
                        .map_err(db_error)
                }
                ActivityScope::Uncategorized => {
                    let sql = "SELECT c.book_id,c.ordinal,c.title,c.added_at,c.available,c.was_read FROM chapters c
                        WHERE c.added_at>0 AND c.added_at>?1
                        AND NOT EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id)
                        ORDER BY c.added_at DESC,c.book_id DESC,c.ordinal DESC LIMIT ?2 OFFSET ?3";
                    conn.prepare(sql)
                        .map_err(db_error)?
                        .query_map(params![after, query.limit, query.offset], map_activity)
                        .map_err(db_error)?
                        .collect::<Result<_, _>>()
                        .map_err(db_error)
                }
                ActivityScope::Category => {
                    let category_id = query
                        .category_id
                        .ok_or_else(|| "collection.invalid".to_string())?;
                    let sql = "SELECT c.book_id,c.ordinal,c.title,c.added_at,c.available,c.was_read FROM chapters c
                        WHERE c.added_at>0 AND c.added_at>?1
                        AND EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id AND m.category_id=?2)
                        ORDER BY c.added_at DESC,c.book_id DESC,c.ordinal DESC LIMIT ?3 OFFSET ?4";
                    conn.prepare(sql)
                        .map_err(db_error)?
                        .query_map(
                            params![after, category_id, query.limit, query.offset],
                            map_activity,
                        )
                        .map_err(db_error)?
                        .collect::<Result<_, _>>()
                        .map_err(db_error)
                }
            }
        }
    }
    fn clear_history(&mut self, id: Option<u32>) -> Result<(), String> {
        self.connection().execute("UPDATE chapters SET visited_at=0 WHERE visited_at>0 AND (?1 IS NULL OR book_id=?1)", [id]).map_err(db_error)?;
        Ok(())
    }
    fn clear_updates(&mut self) -> Result<(), String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        let cutoff: f64 = tx
            .query_row(
                "SELECT MAX(unixepoch('subsec'), COALESCE((SELECT MAX(added_at) FROM chapters), 0.0))",
                [],
                |row| row.get(0),
            )
            .map_err(db_error)?;
        let encoded =
            serde_json::to_string(&cutoff).map_err(|_| "collection.invalid".to_string())?;
        tx.execute(
            "INSERT INTO app_kv(key,value_type,value_json,updated_at)
             VALUES(?1,'double',?2,unixepoch('subsec'))
             ON CONFLICT(key) DO UPDATE SET
                 value_type='double',
                 value_json=excluded.value_json,
                 updated_at=excluded.updated_at",
            params![UPDATES_AFTER_KEY, encoded],
        )
        .map_err(db_error)?;
        tx.commit().map_err(db_error)
    }
    fn mark_as_read(&mut self, id: u32, index: u32, value: bool) -> Result<(), String> {
        set_flags(self.connection(), id, index, Some(value), None)
    }
}
