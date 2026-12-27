//! SQLite owns order, checkpoints and job identity. A mutation that changes a
//! selection rotates its generation so a previous fetch cannot complete it.
use super::{CHANGED, INVALID, LIMIT, STORAGE, UNAVAILABLE, db_error, session, terminal_session};
use crate::data::feature_preferences::{self, LegacyRows};
use crate::domain::{
    activity::ReviewedUpdate,
    downloads::{
        DownloadAction, DownloadFailure, DownloadJob, DownloadQueue, DownloadState, MAX_JOBS,
        MAX_PENDING,
    },
    hex_digest,
    linked::{MAX_CHAPTERS, MAX_DOWNLOAD_BYTES, valid_title},
};
use rusqlite::{Connection, OptionalExtension, params};
use serde::{Deserialize, Deserializer};
use serde_json::value::RawValue;
use sha2::{Digest, Sha256};
use std::collections::HashSet;

#[cfg(any(test, target_os = "android"))]
use super::worker::scheduled::visible_pattern;
#[cfg(not(any(test, target_os = "android")))]
fn visible_pattern() -> Option<String> {
    None
}

pub(super) fn snapshot(
    conn: &Connection,
    db: &str,
    revision: i64,
) -> Result<DownloadQueue, String> {
    let mut statement = conn
        .prepare_cached(
            "SELECT j.book_id,b.title,j.completed,j.state,j.failure,(j.owner IN (?1,?3)
              OR (?4 IS NOT NULL AND j.owner GLOB ?4)),j.generation,
            (SELECT count(*) FROM download_pending p WHERE p.book_id=j.book_id)
         FROM download_jobs j JOIN books b ON b.id=j.book_id ORDER BY j.position LIMIT ?2",
        )
        .map_err(db_error)?;
    let mut rows = statement
        .query(params![
            session()?,
            (MAX_JOBS + 1) as u32,
            terminal_session()?,
            visible_pattern()
        ])
        .map_err(db_error)?;
    let mut jobs = Vec::new();
    let mut verifying = Vec::new();
    let sample = super::registry::last_rate(db);
    let mut wake_after_ms = None;
    while let Some(row) = rows.next().map_err(db_error)? {
        if jobs.len() == MAX_JOBS {
            return Err(LIMIT.into());
        }
        let book_id = row.get(0).map_err(db_error)?;
        let title = row.get(1).map_err(db_error)?;
        let completed: u32 = row.get(2).map_err(db_error)?;
        let pending: u32 = row.get(7).map_err(db_error)?;
        if pending == 0 || pending > MAX_CHAPTERS as u32 || completed > MAX_CHAPTERS as u32 {
            return Err(STORAGE.into());
        }
        let state = match row.get::<_, String>(3).map_err(db_error)?.as_str() {
            "queued" if row.get::<_, bool>(5).map_err(db_error)? => {
                wake_after_ms = Some(350);
                DownloadState::Queued
            }
            "queued" | "paused" => DownloadState::Paused,
            "failed" => DownloadState::Failed,
            _ => return Err(STORAGE.into()),
        };
        let failure = match row
            .get::<_, Option<String>>(4)
            .map_err(db_error)?
            .as_deref()
        {
            None => None,
            Some("unavailable") => Some(DownloadFailure::Unavailable),
            Some("changed") => Some(DownloadFailure::Changed),
            Some("network") => Some(DownloadFailure::Network),
            Some("content") => Some(DownloadFailure::Content),
            Some("verification") => {
                verifying.push((book_id, row.get::<_, String>(6).map_err(db_error)?));
                Some(DownloadFailure::Verification)
            }
            Some("storage") => Some(DownloadFailure::Storage),
            Some(_) => return Err(STORAGE.into()),
        };
        // Control requests rotate the generation. A sample for a cancelled
        // job must not appear on a new selection for the same book.
        let last_chapter_bytes_per_second = match &sample {
            Some(rate)
                if state == DownloadState::Queued
                    && completed > 0
                    && book_id == rate.book_id
                    && row.get::<_, String>(6).map_err(db_error)? == rate.generation =>
            {
                Some(rate.bytes_per_second)
            }
            _ => None,
        };
        jobs.push(DownloadJob {
            last_chapter_bytes_per_second,
            book_id,
            title,
            total: completed + pending,
            completed,
            state,
            failure,
        });
    }
    let challenge = super::registry::challenge(db, &verifying);
    Ok(DownloadQueue {
        jobs,
        revision,
        wake_after_ms,
        challenge,
    })
}

struct Capacity {
    jobs: usize,
    chapters: usize,
}

impl Capacity {
    // Under the immediate transaction no other writer can consume a slot.
    fn remaining(conn: &Connection) -> Result<Self, String> {
        let (jobs, pending): (u32, u32) = conn.query_row(
            "SELECT (SELECT count(*) FROM download_jobs),(SELECT count(*) FROM download_pending)",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .map_err(db_error)?;
        Ok(Self {
            jobs: MAX_JOBS.checked_sub(jobs as usize).ok_or(LIMIT)?,
            chapters: MAX_PENDING.checked_sub(pending as usize).ok_or(LIMIT)?,
        })
    }

    fn reserve(&mut self, jobs: usize, chapters: usize) -> bool {
        if jobs > self.jobs || chapters > self.chapters {
            return false;
        }
        self.jobs -= jobs;
        self.chapters -= chapters;
        true
    }
}

pub(in crate::data) fn check_capacity(
    conn: &Connection,
    new_jobs: usize,
    new_chapters: usize,
) -> Result<(), String> {
    Capacity::remaining(conn)?
        .reserve(new_jobs, new_chapters)
        .then_some(())
        .ok_or_else(|| LIMIT.into())
}

/// A bounded selection needs one indexed lookup per chosen ID within one
/// statement. The digest excludes completed counts and pending ordinals:
/// ordinary checkpoints advance those, while edits rotate the generation.
pub(super) fn control_digests(
    conn: &Connection,
    ids: &[u32],
    operation: Option<DownloadAction>,
) -> Result<Vec<String>, String> {
    let mut query = conn
        .prepare_cached(
            "SELECT j.book_id,j.state,j.failure,j.link_revision=b.link_revision,
                coalesce(j.owner IN (?2,?3) OR j.owner GLOB ?4,0),
                CASE WHEN octet_length(j.generation)=32 AND coalesce(octet_length(j.owner),0)<=128
                     THEN json_array(j.position,j.book_id,j.generation,j.owner,
                                     j.state,j.failure,j.link_revision,b.link_revision) END
         FROM json_each(?1) wanted
         CROSS JOIN download_jobs j ON j.book_id=wanted.value
         JOIN books b ON b.id=j.book_id
         ORDER BY wanted.key",
        )
        .map_err(db_error)?;
    let mut rows = query
        .query(params![
            serde_json::to_string(ids).map_err(|_| INVALID)?,
            session()?,
            terminal_session()?,
            visible_pattern(),
        ])
        .map_err(db_error)?;
    let mut result = Vec::with_capacity(ids.len());
    for &id in ids {
        let row = rows.next().map_err(db_error)?.ok_or(CHANGED)?;
        if row.get::<_, u32>(0).map_err(db_error)? != id {
            return Err(CHANGED.into());
        }
        let active = row.get::<_, bool>(4).map_err(db_error)?;
        if let Some(action) = operation {
            let state = row.get::<_, String>(1).map_err(db_error)?;
            let failure = row.get::<_, Option<String>>(2).map_err(db_error)?;
            let linked = row.get::<_, bool>(3).map_err(db_error)?;
            // Stale process owners appear paused, just as in snapshot().
            // Verification must go through its separately guarded handoff.
            let eligible = match action {
                DownloadAction::Cancel => true,
                DownloadAction::Pause => state == "queued" && active,
                DownloadAction::Resume => {
                    linked
                        && !active
                        && matches!(
                            (state.as_str(), failure.as_deref()),
                            ("paused" | "queued", None)
                                | (
                                    "failed",
                                    Some("network" | "content" | "unavailable" | "storage")
                                )
                        )
                }
                DownloadAction::RetryFailed => false,
            };
            if !eligible {
                return Err(CHANGED.into());
            }
        }
        let identity = row
            .get_ref(5)
            .map_err(db_error)?
            .as_str()
            .map_err(|_| STORAGE)?;
        let digest = Sha256::new()
            .chain_update(b"nextreader/download-control/v1\0")
            .chain_update([u8::from(active)])
            .chain_update(identity.as_bytes())
            .finalize();
        result.push(hex_digest(&digest));
    }
    Ok(result)
}

pub(super) fn control(
    conn: &Connection,
    action: DownloadAction,
    id: Option<u32>,
    owner: &str,
) -> Result<(), String> {
    if id == Some(0) || (id.is_some() && action == DownloadAction::RetryFailed) {
        return Err(INVALID.into());
    }
    // A single book is a point range on the unique book_id index. In
    // particular, add_books may resume many existing selections in one edit.
    let (first, last) = id.map_or((1, u32::MAX), |book| (book, book));
    match action {
        DownloadAction::Cancel => {
            conn.execute(
                "DELETE FROM download_jobs WHERE book_id BETWEEN ?1 AND ?2",
                [first, last],
            )
            .map_err(db_error)?;
        }
        DownloadAction::Pause => {
            // A worker may have failed since the request was made. Keep its
            // failure and any pending verification bound to that generation.
            conn.execute(
                "UPDATE download_jobs SET state='paused',owner=NULL,
                 generation=lower(hex(randomblob(16)))
                 WHERE book_id BETWEEN ?1 AND ?2 AND state='queued'",
                [first, last],
            )
            .map_err(db_error)?;
        }
        DownloadAction::Resume | DownloadAction::RetryFailed => {
            conn.prepare_cached(
                "UPDATE download_jobs SET state='queued',owner=?1,failure=NULL,
                generation=lower(hex(randomblob(16))) WHERE book_id BETWEEN ?2 AND ?3
                AND (state<>'queued' OR (owner NOT IN (?5,?6) AND NOT coalesce(owner GLOB ?7,0)))
                AND (?4=0 OR state='failed')",
            )
            .map_err(db_error)?
            .execute(params![
                owner,
                first,
                last,
                action == DownloadAction::RetryFailed,
                session()?,
                terminal_session()?,
                visible_pattern()
            ])
            .map_err(db_error)?;
        }
    }
    Ok(())
}

fn selection(id: u32, chapters: &[u32]) -> Result<(), String> {
    if id == 0
        || chapters.len() > MAX_CHAPTERS
        || chapters.iter().any(|&n| n as usize >= MAX_CHAPTERS)
    {
        return Err(INVALID.into());
    }
    Ok(())
}

/// Updates submits one book at a time. Preserve its order and validate all
/// displayed rows under the same writer lock as job admission.
pub fn add_reviewed_updates(
    db: &str,
    entries: Vec<ReviewedUpdate>,
) -> Result<DownloadQueue, String> {
    let id = entries.first().ok_or(INVALID)?.book_id;
    if db.is_empty() || id == 0 || entries.len() > 5_000 {
        return Err(INVALID.into());
    }
    let mut keys = Vec::with_capacity(entries.len());
    let mut seen = HashSet::with_capacity(entries.len());
    for row in &entries {
        if row.book_id != id
            || row.index as usize >= MAX_CHAPTERS
            || !seen.insert(row.index)
            || !super::valid_review_id(&row.revision)
        {
            return Err(INVALID.into());
        }
        keys.push((id, row.index));
    }
    super::edit(db, |tx| {
        let current = crate::data::activity::reviewed_updates(tx, &keys).map_err(|e| {
            if e == "updates.stale" {
                "downloads.stale".to_owned()
            } else {
                e
            }
        })?;
        if current != entries {
            return Err("downloads.stale".into());
        }
        let chapters: Vec<_> = keys.into_iter().map(|(_, index)| index).collect();
        // Availability is deliberately not part of an update's flag token.
        // Refuse to silently shrink the selection if a copy just arrived.
        let missing: u32 = tx
            .query_row(
                "SELECT count(*) FROM json_each(?2) s
             JOIN linked_chapters l ON l.book_id=?1 AND l.ordinal=s.value
             JOIN chapters c USING(book_id,ordinal) WHERE c.available=0",
                params![id, serde_json::to_string(&chapters).map_err(|_| INVALID)?],
                |r| r.get(0),
            )
            .map_err(db_error)?;
        if missing as usize != chapters.len() {
            return Err("downloads.stale".into());
        }
        add(tx, id, chapters)
    })
}

fn eviction_selection(db: &str, id: u32, chapters: &mut [u32], token: &str) -> Result<(), String> {
    selection(id, chapters)?;
    if db.is_empty() || chapters.is_empty() || !super::valid_review_id(token) {
        return Err(INVALID.into());
    }
    chapters.sort_unstable();
    if chapters.windows(2).any(|pair| pair[0] == pair[1]) {
        return Err(INVALID.into());
    }
    Ok(())
}

/// Only matching pending work participates in this review. A checkpoint
/// elsewhere in the queue must not invalidate a user's confirmation.
fn eviction_digest(
    tx: &Connection,
    id: u32,
    chapters: &[u32],
    displayed: Option<&str>,
) -> Result<String, String> {
    let catalog = crate::data::annotations::catalog_read_revision(tx, id).map_err(|e| {
        if e == "collection.missing" {
            "downloads.stale".to_owned()
        } else {
            e
        }
    })?;
    if displayed.is_some_and(|expected| expected != catalog) {
        return Err("downloads.stale".into());
    }
    let links = super::replaceable_links(tx, Some(id))?;
    let mut query = tx.prepare_cached(&format!(
        "SELECT CASE WHEN octet_length(c.body)<=?3 THEN c.body END,
                l.chapter_url,hex(i.revision),coalesce(j.generation,'')
         FROM chapters c JOIN {links} l USING(book_id,ordinal)
         JOIN books b ON b.id=c.book_id
         LEFT JOIN chapter_image_sets i USING(book_id,ordinal)
         LEFT JOIN download_pending p USING(book_id,ordinal)
         LEFT JOIN download_jobs j ON j.book_id=p.book_id
         WHERE c.book_id=?1 AND c.ordinal=?2 AND c.available=1
           AND octet_length(l.chapter_url) BETWEEN 1 AND 4096
           AND (p.book_id IS NULL OR (j.link_revision=b.link_revision AND octet_length(j.generation)=32))"
    )).map_err(db_error)?;
    let mut digest = Sha256::new()
        .chain_update(b"nextreader/eviction/v1\0")
        .chain_update(catalog.as_bytes());
    // Same total hashing budget as offline storage cleanup. The image
    // revision already binds the image set to its text and page digests.
    let mut remaining = 512 * 1024 * 1024usize;
    for &index in chapters {
        let mut rows = query
            .query(params![id, index, remaining.min(MAX_DOWNLOAD_BYTES) as i64])
            .map_err(db_error)?;
        let row = rows.next().map_err(db_error)?.ok_or("downloads.stale")?;
        digest.update(index.to_be_bytes());
        for column in 0..4 {
            let field = row
                .get_ref(column)
                .map_err(db_error)?
                .as_str()
                .map_err(|_| LIMIT)?;
            remaining = remaining.checked_sub(field.len()).ok_or(LIMIT)?;
            digest.update((field.len() as u64).to_be_bytes());
            digest.update(field.as_bytes());
        }
    }
    Ok(hex_digest(&digest.finalize()))
}

pub fn review_eviction(
    db: &str,
    book_id: u32,
    mut chapters: Vec<u32>,
    read_revision: &str,
) -> Result<String, String> {
    eviction_selection(db, book_id, &mut chapters, read_revision)?;
    let mut library = super::SqliteLibrary::open_existing(db).map_err(super::public_error)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    let review = eviction_digest(&tx, book_id, &chapters, Some(read_revision))
        .map_err(super::public_error)?;
    tx.commit().map_err(|_| STORAGE)?;
    Ok(review)
}

pub fn evict_reviewed(
    db: &str,
    book_id: u32,
    mut chapters: Vec<u32>,
    review: &str,
) -> Result<DownloadQueue, String> {
    eviction_selection(db, book_id, &mut chapters, review)?;
    super::edit(db, |tx| {
        if eviction_digest(tx, book_id, &chapters, None)? != review {
            return Err("downloads.stale".into());
        }
        exclude(tx, book_id, &chapters)?;
        let changed = tx
            .execute(
                "UPDATE chapters SET body='',available=0 WHERE book_id=?1 AND available=1
             AND ordinal IN (SELECT value FROM json_each(?2))",
                params![
                    book_id,
                    serde_json::to_string(&chapters).map_err(|_| INVALID)?
                ],
            )
            .map_err(db_error)?;
        if changed != chapters.len() {
            return Err("downloads.stale".into());
        }
        Ok(())
    })
}

pub(super) fn exclude(conn: &Connection, id: u32, chapters: &[u32]) -> Result<(), String> {
    selection(id, chapters)?;
    let mut delete = conn
        .prepare_cached("DELETE FROM download_pending WHERE book_id=?1 AND ordinal=?2")
        .map_err(db_error)?;
    let mut changed = false;
    for index in chapters {
        changed |= delete.execute(params![id, index]).map_err(db_error)? != 0;
    }
    if changed {
        conn.execute("UPDATE download_jobs SET completed=0,generation=lower(hex(randomblob(16))) WHERE book_id=?1",[id]).map_err(db_error)?;
    }
    Ok(())
}

enum Origin {
    User(&'static str),
    Restore,
    Legacy {
        title: String,
        completed: u32,
        failed: bool,
    },
}

pub(super) fn repair(
    conn: &Connection,
    id: u32,
    chapters: &[u32],
    tokens: &[String],
    owner: &'static str,
) -> Result<(), String> {
    selection(id, chapters)?;
    let mut seen = HashSet::with_capacity(chapters.len());
    if chapters.is_empty()
        || chapters.len() != tokens.len()
        || chapters.iter().any(|&index| !seen.insert(index))
        || tokens.iter().any(|token| !super::valid_review_id(token))
    {
        return Err(INVALID.into());
    }
    let (revision, busy): (u32, bool) = conn
        .query_row(
            "SELECT b.link_revision,EXISTS(SELECT 1 FROM download_jobs WHERE book_id=?1)
             FROM books b JOIN linked_books l ON l.book_id=b.id WHERE b.id=?1",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()
        .map_err(db_error)?
        .ok_or("downloads.stale")?;
    // Never implicitly resume, cancel, or change ownership of earlier choices.
    if busy {
        return Err("downloads.paused".into());
    }
    check_capacity(conn, 1, chapters.len())?;
    let mut bytes = 0;
    for (&index, token) in chapters.iter().zip(tokens) {
        if !crate::data::health::matches(conn, id, index, token, Some(&mut bytes))? {
            return Err("downloads.stale".into());
        }
    }
    merge_job(conn, id, revision, Origin::User(owner), 0)?;
    let mut add = conn
        .prepare_cached(
            "INSERT INTO download_pending(book_id,ordinal,repair_token) VALUES(?1,?2,?3)",
        )
        .map_err(db_error)?;
    for (index, token) in chapters.iter().zip(tokens) {
        add.execute(params![id, index, token]).map_err(db_error)?;
    }
    Ok(())
}

pub(super) fn add(conn: &Connection, id: u32, chapters: Vec<u32>) -> Result<(), String> {
    if chapters.is_empty() {
        return Err(INVALID.into());
    }
    append(conn, id, &chapters, Origin::User(session()?))
}

pub(super) fn pending_chapters(conn: &Connection, id: u32) -> Result<Vec<u32>, String> {
    // Read the link and its selection in one snapshot. The unique (book_id,
    // ordinal) index includes repairs and preserves sparse chapter numbers.
    let mut statement = conn
        .prepare_cached(
            "SELECT j.link_revision=b.link_revision,b.chapter_count,p.ordinal
             FROM books b JOIN linked_books l ON l.book_id=b.id
             LEFT JOIN download_jobs j ON j.book_id=b.id
             LEFT JOIN download_pending p ON p.book_id=j.book_id
             WHERE b.id=?1 ORDER BY p.ordinal LIMIT ?2",
        )
        .map_err(db_error)?;
    let mut rows = statement
        .query(params![id, (MAX_CHAPTERS + 1) as u32])
        .map_err(db_error)?;
    let mut ordinals = Vec::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        match row.get::<_, Option<bool>>(0).map_err(db_error)? {
            None => return Ok(Vec::new()), // Linked book without a job.
            Some(false) => return Err("downloads.stale".into()),
            Some(true) => {}
        }
        let count: u32 = row.get(1).map_err(db_error)?;
        let ordinal: u32 = row.get(2).map_err(db_error)?;
        if count as usize > MAX_CHAPTERS || ordinal >= count || ordinals.len() >= MAX_CHAPTERS {
            return Err(STORAGE.into());
        }
        ordinals.push(ordinal);
    }
    if ordinals.is_empty() {
        return Err(UNAVAILABLE.into());
    }
    Ok(ordinals)
}

/// One job owns every pending chapter for a book. A partial selection may
/// extend an active job only for the same caller. Never convert a UI request
/// into a terminal job, or discard terminal restrictions on a UI extension.
/// An inactive job can resume only when its pending selection is included.
/// Re-adding chapters must not dismiss a verification or source-change failure.
fn can_resume(
    conn: &Connection,
    id: u32,
    selected_pending: u32,
    owner: &str,
) -> Result<bool, String> {
    conn.prepare_cached(
        "SELECT CASE WHEN failure IN ('verification','changed') THEN 0
            WHEN state='queued' AND owner IN (?2,?4) THEN owner=?5
            WHEN state='queued' AND owner GLOB ?6 THEN ?5=?2 ELSE
            (SELECT count(*) FROM download_pending WHERE book_id=?1)=?3 END
         FROM download_jobs WHERE book_id=?1",
    )
    .map_err(db_error)?
    .query_row(
        params![
            id,
            session()?,
            selected_pending,
            terminal_session()?,
            owner,
            visible_pattern()
        ],
        |row| row.get(0),
    )
    .map_err(db_error)
}

/// Keep the admission count and the ordered insert on the same predicate.
/// Sparse links leave local-only chapters behind. The extra row detects
/// impossible ordinals without materializing chapter text or an unbounded list.
const ELIGIBLE: &str = "
    WITH eligible AS (
        SELECT c.ordinal, p.ordinal AS pending
        FROM chapters c
        JOIN linked_chapters l USING(book_id,ordinal)
        LEFT JOIN download_pending p USING(book_id,ordinal)
        WHERE c.book_id=?1 AND c.available=0 AND (?2=0 OR c.was_read=0)
        LIMIT ?3
    )";

pub(super) fn add_books(
    conn: &Connection,
    ids: &[u32],
    unread_only: bool,
    owner: &'static str,
) -> Result<(u32, u32), String> {
    let mut capacity = Capacity::remaining(conn)?;
    let mut inspect = conn
        .prepare(&format!(
            "{ELIGIBLE}
         SELECT b.link_revision,j.link_revision,e.total,e.total-e.pending,
                b.chapter_count BETWEEN 1 AND (?3-1) AND e.first>=0 AND e.last<b.chapter_count
         FROM books b JOIN linked_books l ON l.book_id=b.id
         LEFT JOIN download_jobs j ON j.book_id=b.id
         CROSS JOIN (SELECT count(*) AS total,count(pending) AS pending,
                            min(ordinal) AS first,max(ordinal) AS last FROM eligible) e
         WHERE b.id=?1 AND e.total>0"
        ))
        .map_err(db_error)?;
    let mut append = conn
        .prepare(&format!(
            "{ELIGIBLE}
         INSERT INTO download_pending(book_id,ordinal)
         SELECT ?1,ordinal FROM eligible WHERE pending IS NULL ORDER BY ordinal"
        ))
        .map_err(db_error)?;
    let (mut selected, mut failed) = (0, 0);
    for &id in ids {
        let args = params![id, unread_only, (MAX_CHAPTERS + 1) as u32];
        let choice = inspect
            .query_row(args, |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, Option<i64>>(1)?,
                    r.get::<_, u32>(2)?,
                    r.get::<_, u32>(3)?,
                    r.get::<_, bool>(4)?,
                ))
            })
            .optional()
            .map_err(db_error)?;
        let Some((revision, existing, total, new, valid)) = choice else {
            continue;
        };
        // Reject the whole book before resuming or replacing an existing job.
        let Ok(current) = u32::try_from(revision) else {
            failed += 1;
            continue;
        };
        if !valid
            || existing.is_some_and(|prior| prior != revision)
            || (existing.is_some() && !can_resume(conn, id, total - new, owner)?)
            || !capacity.reserve(usize::from(existing.is_none()), new as usize)
        {
            failed += 1;
            continue;
        }
        if new == 0 {
            control(conn, DownloadAction::Resume, Some(id), owner)?;
        } else {
            merge_job(conn, id, current, Origin::User(owner), 0)?;
            if append.execute(args).map_err(db_error)? != new as usize {
                return Err(STORAGE.into());
            }
        }
        selected += total;
    }
    Ok((selected, failed))
}

pub(in crate::data) fn restore_pending(
    conn: &Connection,
    id: u32,
    chapters: &[u32],
) -> Result<(), String> {
    append(conn, id, chapters, Origin::Restore)?;
    feature_preferences::mark_active(conn, super::FEATURE_KEY)
}

fn append(conn: &Connection, id: u32, chapters: &[u32], origin: Origin) -> Result<(), String> {
    selection(id, chapters)?;
    let (count, revision, existing, title): (u32, u32, Option<i64>, String) = conn
        .prepare_cached(
            "SELECT b.chapter_count,b.link_revision,j.link_revision,b.title
         FROM books b JOIN linked_books l ON l.book_id=b.id
         LEFT JOIN download_jobs j ON j.book_id=b.id WHERE b.id=?1",
        )
        .map_err(db_error)?
        .query_row([id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
        .optional()
        .map_err(db_error)?
        .ok_or(UNAVAILABLE)?;
    // Legacy records only had an ID and title. A reused numeric ID must not
    // silently attach the old selection to a different book.
    let skip = if let Origin::Legacy {
        title: expected,
        completed,
        ..
    } = &origin
    {
        // A source switch preserves IDs, titles and ordinals. The old queue
        // has no link revision or chapter keys to authorize the replacement.
        if revision != 0 || existing.is_some() || expected != &title {
            return Err(INVALID.into());
        }
        *completed as usize
    } else {
        0
    };
    let mut inspect=conn.prepare_cached(
        "SELECT c.available,EXISTS(SELECT 1 FROM download_pending WHERE book_id=?1 AND ordinal=?2)
        FROM chapters c JOIN linked_chapters l USING(book_id,ordinal)
        WHERE c.book_id=?1 AND c.ordinal=?2").map_err(db_error)?;
    let mut seen = HashSet::new();
    let mut new = Vec::new();
    let mut offline = 0;
    let mut pending = 0;
    for (offset, &index) in chapters.iter().enumerate() {
        if index >= count {
            return Err(INVALID.into());
        }
        if !seen.insert(index) {
            if matches!(origin, Origin::Legacy { .. }) {
                return Err(INVALID.into());
            }
            continue;
        }
        if offset < skip {
            continue;
        }
        let status: Option<(bool, bool)> = inspect
            .query_row(params![id, index], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()
            .map_err(db_error)?;
        match status {
            Some((true, _)) => offline += 1,
            Some((false, true)) => pending += 1,
            Some((false, false)) => new.push(index),
            None if matches!(origin, Origin::User(_)) => {}
            None => return Err(INVALID.into()),
        }
    }
    if existing.is_some_and(|prior| prior != i64::from(revision)) {
        return Err("downloads.stale".into());
    }
    if existing.is_some()
        && let Origin::User(owner) = origin
        && (pending > 0 || !new.is_empty())
        && !can_resume(conn, id, pending, owner)?
    {
        return Err("downloads.paused".into());
    }
    if new.is_empty() {
        if pending > 0
            && let Origin::User(owner) = origin
        {
            control(conn, DownloadAction::Resume, Some(id), owner)?;
        }
        return Ok(());
    }
    check_capacity(conn, usize::from(existing.is_none()), new.len())?;
    merge_job(conn, id, revision, origin, offline)?;
    let mut add = conn
        .prepare_cached("INSERT INTO download_pending(book_id,ordinal) VALUES(?1,?2)")
        .map_err(db_error)?;
    for index in new {
        add.execute(params![id, index]).map_err(db_error)?;
    }
    Ok(())
}

fn merge_job(
    conn: &Connection,
    id: u32,
    revision: u32,
    origin: Origin,
    offline: u32,
) -> Result<(), String> {
    let (state, owner, completed, failure) = match origin {
        Origin::User(owner) => ("queued", Some(owner), 0, None),
        // Never authorize a new request by merging it into an active job.
        Origin::Restore => ("paused", None, 0, None),
        Origin::Legacy {
            completed,
            failed: true,
            ..
        } => ("failed", None, completed + offline, Some("network")),
        Origin::Legacy {
            completed,
            failed: false,
            ..
        } => ("paused", None, completed + offline, None),
    };
    conn.prepare_cached(
        "INSERT INTO download_jobs(book_id,link_revision,state,owner,completed,failure)
        VALUES(?1,?2,?3,?4,?5,?6)
        ON CONFLICT(book_id) DO UPDATE SET generation=lower(hex(randomblob(16))),
        state=excluded.state,owner=CASE WHEN excluded.state='queued' AND download_jobs.owner GLOB ?7
            THEN download_jobs.owner ELSE excluded.owner END,
        completed=excluded.completed,failure=excluded.failure",
    )
    .map_err(db_error)?
    .execute(params![
        id,
        revision,
        state,
        owner,
        completed,
        failure,
        visible_pattern()
    ])
    .map_err(db_error)?;
    Ok(())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct OldJob<'a> {
    id: u32,
    title: String,
    #[serde(borrow)]
    chapters: &'a RawValue,
    completed: u32,
    state: DownloadState,
    #[serde(rename = "failure")]
    _failure: Option<String>,
}

fn parse(raw: &str) -> Option<(u32, Vec<u32>, Origin)> {
    let job: OldJob = serde_json::from_str(raw).ok()?;
    if !valid_title(&job.title) || job.id == 0 {
        return None;
    }
    let chapters = serde_json::Deserializer::from_str(job.chapters.get())
        .deserialize_seq(LegacyRows)
        .ok()?;
    if chapters.len() > MAX_CHAPTERS || job.completed as usize >= chapters.len() {
        return None;
    }
    let ordinals = chapters
        .into_iter()
        .map(|index| serde_json::from_str::<u32>(index.get()))
        .collect::<Result<Vec<_>, _>>()
        .ok()?;
    Some((
        job.id,
        ordinals,
        Origin::Legacy {
            title: job.title,
            completed: job.completed,
            failed: job.state == DownloadState::Failed,
        },
    ))
}

pub(super) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    const UNITS: usize = 512 * 1024;
    if raw.len() > UNITS * 3 || raw.encode_utf16().count() > UNITS {
        return Ok(false);
    }
    let mut parser = serde_json::Deserializer::from_str(raw);
    let Ok(entries) = parser.deserialize_seq(LegacyRows) else {
        return Ok(false);
    };
    if parser.end().is_err() {
        return Ok(false);
    }
    let mut seen = HashSet::new();
    let mut complete = true;
    for entry in entries {
        let Some((id, ordinals, origin)) = parse(entry.get()) else {
            complete = false;
            continue;
        };
        if seen.contains(&id) {
            complete = false;
            continue;
        }
        match append(conn, id, &ordinals, origin) {
            Ok(()) => {
                seen.insert(id);
            }
            Err(error) if matches!(error.as_str(), INVALID | LIMIT | UNAVAILABLE) => {
                complete = false
            }
            Err(error) => return Err(error),
        }
    }
    Ok(complete)
}
