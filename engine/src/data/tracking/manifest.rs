//! IReader SyncTrackItem uses public catalog IDs, never account IDs.
use super::{http, provider, storage};
use crate::{
    data::credentials,
    domain::tracking::{ReadingStatus, TrackIssue, Tracker, TrackerTitle},
};
use rusqlite::Connection;
use serde_json::{Value, json};
use std::collections::HashSet;

const LIMIT: usize = 2_000;
// MyNovelList (7) requires a private instance address that the wire model lacks.
const SITES: [(i64, Tracker); 4] = [
    (1, Tracker::MyAnimeList),
    (2, Tracker::AniList),
    (3, Tracker::Kitsu),
    (4, Tracker::MangaUpdates),
];

fn issue(error: TrackIssue) -> String {
    match error {
        TrackIssue::Busy | TrackIssue::Stale | TrackIssue::Conflict => "personal.conflict",
        _ => "personal.storage",
    }
    .into()
}

fn favorite(conn: &Connection, book: u32) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM books WHERE id=?1 AND favorite=1)",
        [book],
        |row| row.get(0),
    )
    .map_err(|_| "personal.storage".into())
}

fn public_title(title: &str) -> bool {
    !title.contains(['@', '/', '\\', '='])
        && !title.split_whitespace().any(|word| {
            word.trim_matches('.').contains('.') || word.eq_ignore_ascii_case("localhost")
        })
}

pub(in crate::data) fn sync_manifest(
    conn: &Connection,
    mut key: impl FnMut(u32) -> Result<String, String>,
) -> Result<(Vec<Value>, Vec<String>), String> {
    credentials::require_unlocked(conn).map_err(|_| "personal.storage")?;
    let mut items = Vec::new();
    let mut revisions = Vec::with_capacity(SITES.len());
    for (site, tracker) in SITES {
        let row = storage::read_in(conn, tracker).map_err(issue)?;
        // A disconnected account and one without exportable links look
        // identical on the wire, but only one can accept an incoming link.
        revisions.push(row.revision);
        let Some(account) = row.snapshot.map_err(issue)? else {
            continue;
        };
        for (book, link) in account.links() {
            let Some(last) = link.last else { continue };
            let Ok(media) = link.title.id.parse::<i64>() else {
                continue;
            };
            if media <= 0
                || media.to_string() != link.title.id
                || !public_title(&link.title.title)
                || !favorite(conn, book)?
            {
                continue;
            }
            let global = key(book)?;
            if global.is_empty() || http::reflects_token(&account.token, &global) {
                continue;
            }
            if items.len() >= LIMIT {
                return Err("personal.limit".into());
            }
            let status = match last.status {
                ReadingStatus::Reading => 1,
                ReadingStatus::Complete => 2,
                ReadingStatus::Hold => 3,
                ReadingStatus::Dropped => 4,
                ReadingStatus::Planned => 5,
                ReadingStatus::Repeating => 6,
            };
            items.push(json!({
                "bookGlobalId": global,
                "siteId": site,
                "mediaId": media,
                "title": link.title.title,
                "lastRead": last.chapter,
                "totalChapters": link.title.chapters,
                "score": last.score.unwrap_or_default(),
                "status": status,
                "startReadTime": 0,
                "endReadTime": 0,
            }));
        }
    }
    Ok((items, revisions))
}

pub(in crate::data) fn import_manifest(
    conn: &Connection,
    items: &[Value],
    mut find: impl FnMut(&str) -> Option<u32>,
) -> Result<u32, String> {
    if items.len() > LIMIT {
        return Err("personal.limit".into());
    }
    if items.is_empty() {
        return Ok(0);
    }
    if conn.is_autocommit() {
        return Err("personal.conflict".into());
    }
    credentials::require_unlocked(conn).map_err(|_| "personal.storage")?;
    let mut added = 0;
    for (site, tracker) in SITES {
        let mut candidates = items
            .iter()
            .filter(|item| item["siteId"].as_i64() == Some(site))
            .peekable();
        if candidates.peek().is_none() {
            continue;
        }
        let row = storage::read_in(conn, tracker).map_err(issue)?;
        let Some(mut account) = row.snapshot.map_err(issue)? else {
            continue;
        };
        let mut bound: HashSet<_> = account.linked_ids().collect();
        let before = account.count();
        for item in candidates {
            let Some(media) = item["mediaId"].as_i64().filter(|id| *id > 0) else {
                continue;
            };
            let global = item["bookGlobalId"].as_str().ok_or("personal.invalid")?;
            let Some(book) = find(global) else { continue };
            if book == 0 || bound.contains(&book) || !favorite(conn, book)? {
                continue;
            }
            let title = item["title"].as_str().ok_or("personal.invalid")?;
            let total = item
                .get("totalChapters")
                .map_or(Some(0), Value::as_i64)
                .filter(|n| (0..=1_000_000).contains(n))
                .ok_or("personal.invalid")?;
            let id = media.to_string();
            if !public_title(title)
                || provider::clean_label(title).as_deref().ok() != Some(title)
                || http::reflects_token(&account.token, title)
                || http::reflects_token(&account.token, &id)
            {
                continue;
            }
            if bound.len() >= LIMIT {
                return Err("personal.limit".into());
            }
            // A manifest proves neither remote account ownership nor remote
            // progress. Require a manual refresh before enabling automatic sends.
            account
                .add(
                    book,
                    TrackerTitle {
                        id,
                        title: title.into(),
                        chapters: total as i32,
                    },
                    None,
                )
                .map_err(issue)?;
            bound.insert(book);
            added += 1;
        }
        if account.count() != before {
            storage::append_manifest(conn, &account, &row.revision).map_err(issue)?;
        }
    }
    Ok(added)
}
