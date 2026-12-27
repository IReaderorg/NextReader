//! Foreground review and durable, device-bound library refresh permission.
//! Download plans never grant library refresh access, or vice versa.
mod refresh;

use super::{STORAGE, Step, Stop, fingerprint, registry, wasm_sources, write};
use crate::domain::community_translations::mature_genres;
use nextreader_source_host::runtime::WasmSourceHost;
use rusqlite::{Connection, OptionalExtension, params};
use std::{
    collections::BTreeMap,
    sync::{Mutex, atomic::Ordering},
    time::{Duration, Instant},
};

#[derive(Clone, Copy, PartialEq)]
pub(super) struct Policy {
    pub epoch: i64,
    pub filter: i32,
    pub skip_empty: bool,
    pub queue_new: bool,
}

struct Review {
    db: String,
    policy: Policy,
    started: Instant,
    grants: BTreeMap<String, String>,
}

static PENDING: Mutex<Option<Review>> = Mutex::new(None);

fn grants(
    dir: &str,
    conn: &Connection,
    policy: Policy,
) -> Result<BTreeMap<String, String>, String> {
    let installed = wasm_sources::list_sources(dir)?;
    let mut result = BTreeMap::new();
    let mut books = conn
        .prepare(
            "SELECT l.book_url,l.genres_json FROM linked_books l JOIN books b ON b.id=l.book_id
         WHERE b.favorite=1 AND l.source_id=?1
           AND NOT EXISTS(SELECT 1 FROM book_organization o WHERE o.book_id=b.id AND o.archived)
           AND NOT EXISTS(SELECT 1 FROM book_update_policy u WHERE u.book_id=b.id
                          AND u.mode IN ('manual','paused'))
           AND (?2=0 OR b.publication_status=3-?2)
           AND (?3=0 OR EXISTS(SELECT 1 FROM linked_chapters c WHERE c.book_id=b.id))",
        )
        .map_err(|_| STORAGE)?;
    for source in &installed {
        let Some(token) = fingerprint(source) else {
            continue;
        };
        if installed.iter().filter(|row| row.id == source.id).count() != 1 {
            continue;
        }
        let mut rows = books
            .query(params![source.id, policy.filter, policy.skip_empty])
            .map_err(|_| STORAGE)?;
        while let Some(row) = rows.next().map_err(|_| STORAGE)? {
            let url: String = row.get(0).map_err(|_| STORAGE)?;
            let genres = crate::data::similar_titles::decode(row.get(1).map_err(|_| STORAGE)?)
                .map_err(|_| STORAGE)?
                .unwrap_or_default();
            if !mature_genres(&genres)
                && wasm_sources::check_linked_origin(&url, &source.approved_origins).is_ok()
            {
                result.insert(source.id.clone(), token);
                break;
            }
        }
    }
    Ok(result)
}

pub(super) fn control(
    db: &str,
    dir: &str,
    reader: &Connection,
    action: i32,
    policy: Policy,
) -> Result<i32, String> {
    let epoch = policy.epoch;
    if epoch <= 0 {
        return Err(STORAGE.into());
    }
    if action == 3 {
        return reader
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM periodic_library WHERE epoch=?1)",
                [epoch],
                |r| r.get(0),
            )
            .map_err(|_| STORAGE.into());
    }
    let mut pending = PENDING.lock().map_err(|_| STORAGE)?;
    if action == 2 {
        if pending
            .as_ref()
            .is_some_and(|p| p.db == db && p.policy.epoch == epoch)
        {
            *pending = None;
        }
        let _claim = registry::database(db)?;
        return write(db, |tx| {
            tx.execute("DELETE FROM periodic_library WHERE epoch=?1", [epoch])
                .map_err(|_| STORAGE)?;
            Ok(1)
        });
    }
    if !matches!(action, 1 | 4) || !(0..=2).contains(&policy.filter) {
        return Err(STORAGE.into());
    }
    let _guard = wasm_sources::source_guard();
    if action == 4 {
        *pending = None;
        let grants = grants(dir, reader, policy)?;
        let count = i32::try_from(grants.len()).map_err(|_| STORAGE)?;
        if count > 0 {
            *pending = Some(Review {
                db: db.to_owned(),
                policy,
                started: Instant::now(),
                grants,
            });
        }
        return Ok(count);
    }
    let Some(review) = pending.take() else {
        return Ok(0);
    };
    if review.db != db
        || review.policy != policy
        || review.started.elapsed() > Duration::from_secs(300)
    {
        return Ok(0);
    }
    let _claim = registry::database(db)?;
    write(db, |tx| {
        if grants(dir, tx, policy)? != review.grants {
            return Ok(0);
        }
        tx.execute("DELETE FROM periodic_library_sources", [])
            .map_err(|_| STORAGE)?;
        tx.execute("DELETE FROM periodic_library", [])
            .map_err(|_| STORAGE)?;
        tx.execute(
            "INSERT INTO periodic_library(singleton,epoch,completion,skip_empty,queue_new)
             VALUES(1,?1,?2,?3,?4)",
            params![epoch, policy.filter, policy.skip_empty, policy.queue_new],
        )
        .map_err(|_| STORAGE)?;
        for (id, tag) in &review.grants {
            tx.execute(
                "INSERT INTO periodic_library_sources(epoch,source_id,fingerprint) VALUES(?1,?2,?3)",
                params![epoch,id,tag]
            ).map_err(|_| STORAGE)?;
        }
        Ok(1)
    })
}

#[derive(PartialEq)]
struct Target {
    epoch: i64,
    cursor: u32,
    upper: u32,
    id: u32,
    source: String,
    url: String,
    token: String,
    revision: u32,
    policy_revision: u32,
    updated: f64,
    title: String,
    author: String,
    synopsis: String,
    genres: Vec<String>,
    queue: bool,
}

fn next(conn: &Connection, epoch: i64) -> Result<Option<Target>, String> {
    conn.query_row(
        "SELECT p.cursor,p.upper_id,b.id,l.source_id,l.book_url,s.fingerprint,b.link_revision,
                b.last_updated,b.title,b.author,l.synopsis,l.genres_json,p.queue_new,
                coalesce(u.revision,0)
         FROM periodic_library p JOIN periodic_library_sources s USING(epoch)
         JOIN linked_books l ON s.source_id=l.source_id JOIN books b ON b.id=l.book_id
         LEFT JOIN book_update_policy u ON u.book_id=b.id
         WHERE p.epoch=?1 AND b.favorite=1 AND b.id>p.cursor AND b.id<=p.upper_id
           AND NOT EXISTS(SELECT 1 FROM book_organization o WHERE o.book_id=b.id AND o.archived)
           AND (u.book_id IS NULL OR u.mode='inherit' OR
                (u.mode='interval' AND b.last_updated+3600*u.interval_hours<=unixepoch('subsec')))
           AND (p.completion=0 OR b.publication_status=3-p.completion)
           AND (p.skip_empty=0 OR EXISTS(SELECT 1 FROM linked_chapters c WHERE c.book_id=b.id))
         ORDER BY b.id LIMIT 1",
        [epoch],
        |row| {
            Ok(Target {
                epoch,
                cursor: row.get(0)?,
                upper: row.get(1)?,
                id: row.get(2)?,
                source: row.get(3)?,
                url: row.get(4)?,
                token: row.get(5)?,
                revision: row.get(6)?,
                updated: row.get(7)?,
                title: row.get(8)?,
                author: row.get(9)?,
                synopsis: row.get(10)?,
                genres: crate::data::similar_titles::decode(row.get(11)?)?.unwrap_or_default(),
                queue: row.get(12)?,
                policy_revision: row.get(13)?,
            })
        },
    )
    .optional()
    .map_err(|_| STORAGE.into())
}

// A worker can retire while waiting for the writer or while staging changes.
// A retired transaction must not advance the cursor or publish partial work.
fn write_active<T>(
    db: &str,
    stop: &Stop,
    mut proceed: impl FnMut() -> bool,
    change: impl FnOnce(&Connection) -> Result<T, String>,
) -> Result<Option<T>, String> {
    let mut active = || {
        !stop.cancelled.load(Ordering::Acquire)
            && proceed()
            && !stop.cancelled.load(Ordering::Acquire)
    };
    let mut retired = false;
    let result = write(db, |tx| {
        if !active() {
            return Ok(None);
        }
        let value = change(tx)?;
        if !active() {
            retired = true;
            return Err("downloads.stale".into());
        }
        Ok(Some(value))
    });
    if retired { Ok(None) } else { result }
}

pub(super) fn step(
    db: &str,
    dir: &str,
    reader: &Connection,
    epoch: i64,
    host: &WasmSourceHost,
    stop: &Stop,
    mut proceed: impl FnMut() -> bool,
) -> Result<Step, String> {
    if !proceed() || stop.cancelled.load(Ordering::Acquire) {
        return Ok(Step::Deferred);
    }
    let Some(_lease) = super::Lease::acquire(db, dir)? else {
        return Ok(Step::Busy);
    };
    let Some(target) = write_active(db, stop, &mut proceed, |tx| {
        tx.execute(
            "UPDATE periodic_library SET upper_id=(SELECT coalesce(max(id),0) FROM books)
             WHERE epoch=?1 AND upper_id=0",
            [epoch],
        )
        .map_err(|_| STORAGE)?;
        let target = next(tx, epoch)?;
        if target.is_none() {
            tx.execute(
                "UPDATE periodic_library SET cursor=0,upper_id=0 WHERE epoch=?1",
                [epoch],
            )
            .map_err(|_| STORAGE)?;
        }
        Ok(target)
    })?
    else {
        return Ok(Step::Deferred);
    };
    let Some(target) = target else {
        return Ok(Step::Complete);
    };
    let mut current = || {
        !stop.cancelled.load(Ordering::Acquire)
            && proceed()
            && next(reader, epoch).is_ok_and(|candidate| candidate.as_ref() == Some(&target))
    };
    // A bad source or a challenge must not starve the rest of the library.
    let fetched = if mature_genres(&target.genres) {
        None
    } else {
        refresh::load(dir, reader, &target, host, stop, &mut current).ok()
    };
    if !current() {
        return Ok(Step::Deferred);
    }
    let _guard = wasm_sources::source_guard();
    let details = fetched.and_then(|(session, details)| {
        let installer = nextreader_source_host::repository::SourceInstaller::new(dir);
        session.verify(&installer, true).ok()?;
        Some(details)
    });
    // The platform guard checks the admitted session on the worker thread.
    // Do not call current() in the writer: it also queries the separate reader.
    let outcome = publish(db, &target, details.as_ref(), stop, proceed)?;
    if target.queue && outcome == Step::More {
        registry::notify(db);
    }
    Ok(outcome)
}

fn publish(
    db: &str,
    target: &Target,
    details: Option<&refresh::Snapshot>,
    stop: &Stop,
    proceed: impl FnMut() -> bool,
) -> Result<Step, String> {
    let result = write_active(db, stop, proceed, |tx| {
        if next(tx, target.epoch)?.as_ref() != Some(target) {
            return Ok(Step::Deferred);
        }
        if let Some(details) = details {
            refresh::commit(tx, target, details)?;
        }
        tx.execute(
            "UPDATE periodic_library SET cursor=?1 WHERE epoch=?2 AND cursor=?3 AND upper_id=?4",
            params![target.id, target.epoch, target.cursor, target.upper],
        )
        .map_err(|_| STORAGE)?;
        Ok(Step::More)
    })?;
    Ok(result.unwrap_or(Step::Deferred))
}
