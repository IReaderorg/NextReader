//! Bounded linked-book update plans. A selection binds one stored link and
//! one approved installation. It is an equality check, never authorization.
use super::{MigrationStore, RefreshTarget, db_error, refresh_targets};
use crate::{
    data::{restore::preview_library, update_policy, wasm_sources},
    domain::shelf_query::MAX_PAGE,
};
use nextreader_source_host::{
    repository::{InstalledWasmSource, SourceInstaller},
    runtime::sha256_hex,
};
use nextreader_source_sdk::protocol::ABI_VERSION;
use rusqlite::{Connection, params_from_iter};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdatePage {
    pub total: Option<u32>,
    pub through: u32,
    pub items: Vec<UpdateItem>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateItem {
    pub book_id: u32,
    #[serde(flatten)]
    pub state: UpdateState,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "camelCase")]
pub enum UpdateState {
    Ready { selection: String },
    Refreshed { added: u32 },
    Failed { issue: UpdateIssue },
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UpdateIssue {
    NotFound,
    Permission,
    Incompatible,
    Conflict,
    VerificationRequired,
    Limit,
    Timeout,
    Unavailable,
    InvalidInput,
}

fn installations(dir: &str) -> Result<HashMap<String, InstalledWasmSource>, String> {
    let sources = {
        let _guard = wasm_sources::source_guard();
        SourceInstaller::new(dir).list_sources()?
    };
    Ok(sources.into_iter().map(|s| (s.id.clone(), s)).collect())
}

fn selected<'a>(
    target: &RefreshTarget,
    policy_revision: u32,
    sources: &'a HashMap<String, InstalledWasmSource>,
) -> Result<(&'a InstalledWasmSource, String), UpdateIssue> {
    let source = sources
        .get(&target.source_id)
        .filter(|s| !s.nsfw)
        .ok_or(UpdateIssue::NotFound)?;
    if !source.enabled || source.approved_origins.is_empty() {
        return Err(UpdateIssue::Permission);
    }
    if source.abi != ABI_VERSION {
        return Err(UpdateIssue::Incompatible);
    }
    wasm_sources::check_linked_origin(&target.book_url, &source.approved_origins)
        .map_err(|_| UpdateIssue::Conflict)?;
    let mut fields = serde_json::to_vec(&(
        target.book_id,
        target.revision,
        &target.source_id,
        &target.book_url,
        &source.sha256,
        &source.approved_origins,
    ))
    .map_err(|_| UpdateIssue::InvalidInput)?;
    // Keep selections for books without an override compatible with earlier
    // clients. Even a reset invalidates a reviewed non-default selection.
    if policy_revision != 0 {
        fields.extend_from_slice(b"\0book-update-policy/v1\0");
        fields.extend_from_slice(&policy_revision.to_be_bytes());
    }
    Ok((source, sha256_hex(&fields)))
}

fn scope(conn: &Connection) -> Result<(&'static str, &'static str), String> {
    Ok(if update_policy::available(conn)? {
        (
            "FROM linked_books l LEFT JOIN book_update_policy u USING(book_id)
          WHERE (u.book_id IS NULL OR u.mode IN ('inherit','manual','interval'))",
            "coalesce(u.revision,0)",
        )
    } else {
        ("FROM linked_books l WHERE 1", "0")
    })
}

fn batch(conn: &Connection, ids: &[u32]) -> Result<Vec<(RefreshTarget, u32)>, String> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let (eligible, revision) = scope(conn)?;
    let placeholders = vec!["?"; ids.len()].join(",");
    let mut query = conn
        .prepare(&format!(
            "SELECT l.book_id,{revision} {eligible} AND l.book_id IN ({placeholders})"
        ))
        .map_err(db_error)?;
    let policies = query
        .query_map(params_from_iter(ids), |r| {
            Ok((r.get::<_, u32>(0)?, r.get::<_, u32>(1)?))
        })
        .map_err(db_error)?
        .collect::<rusqlite::Result<HashMap<_, _>>>()
        .map_err(db_error)?;
    let ids: Vec<_> = ids
        .iter()
        .copied()
        .filter(|id| policies.contains_key(id))
        .collect();
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let targets = refresh_targets(conn, &ids)?;
    if targets.len() != ids.len() {
        return Err("refresh.storage".into());
    }
    targets
        .into_iter()
        .map(|target| {
            let revision = *policies.get(&target.book_id).ok_or("refresh.storage")?;
            Ok((target, revision))
        })
        .collect()
}

/// Keep explicit single-book refreshes and reader lookups independent of
/// bulk policy. The final batch may contain only one book.
pub fn bulk_targets(db: &str, book_ids: &[u32]) -> Result<Vec<RefreshTarget>, String> {
    if db.is_empty() || book_ids.is_empty() || book_ids.len() > MAX_PAGE || book_ids.contains(&0) {
        return Err("refresh.invalid".into());
    }
    let mut seen = HashSet::new();
    let ids: Vec<_> = book_ids
        .iter()
        .copied()
        .filter(|id| seen.insert(*id))
        .collect();
    MigrationStore(db.to_owned())
        .read(|conn| {
            Ok(batch(conn, &ids)?
                .into_iter()
                .map(|(target, _)| target)
                .collect())
        })
        .map_err(|_| "refresh.storage".into())
}

/// One read-only SQLite snapshot per page. Fix an upper boundary on the
/// first page so incoming links cannot keep a foreground update running.
pub fn plan(
    db: &str,
    dir: &str,
    after: u32,
    through: Option<u32>,
    limit: u32,
) -> Result<UpdatePage, String> {
    if !(1..=MAX_PAGE).contains(&(limit as usize))
        || (after == 0) != through.is_none()
        || through.is_some_and(|end| end <= after)
    {
        return Err("update.invalid".into());
    }
    let (total, through, targets) = MigrationStore(db.to_owned())
        .read(|conn| {
            let (eligible, _) = scope(conn)?;
            let (total, through) = match through {
                Some(end) => (None, end),
                None => conn
                    .query_row(
                        &format!("SELECT count(*),coalesce(max(l.book_id),0) {eligible}"),
                        [],
                        |row| Ok((Some(row.get::<_, u32>(0)?), row.get::<_, u32>(1)?)),
                    )
                    .map_err(db_error)?,
            };
            let mut stmt = conn
                .prepare(&format!(
                    "SELECT l.book_id {eligible} AND l.book_id>?1 AND l.book_id<=?2
                     ORDER BY l.book_id LIMIT ?3"
                ))
                .map_err(db_error)?;
            let ids = stmt
                .query_map([after, through, limit], |row| row.get::<_, u32>(0))
                .map_err(db_error)?
                .collect::<Result<Vec<_>, _>>()
                .map_err(db_error)?;
            let targets = batch(conn, &ids)?;
            Ok((total, through, targets))
        })
        .map_err(|_| "refresh.storage")?;
    let mut page = UpdatePage {
        total,
        through,
        items: Vec::with_capacity(targets.len()),
    };
    if !targets.is_empty() {
        let sources = installations(dir)?;
        for (target, policy_revision) in targets {
            page.items.push(UpdateItem {
                book_id: target.book_id,
                state: match selected(&target, policy_revision, &sources) {
                    Ok((_, selection)) => UpdateState::Ready { selection },
                    Err(issue) => UpdateState::Failed { issue },
                },
            });
        }
    }
    Ok(page)
}

/// Reload the identity before any guest executes. The shared catalog path
/// rechecks installation, settings and revision before its atomic save.
pub fn apply(
    db: &str,
    dir: &str,
    book_id: u32,
    selection: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<UpdateItem, String> {
    if book_id == 0 || selection.len() != 64 || !selection.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err("update.invalid".into());
    }
    if cancelled() {
        return Err("catalog.cancelled".into());
    }
    let failure = |issue| UpdateItem {
        book_id,
        state: UpdateState::Failed { issue },
    };
    let Some((target, policy_revision)) = MigrationStore(db.to_owned())
        .read(|conn| batch(conn, &[book_id]))
        .map_err(|_| "refresh.storage")?
        .pop()
    else {
        return Ok(failure(UpdateIssue::Conflict));
    };
    let (digest, origins) = {
        let sources = installations(dir)?;
        match selected(&target, policy_revision, &sources) {
            Ok((source, current)) if selection == current => {
                (source.sha256.clone(), source.approved_origins.clone())
            }
            Ok(_) => return Ok(failure(UpdateIssue::Conflict)),
            Err(issue) => return Ok(failure(issue)),
        }
    };
    // Keep no read transaction open across network calls. Re-read the
    // book's policy at the existing request and publication checkpoints.
    let reader = preview_library(db).map_err(|_| "refresh.storage")?;
    let still_current = || {
        update_policy::current(&reader, book_id)
            .is_ok_and(|policy| policy.revision == policy_revision && policy.mode != "paused")
    };
    let stopped = || cancelled() || !still_current();
    match wasm_sources::refresh_target_checked(db, dir, target, &digest, Some(&origins), &stopped) {
        Ok(receipt) => Ok(UpdateItem {
            book_id,
            state: UpdateState::Refreshed {
                added: receipt.added,
            },
        }),
        Err(error) if error == "catalog.cancelled" && !cancelled() && !still_current() => {
            Ok(failure(UpdateIssue::Conflict))
        }
        Err(error) => Ok(failure(match error.as_str() {
            "catalog.stale" | "refresh.stale" => UpdateIssue::Conflict,
            "catalog.invalid" | "refresh.invalid" => UpdateIssue::InvalidInput,
            "catalog.verification" => UpdateIssue::VerificationRequired,
            "catalog.limit" => UpdateIssue::Limit,
            "catalog.unavailable" => UpdateIssue::Unavailable,
            "catalog.timeout" => UpdateIssue::Timeout,
            "catalog.cancelled" | "catalog.storage" | "refresh.storage" => return Err(error),
            _ => return Err("refresh.storage".into()),
        })),
    }
}
