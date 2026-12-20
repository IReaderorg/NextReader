//! A queue backup contains pending choices only. The ordered book and chapter
//! frames already carry their source identities. Never export worker state.
use super::{
    Entry, Frames, INVALID, LIMIT, Record, RestoreNotice, RestoreNoticeKind, RestoreReport,
    linked_digest, table_exists,
};
use crate::data::{downloads as queue, sqlite::db_error};
use crate::domain::{
    downloads::{MAX_JOBS, MAX_PENDING},
    linked::MAX_CHAPTERS,
};
use prost::Message;
use rusqlite::{Connection, OptionalExtension};
use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};

#[derive(Message)]
struct BackupDownload {
    #[prost(uint32, tag = "1")]
    book_number: u32,
    #[prost(uint32, repeated, tag = "2")]
    chapters: Vec<u32>,
}

impl Record for BackupDownload {
    const MAX_BYTES: usize = 64 * 1024;
}

// A repair authorizes replacing this exact local copy. The archive already
// carries that copy. Restore only missing-chapter intents, never replacement
// authority or fingerprints. Leave empty (invalid) jobs visible to validation.
const PORTABLE: &str = "
    NOT EXISTS(SELECT 1 FROM download_pending p WHERE p.book_id=j.book_id)
    OR EXISTS(SELECT 1 FROM download_pending p
              WHERE p.book_id=j.book_id AND p.repair_token IS NULL)";

pub(super) fn count(conn: &Connection) -> Result<u32, String> {
    let n: u32 = conn
        .query_row(
            &format!("SELECT count(*) FROM download_jobs j WHERE {PORTABLE}"),
            [],
            |r| r.get(0),
        )
        .map_err(db_error)?;
    if n as usize > MAX_JOBS {
        return Err(LIMIT.into());
    }
    Ok(n)
}

pub(super) fn write(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    count: u32,
) -> Result<(), String> {
    if count == 0 {
        return Ok(());
    }
    queue::check_capacity(conn, 0, 0)?;
    let mut jobs = conn
        .prepare(&format!(
            "WITH ordered AS (SELECT id,row_number() OVER (ORDER BY id) AS n FROM books)
             SELECT book_id,n FROM download_jobs j JOIN ordered b ON b.id=j.book_id
             WHERE {PORTABLE} ORDER BY j.position"
        ))
        .map_err(db_error)?;
    let mut pending = conn
        .prepare(
            "SELECT p.ordinal,c.available FROM download_pending p
        JOIN chapters c USING(book_id,ordinal)
        WHERE book_id=?1 AND p.repair_token IS NULL ORDER BY p.position",
        )
        .map_err(db_error)?;
    let mut rows = jobs.query([]).map_err(db_error)?;
    let mut written = 0;
    while let Some(row) = rows.next().map_err(db_error)? {
        let book_number = row.get(1).map_err(db_error)?;
        let mut items = pending
            .query([row.get::<_, u32>(0).map_err(db_error)?])
            .map_err(db_error)?;
        let mut chapters = Vec::new();
        while let Some(item) = items.next().map_err(db_error)? {
            if item.get::<_, bool>(1).map_err(db_error)? || chapters.len() >= MAX_CHAPTERS {
                return Err(INVALID.into());
            }
            chapters.push(item.get(0).map_err(db_error)?);
        }
        if chapters.is_empty() {
            return Err(INVALID.into());
        }
        out.put(&BackupDownload {
            book_number,
            chapters,
        })?;
        written += 1;
    }
    if written != count {
        return Err(INVALID.into());
    }
    Ok(())
}

// Use fixed-size keys instead of making another copy of every chapter URL.
pub(super) struct Intent {
    offset: usize,
    book: [u8; 32],
    chapters: Vec<[u8; 32]>,
}

pub(super) fn read(
    frames: &mut Frames<impl Read>,
    count: u32,
    books: &[Entry],
) -> Result<Vec<Intent>, String> {
    if count as usize > MAX_JOBS || count as usize > books.len() {
        return Err(INVALID.into());
    }
    let mut intents = Vec::new();
    let mut seen = HashSet::new();
    let mut total = 0;
    for _ in 0..count {
        let row: BackupDownload = frames.get()?;
        let offset = row.book_number.checked_sub(1).ok_or(INVALID)? as usize;
        let entry = books.get(offset).ok_or(INVALID)?;
        let link = entry.book.link.as_ref().ok_or(INVALID)?;
        let book = linked_digest(&link.source_id, &link.book_url);
        total += row.chapters.len();
        if !seen.insert(book)
            || row.chapters.is_empty()
            || row.chapters.len() > MAX_CHAPTERS
            || total > MAX_PENDING
        {
            return Err(INVALID.into());
        }
        let mut unique = HashSet::new();
        let mut chapters = Vec::new();
        for ordinal in row.chapters {
            let chapter = entry.chapters.get(ordinal as usize).ok_or(INVALID)?;
            if chapter.available || !unique.insert(ordinal) {
                return Err(INVALID.into());
            }
            chapters.push(linked_digest(
                &link.source_id,
                chapter.link_url.as_deref().ok_or(INVALID)?,
            ));
        }
        intents.push(Intent {
            offset,
            book,
            chapters,
        });
    }
    Ok(intents)
}

fn additions(conn: &Connection, id: u32, intent: &Intent) -> Result<Vec<u32>, String> {
    let link: Option<(String, String)> = conn
        .prepare_cached("SELECT source_id,book_url FROM linked_books WHERE book_id=?1")
        .map_err(db_error)?
        .query_row([id], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()
        .map_err(db_error)?;
    let Some((source, url)) = link else {
        return Ok(Vec::new());
    };
    if linked_digest(&source, &url) != intent.book {
        return Ok(Vec::new());
    }
    let mut candidates=conn.prepare_cached(
        "SELECT l.ordinal,l.chapter_url FROM linked_chapters l JOIN chapters c USING(book_id,ordinal)
         WHERE l.book_id=?1 AND c.available=0 AND NOT EXISTS(
            SELECT 1 FROM download_pending p WHERE p.book_id=l.book_id AND p.ordinal=l.ordinal)"
    ).map_err(db_error)?;
    let mut rows = candidates.query([id]).map_err(db_error)?;
    let mut ordinals = HashMap::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        if ordinals.len() == MAX_CHAPTERS {
            return Err(LIMIT.into());
        }
        let key = linked_digest(&source, &row.get::<_, String>(1).map_err(db_error)?);
        ordinals.insert(key, row.get::<_, u32>(0).map_err(db_error)?);
    }
    Ok(intent
        .chapters
        .iter()
        .filter_map(|key| ordinals.get(key).copied())
        .collect())
}

pub(super) fn merge(
    conn: &Connection,
    entries: Vec<Intent>,
    books: &[Option<u32>],
    apply: bool,
    report: &mut RestoreReport,
) -> Result<(), String> {
    if entries.is_empty() {
        return Ok(());
    }
    report.warnings.push(RestoreNotice::new(
        RestoreNoticeKind::Downloads,
        entries.len() as u32,
    ));
    if !apply && !table_exists(conn, "download_jobs").map_err(db_error)? {
        return Ok(());
    }
    let mut new_jobs = 0;
    let mut new_chapters = 0;
    let mut pending = Vec::new();
    for entry in entries {
        let Some(id) = books.get(entry.offset).copied().ok_or(INVALID)? else {
            if apply {
                return Err(INVALID.into());
            }
            new_jobs += 1;
            new_chapters += entry.chapters.len();
            continue;
        };
        let items = additions(conn, id, &entry)?;
        if items.is_empty() {
            continue;
        }
        let exists = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM download_jobs WHERE book_id=?1)",
                [id],
                |r| r.get::<_, bool>(0),
            )
            .map_err(db_error)?;
        new_jobs += usize::from(!exists);
        new_chapters += items.len();
        if apply {
            pending.push((id, items));
        }
    }
    queue::check_capacity(conn, new_jobs, new_chapters)?;
    for (id, items) in pending {
        // A merge that adds choices pauses an active matching job. A duplicate
        // leaves its current state, progress and in-flight request untouched.
        queue::restore_pending(conn, id, &items)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::backup::{BackupBook, BackupChapter, BackupLink};

    #[test]
    fn rejects_duplicate_unlinked_unavailable_or_out_of_range_selections() {
        let entry = Entry {
            book: BackupBook {
                link: Some(BackupLink {
                    source_id: "sample.source".into(),
                    book_url: "https://example.test/novel".into(),
                    ..Default::default()
                }),
                ..Default::default()
            },
            chapters: vec![
                BackupChapter {
                    link_url: Some("https://example.test/read".into()),
                    ..Default::default()
                },
                BackupChapter {
                    link_url: Some("https://example.test/saved".into()),
                    available: true,
                    ..Default::default()
                },
                BackupChapter::default(),
            ],
            marks: Vec::new(),
            images: Default::default(),
            saved: Default::default(),
        };
        let decode = |jobs: Vec<(u32, Vec<u32>)>| {
            let count = jobs.len() as u32;
            let mut encoder = Frames {
                stream: Vec::new(),
                remaining: 1024 * 1024,
            };
            for (book_number, chapters) in jobs {
                encoder
                    .put(&BackupDownload {
                        book_number,
                        chapters,
                    })
                    .expect("record");
            }
            let mut decoder = Frames {
                stream: encoder.stream.as_slice(),
                remaining: 1024 * 1024,
            };
            read(&mut decoder, count, std::slice::from_ref(&entry))
        };
        assert!(decode(vec![(1, vec![0])]).is_ok());
        for bad in [
            vec![(0, vec![0])],
            vec![(2, vec![0])],
            vec![(1, vec![])],
            vec![(1, vec![0, 0])],
            vec![(1, vec![1])],
            vec![(1, vec![2])],
            vec![(1, vec![u32::MAX])],
            vec![(1, vec![0]), (1, vec![0])],
            vec![(1, vec![0; MAX_CHAPTERS + 1])],
        ] {
            assert!(decode(bad).is_err());
        }
    }
}
