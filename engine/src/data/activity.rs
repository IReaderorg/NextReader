use super::sqlite::{SqliteLibrary, db_error, set_flags};
use crate::domain::activity::{Activity, ActivityQuery, ActivityRepository, ActivityScope};
use rusqlite::{
    Connection, OptionalExtension, TransactionBehavior, params, params_from_iter, types::Value,
};
use std::collections::HashSet;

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

fn normalized_search(raw: Option<&str>) -> Option<String> {
    raw.map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_lowercase)
}

fn append_scope(
    sql: &mut String,
    args: &mut Vec<Value>,
    query: &ActivityQuery,
) -> Result<(), String> {
    match query.scope {
        ActivityScope::All => {}
        ActivityScope::Uncategorized => {
            sql.push_str(" AND NOT EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id)");
        }
        ActivityScope::Category => {
            let category_id = query
                .category_id
                .ok_or_else(|| "collection.invalid".to_string())?;
            sql.push_str(
                " AND EXISTS (SELECT 1 FROM membership m WHERE m.book_id=c.book_id AND m.category_id=?)",
            );
            args.push(Value::from(i64::from(category_id)));
        }
    }
    Ok(())
}

fn query_filtered(
    conn: &Connection,
    sql: &str,
    args: &[Value],
    needle: Option<&str>,
    group_by_novel: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<Activity>, String> {
    let mut stmt = conn.prepare(sql).map_err(db_error)?;
    let mut rows = stmt
        .query(params_from_iter(args.iter()))
        .map_err(db_error)?;
    let mut seen_books = HashSet::new();
    let mut skipped = 0u32;
    let target = limit as usize;
    let mut items = Vec::with_capacity(target.min(64));
    while let Some(row) = rows.next().map_err(db_error)? {
        let activity = map_activity(row).map_err(db_error)?;
        if let Some(q) = needle {
            let book_title: String = row.get(6).map_err(db_error)?;
            if !book_title.to_lowercase().contains(q) && !activity.title.to_lowercase().contains(q)
            {
                continue;
            }
        }
        if group_by_novel && !seen_books.insert(activity.book_id) {
            continue;
        }
        if skipped < offset {
            skipped += 1;
            continue;
        }
        items.push(activity);
        if items.len() == target {
            break;
        }
    }
    Ok(items)
}

impl SqliteLibrary {
    /// A concurrent visit invalidates the batch. Never clear a newer visit,
    /// progress, annotations, download state or chapter read flags.
    pub fn remove_history_selected(
        &mut self,
        entries: &[crate::domain::activity::HistorySelection],
        by_book: bool,
    ) -> Result<(), String> {
        if entries.is_empty() || entries.len() > 5_000 {
            return Err("collection.invalid".into());
        }
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        {
            let sql = if by_book {
                "UPDATE chapters SET visited_at=0
                 WHERE book_id=?1 AND visited_at>0 AND visited_at<=?3
                 AND EXISTS (SELECT 1 FROM chapters WHERE book_id=?1
                             AND ordinal=?2 AND visited_at=?3)"
            } else {
                "UPDATE chapters SET visited_at=0
                 WHERE book_id=?1 AND ordinal=?2 AND visited_at=?3"
            };
            let mut remove = tx.prepare(sql).map_err(db_error)?;
            let mut newer = tx
                .prepare("SELECT EXISTS(SELECT 1 FROM chapters WHERE book_id=? AND visited_at>?)")
                .map_err(db_error)?;
            for item in entries {
                if item.book_id == 0 || !item.time.is_finite() || item.time <= 0.0 {
                    return Err("collection.invalid".into());
                }
                if by_book
                    && newer
                        .query_row(params![item.book_id, item.time], |row| {
                            row.get::<_, bool>(0)
                        })
                        .map_err(db_error)?
                {
                    return Err("history.stale".into());
                }
                if remove
                    .execute(params![item.book_id, item.index, item.time])
                    .map_err(db_error)?
                    == 0
                {
                    return Err("history.stale".into());
                }
            }
        }
        tx.commit().map_err(db_error)
    }
}

impl ActivityRepository for SqliteLibrary {
    fn page(&mut self, history: bool, offset: u32, limit: u32) -> Result<Vec<Activity>, String> {
        self.query(&ActivityQuery {
            history,
            offset,
            limit,
            scope: ActivityScope::All,
            category_id: None,
            search: None,
            group_by_novel: None,
            since: None,
            until: None,
        })
    }
    fn query(&mut self, query: &ActivityQuery) -> Result<Vec<Activity>, String> {
        let conn = self.connection();
        let needle = normalized_search(query.search.as_deref());
        let group_by_novel = query.group_by_novel.unwrap_or(false);
        if query.history {
            if needle.is_none() && !group_by_novel && query.since.is_none() && query.until.is_none()
            {
                return match query.scope {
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
                };
            }
            let mut sql = String::from(
                "SELECT c.book_id,c.ordinal,c.title,c.visited_at,c.available,c.was_read,b.title
                 FROM chapters c JOIN books b ON b.id=c.book_id
                 WHERE c.visited_at>0",
            );
            let mut args = Vec::new();
            if let Some(since) = query.since {
                sql.push_str(" AND c.visited_at>=?");
                args.push(Value::from(since));
            }
            if let Some(until) = query.until {
                sql.push_str(" AND c.visited_at<?");
                args.push(Value::from(until));
            }
            append_scope(&mut sql, &mut args, query)?;
            sql.push_str(" ORDER BY c.visited_at DESC,c.book_id DESC,c.ordinal DESC");
            if needle.is_none() && !group_by_novel {
                sql.push_str(" LIMIT ? OFFSET ?");
                args.push(Value::from(i64::from(query.limit)));
                args.push(Value::from(i64::from(query.offset)));
                return conn
                    .prepare(&sql)
                    .map_err(db_error)?
                    .query_map(params_from_iter(args.iter()), map_activity)
                    .map_err(db_error)?
                    .collect::<Result<_, _>>()
                    .map_err(db_error);
            }
            query_filtered(
                conn,
                &sql,
                &args,
                needle.as_deref(),
                group_by_novel,
                query.offset,
                query.limit,
            )
        } else {
            let after = updates_after(conn)?;
            if needle.is_none() && query.since.is_none() && query.until.is_none() {
                return match query.scope {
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
                };
            }
            let mut sql = String::from(
                "SELECT c.book_id,c.ordinal,c.title,c.added_at,c.available,c.was_read,b.title
                 FROM chapters c JOIN books b ON b.id=c.book_id
                 WHERE c.added_at>0 AND c.added_at>?",
            );
            let mut args = vec![Value::from(after)];
            if let Some(since) = query.since {
                sql.push_str(" AND c.added_at>=?");
                args.push(Value::from(since));
            }
            if let Some(until) = query.until {
                sql.push_str(" AND c.added_at<?");
                args.push(Value::from(until));
            }
            append_scope(&mut sql, &mut args, query)?;
            sql.push_str(" ORDER BY c.added_at DESC,c.book_id DESC,c.ordinal DESC");
            if needle.is_none() {
                sql.push_str(" LIMIT ? OFFSET ?");
                args.push(Value::from(i64::from(query.limit)));
                args.push(Value::from(i64::from(query.offset)));
                return conn
                    .prepare(&sql)
                    .map_err(db_error)?
                    .query_map(params_from_iter(args.iter()), map_activity)
                    .map_err(db_error)?
                    .collect::<Result<_, _>>()
                    .map_err(db_error);
            }
            query_filtered(
                conn,
                &sql,
                &args,
                needle.as_deref(),
                false,
                query.offset,
                query.limit,
            )
        }
    }
    fn clear_history(&mut self, id: Option<u32>) -> Result<(), String> {
        self.connection().execute("UPDATE chapters SET visited_at=0 WHERE visited_at>0 AND (?1 IS NULL OR book_id=?1)", [id]).map_err(db_error)?;
        Ok(())
    }
    fn remove_history_entry(&mut self, id: u32, index: u32) -> Result<(), String> {
        if id == 0 {
            return Err("collection.invalid".into());
        }
        self.connection()
            .execute(
                "UPDATE chapters SET visited_at=0 WHERE book_id=?1 AND ordinal=?2 AND visited_at>0",
                [id, index],
            )
            .map_err(db_error)?;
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
