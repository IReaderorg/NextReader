//! User-selected progress is captured once. Later edits, deletions or source
//! migrations must not let an older response overwrite a newer local position.
use super::{
    ACCOUNT, INVALID, LIMIT, MAX_CHANGES, MAX_DATA, MAX_TIME, REMOTE, STALE, STORAGE, account,
    db_error, valid_id, valid_text,
};
use crate::domain::cloud_sync::{
    CloudChoice, CloudConflict, CloudEntity, CloudFailure, CloudMutation,
};
use rusqlite::{Connection, OptionalExtension, params};
use sha2::{Digest, Sha256};
use std::collections::HashMap;

#[derive(Clone, PartialEq)]
pub(super) struct Version {
    pub summary: String,
    pub stamp: i64,
    pub chapter: Option<u32>,
    pub progress: Option<f64>,
}

impl Version {
    pub fn valid(&self) -> bool {
        valid_text(&self.summary, 2048)
            && !self.summary.is_empty()
            && (0..=MAX_TIME).contains(&self.stamp)
            && self.chapter.is_some() == self.progress.is_some()
            && self.progress.is_none_or(|v| (0.0..=1.0).contains(&v))
    }
    pub fn same_content(&self, other: &Self) -> bool {
        self.summary == other.summary && self.progress == other.progress
    }
    fn display(&self) -> String {
        if self.chapter.is_some() {
            String::new()
        } else {
            self.summary.clone()
        }
    }
}

pub(super) struct Change {
    pub id: String,
    pub kind: CloudEntity,
    pub entity_id: String,
    pub book_id: Option<u32>,
    pub title: String,
    pub local: Version,
    pub remote: Option<Version>,
    pub keep_local: bool,
    pub attempts: u32,
    pub failure: Option<CloudFailure>,
    pub scope: Option<[u8; 32]>,
}

impl Change {
    pub fn pending(&self) -> bool {
        self.remote.is_none() || self.keep_local
    }

    pub fn check_local(&self, conn: &Connection) -> Result<(), String> {
        if let Some(id) = self.book_id {
            let (key, current) = position(conn, id)?;
            if key != self.entity_id || self.local != current {
                return Err(STALE.into());
            }
        }
        Ok(())
    }

    pub fn remote_version(
        &self,
        conn: &Connection,
        summary: String,
        stamp: i64,
        scroll: f64,
    ) -> Result<Version, String> {
        let (chapter, progress) = if let Some(book) = self.book_id {
            let index = summary
                .strip_prefix("nr1-")
                .and_then(|value| value.split_once('-'))
                .and_then(|(ordinal, _)| ordinal.parse::<u32>().ok())
                .ok_or(REMOTE)?;
            if chapter_key(conn, book, index)? != summary {
                return Err(REMOTE.into());
            }
            (Some(index), Some(scroll))
        } else {
            (None, None)
        };
        let version = Version {
            summary,
            stamp,
            chapter,
            progress,
        };
        if !version.valid() {
            return Err(REMOTE.into());
        }
        Ok(version)
    }
}

pub(super) fn chapter_key(conn: &Connection, book: u32, index: u32) -> Result<String, String> {
    let (title,url,available)=conn.prepare_cached(
        "SELECT c.title,l.chapter_url,c.available FROM chapters c LEFT JOIN linked_chapters l USING(book_id,ordinal)
         WHERE c.book_id=?1 AND c.ordinal=?2"
    ).map_err(db_error)?.query_row([book,index],|r|Ok((r.get::<_,String>(0)?,r.get::<_,Option<String>>(1)?,r.get::<_,bool>(2)?)))
        .optional().map_err(db_error)?.ok_or(REMOTE)?;
    if !available {
        return Err("cloud.unavailable".into());
    }
    let key = Sha256::new()
        .chain_update(b"omnira/progress/v1\0")
        .chain_update(url.as_deref().unwrap_or(&title))
        .finalize();
    Ok(format!("nr1-{index}-{}", super::hex_digest(&key)))
}

fn position(conn: &Connection, book: u32) -> Result<(String, Version), String> {
    position_with(conn, book, chapter_key)
}

pub(super) fn position_with(
    conn: &Connection,
    book: u32,
    identify: fn(&Connection, u32, u32) -> Result<String, String>,
) -> Result<(String, Version), String> {
    let (key,chapter,progress,stamp)=conn.prepare_cached(
        "SELECT lower(hex(digest)),chapter,progress,CAST(round(last_read*1000) AS INTEGER) FROM books WHERE id=?1"
    ).map_err(db_error)?.query_row([book],|r|Ok((r.get::<_,String>(0)?,r.get::<_,u32>(1)?,r.get(2)?,r.get(3)?)))
        .optional().map_err(db_error)?.ok_or(STALE)?;
    let version = Version {
        summary: identify(conn, book, chapter)?,
        stamp,
        chapter: Some(chapter),
        progress: Some(progress),
    };
    if key.len() != 64 || !version.valid() {
        return Err(STORAGE.into());
    }
    Ok((format!("nr1-{key}"), version))
}

pub(super) fn rows(conn: &Connection) -> Result<Vec<Change>, String> {
    let mut statement=conn.prepare_cached(
        "SELECT j.id,j.kind,j.entity_id,j.book_id,coalesce(b.title,j.title),j.local_summary,j.local_updated,
         j.local_chapter,j.local_progress,j.remote_summary,j.remote_updated,j.remote_chapter,j.remote_progress,
         j.keep_local,j.attempts,j.failure,j.scope FROM cloud_changes j LEFT JOIN books b ON b.id=j.book_id
         ORDER BY j.position LIMIT ?1"
    ).map_err(db_error)?;
    let mut rows = statement
        .query([(MAX_CHANGES + 1) as u32])
        .map_err(db_error)?;
    let mut changes = Vec::new();
    let mut size = 0;
    while let Some(row) = rows.next().map_err(db_error)? {
        let read = |index| -> Result<Version, String> {
            let version = Version {
                summary: row.get(index).map_err(db_error)?,
                stamp: row.get(index + 1).map_err(db_error)?,
                chapter: row.get(index + 2).map_err(db_error)?,
                progress: row.get(index + 3).map_err(db_error)?,
            };
            if !version.valid() {
                return Err(STORAGE.into());
            }
            Ok(version)
        };
        let change = Change {
            id: row.get(0).map_err(db_error)?,
            kind: match row.get::<_, String>(1).map_err(db_error)?.as_str() {
                "library_snapshot" => CloudEntity::LibrarySnapshot,
                "book" => CloudEntity::Book,
                _ => return Err(STORAGE.into()),
            },
            entity_id: row.get(2).map_err(db_error)?,
            book_id: row.get(3).map_err(db_error)?,
            title: row.get(4).map_err(db_error)?,
            local: read(5)?,
            remote: if row.get::<_, Option<i64>>(10).map_err(db_error)?.is_some() {
                Some(read(9)?)
            } else {
                None
            },
            keep_local: row.get(13).map_err(db_error)?,
            attempts: row.get(14).map_err(db_error)?,
            failure: match row
                .get::<_, Option<String>>(15)
                .map_err(db_error)?
                .as_deref()
            {
                Some("network") => Some(CloudFailure::Network),
                Some("rejected") => Some(CloudFailure::Rejected),
                None => None,
                _ => return Err(STORAGE.into()),
            },
            scope: row.get(16).map_err(db_error)?,
        };
        if !valid_id(&change.id) || !valid_id(&change.entity_id) {
            return Err(STORAGE.into());
        }
        size += change.title.len()
            + change.local.summary.len()
            + change.remote.as_ref().map_or(0, |r| r.summary.len());
        if changes.len() == MAX_CHANGES || size > MAX_DATA {
            return Err(LIMIT.into());
        }
        changes.push(change);
    }
    Ok(changes)
}

pub(super) fn presentation(
    conn: &Connection,
) -> Result<(Vec<CloudMutation>, Vec<CloudConflict>), String> {
    let mut queue = Vec::new();
    let mut conflicts = Vec::new();
    let mut subject = None;
    for change in rows(conn)? {
        let local = change.local;
        if !change.keep_local
            && let Some(remote) = change.remote
        {
            // A different account must not see the previous remote position.
            // Leave it pending so the original subject can still resolve it.
            if change.book_id.is_some() {
                let current = subject.get_or_insert_with(|| account::conflict_scope(conn).ok());
                if current.is_none() || *current != change.scope {
                    continue;
                }
            }
            conflicts.push(CloudConflict {
                id: change.id,
                kind: change.kind,
                entity_id: change.entity_id,
                title: change.title,
                local_summary: local.display(),
                remote_summary: remote.display(),
                local_updated_at_ms: local.stamp,
                remote_updated_at_ms: remote.stamp,
                local_chapter: local.chapter,
                remote_chapter: remote.chapter,
                local_progress: local.progress,
                remote_progress: remote.progress,
            });
        } else {
            let book_count = local
                .summary
                .strip_suffix(" books & reading progress snapshot")
                .and_then(|n| n.parse().ok());
            queue.push(CloudMutation {
                id: change.id,
                kind: change.kind,
                entity_id: change.entity_id,
                title: change.title,
                summary: local.display(),
                updated_at_ms: local.stamp,
                attempts: change.attempts,
                failure: change.failure,
                book_count,
                chapter: local.chapter,
                progress: local.progress,
            });
        }
    }
    Ok((queue, conflicts))
}

fn refresh_local(conn: &Connection, id: &str, local: &Version) -> Result<(), String> {
    let updated = conn
        .prepare_cached(
            "UPDATE cloud_changes SET local_summary=?1,local_updated=?2,local_chapter=?3,
             local_progress=?4 WHERE id=?5",
        )
        .map_err(db_error)?
        .execute(params![
            local.summary,
            local.stamp,
            local.chapter,
            local.progress,
            id
        ])
        .map_err(db_error)?;
    if updated != 1 {
        return Err(STALE.into());
    }
    Ok(())
}

pub(super) fn enqueue(conn: &Connection, scope: &[u8; 32]) -> Result<(), String> {
    let mut selected = conn
        .prepare_cached(
            "SELECT b.id FROM books b JOIN chapters c ON c.book_id=b.id AND c.ordinal=b.chapter
         WHERE b.last_read>0 AND c.available=1 ORDER BY b.id LIMIT ?1",
        )
        .map_err(db_error)?;
    let books = selected
        .query_map([(MAX_CHANGES + 1) as u32], |r| r.get::<_, u32>(0))
        .map_err(db_error)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(db_error)?;
    if books.is_empty() {
        return Err("cloud.empty".into());
    }
    if books.len() > MAX_CHANGES {
        return Err(LIMIT.into());
    }
    // Only an explicit fresh capture supersedes an old, unbound text marker.
    // A user decision still awaiting review remains local.
    conn.execute(
        "DELETE FROM cloud_changes WHERE book_id IS NULL AND
            (remote_updated IS NULL OR keep_local=1)",
        [],
    )
    .map_err(db_error)?;
    let current: HashMap<_, _> = rows(conn)?
        .into_iter()
        .filter_map(|entry| entry.book_id.map(|id| (id, entry)))
        .collect();
    let mut save=conn.prepare_cached(
        "INSERT INTO cloud_changes(kind,entity_id,book_id,local_summary,local_updated,local_chapter,local_progress,scope)
         VALUES('book',?1,?2,?3,?4,?5,?6,?7)"
    ).map_err(db_error)?;
    let mut subject = None;
    for book in books {
        let (entity, local) = position(conn, book)?;
        if let Some(prior) = current.get(&book) {
            let same_owner = entity == prior.entity_id && prior.scope.as_ref() == Some(scope);
            if !prior.pending() {
                // Re-capture can update the local side for a fresh review.
                // Keep the remote version and the unresolved decision intact.
                if same_owner && prior.local != local {
                    let active = subject.get_or_insert_with(|| account::conflict_scope(conn).ok());
                    if active.as_ref() == Some(scope) {
                        refresh_local(conn, &prior.id, &local)?;
                    }
                }
                continue;
            }
            if same_owner && prior.local == local {
                continue;
            }
            conn.execute("DELETE FROM cloud_changes WHERE book_id=?1", [book])
                .map_err(db_error)?;
        }
        save.execute(params![
            entity,
            book,
            local.summary,
            local.stamp,
            local.chapter,
            local.progress,
            scope
        ])
        .map_err(db_error)?;
    }
    Ok(())
}

pub(super) fn resolve(conn: &Connection, id: &str, choice: CloudChoice) -> Result<(), String> {
    if !valid_id(id) {
        return Err(INVALID.into());
    }
    let change = rows(conn)?
        .into_iter()
        .find(|r| r.id == id && !r.pending())
        .ok_or(STALE)?;
    let remote = change.remote.as_ref().ok_or(STALE)?;
    if change.book_id.is_some() && change.scope != Some(account::conflict_scope(conn)?) {
        return Err(ACCOUNT.into());
    }
    match choice {
        CloudChoice::Local => {
            if let Some(book) = change.book_id {
                let (key, local) = position(conn, book)?;
                if key != change.entity_id {
                    return Err(STALE.into());
                }
                refresh_local(conn, id, &local)?;
            }
            conn.execute(
                "UPDATE cloud_changes SET keep_local=1,attempts=0,failure=NULL WHERE id=?1",
                [id],
            )
            .map_err(db_error)?;
        }
        CloudChoice::Remote => {
            // Legacy text summaries have no reliable book/chapter link. Only
            // typed snapshots can change an offline reading position.
            if let Some(book) = change.book_id {
                change.check_local(conn)?;
                let chapter = remote.chapter.ok_or(REMOTE)?;
                if chapter_key(conn, book, chapter)? != remote.summary {
                    return Err(STALE.into());
                }
                conn.execute(
                    "UPDATE books SET chapter=?1,progress=?2,last_read=?3 WHERE id=?4",
                    params![chapter, remote.progress, remote.stamp as f64 / 1000.0, book],
                )
                .map_err(db_error)?;
            }
            conn.execute("DELETE FROM cloud_changes WHERE id=?1", [id])
                .map_err(db_error)?;
        }
    }
    let operation = match choice {
        CloudChoice::Local => "keptLocal",
        CloudChoice::Remote => "keptRemote",
    };
    conn.execute(
        "UPDATE cloud_state SET operation=?1,pushed=0,pulled=0,failed=0",
        [operation],
    )
    .map_err(db_error)?;
    Ok(())
}
