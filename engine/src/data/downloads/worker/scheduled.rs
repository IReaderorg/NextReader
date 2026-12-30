//! OS-owned work uses the same queue, attempt checks, WASM host and
//! checkpoint as interactive downloads. Only an explicit foreground launch
//! can move a current UI selection into a restartable plan.
#[cfg(target_os = "android")]
mod android;
mod periodic;
mod slice;

use super::{Fetch, Lease, Task, next_for, process, session, wasm_sources, write};
use crate::data::downloads::{STORAGE, registry};
use crate::data::wasm_sources::WasmInstalledSource;
use crate::domain::downloads::MAX_JOBS;
use omnira_source_host::runtime::sha256_hex;
use rusqlite::params;
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicI64, Ordering},
};

// Only the app's single private Android installation may disclose a queued
// state for its own plan. A database restored on a different device waits
// for an explicit new user action. This does not grant worker access.
static DEVICE_EPOCH: AtomicI64 = AtomicI64::new(0);

pub(in crate::data::downloads) fn visible_pattern() -> Option<String> {
    Plan::new(DEVICE_EPOCH.load(Ordering::Acquire))
        .ok()
        .map(|plan| plan.pattern)
}

pub(super) struct Plan {
    epoch: i64,
    pattern: String,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum NoticeAction {
    Pause,
    Resume,
    Cancel,
    CancelPaused,
}

#[derive(Default)]
pub(super) struct Stop {
    deferred: Arc<AtomicBool>,
    cancelled: Arc<AtomicBool>,
}

impl Stop {
    pub(super) fn defer(&self) {
        self.deferred.store(true, Ordering::Release);
        self.cancelled.store(true, Ordering::Release);
    }
}

#[derive(Debug, Eq, PartialEq)]
pub(super) enum Step {
    Idle,
    More,
    Complete,
    Deferred,
    Busy,
}

// Keep the durable tag inside the local-only owner column. The installation
// digest covers the approved origins and adult flag, including replacements
// that reuse the same WASM bytes. No URLs or credentials are persisted here.
fn fingerprint(source: &WasmInstalledSource) -> Option<String> {
    if !source.enabled
        || source.nsfw
        || source.approved_origins.is_empty()
        || source.sha256.len() != 64
        || !source.sha256.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return None;
    }
    Some(sha256_hex(&serde_json::to_vec(source).ok()?))
}

pub(in crate::data::downloads) fn approved(task: &Task, source: &WasmInstalledSource) -> bool {
    source.id == task.source_id
        && fingerprint(source).is_some_and(|digest| {
            task.owner
                .rsplit_once(':')
                .is_some_and(|(_, token)| token == digest)
        })
}

impl Plan {
    pub(super) fn new(epoch: i64) -> Result<Self, String> {
        if epoch <= 0 {
            return Err("downloads.invalid".into());
        }
        Ok(Self {
            epoch,
            pattern: format!("android-v1:{epoch:016x}:*"),
        })
    }

    pub(super) fn observe(&self) {
        DEVICE_EPOCH.store(self.epoch, Ordering::Release);
    }

    fn approved_owner(
        &self,
        installed: &[WasmInstalledSource],
        source_id: &str,
        url: &str,
    ) -> Option<String> {
        let mut matches = installed.iter().filter(|row| row.id == source_id);
        let source = matches.next()?;
        if matches.next().is_some()
            || wasm_sources::check_linked_origin(url, &source.approved_origins).is_err()
        {
            return None;
        }
        Some(format!(
            "{}{}",
            self.pattern.trim_end_matches('*'),
            fingerprint(source)?
        ))
    }

    /// The caller holds the installation read guard while resolving sources
    /// and authorizing the current UI session. A background wake never calls
    /// this operation. It can only consume a previously tagged selection.
    pub(super) fn arm(&self, db: &str, installed: &[WasmInstalledSource]) -> Result<bool, String> {
        let _claim = registry::database(db)?;
        let result = write(db, |tx| {
            let mut query=tx.prepare(
                "SELECT j.book_id,l.source_id,l.book_url,j.link_revision=b.link_revision
                 FROM download_jobs j JOIN linked_books l USING(book_id) JOIN books b ON b.id=j.book_id
                 WHERE j.owner=?1 AND j.state='queued' LIMIT ?2"
            ).map_err(|_|STORAGE)?;
            let jobs = query
                .query_map(params![session()?, (MAX_JOBS + 1) as u32], |row| {
                    Ok((
                        row.get::<_, u32>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, bool>(3)?,
                    ))
                })
                .map_err(|_| STORAGE)?
                .collect::<Result<Vec<_>, _>>()
                .map_err(|_| STORAGE)?;
            if jobs.len() > MAX_JOBS {
                return Err("downloads.limit".into());
            }
            for (book, source_id, url, current) in jobs {
                if let Some(owner) = self
                    .approved_owner(installed, &source_id, &url)
                    .filter(|_| current)
                {
                    tx.execute(
                        "UPDATE download_jobs SET owner=?1 WHERE book_id=?2",
                        params![owner, book],
                    )
                    .map_err(|_| STORAGE)?;
                } else {
                    tx.execute("UPDATE download_jobs SET owner=NULL,state='failed',failure='changed' WHERE book_id=?1",[book]).map_err(|_|STORAGE)?;
                }
            }
            tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM download_jobs WHERE owner GLOB ?1)",
                [&self.pattern],
                |row| row.get(0),
            )
            .map_err(|_| STORAGE.into())
        })?;
        self.observe();
        registry::notify(db);
        Ok(result)
    }

    pub(super) fn pause(&self, db: &str, revoke: bool) -> Result<bool, String> {
        let _claim = registry::database(db)?;
        let paused = write(db, |tx| {
            // Disabling also revokes newly queued UI jobs awaiting enrollment.
            // They must not be sent over the unrestricted foreground path.
            tx.execute(
                "UPDATE download_jobs SET state='paused',owner=NULL,generation=lower(hex(randomblob(16)))
                 WHERE state='queued' AND (owner GLOB ?1 OR (?2 AND owner=?3))",
                params![&self.pattern, revoke, session()?],
            ).map(|n|n>0).map_err(|_|STORAGE.into())
        })?;
        if paused {
            registry::notify(db);
        }
        Ok(paused)
    }

    /// A notification pause rotates each attempt into a run-bound generation.
    /// Re-derive it from the original device approval and current installation
    /// on resume. Manual edits, replacement, restore or revocation invalidate
    /// the match without keeping URLs or book lists in Android preferences.
    pub(super) fn notice(
        &self,
        db: &str,
        run: i64,
        action: NoticeAction,
        installed: &[WasmInstalledSource],
    ) -> Result<bool, String> {
        if run <= 0 {
            return Err("downloads.invalid".into());
        }
        let _claim = registry::database(db)?;
        let changed = write(db, |tx| {
            if action == NoticeAction::Cancel {
                return tx
                    .execute(
                        "DELETE FROM download_jobs WHERE state='queued' AND owner GLOB ?1",
                        [&self.pattern],
                    )
                    .map(|n| n != 0)
                    .map_err(|_| STORAGE.into());
            }
            let pausing = action == NoticeAction::Pause;
            let mut query = tx
                .prepare(
                    "SELECT j.book_id,j.link_revision,j.owner,j.generation,l.source_id,l.book_url
                 FROM download_jobs j JOIN linked_books l USING(book_id)
                 JOIN books b ON b.id=j.book_id
                 WHERE (?1 AND j.state='queued' AND j.owner GLOB ?2)
                    OR (NOT ?1 AND j.state='paused' AND j.link_revision=b.link_revision)
                 LIMIT ?3",
                )
                .map_err(|_| STORAGE)?;
            let entries = query
                .query_map(
                    params![pausing, &self.pattern, (MAX_JOBS + 1) as u32],
                    |row| {
                        Ok((
                            row.get::<_, u32>(0)?,
                            row.get::<_, u32>(1)?,
                            row.get::<_, Option<String>>(2)?,
                            row.get::<_, String>(3)?,
                            row.get::<_, String>(4)?,
                            row.get::<_, String>(5)?,
                        ))
                    },
                )
                .map_err(|_| STORAGE)?
                .collect::<Result<Vec<_>, _>>()
                .map_err(|_| STORAGE)?;
            if entries.len() > MAX_JOBS {
                return Err("downloads.limit".into());
            }
            let mut affected = 0;
            for (book, revision, active_owner, generation, source, url) in entries {
                let owner = if pausing {
                    active_owner.ok_or(STORAGE)?
                } else if let Some(owner) = self.approved_owner(installed, &source, &url) {
                    owner
                } else {
                    continue;
                };
                let digest =
                    sha256_hex(format!("pause-v1:{run}:{book}:{revision}:{owner}").as_bytes());
                let paused = &digest[..32];
                if pausing {
                    affected += tx.execute(
                        "UPDATE download_jobs SET state='paused',owner=NULL,generation=?1 WHERE book_id=?2",
                        params![paused, book],
                    ).map_err(|_| STORAGE)?;
                } else if generation == paused {
                    affected += if action == NoticeAction::Resume {
                        tx.execute(
                            "UPDATE download_jobs SET state='queued',owner=?1,generation=lower(hex(randomblob(16)))
                             WHERE book_id=?2",
                            params![owner, book],
                        )
                    } else {
                        tx.execute("DELETE FROM download_jobs WHERE book_id=?1", [book])
                    }.map_err(|_| STORAGE)?;
                }
            }
            Ok(affected > 0)
        })?;
        if changed {
            self.observe();
            registry::notify(db);
        }
        Ok(changed)
    }

    /// One cancellable transfer per host call. The lease is held until the
    /// result is committed or discarded, even when Android stops the worker.
    pub(super) fn step(
        &self,
        db: &str,
        dir: &str,
        stop: &Stop,
        fetch: &Fetch<'_>,
    ) -> Result<Step, String> {
        if stop.deferred.load(Ordering::Acquire) {
            return Ok(Step::Deferred);
        }
        let Some(lease) = Lease::acquire_step(db, dir)? else {
            return Ok(Step::Busy);
        };
        let Some(mut task) = next_for(db, Some(&self.pattern))? else {
            return Ok(Step::Idle);
        };
        task.deferred = Some(Arc::clone(&stop.deferred));
        task.cancelled = Arc::clone(&stop.cancelled);
        let task = Arc::new(task);
        let saved = match process(db, &lease, &task, fetch) {
            Ok(saved) => saved,
            Err(_) => task.checkpoint(db, &lease, Err(super::Failure::Storage.into()))?,
        };
        if stop.deferred.load(Ordering::Acquire) {
            return Ok(Step::Deferred);
        }
        if saved
            && super::SqliteLibrary::open(db)?
                .connection()
                .query_row(
                    "SELECT NOT EXISTS(SELECT 1 FROM download_jobs)",
                    [],
                    |row| row.get::<_, bool>(0),
                )
                .map_err(|_| STORAGE)?
        {
            return Ok(Step::Complete);
        }
        Ok(Step::More)
    }
}
