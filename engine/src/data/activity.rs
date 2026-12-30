use super::sqlite::{SqliteLibrary, db_error, set_flags};
use crate::domain::activity::{Activity, ActivityQuery, ActivityRepository, ActivityScope};
use crate::domain::activity::{ActivityClearPreview, ReviewedUpdate};
use rusqlite::{
    Connection, OptionalExtension, TransactionBehavior, params, params_from_iter, types::Value,
};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};

const UPDATES_AFTER_KEY: &str = "omnira.updatesAfter.v1";
const UNDISMISSED_UPDATE: &str = "NOT EXISTS (
    SELECT 1 FROM dismissed_updates d
    WHERE d.book_id=c.book_id AND d.ordinal=c.ordinal AND d.added_at=c.added_at
)";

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
    // Without a search, grouped history streams just the indexed keys. Fetch
    // details for the chosen page while that same SQLite snapshot is active.
    let mut visit = if group_by_novel && needle.is_none() {
        Some(
            conn.prepare_cached(
                "SELECT book_id,ordinal,title,visited_at,available,was_read
             FROM chapters WHERE book_id=?1 AND ordinal=?2",
            )
            .map_err(db_error)?,
        )
    } else {
        None
    };
    let mut seen_books = HashSet::new();
    // In a long history, the same book title can occur thousands of times.
    // Cache the result of the comparison, never a copy of the title.
    let mut matches = HashMap::<u32, bool>::new();
    let mut folded = String::new();
    let mut skipped = 0u32;
    let target = limit as usize;
    let mut items = Vec::with_capacity(target.min(64));
    while let Some(row) = rows.next().map_err(db_error)? {
        let book_id: u32 = row.get(0).map_err(db_error)?;
        if group_by_novel && seen_books.contains(&book_id) {
            continue;
        }
        if let Some(q) = needle {
            let mut contains = |column: usize| -> Result<bool, String> {
                let text = row
                    .get_ref(column)
                    .map_err(db_error)?
                    .as_str()
                    .map_err(|_| "collection.invalid")?;
                // Reuse a bounded buffer for the common ASCII case. Keep
                // Rust's full string lowercase rules for Unicode titles.
                if text.len() <= 4096 && text.is_ascii() {
                    if text.len() < q.len() || !q.is_ascii() {
                        return Ok(false);
                    }
                    folded.clear();
                    folded.push_str(text);
                    folded.make_ascii_lowercase();
                    Ok(folded.contains(q))
                } else {
                    Ok(text.to_lowercase().contains(q))
                }
            };
            let book_matches = if let Some(hit) = matches.get(&book_id) {
                *hit
            } else {
                let hit = contains(6)?;
                if matches.len() < 4096 {
                    matches.insert(book_id, hit);
                }
                hit
            };
            if !book_matches && !contains(2)? {
                continue;
            }
        }
        // Group only after a chapter or book matches the search.
        if group_by_novel {
            seen_books.insert(book_id);
        }
        if skipped < offset {
            skipped += 1;
            continue;
        }
        items.push(if let Some(visit) = &mut visit {
            let ordinal: u32 = row.get(1).map_err(db_error)?;
            visit
                .query_row([book_id, ordinal], map_activity)
                .map_err(db_error)?
        } else {
            map_activity(row).map_err(db_error)?
        });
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

impl SqliteLibrary {
    /// Fetch one extra event to determine whether there is another page.
    /// The extra event and duplicate books never cross the app boundary.
    pub(crate) fn activity_window(
        db: &str,
        query: ActivityQuery,
    ) -> Result<crate::domain::activity::ActivityWindow, String> {
        crate::domain::activity::validate_activity_query(&query)?;
        let limit = query.limit as usize;
        let mut library = Self::open(db)?;
        let tx = library.connection().transaction().map_err(db_error)?;
        let mut events = read_activity(
            &tx,
            &ActivityQuery {
                limit: query.limit + 1,
                ..query
            },
        )?;
        let has_next_page = events.len() > limit;
        events.truncate(limit);
        let mut seen = HashSet::with_capacity(events.len());
        let ids: Vec<_> = events
            .iter()
            .map(|event| event.book_id)
            .filter(|&id| seen.insert(id))
            .collect();
        let books = super::shelf_query::hydrate(&tx, &ids, Some(db))?;
        let updates = if query.history {
            Vec::new()
        } else {
            let keys: Vec<_> = events
                .iter()
                .map(|event| (event.book_id, event.index))
                .collect();
            reviewed_updates(&tx, &keys)?
        };
        tx.commit().map_err(db_error)?;
        Ok(crate::domain::activity::ActivityWindow {
            events,
            books,
            has_next_page,
            updates,
        })
    }
}

/// One bounded lookup per group, independent of how many books it spans.
/// Tokens bind each displayed update to the edition and both flags. The
/// chapter body and source locator stay inside the engine.
pub(super) fn reviewed_updates(
    conn: &Connection,
    keys: &[(u32, u32)],
) -> Result<Vec<ReviewedUpdate>, String> {
    let after = updates_after(conn)?;
    let mut result = HashMap::with_capacity(keys.len());
    for window in keys.chunks(250) {
        let pairs = std::iter::repeat_n("(?,?)", window.len())
            .collect::<Vec<_>>()
            .join(",");
        let sql = format!(
            "WITH selected(book_id,ordinal) AS (VALUES {pairs})
             SELECT c.book_id,c.ordinal,b.digest,b.link_revision,c.title,c.added_at,
                    c.was_read,c.bookmarked
             FROM selected s JOIN chapters c ON s.book_id=c.book_id AND s.ordinal=c.ordinal
             JOIN books b ON b.id=s.book_id
             WHERE {UNDISMISSED_UPDATE}"
        );
        let mut statement = conn.prepare_cached(&sql).map_err(db_error)?;
        let mut rows = statement
            .query(params_from_iter(
                window.iter().flat_map(|&(id, index)| [id, index]),
            ))
            .map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let book_id: u32 = row.get(0).map_err(db_error)?;
            let index: u32 = row.get(1).map_err(db_error)?;
            let digest: Vec<u8> = row.get(2).map_err(db_error)?;
            let revision: i64 = row.get(3).map_err(db_error)?;
            let title: String = row.get(4).map_err(db_error)?;
            let time: f64 = row.get(5).map_err(db_error)?;
            let read: bool = row.get(6).map_err(db_error)?;
            let bookmarked: bool = row.get(7).map_err(db_error)?;
            if !time.is_finite() || time <= after {
                return Err("updates.stale".into());
            }
            let mut stamp = Sha256::new();
            stamp.update(b"updates.v1");
            stamp.update(book_id.to_le_bytes());
            stamp.update(index.to_le_bytes());
            stamp.update(digest);
            stamp.update(revision.to_le_bytes());
            stamp.update(time.to_le_bytes());
            stamp.update([u8::from(read), u8::from(bookmarked)]);
            stamp.update(title.as_bytes());
            result.insert(
                (book_id, index),
                ReviewedUpdate {
                    book_id,
                    index,
                    revision: crate::domain::hex_digest(&stamp.finalize()),
                    bookmarked,
                },
            );
        }
    }
    keys.iter()
        .map(|key| result.remove(key).ok_or_else(|| "updates.stale".into()))
        .collect()
}

impl SqliteLibrary {
    pub(crate) fn change_reviewed_updates(
        &mut self,
        entries: &[ReviewedUpdate],
        read: Option<bool>,
        bookmarked: Option<bool>,
    ) -> Result<(), String> {
        if read.is_some() == bookmarked.is_some() {
            return Err("collection.invalid".into());
        }
        self.apply_reviewed_updates(entries, |tx, keys| {
            for &(book, index) in keys {
                set_flags(tx, book, index, read, bookmarked)?;
            }
            Ok(())
        })
    }

    /// Hide only the reviewed addition. A later addition at the same ordinal
    /// remains visible without changing the chapter's date fetched.
    pub(crate) fn dismiss_reviewed_updates(
        &mut self,
        entries: &[ReviewedUpdate],
    ) -> Result<(), String> {
        self.apply_reviewed_updates(entries, |tx, keys| {
            let mut dismiss = tx
                .prepare(
                    "INSERT INTO dismissed_updates(book_id,ordinal,added_at)
                     SELECT book_id,ordinal,added_at FROM chapters WHERE book_id=?1 AND ordinal=?2
                     ON CONFLICT(book_id,ordinal) DO UPDATE SET added_at=excluded.added_at",
                )
                .map_err(db_error)?;
            for &(book, index) in keys {
                if dismiss.execute([book, index]).map_err(db_error)? != 1 {
                    return Err("updates.stale".into());
                }
            }
            Ok(())
        })
    }

    fn apply_reviewed_updates(
        &mut self,
        entries: &[ReviewedUpdate],
        apply: impl FnOnce(&Connection, &[(u32, u32)]) -> Result<(), String>,
    ) -> Result<(), String> {
        if entries.is_empty() || entries.len() > 5_000 {
            return Err("collection.invalid".into());
        }
        let mut seen = HashSet::with_capacity(entries.len());
        let mut keys = Vec::with_capacity(entries.len());
        for entry in entries {
            let key = (entry.book_id, entry.index);
            if entry.book_id == 0 || entry.revision.len() != 64 || !seen.insert(key) {
                return Err("collection.invalid".into());
            }
            keys.push(key);
        }
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        if reviewed_updates(&tx, &keys)?.as_slice() != entries {
            return Err("updates.stale".into());
        }
        apply(&tx, &keys)?;
        tx.commit().map_err(db_error)
    }
}

fn read_activity(conn: &Connection, query: &ActivityQuery) -> Result<Vec<Activity>, String> {
    let needle = normalized_search(query.search.as_deref());
    let group_by_novel = query.group_by_novel.unwrap_or(false);
    if query.history {
        if needle.is_none() && !group_by_novel && query.since.is_none() && query.until.is_none() {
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
        let mut sql = String::from("SELECT c.book_id,c.ordinal");
        if needle.is_some() || !group_by_novel {
            sql.push_str(",c.title,c.visited_at,c.available,c.was_read");
        }
        if needle.is_some() {
            sql.push_str(",b.title");
        }
        sql.push_str(" FROM chapters c JOIN books b ON b.id=c.book_id WHERE c.visited_at>0");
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
        let mut sql =
            String::from("SELECT c.book_id,c.ordinal,c.title,c.added_at,c.available,c.was_read");
        if needle.is_some() {
            sql.push_str(",b.title FROM chapters c JOIN books b ON b.id=c.book_id");
        } else {
            sql.push_str(" FROM chapters c");
        }
        sql.push_str(" WHERE c.added_at>0 AND c.added_at>? AND ");
        sql.push_str(UNDISMISSED_UPDATE);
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

/// Stream the keys and timestamps in feed order. A count or a latest time
/// alone cannot identify edits to older rows during the confirmation dialog.
fn activity_clear_scope(conn: &Connection, history: bool) -> Result<ActivityClearPreview, String> {
    let (after, sql) = if history {
        (
            0.0,
            String::from(
                "SELECT book_id,ordinal,visited_at FROM chapters
               WHERE visited_at>?1 ORDER BY visited_at DESC,book_id DESC,ordinal DESC",
            ),
        )
    } else {
        (
            updates_after(conn)?,
            format!(
                "SELECT c.book_id,c.ordinal,c.added_at FROM chapters c
             WHERE c.added_at>0 AND c.added_at>?1 AND {UNDISMISSED_UPDATE}
             ORDER BY c.added_at DESC,c.book_id DESC,c.ordinal DESC"
            ),
        )
    };
    let mut statement = conn.prepare(&sql).map_err(db_error)?;
    let mut rows = statement.query([after]).map_err(db_error)?;
    let mut hash = Sha256::new();
    hash.update(b"omnira.activity.clear.v1");
    hash.update([u8::from(history)]);
    hash.update(after.to_bits().to_le_bytes());
    let mut count = 0u32;
    while let Some(row) = rows.next().map_err(db_error)? {
        let book: u32 = row.get(0).map_err(db_error)?;
        let chapter: u32 = row.get(1).map_err(db_error)?;
        let time: f64 = row.get(2).map_err(db_error)?;
        if !time.is_finite() {
            return Err("collection.invalid".into());
        }
        hash.update(book.to_le_bytes());
        hash.update(chapter.to_le_bytes());
        hash.update(time.to_bits().to_le_bytes());
        count = count.checked_add(1).ok_or("collection.invalid")?;
    }
    if history {
        // A saved work has a separate ID namespace from a book. Include the
        // position revision too: two checkpoints can share a millisecond.
        let mut statement = conn
            .prepare(
                "SELECT a.book_id,a.updated_ms,a.episode,
                        coalesce(v.revision,(SELECT max(p.revision)
                          FROM media_illustrated_positions p
                          WHERE p.book_id=a.book_id AND p.slot=''),0)
                 FROM saved_media_activity a
                 LEFT JOIN media_positions v ON v.episode=a.episode
                 WHERE a.updated_ms>0 ORDER BY a.updated_ms DESC,a.book_id DESC",
            )
            .map_err(db_error)?;
        let mut rows = statement.query([]).map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let id: u32 = row.get(0).map_err(db_error)?;
            let visit: i64 = row.get(1).map_err(db_error)?;
            let episode: Option<String> = row.get(2).map_err(db_error)?;
            let revision: u32 = row.get(3).map_err(db_error)?;
            hash.update(b"saved-media");
            hash.update(id.to_le_bytes());
            hash.update(visit.to_le_bytes());
            hash.update(episode.unwrap_or_default().as_bytes());
            hash.update(revision.to_le_bytes());
            count = count.checked_add(1).ok_or("collection.invalid")?;
        }
        let mut statement = conn
            .prepare(
                "SELECT id,revision,updated_ms FROM media_visits WHERE updated_ms>0 ORDER BY id",
            )
            .map_err(db_error)?;
        let mut rows = statement.query([]).map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            hash.update(b"unsaved-media");
            for column in 0..3 {
                hash.update(row.get::<_, i64>(column).map_err(db_error)?.to_le_bytes());
            }
            count = count.checked_add(1).ok_or("collection.invalid")?;
        }
    }
    Ok(ActivityClearPreview {
        history,
        count,
        revision: crate::domain::hex_digest(&hash.finalize()),
    })
}

impl SqliteLibrary {
    pub(crate) fn preview_activity_clear(
        &mut self,
        history: bool,
    ) -> Result<ActivityClearPreview, String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        let preview = activity_clear_scope(&tx, history)?;
        tx.commit().map_err(db_error)?;
        Ok(preview)
    }

    pub(crate) fn clear_activity_reviewed(
        &mut self,
        approved: &ActivityClearPreview,
    ) -> Result<(), String> {
        if approved.count == 0 || approved.revision.len() != 64 {
            return Err("collection.invalid".into());
        }
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        if activity_clear_scope(&tx, approved.history)? != *approved {
            return Err("activity.stale".into());
        }
        if approved.history {
            clear_visits(&tx, None)?;
        } else {
            clear_update_feed(&tx)?;
        }
        tx.commit().map_err(db_error)
    }
}

fn clear_update_feed(conn: &Connection) -> Result<(), String> {
    // Match the partial recent_additions index. Only positive additions
    // appear in this feed and the wall-clock cutoff is always positive.
    let cutoff: f64 = conn
        .query_row(
            "SELECT MAX(unixepoch('subsec'), COALESCE(
                (SELECT MAX(added_at) FROM chapters WHERE added_at>0), 0.0))",
            [],
            |row| row.get(0),
        )
        .map_err(db_error)?;
    let encoded = serde_json::to_string(&cutoff).map_err(|_| "collection.invalid".to_string())?;
    conn.execute(
        "INSERT INTO app_kv(key,value_type,value_json,updated_at)
         VALUES(?1,'double',?2,unixepoch('subsec'))
         ON CONFLICT(key) DO UPDATE SET
             value_type='double',
             value_json=excluded.value_json,
             updated_at=excluded.updated_at",
        params![UPDATES_AFTER_KEY, encoded],
    )
    .map_err(db_error)?;
    conn.execute("DELETE FROM dismissed_updates WHERE added_at<=?1", [cutoff])
        .map_err(db_error)?;
    Ok(())
}

fn clear_visits(conn: &Connection, id: Option<u32>) -> Result<(), String> {
    conn.execute(
        "UPDATE chapters SET visited_at=0 WHERE visited_at>0 AND (?1 IS NULL OR book_id=?1)",
        [id],
    )
    .map_err(db_error)?;
    if id.is_none() {
        // Remove the visit, not the thumbnail, episode association, page
        // offset or bookmarks. A later checkpoint makes it recent again.
        conn.execute(
            "UPDATE saved_media_activity SET updated_ms=0 WHERE updated_ms>0",
            [],
        )
        .map_err(db_error)?;
        super::wasm_sources::saved::visits::clear(conn, None)?;
    }
    Ok(())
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
        read_activity(self.connection(), query)
    }
    fn clear_history(&mut self, id: Option<u32>) -> Result<(), String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        clear_visits(&tx, id)?;
        tx.commit().map_err(db_error)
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
        clear_update_feed(&tx)?;
        tx.commit().map_err(db_error)
    }
    fn mark_as_read(&mut self, id: u32, index: u32, value: bool) -> Result<(), String> {
        set_flags(self.connection(), id, index, Some(value), None)
    }
}
