//! Bounded linked-book update plans. A selection binds one stored link and
//! one approved installation. It is an equality check, never authorization.
use super::{MigrationStore, RefreshTarget, db_error, refresh_targets};
use crate::{data::wasm_sources, domain::shelf_query::MAX_PAGE};
use nextreader_source_host::{
    repository::{InstalledWasmSource, SourceInstaller},
    runtime::sha256_hex,
};
use nextreader_source_sdk::protocol::ABI_VERSION;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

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
    let fields = serde_json::to_vec(&(
        target.book_id,
        target.revision,
        &target.source_id,
        &target.book_url,
        &source.sha256,
        &source.approved_origins,
    ))
    .map_err(|_| UpdateIssue::InvalidInput)?;
    Ok((source, sha256_hex(&fields)))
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
            let (total, through) = match through {
                Some(end) => (None, end),
                None => conn
                    .query_row(
                        "SELECT count(*),coalesce(max(book_id),0) FROM linked_books",
                        [],
                        |row| Ok((Some(row.get::<_, u32>(0)?), row.get::<_, u32>(1)?)),
                    )
                    .map_err(db_error)?,
            };
            let mut stmt = conn
                .prepare(
                    "SELECT book_id FROM linked_books WHERE book_id>?1 AND book_id<=?2
             ORDER BY book_id LIMIT ?3",
                )
                .map_err(db_error)?;
            let ids = stmt
                .query_map([after, through, limit], |row| row.get::<_, u32>(0))
                .map_err(db_error)?
                .collect::<Result<Vec<_>, _>>()
                .map_err(db_error)?;
            let targets = if ids.is_empty() {
                Vec::new()
            } else {
                refresh_targets(conn, &ids)?
            };
            if targets.len() != ids.len() {
                return Err("refresh.storage".into());
            }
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
        for target in targets {
            page.items.push(UpdateItem {
                book_id: target.book_id,
                state: match selected(&target, &sources) {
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
    let Some(target) = MigrationStore(db.to_owned())
        .read(|conn| refresh_targets(conn, &[book_id]))
        .map_err(|_| "refresh.storage")?
        .pop()
    else {
        return Ok(failure(UpdateIssue::Conflict));
    };
    let (digest, origins) = {
        let sources = installations(dir)?;
        match selected(&target, &sources) {
            Ok((source, current)) if selection == current => {
                (source.sha256.clone(), source.approved_origins.clone())
            }
            Ok(_) => return Ok(failure(UpdateIssue::Conflict)),
            Err(issue) => return Ok(failure(issue)),
        }
    };
    match wasm_sources::refresh_target_checked(db, dir, target, &digest, Some(&origins), cancelled)
    {
        Ok(receipt) => Ok(UpdateItem {
            book_id,
            state: UpdateState::Refreshed {
                added: receipt.added,
            },
        }),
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
