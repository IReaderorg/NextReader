//! Restricted terminal adapter. Selection, control, checkpointing and retries
//! use the same durable queue and worker as the app and server.
use super::{
    DownloadAction, DownloadQueue, DownloadSelection, INVALID, STORAGE, edit, edit_with_result,
    poll_with, queue, registry, session, terminal_session, worker,
};
use crate::data::wasm_sources;
use crate::domain::downloads::{DownloadState, MAX_JOBS};
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::{HashMap, HashSet};
use std::time::Duration;

const PERMISSION: &str = "downloads.permission";
const MISSING: &str = "downloads.not_found";

#[derive(Clone, Copy, PartialEq, Eq)]
enum Access {
    Hidden,
    Disabled,
    Allowed,
}

struct Sources(HashMap<String, Access>);

impl Sources {
    fn load(dir: &str) -> Result<Self, String> {
        let rows = wasm_sources::list_sources(dir).map_err(|_| STORAGE)?;
        Ok(Self(
            rows.into_iter()
                .map(|row| {
                    let access = if row.nsfw {
                        Access::Hidden
                    } else if !row.enabled || row.approved_origins.is_empty() {
                        Access::Disabled
                    } else {
                        Access::Allowed
                    };
                    (row.id, access)
                })
                .collect(),
        ))
    }

    fn access(&self, id: &str) -> Access {
        self.0.get(id).copied().unwrap_or(Access::Disabled)
    }

    fn require_book(&self, conn: &Connection, book_id: u32) -> Result<(), String> {
        let source: String = conn
            .query_row(
                "SELECT source_id FROM linked_books WHERE book_id=?1",
                [book_id],
                |row| row.get(0),
            )
            .optional()
            .map_err(|_| STORAGE)?
            .ok_or(MISSING)?;
        if self.access(&source) != Access::Allowed {
            return Err(PERMISSION.into());
        }
        Ok(())
    }

    // Read the same link identities as the snapshot and operation. A missing
    // or disabled module may still have a visible job that needs cancellation.
    fn jobs(
        &self,
        conn: &Connection,
        mut check: impl FnMut(u32, Access, &str) -> Result<(), String>,
    ) -> Result<HashSet<u32>, String> {
        let mut query = conn
            .prepare_cached(
                "SELECT j.book_id,l.source_id,j.state FROM download_jobs j
             JOIN linked_books l USING(book_id) LIMIT ?1",
            )
            .map_err(|_| STORAGE)?;
        let mut rows = query.query([(MAX_JOBS + 1) as u32]).map_err(|_| STORAGE)?;
        let mut hidden = HashSet::new();
        let mut count = 0;
        while let Some(row) = rows.next().map_err(|_| STORAGE)? {
            count += 1;
            if count > MAX_JOBS {
                return Err(super::LIMIT.into());
            }
            let id = row.get(0).map_err(|_| STORAGE)?;
            let source: String = row.get(1).map_err(|_| STORAGE)?;
            let state: String = row.get(2).map_err(|_| STORAGE)?;
            let access = self.access(&source);
            if access == Access::Hidden {
                hidden.insert(id);
            }
            check(id, access, &state)?;
        }
        Ok(hidden)
    }
}

fn visible(mut queue: DownloadQueue, hidden: &HashSet<u32>) -> DownloadQueue {
    queue.jobs.retain(|job| !hidden.contains(&job.book_id));
    for job in &mut queue.jobs {
        job.title.clear();
    }
    queue.challenge = None;
    if !queue
        .jobs
        .iter()
        .any(|job| job.state == DownloadState::Queued)
    {
        queue.wake_after_ms = None;
    }
    queue
}

pub fn poll(db: &str, dir: &str, revision: i64) -> Result<Option<DownloadQueue>, String> {
    let _source = wasm_sources::source_guard();
    poll_with(db, revision, |conn, queue| {
        let hidden = Sources::load(dir)?.jobs(conn, |_, _, _| Ok(()))?;
        Ok(visible(queue, &hidden))
    })
}

pub fn add(
    db: &str,
    dir: &str,
    book_id: u32,
    unread_only: bool,
    enqueue_only: bool,
) -> Result<DownloadSelection, String> {
    if book_id == 0 {
        return Err(INVALID.into());
    }
    let _claim = registry::database(db)?;
    let guard = wasm_sources::source_guard();
    let sources = Sources::load(dir)?;
    let (queue, ((selected, failed), hidden)) = edit_with_result(db, |tx| {
        sources.require_book(tx, book_id)?;
        if enqueue_only
            && tx
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM download_jobs WHERE book_id=?1
            AND owner IN (?2,?3))",
                    params![book_id, session()?, terminal_session()?],
                    |r| r.get::<_, bool>(0),
                )
                .map_err(|_| STORAGE)?
        {
            return Err("downloads.conflict".into());
        }
        let selection = queue::add_books(tx, &[book_id], unread_only, terminal_session()?)?;
        if enqueue_only && selection.0 > 0 {
            queue::control(
                tx,
                DownloadAction::Pause,
                Some(book_id),
                terminal_session()?,
            )?;
        }
        Ok((selection, sources.jobs(tx, |_, _, _| Ok(()))?))
    })?;
    drop(guard);
    let queue = visible(queue, &hidden);
    if !enqueue_only && selected > 0 && queue.wake_after_ms.is_some() {
        worker::start(db, dir)?;
    }
    Ok(DownloadSelection {
        queue,
        selected,
        failed,
    })
}

/// A terminal repair never starts a download. Admit and pause in the same
/// transaction so a running worker cannot see an unconfirmed network request.
pub fn repair(
    db: &str,
    dir: &str,
    book_id: u32,
    chapter: u32,
    token: String,
) -> Result<DownloadQueue, String> {
    if book_id == 0 {
        return Err(INVALID.into());
    }
    let _claim = registry::database(db)?;
    let _guard = wasm_sources::source_guard();
    let sources = Sources::load(dir)?;
    let (queue, hidden) = edit_with_result(db, |tx| {
        sources.require_book(tx, book_id)?;
        let owner = terminal_session()?;
        queue::repair(tx, book_id, &[chapter], &[token], owner)?;
        queue::control(tx, DownloadAction::Pause, Some(book_id), owner)?;
        sources.jobs(tx, |_, _, _| Ok(()))
    })?;
    Ok(visible(queue, &hidden))
}

pub fn control(
    db: &str,
    dir: &str,
    action: DownloadAction,
    book_id: Option<u32>,
) -> Result<DownloadQueue, String> {
    let _claim = registry::database(db)?;
    let guard = wasm_sources::source_guard();
    let sources = Sources::load(dir)?;
    let starts = matches!(action, DownloadAction::Resume | DownloadAction::RetryFailed);
    let (queue, (hidden, matched)) = edit_with_result(db, |tx| {
        let mut matched = false;
        let hidden = sources.jobs(tx, |id, access, state| {
            if book_id.is_some_and(|target| id != target)
                || action == DownloadAction::RetryFailed && state != "failed"
                || action == DownloadAction::Pause && book_id.is_none() && state != "queued"
            {
                return Ok(());
            }
            if access == Access::Hidden || starts && access != Access::Allowed {
                return Err(PERMISSION.into());
            }
            matched = true;
            Ok(())
        })?;
        if book_id.is_some() && !matched {
            return Err(MISSING.into());
        }
        queue::control(tx, action, book_id, terminal_session()?)?;
        Ok((hidden, matched))
    })?;
    drop(guard);
    let queue = visible(queue, &hidden);
    if starts && matched && queue.wake_after_ms.is_some() {
        worker::start(db, dir)?;
    }
    Ok(queue)
}

/// Local CLI only. Invalidate this process's pending attempts before waiting
/// for an in-flight request. Existing chapter checkpoints remain committed.
pub fn interrupt(db: &str) -> Result<(), String> {
    edit(db, |tx| {
        tx.execute(
            "UPDATE download_jobs SET state='paused', owner=NULL,
            generation=lower(hex(randomblob(16))) WHERE owner=?1 AND state='queued'",
            [terminal_session()?],
        )
        .map_err(|_| STORAGE)?;
        Ok(())
    })?;
    // A provider can be in a bounded blocking request. The generation change
    // makes any tardy response ineligible even if shutdown reaches its bound.
    registry::idle_after(db, Duration::from_secs(2));
    Ok(())
}

/// Foreground owners wait for the real worker, even if an empty snapshot
/// arrives just before the worker releases its registry entry.
pub fn wait(
    db: &str,
    dir: &str,
    cancelled: &dyn Fn() -> bool,
    progress: &mut dyn FnMut(&DownloadQueue),
) -> Result<DownloadQueue, String> {
    let mut revision = -1;
    loop {
        if cancelled() {
            interrupt(db)?;
            return Err("downloads.cancelled".into());
        }
        let idle = registry::idle_after(db, Duration::from_millis(150));
        if let Some(queue) = poll(db, dir, if idle { -1 } else { revision })? {
            progress(&queue);
            if idle {
                return Ok(queue);
            }
            revision = queue.revision;
        }
    }
}
