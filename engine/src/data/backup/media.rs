//! Optional v18 section for the saved media shelf and illustrated progress.
//! Persist public catalog locators and semantic page keys only. A source
//! installation, its permissions and its playback session never travel.
use super::{
    Entry, Frames, INVALID, LIMIT, MAX_BOOKS, Record, RestoreNotice, RestoreNoticeKind,
    RestoreReport, db_error, linked_digest, table_exists,
};
use crate::data::{
    restore::Guard,
    wasm_sources::{illustrated::progress, saved},
};
use crate::domain::illustrated::IllustratedPosition;
use prost::Message;
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};

#[cfg(test)]
mod tests;

const MAX_POSITIONS: usize = 65_536;
const MAX_OWNERS: usize = MAX_BOOKS + saved::MAX_SAVED;

#[derive(Message)]
struct Header {
    #[prost(uint32, tag = "1")]
    owners: u32,
    #[prost(bool, tag = "2")]
    providers: bool,
}

impl Record for Header {
    const MAX_BYTES: usize = 16;
}

#[derive(Message)]
struct Title {
    #[prost(string, tag = "1")]
    source: String,
    #[prost(string, tag = "2")]
    url: String,
    #[prost(string, tag = "3")]
    title: String,
    #[prost(string, tag = "4")]
    kind: String,
}

impl Title {
    fn valid(&self) -> bool {
        saved::valid_entry(&self.source, &self.url, &self.title, &self.kind)
    }
}

#[derive(Message)]
struct Owner {
    #[prost(bytes = "vec", tag = "1")]
    work: Vec<u8>,
    #[prost(message, optional, tag = "2")]
    title: Option<Title>,
    #[prost(uint32, tag = "3")]
    positions: u32,
}

impl Record for Owner {
    const MAX_BYTES: usize = 6 * 1024;
}

#[derive(Message)]
struct Mark {
    #[prost(string, tag = "1")]
    chapter: String,
    #[prost(string, tag = "2")]
    leaf: String,
    #[prost(uint32, tag = "3")]
    page: u32,
    #[prost(uint32, tag = "4")]
    offset: u32,
}

impl Record for Mark {
    const MAX_BYTES: usize = 160;
}

struct Work {
    key: [u8; 32],
    title: Option<Title>,
    /// First item is the resume point, then bookmarks ordered by chapter key.
    positions: Vec<IllustratedPosition>,
}

impl Work {
    // Only the reader's explicit Save action may adopt private checkpoints.
    // A cleared visit still owns its position through the digest. Linked
    // books restore normally unless an illustrated resume covers the same
    // chapter. In that case defer its page ledger while keeping the book.
    fn conflicts(&self, conn: &Connection) -> Result<bool, String> {
        if let Some(title) = &self.title {
            conn.prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM media_visits WHERE work_key=?1)
                     OR EXISTS(SELECT 1 FROM media_visits
                               WHERE source_id=?2 AND book_url=?3 AND episode IS NOT NULL)",
            )
            .map_err(db_error)?
            .query_row(params![&self.key[..], title.source, title.url], |r| {
                r.get(0)
            })
            .map_err(db_error)
        } else {
            let resume = self.positions.first().ok_or(INVALID)?;
            conn.prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM media_visits WHERE work_key=?1 AND chapter_key=?2)",
            )
            .map_err(db_error)?
            .query_row(params![&self.key[..], resume.chapter_key], |r| r.get(0))
            .map_err(db_error)
        }
    }
}

#[derive(Default)]
pub(super) struct Archive {
    works: Vec<Work>,
    // Positions refer to archive book order, never to DB row numbers.
    linked: HashMap<[u8; 32], usize>,
}

impl Archive {
    pub(super) fn present(&self) -> bool {
        !self.works.is_empty()
    }

    pub(super) fn bind(&self, conn: &Connection, guard: &mut Guard) -> Result<(), String> {
        if self.present() && table_exists(conn, "media_visits").map_err(db_error)? {
            for work in &self.works {
                if work.conflicts(conn)? {
                    guard.media_conflict(&work.key, work.title.is_some())?;
                }
            }
        }
        if self.works.iter().any(|w| w.title.is_some()) {
            guard.scan(
                conn,
                "saved_media",
                "SELECT id,source_id,book_url,title,kind FROM saved_media ORDER BY id",
            )?;
            guard.scan(
                conn,
                "media_illustrated_positions",
                "SELECT * FROM media_illustrated_positions ORDER BY book_id,work_key,slot",
            )?;
        }
        if !self.linked.is_empty() {
            guard.scan(
                conn,
                "linked_books",
                "SELECT book_id,source_id,book_url FROM linked_books ORDER BY book_id",
            )?;
            guard.scan(
                conn,
                "illustrated_positions",
                "SELECT * FROM illustrated_positions ORDER BY book_id,work_key,slot",
            )?;
        }
        Ok(())
    }

    pub(super) fn write(
        self,
        frames: &mut Frames<impl Write>,
        providers: bool,
    ) -> Result<(), String> {
        frames.put(&Header {
            owners: self.works.len() as u32,
            providers,
        })?;
        for work in self.works {
            frames.put(&Owner {
                work: work.key.to_vec(),
                title: work.title,
                positions: work.positions.len() as u32,
            })?;
            for p in work.positions {
                frames.put(&Mark {
                    chapter: p.chapter_key,
                    leaf: p.page_key,
                    page: p.page,
                    offset: p.offset,
                })?;
            }
        }
        Ok(())
    }
}

pub(super) fn collect(conn: &Connection) -> Result<Archive, String> {
    let mut archive = Archive::default();
    let mut remaining = MAX_POSITIONS;
    let mut append = |id, key, title: Option<Title>| -> Result<(), String> {
        let ledger = if title.is_some() {
            &progress::MEDIA
        } else {
            &progress::LINKED
        };
        let state = progress::positions_in(ledger, conn, id, &key).map_err(|_| INVALID)?;
        // A replaced provider can leave private recovery rows for the previous
        // edition. They are never attached to the new edition in a backup.
        if title.is_none() && state.resume.is_none() {
            return Ok(());
        }
        let mut positions = Vec::new();
        positions.extend(state.resume);
        positions.extend(state.bookmarks);
        remaining = remaining.checked_sub(positions.len()).ok_or(LIMIT)?;
        if archive.works.len() >= MAX_OWNERS {
            return Err(LIMIT.into());
        }
        archive.works.push(Work {
            key,
            title,
            positions,
        });
        Ok(())
    };
    if table_exists(conn, "saved_media").map_err(db_error)? {
        let mut query = conn
            .prepare("SELECT id,source_id,book_url,title,kind FROM saved_media ORDER BY id LIMIT ?")
            .map_err(db_error)?;
        let limit = i64::try_from(saved::MAX_SAVED + 1).map_err(|_| LIMIT)?;
        let mut rows = query.query([limit]).map_err(db_error)?;
        let mut count = 0;
        while let Some(row) = rows.next().map_err(db_error)? {
            count += 1;
            if count > saved::MAX_SAVED {
                return Err(LIMIT.into());
            }
            let title = Title {
                source: row.get(1).map_err(db_error)?,
                url: row.get(2).map_err(db_error)?,
                title: row.get(3).map_err(db_error)?,
                kind: row.get(4).map_err(db_error)?,
            };
            if !title.valid() {
                return Err(INVALID.into());
            }
            let key = linked_digest(&title.source, &title.url);
            append(row.get::<_, u32>(0).map_err(db_error)?, key, Some(title))?;
        }
    }
    if table_exists(conn, "illustrated_positions").map_err(db_error)? {
        let mut query = conn
            .prepare(
                "SELECT l.book_id,l.source_id,l.book_url FROM linked_books l
             WHERE EXISTS(SELECT 1 FROM illustrated_positions p WHERE p.book_id=l.book_id)
             ORDER BY l.book_id",
            )
            .map_err(db_error)?;
        let mut rows = query.query([]).map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let source: String = row.get(1).map_err(db_error)?;
            let url: String = row.get(2).map_err(db_error)?;
            append(
                row.get::<_, u32>(0).map_err(db_error)?,
                linked_digest(&source, &url),
                None,
            )?;
        }
    }
    Ok(archive)
}

pub(super) fn read(
    frames: &mut Frames<impl Read>,
    books: &[Entry],
    original_metadata: bool,
) -> Result<(Archive, bool), String> {
    let header: Header = frames.get()?;
    // v19 can carry original publication data alone. Its section header
    // indicates whether the provider footer follows, even with no media.
    if header.owners == 0 && original_metadata {
        return Ok((Archive::default(), header.providers));
    }
    if header.owners == 0 || header.owners as usize > MAX_OWNERS {
        return Err(INVALID.into());
    }
    let mut links = HashMap::new();
    for (index, book) in books.iter().enumerate() {
        if let Some(link) = &book.book.link {
            let key = linked_digest(&link.source_id, &link.book_url);
            if links.insert(key, index).is_some() {
                return Err(INVALID.into());
            }
        }
    }
    let mut titles = HashSet::new();
    let mut archive = Archive::default();
    let mut remaining = MAX_POSITIONS;
    for _ in 0..header.owners {
        let owner: Owner = frames.get()?;
        let key: [u8; 32] = owner.work.try_into().map_err(|_| INVALID)?;
        if let Some(title) = &owner.title {
            if !title.valid()
                || key != linked_digest(&title.source, &title.url)
                || !titles.insert(key)
                || titles.len() > saved::MAX_SAVED
            {
                return Err(INVALID.into());
            }
        } else {
            if owner.positions == 0 {
                return Err(INVALID.into());
            }
            let index = links.remove(&key).ok_or(INVALID)?;
            archive.linked.insert(key, index);
        }
        let count = owner.positions as usize;
        if count > progress::MAX_BOOKMARKS + 1 {
            return Err(LIMIT.into());
        }
        remaining = remaining.checked_sub(count).ok_or(LIMIT)?;
        let mut positions = Vec::<IllustratedPosition>::with_capacity(count);
        for n in 0..count {
            let mark: Mark = frames.get()?;
            let position = IllustratedPosition {
                chapter_key: mark.chapter,
                page_key: mark.leaf,
                page: mark.page,
                offset: mark.offset,
            };
            if !progress::valid_position(&position)
                || (n > 1 && positions[n - 1].chapter_key >= position.chapter_key)
            {
                return Err(INVALID.into());
            }
            positions.push(position);
        }
        archive.works.push(Work {
            key,
            title: owner.title,
            positions,
        });
    }
    Ok((archive, header.providers))
}

fn saved_title(conn: &Connection, title: &Title) -> Result<Option<(u32, String)>, String> {
    conn.prepare_cached("SELECT id,kind FROM saved_media WHERE source_id=? AND book_url=?")
        .map_err(db_error)?
        .query_row(params![title.source, title.url], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })
        .optional()
        .map_err(db_error)
}

fn current_link(conn: &Connection, id: u32) -> Result<Option<[u8; 32]>, String> {
    conn.prepare_cached("SELECT source_id,book_url FROM linked_books WHERE book_id=?")
        .map_err(db_error)?
        .query_row([id], |r| {
            let source: String = r.get(0)?;
            let url: String = r.get(1)?;
            Ok(linked_digest(&source, &url))
        })
        .optional()
        .map_err(db_error)
}

// These two local writers report SQLite errors through the source adapter.
// A full destination must not make a validated archive look malformed.
fn media_write_error(code: String) -> &'static str {
    match code.as_str() {
        "source.unavailable" => "profile.storage",
        "source.limit" => LIMIT,
        _ => INVALID,
    }
}

impl Archive {
    pub(super) fn merge(
        self,
        conn: &Connection,
        destinations: &[Option<u32>],
        apply: bool,
        report: &mut RestoreReport,
    ) -> Result<(), String> {
        if !self.present() {
            return Ok(());
        }
        let has_visits = table_exists(conn, "media_visits").map_err(db_error)?;
        let has_media = table_exists(conn, "saved_media").map_err(db_error)?;
        let has_links = table_exists(conn, "linked_books").map_err(db_error)?;
        let has_marks = table_exists(conn, "illustrated_positions").map_err(db_error)?;
        let has_media_marks =
            table_exists(conn, "media_illustrated_positions").map_err(db_error)?;
        let mut total = if has_media {
            let count: i64 = conn
                .query_row("SELECT count(*) FROM saved_media", [], |row| row.get(0))
                .map_err(db_error)?;
            usize::try_from(count).map_err(|_| INVALID)?
        } else {
            0
        };
        let (mut titles, mut kept, mut resumes, mut marks) = (0, 0, 0, 0);
        for work in self.works {
            if has_visits && work.conflicts(conn)? {
                kept += 1;
                continue;
            }
            let (ledger, id) = if let Some(title) = work.title {
                let current = if has_media {
                    saved_title(conn, &title)?
                } else {
                    None
                };
                let id = if let Some((id, kind)) = current {
                    kept += 1;
                    if kind != title.kind {
                        continue;
                    }
                    has_media_marks.then_some(id)
                } else {
                    if total >= saved::MAX_SAVED {
                        return Err(LIMIT.into());
                    }
                    total += 1;
                    titles += 1;
                    if apply {
                        Some(
                            saved::insert_in(
                                conn,
                                &title.source,
                                &title.url,
                                &title.title,
                                &title.kind,
                            )
                            .map_err(media_write_error)?,
                        )
                    } else {
                        None
                    }
                };
                (&progress::MEDIA, id)
            } else {
                let index = *self.linked.get(&work.key).ok_or(INVALID)?;
                let id = destinations.get(index).copied().ok_or(INVALID)?;
                if let Some(id) = id
                    && (!has_links || current_link(conn, id)? != Some(work.key))
                {
                    // The local book has moved. Its reading position belongs
                    // to that other provider and must never be reassigned.
                    kept += 1;
                    continue;
                }
                (&progress::LINKED, id.filter(|_| has_marks))
            };
            let (added, count) =
                progress::restore_positions(ledger, conn, id, &work.key, &work.positions, apply)
                    .map_err(media_write_error)?;
            resumes += u32::from(added);
            marks += count as u32;
        }
        for (kind, count) in [
            (RestoreNoticeKind::SavedMedia, titles),
            (RestoreNoticeKind::ExistingMedia, kept),
            (RestoreNoticeKind::IllustratedResume, resumes),
            (RestoreNoticeKind::IllustratedBookmarks, marks),
        ] {
            if count > 0 {
                report.warnings.push(RestoreNotice::new(kind, count));
            }
        }
        Ok(())
    }
}
