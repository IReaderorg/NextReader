//! A bounded, process-owned worker per active library.
#[cfg(any(test, target_os = "android"))]
pub(super) mod scheduled;
#[cfg(test)]
mod tests;
use super::{
    SqliteLibrary, db_error,
    registry::Lease,
    session,
    source::{self, Issue},
    terminal_session, write,
};
use crate::data::{
    chapter_images, linked,
    telemetry::{Layer, Metrics},
    trace_scope, wasm_sources,
    wasm_sources::parts::ChapterParts,
};
use crate::domain::{
    downloads::{DownloadChallenge, DownloadFailure as Failure},
    linked::validate_text,
};
use rusqlite::{Connection, OptionalExtension, params};
use std::sync::{Arc, atomic::AtomicBool};
use std::time::Duration;

const BACKOFF: [Duration; 2] = [Duration::from_millis(250), Duration::from_secs(1)];

pub(super) struct Task {
    pub terminal: bool,
    pub(super) owner: String,
    deferred: Option<Arc<AtomicBool>>,
    pub book_id: u32,
    pub generation: String,
    pub revision: u32,
    pub source_id: String,
    pub ordinal: u32,
    pub url: String,
    repair_token: Option<String>,
    pub cancelled: Arc<AtomicBool>,
}

fn next(db: &str) -> Result<Option<Task>, String> {
    next_for(db, None)
}

// The normal worker and an OS appointment have disjoint ownership.
// An appointment can never dispatch a foreground or terminal request.
fn next_for(db: &str, scheduled: Option<&str>) -> Result<Option<Task>, String> {
    SqliteLibrary::open(db)?
        .connection()
        .prepare_cached(
            "SELECT j.book_id,j.generation,j.link_revision,l.source_id,p.ordinal,c.chapter_url,
             j.owner=?2,j.owner,p.repair_token
         FROM download_jobs j JOIN linked_books l USING(book_id)
         JOIN download_pending p ON p.position=(
            SELECT position FROM download_pending WHERE book_id=j.book_id ORDER BY position LIMIT 1)
         JOIN linked_chapters c ON c.book_id=p.book_id AND c.ordinal=p.ordinal
         WHERE j.state='queued' AND (
            (?3 IS NULL AND j.owner IN (?1,?2)) OR (?3 IS NOT NULL AND j.owner GLOB ?3)
          ) ORDER BY j.position LIMIT 1",
        )
        .map_err(db_error)?
        .query_row(params![session()?, terminal_session()?, scheduled], |row| {
            Ok(Task {
                terminal: row.get(6)?,
                owner: row.get(7)?,
                deferred: None,
                book_id: row.get(0)?,
                generation: row.get(1)?,
                revision: row.get(2)?,
                source_id: row.get(3)?,
                ordinal: row.get(4)?,
                url: row.get(5)?,
                repair_token: row.get("repair_token")?,
                cancelled: Arc::default(),
            })
        })
        .optional()
        .map_err(db_error)
}

impl Task {
    fn current(&self, conn: &Connection) -> Result<bool, String> {
        conn.prepare_cached(
            "SELECT EXISTS(SELECT 1 FROM download_jobs j JOIN download_pending p USING(book_id)
             JOIN linked_books l USING(book_id) JOIN linked_chapters c USING(book_id,ordinal)
             JOIN books b ON b.id=j.book_id
             WHERE j.book_id=?1 AND j.generation=?2 AND j.owner=?3 AND j.state='queued'
             AND b.link_revision=?4 AND l.source_id=?5 AND p.ordinal=?6 AND c.chapter_url=?7
             AND p.repair_token IS ?8)",
        )
        .map_err(db_error)?
        .query_row(
            params![
                self.book_id,
                self.generation,
                &self.owner,
                self.revision,
                self.source_id,
                self.ordinal,
                self.url,
                self.repair_token,
            ],
            |r| r.get(0),
        )
        .map_err(db_error)
    }

    pub(super) fn pending(&self, db: &str) -> Result<bool, String> {
        self.current(SqliteLibrary::open(db)?.connection())
    }

    // Recheck the approved copy before each dispatch, including retries.
    // Frequent host liveness probes stay independent of chapter size.
    fn dispatchable(&self, db: &str, paced: Option<SqliteLibrary>) -> Result<bool, String> {
        if self.cancelled() {
            return Ok(false);
        }
        let mut library = match paced {
            Some(library) => library,
            None => SqliteLibrary::open(db)?,
        };
        let conn = library.connection();
        Ok(self.still_matches(conn)? && !self.cancelled() && self.current(conn)?)
    }

    fn still_matches(&self, conn: &Connection) -> Result<bool, String> {
        match &self.repair_token {
            Some(token) => {
                crate::data::health::matches(conn, self.book_id, self.ordinal, token, None)
            }
            None => Ok(true),
        }
    }

    fn cancelled(&self) -> bool {
        self.cancelled.load(std::sync::atomic::Ordering::Relaxed)
    }

    fn fail(&self, conn: &Connection, issue: Issue, lease: &Lease) -> Result<(), String> {
        let key = match issue.failure {
            Failure::Unavailable => "unavailable",
            Failure::Changed => "changed",
            Failure::Network => "network",
            Failure::Content => "content",
            Failure::Verification => "verification",
            Failure::Storage => "storage",
        };
        conn.execute(
            "UPDATE download_jobs SET state='failed',owner=NULL,failure=?1 WHERE book_id=?2",
            params![key, self.book_id],
        )
        .map_err(db_error)?;
        if let Some(request) = issue.request {
            // A reader can only see this token if this transaction commits.
            lease.publish(DownloadChallenge {
                book_id: self.book_id,
                token: self.generation.clone(),
                source_id: self.source_id.clone(),
                request,
            });
        }
        Ok(())
    }

    fn checkpoint(
        &self,
        db: &str,
        lease: &Lease,
        outcome: Result<ChapterParts, Issue>,
    ) -> Result<bool, String> {
        let _guard = wasm_sources::source_guard();
        write(db, |conn| {
            // OS resource loss is transient. A later host must be able to
            // claim this exact selection without reviving a user pause.
            if self
                .deferred
                .as_ref()
                .is_some_and(|flag| flag.load(std::sync::atomic::Ordering::Acquire))
            {
                return Ok(false);
            }
            if !self.current(conn)? {
                // A stale link can leave the same job at the front forever.
                // Never fail a replacement attempt, a pause, or another owner.
                conn.execute(
                    "UPDATE download_jobs SET state='failed',owner=NULL,failure='changed'
                     WHERE book_id=?1 AND generation=?2 AND owner=?3 AND state='queued'
                     AND link_revision=?4 AND link_revision<>(SELECT link_revision FROM books WHERE id=?1)",
                    params![self.book_id, self.generation, &self.owner, self.revision],
                )
                .map_err(db_error)?;
                return Ok(false);
            }
            if self.cancelled() || (outcome.is_ok() && !self.still_matches(conn)?) {
                self.fail(conn, Failure::Changed.into(), lease)?;
                return Ok(false);
            }
            // The chapter boundary survives an Android work slice or restart.
            // Neither credentials nor source/book identifiers are stored here.
            conn.execute(
                "UPDATE download_pacing SET completed_ms=CAST(unixepoch('subsec')*1000 AS INTEGER) WHERE singleton=1",
                [],
            ).map_err(db_error)?;
            match outcome {
                Ok(parts) => {
                    linked::set_download(
                        conn,
                        self.book_id,
                        self.revision,
                        Some(self.ordinal),
                        &self.url,
                        Some(&parts.text),
                    )?;
                    // This same write transaction includes the queue progress
                    // trigger. A late image error rolls all three changes back.
                    if !parts.images.is_empty() {
                        chapter_images::save(
                            conn,
                            self.book_id,
                            self.ordinal,
                            &parts.text,
                            &parts.images,
                        )?;
                    }
                    Ok(true)
                }
                Err(issue) => self.fail(conn, issue, lease).map(|()| false),
            }
        })
    }
}

type Fetch<'a> = dyn Fn(&Task, &(dyn Fn() -> bool + Sync)) -> Result<ChapterParts, Issue> + 'a;

/// Only queued chapter transfers wait. Interactive reads never enter this path.
/// Wait outside SQLite and source locks, waking promptly on cancellation or
/// a policy change. If no wait is needed, reuse the open connection for
/// the first dispatch check. Retries use the worker's backoff separately.
fn pace(db: &str, lease: &Lease, task: &Task) -> Result<Option<SqliteLibrary>, String> {
    loop {
        if task.cancelled() {
            return Ok(None);
        }
        let version = lease.version();
        let mut library = SqliteLibrary::open(db)?;
        let millis = library
            .connection()
            .prepare_cached(
                "SELECT max(0, min(delay_ms, 10000,
                    completed_ms + delay_ms - CAST(unixepoch('subsec')*1000 AS INTEGER)))
             FROM download_pacing WHERE singleton=1",
            )
            .map_err(db_error)?
            .query_row([], |row| row.get::<_, u32>(0))
            .map_err(db_error)?;
        if millis == 0 {
            return Ok(Some(library));
        }
        drop(library);
        let start = std::time::Instant::now();
        let budget = Duration::from_millis(u64::from(millis));
        loop {
            let remaining = budget.saturating_sub(start.elapsed());
            if remaining.is_zero() || task.cancelled() {
                return Ok(None);
            }
            // JNI may revoke a scheduled slice without signalling the lease.
            let wait = if task.deferred.is_some() {
                remaining.min(Duration::from_millis(150))
            } else {
                remaining
            };
            lease.wait(version, wait);
            if lease.version() != version {
                if !task.pending(db)? {
                    return Ok(None);
                }
                break;
            }
        }
    }
}

// This is useful chapter data, including decoded images, per active fetch
// second. Do not present it as network bandwidth or include pacing/retries.
fn payload_rate(bytes: u64, elapsed: Duration) -> Option<u32> {
    if bytes == 0 || elapsed.is_zero() {
        return None;
    }
    let per_second = (u128::from(bytes) * 1_000_000_000) / elapsed.as_nanos();
    u32::try_from(per_second).ok().filter(|rate| *rate > 0)
}

fn process(db: &str, lease: &Lease, task: &Arc<Task>, fetch: &Fetch<'_>) -> Result<bool, String> {
    lease.begin(task)?;
    let mut paced = pace(db, lease, task)?;
    let mut retries = BACKOFF.into_iter();
    loop {
        let version = lease.version();
        if !task.dispatchable(db, paced.take())? {
            return task.checkpoint(db, lease, Err(Failure::Changed.into()));
        }
        let active = || !task.cancelled() && task.pending(db).unwrap_or(false);
        let trace = trace_scope::begin(db, Layer::Worker, "downloads");
        let started = std::time::Instant::now();
        let result =
            trace_scope::during(trace.as_ref(), || fetch(task, &active)).and_then(|parts| {
                if parts.images.is_empty() || !parts.text.is_empty() {
                    validate_text(&parts.text).map_err(|_| Failure::Content)?;
                }
                if task.repair_token.is_some() && crate::domain::health::suspicious(&parts.text) {
                    return Err(Failure::Content.into());
                }
                Ok(parts)
            });
        let elapsed = started.elapsed();
        let bytes = result.as_ref().ok().map(|parts| {
            parts.text.len() as u64
                + parts
                    .images
                    .iter()
                    .map(|image| image.png.len() as u64)
                    .sum::<u64>()
        });
        if let Some(trace) = trace {
            let error = if task.cancelled() {
                Some("interrupted")
            } else {
                result.as_ref().err().map(|issue| match issue.failure {
                    Failure::Unavailable => "unavailable",
                    Failure::Changed => "conflict",
                    Failure::Network => "network",
                    Failure::Content => "provider",
                    Failure::Verification => "verification_required",
                    Failure::Storage => "storage",
                })
            };
            trace.finish(
                error,
                Metrics {
                    retry_count: Some((BACKOFF.len() - retries.len()) as u32),
                    response_bytes: bytes,
                    ..Metrics::default()
                },
            );
        }
        if result
            .as_ref()
            .is_err_and(|issue| issue.failure == Failure::Network)
            && !task.cancelled()
            && let Some(delay) = retries.next()
        {
            lease.wait(version, delay);
            continue;
        }
        let committed = trace_scope::measure(db, Layer::Database, "downloads", || {
            task.checkpoint(db, lease, result)
        })?;
        if committed {
            lease.remember_rate(task, bytes.and_then(|n| payload_rate(n, elapsed)));
        }
        return Ok(committed);
    }
}

fn drain(db: &str, lease: &Lease, fetch: &Fetch<'_>) -> Result<(), String> {
    loop {
        let version = lease.version();
        if let Some(task) = next(db)? {
            let task = Arc::new(task);
            if process(db, lease, &task, fetch).is_err() {
                // The original transaction failed, so a checkpoint and body
                // can never diverge. Mark the job retryable in a fresh one.
                task.checkpoint(db, lease, Err(Failure::Storage.into()))?;
            }
        } else if lease.finish_if_idle(version) {
            return Ok(());
        }
    }
}

pub(super) fn start(db: &str, dir: &str) -> Result<(), String> {
    let Some(lease) = Lease::acquire(db, dir)? else {
        return Ok(());
    };
    let db = db.to_owned();
    let dir = dir.to_owned();
    let trace = trace_scope::begin(&db, Layer::Worker, "downloads");
    let queued = trace.as_ref().map(|_| std::time::Instant::now());
    std::thread::Builder::new()
        .name("nextreader-download".into())
        .spawn(move || {
            // Dispatch latency for this worker, independent of persisted chapter age.
            let queue_us =
                queued.map(|at| u64::try_from(at.elapsed().as_micros()).unwrap_or(u64::MAX));
            let result = trace_scope::during(trace.as_ref(), || {
                drain(&db, &lease, &|task, active| {
                    source::fetch(wasm_sources::host(), &dir, task, active)
                })
            });
            if let Some(trace) = trace {
                trace.finish(
                    result.as_ref().err().map(|_| "storage"),
                    Metrics {
                        queue_us,
                        ..Metrics::default()
                    },
                );
            }
            if result.is_err() {
                // If even the failure checkpoint is unavailable, stop the loop.
                // Leave the queue intact for explicit retry after storage recovers.
                let _stop = write(&db, |conn| {
                    conn.execute(
                        "UPDATE download_jobs SET state='failed',failure='storage',owner=NULL
                    WHERE state='queued' AND owner IN (?1,?2)",
                        [session()?, terminal_session()?],
                    )
                    .map_err(db_error)?;
                    Ok(())
                });
            }
        })
        .map_err(|_| super::STORAGE)?;
    Ok(())
}
