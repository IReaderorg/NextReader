//! Read-only projection of IReader's authenticated synced_books table.
use super::*;
use std::collections::{BTreeMap, HashSet};

const ROWS: usize = 2_000;
const PAGE: usize = 250;
const COLUMNS: &str = "user_id,book_id,source_id,book_url,title,author,description,genres,status,cover_url,favorite,last_read";

#[derive(serde::Deserialize)]
struct Row {
    user_id: String,
    book_id: String,
    source_id: i64,
    book_url: String,
    title: String,
    last_read: i64,
    author: Option<String>,
    description: Option<String>,
    genres: Option<String>,
    status: Option<i64>,
    cover_url: Option<String>,
    favorite: Option<bool>,
}

fn page(status: u16, bytes: &[u8], first: bool) -> Result<Vec<Row>, String> {
    match status {
        200 | 206 => serde_json::from_slice(bytes).map_err(|_| INVALID.into()),
        401 | 403 => Err(ACCOUNT.into()),
        404 if first => {
            // A fresh project can have only sync_manifest. Never interpret
            // a generic route error or a disappearing page as an empty shelf.
            let error: Value = serde_json::from_slice(bytes).map_err(|_| NETWORK)?;
            match error["code"].as_str() {
                Some("PGRST205" | "42P01") => Ok(Vec::new()),
                _ => Err(NETWORK.into()),
            }
        }
        409 | 412 => Err(CONFLICT.into()),
        _ => Err(NETWORK.into()),
    }
}

#[derive(Default)]
struct Books {
    keys: HashSet<String>,
    items: BTreeMap<String, Value>,
    timestamp: i64,
}

impl Books {
    fn push(&mut self, subject: &str, row: Row) -> Result<(), String> {
        if row.user_id != subject {
            return Err(ACCOUNT.into());
        }
        let global = format!("{}|{}", row.source_id, row.book_url);
        if row.book_id.is_empty()
            || row.book_url.trim().is_empty()
            || row.title.trim().is_empty()
            || !(0..super::super::super::MAX_TIME).contains(&row.last_read)
        {
            return Err(INVALID.into());
        }
        if self.items.len() >= ROWS || global.len() > 4096 || row.book_id.len() > 4096 {
            return Err(LIMIT.into());
        }
        if !self.keys.insert(row.book_id) || self.items.contains_key(&global) {
            return Err(CONFLICT.into());
        }
        let genres = row.genres.as_deref().unwrap_or_default();
        let list = if genres.trim().is_empty() {
            Vec::new()
        } else {
            let values: Vec<_> = genres.split(',').take(257).collect();
            if values.len() > 256 {
                return Err(LIMIT.into());
            }
            values
        };
        let book = json!({
            "globalId": global, "sourceId": row.source_id, "key": row.book_url,
            "title": row.title, "author": row.author.unwrap_or_default(),
            "description": row.description.unwrap_or_default(), "genres": list,
            "status": row.status.unwrap_or_default(), "coverUrl": row.cover_url.unwrap_or_default(),
            "favorite": row.favorite.unwrap_or(true), "lastModified": row.last_read,
            "categories": [], "downloadedChapterCount": 0,
        });
        self.timestamp = self.timestamp.max(row.last_read);
        self.items.insert(global, book);
        Ok(())
    }

    fn finish(self) -> Result<Existing, String> {
        let mut document = json!({"version":1});
        if !self.items.is_empty() {
            document["timestamp"] = json!(self.timestamp);
            document["deviceId"] = json!("supabase-remote");
            document["books"] = Value::Array(self.items.into_values().collect());
            document["progress"] = json!([]);
            document["tombstones"] = json!([]);
        }
        if serde_json::to_vec(&document).map_err(|_| INVALID)?.len() > MAX {
            return Err(LIMIT.into());
        }
        Ok(Existing {
            document,
            version: None,
        })
    }
}

pub(super) fn read(
    project: &SyncProjectInput,
    session: &ProjectSession,
) -> Result<Existing, String> {
    let mut books = Books::default();
    let mut remaining = MAX;
    let base = Url::parse(&format!("{}/rest/v1/synced_books", project.url)).map_err(|_| INVALID)?;
    // Query until an empty page, even when PostgREST caps pages below PAGE.
    // Reject pathological tiny pages instead of accepting a truncated shelf.
    for _ in 0..32 {
        if session.expiring() {
            return Err(ACCOUNT.into());
        }
        let offset = books.items.len();
        let limit = PAGE.min(ROWS + 1 - offset);
        let mut url = base.clone();
        url.query_pairs_mut()
            .append_pair("select", COLUMNS)
            .append_pair("user_id", &format!("eq.{}", session.user_id))
            .append_pair("order", "book_id.asc")
            .append_pair("offset", &offset.to_string())
            .append_pair("limit", &limit.to_string());
        let (status, data) = request(
            "GET",
            &url,
            project,
            Some(&session.access_token),
            None,
            remaining,
        )?;
        remaining = remaining.checked_sub(data.len()).ok_or(LIMIT)?;
        let rows = page(status, &data, offset == 0)?;
        if rows.len() > limit {
            return Err(LIMIT.into());
        }
        if rows.is_empty() {
            return books.finish();
        }
        for row in rows {
            books.push(&session.user_id, row)?;
        }
    }
    Err(LIMIT.into())
}

#[cfg(test)]
mod tests;
