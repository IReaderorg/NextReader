//! Reviewed chapter flags for Book Details. The same guarded change is used
//! for Undo with the returned ordinals, revision and opposite value.
use crate::{
    data::{
        collection_page::{MAX_HEADING_TOTAL, MISSING, STORAGE, read, storage},
        sqlite::{ChapterHeading, SqliteLibrary, chapter_heading, contents_query},
    },
    domain::{
        ChapterInfo,
        annotations::{
            ChapterCatalog, ChapterCatalogWindow, ChapterFlagChange, ChapterMatch,
            ChapterMatchQuery, ReaderBookmark, check_batch, literal_search,
        },
        collection_page::MAX_HEADING_BYTES,
        hex_digest,
        linked::MAX_CHAPTERS,
        valid_position_revision,
    },
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params, params_from_iter};
use sha2::{Digest, Sha256};

const STALE: &str = "chapterFlags.stale";
const INVALID: &str = "chapterFlags.invalid";
const UNAVAILABLE: &str = "chapterFlags.unavailable";
const PAGE: u32 = 512;
const MAX_PAGES: usize = 8;
const TITLE_TARGET: usize = 256 * 1024;
// Legacy and portable archives can carry more chapters than one linked
// source. Neither the source limit nor the edit batch size changes.
const MAX_CATALOG: u32 = 100_000;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Projection {
    Full,
    Window,
    Flags,
}

struct Snapshot {
    headings: Sha256,
    read: Vec<u8>,
    bookmarks: Vec<u8>,
    rows: Vec<ChapterInfo>,
    rest: Vec<String>,
}

impl Snapshot {
    fn new(headings: Sha256, count: u32, keep: u32) -> Self {
        Self {
            headings,
            read: Vec::with_capacity(count as usize),
            bookmarks: Vec::with_capacity(count as usize),
            rows: Vec::with_capacity(keep as usize),
            rest: Vec::new(),
        }
    }

    fn record(&mut self, ordinal: u32, row: &ChapterHeading<'_>) {
        heading(&mut self.headings, ordinal, row.title);
        self.read.push(u8::from(row.was_read));
        self.bookmarks.push(u8::from(row.bookmarked));
    }

    fn flags(&self, bookmark: bool) -> &[u8] {
        if bookmark {
            &self.bookmarks
        } else {
            &self.read
        }
    }

    fn revision(&self, bookmark: bool) -> String {
        // Hash large headings once. Availability, timestamps and the other
        // flag are deliberately independent of the operation being reviewed.
        let stamp = self
            .headings
            .clone()
            .chain_update([u8::from(bookmark)])
            .chain_update(self.flags(bookmark))
            .finalize();
        hex_digest(&stamp)
    }

    fn into_catalog(self) -> ChapterCatalog {
        ChapterCatalog {
            read_revision: self.revision(false),
            bookmark_revision: self.revision(true),
            rows: self.rows,
        }
    }
}

fn edition(conn: &Connection, id: u32) -> Result<(Sha256, u32), String> {
    let (identity, count) = conn
        .query_row(
            "SELECT digest,link_revision,chapter_count FROM books
             WHERE id=? AND octet_length(digest)=32",
            [id],
            |row| {
                let digest = row.get_ref(0)?.as_blob()?;
                let link: u32 = row.get(1)?;
                let count: u32 = row.get(2)?;
                let hash = Sha256::new()
                    .chain_update(b"nextreader/chapter-flags/v1\0")
                    .chain_update(id.to_be_bytes())
                    .chain_update(digest)
                    .chain_update(link.to_be_bytes())
                    .chain_update(count.to_be_bytes());
                Ok((hash, count))
            },
        )
        .optional()
        .map_err(storage)?
        .ok_or(MISSING)?;
    if !(1..=MAX_CATALOG).contains(&count) {
        return Err(STORAGE.into());
    }
    Ok((identity, count))
}

fn visit(
    conn: &Connection,
    id: u32,
    start: u32,
    count: u32,
    flags_only: bool,
    mut take: impl FnMut(u32, ChapterHeading<'_>),
) -> Result<(), String> {
    // At open, include malformed negative ordinals and one extra row in
    // the scan so a damaged catalog cannot masquerade as a complete one.
    let lower = if start == 0 {
        i64::MIN
    } else {
        i64::from(start)
    };
    let limit = count + u32::from(start == 0);
    let mut statement = contents_query(conn, flags_only).map_err(storage)?;
    let mut cursor = statement
        .query(params![id, lower, limit, MAX_HEADING_BYTES as u32])
        .map_err(storage)?;
    let mut remaining = MAX_HEADING_TOTAL;
    let mut next = start;
    let end = start + count;
    while let Some(row) = cursor.next().map_err(storage)? {
        let ordinal: u32 = row.get(0).map_err(storage)?;
        if ordinal != next || next >= end {
            return Err(MISSING.into());
        }
        let item = chapter_heading(row).map_err(storage)?;
        if item.added_at.is_some_and(|date| !date.is_finite()) {
            return Err(STORAGE.into());
        }
        remaining = remaining.checked_sub(item.title.len()).ok_or(STORAGE)?;
        take(ordinal, item);
        next += 1;
    }
    if next != end {
        return Err(MISSING.into());
    }
    Ok(())
}

fn heading(hash: &mut Sha256, ordinal: u32, title: &str) {
    hash.update(ordinal.to_be_bytes());
    hash.update((title.len() as u32).to_be_bytes());
    hash.update(title.as_bytes());
}

fn page_hash(edition: &Sha256, start: u32) -> Sha256 {
    edition
        .clone()
        .chain_update(b"page/v1\0")
        .chain_update(start.to_be_bytes())
}

fn stamp_row(hash: &mut Sha256, ordinal: u32, row: &ChapterHeading<'_>) {
    heading(hash, ordinal, row.title);
    hash.update([u8::from(row.bookmarked), u8::from(row.was_read)]);
    stamp_availability(hash, row);
}

fn stamp_availability(hash: &mut Sha256, row: &ChapterHeading<'_>) {
    hash.update([
        u8::from(row.available),
        u8::from(row.added_at.is_some()),
        u8::from(row.uploaded_at_ms.is_some()),
    ]);
    if let Some(date) = row.added_at {
        hash.update(date.to_be_bytes());
    }
    if let Some(date) = row.uploaded_at_ms {
        hash.update(date.to_be_bytes());
    }
}

fn snapshot(conn: &Connection, id: u32, projection: Projection) -> Result<Snapshot, String> {
    let (base, count) = edition(conn, id)?;
    let keep = match projection {
        Projection::Full if count as usize > MAX_CHAPTERS => return Err(STORAGE.into()),
        Projection::Full => count,
        Projection::Window => count.min(PAGE),
        Projection::Flags => 0,
    };
    let mut result = Snapshot::new(base.clone(), count, keep);
    let mut chunk = Sha256::new();
    visit(
        conn,
        id,
        0,
        count,
        projection == Projection::Flags,
        |ordinal, row| {
            result.record(ordinal, &row);
            if ordinal < keep {
                result.rows.push(row.into_info());
            } else if projection == Projection::Window {
                if ordinal % PAGE == 0 {
                    chunk = page_hash(&base, ordinal);
                }
                stamp_row(&mut chunk, ordinal, &row);
                if ordinal + 1 == count || (ordinal + 1) % PAGE == 0 {
                    result
                        .rest
                        .push(hex_digest(&std::mem::take(&mut chunk).finalize()));
                }
            }
        },
    )?;
    Ok(result)
}

/// Bind an export review to the same edition and chapter list displayed
/// during selection. The caller owns a consistent read transaction.
pub(in crate::data) fn catalog_read_revision(conn: &Connection, id: u32) -> Result<String, String> {
    Ok(snapshot(conn, id, Projection::Flags)?.revision(false))
}

fn load(db: &str, id: u32, projection: Projection) -> Result<Snapshot, String> {
    if id == 0 {
        return Err(INVALID.into());
    }
    read(db, |conn| snapshot(conn, id, projection)).map_err(|_| UNAVAILABLE.into())
}

pub fn chapter_catalog(db: &str, book_id: u32) -> Result<ChapterCatalog, String> {
    Ok(load(db, book_id, Projection::Full)?.into_catalog())
}

pub fn open_chapter_catalog(db: &str, book_id: u32) -> Result<ChapterCatalogWindow, String> {
    let mut current = load(db, book_id, Projection::Window)?;
    Ok(ChapterCatalogWindow {
        total: current.read.len() as u32,
        rest: std::mem::take(&mut current.rest),
        catalog: current.into_catalog(),
    })
}

fn guarded_error(error: String) -> String {
    (if error == MISSING { STALE } else { UNAVAILABLE }).into()
}

/// Return all matching headings or defer to the paged catalog. Keep hashing
/// after overflow so a stale selection cannot pass as a valid fallback.
pub fn chapter_catalog_matches(
    db: &str,
    query: &ChapterMatchQuery,
) -> Result<Option<Vec<ChapterMatch>>, String> {
    if query.book_id == 0
        || !valid_position_revision(&query.read_revision)
        || !valid_position_revision(&query.bookmark_revision)
    {
        return Err(INVALID.into());
    }
    if query.term.len() > 512 {
        return Ok(None);
    }
    let literal = if query.term.is_empty() {
        None
    } else {
        let Ok(pattern) = literal_search(&query.term) else {
            return Ok(None);
        };
        Some(pattern)
    };
    read(db, |conn| {
        let (base, count) = edition(conn, query.book_id)?;
        let mut current = Snapshot::new(base, count, 0);
        let mut matches = Some(Vec::new());
        let mut bytes = 0;
        visit(conn, query.book_id, 0, count, false, |index, row| {
            current.record(index, &row);
            let Some(rows) = matches.as_mut() else {
                return;
            };
            if (query.unread_only && row.was_read)
                || (query.bookmarked_only && !row.bookmarked)
                || (query.offline_only && !row.available)
            {
                return;
            }
            let selected = query.ordinal == Some(index)
                || match &literal {
                    Some(pattern) => pattern.is_match(row.title),
                    None => query.ordinal.is_none(),
                };
            if !selected {
                return;
            }
            bytes += row.title.len();
            if rows.len() == PAGE as usize || bytes > TITLE_TARGET {
                matches = None;
                return;
            }
            rows.push(ChapterMatch {
                index,
                row: row.into_info(),
            });
        })?;
        if current.revision(false) != query.read_revision
            || current.revision(true) != query.bookmark_revision
        {
            return Err(MISSING.into());
        }
        Ok(matches)
    })
    .map_err(guarded_error)
}

/// Seek to the displayed chapter only. Reading progress and changes to other
/// chapter flags must not invalidate an open Reader bookmark action.
fn reader_bookmark(conn: &Connection, book_id: u32, index: u32) -> Result<ReaderBookmark, String> {
    let (mut hash, total) = edition(conn, book_id)?;
    if index >= total {
        return Err(MISSING.into());
    }
    let mut statement = contents_query(conn, false).map_err(storage)?;
    let mut cursor = statement
        .query(params![book_id, index, 1, MAX_HEADING_BYTES as u32])
        .map_err(storage)?;
    let record = cursor.next().map_err(storage)?.ok_or(MISSING)?;
    if record.get::<_, u32>(0).map_err(storage)? != index {
        return Err(MISSING.into());
    }
    let row = chapter_heading(record).map_err(storage)?;
    if !row.available || row.added_at.is_some_and(|date| !date.is_finite()) {
        return Err(STORAGE.into());
    }
    hash.update(b"reader-bookmark/v1\0");
    heading(&mut hash, index, row.title);
    hash.update([u8::from(row.bookmarked)]);
    stamp_availability(&mut hash, &row);
    Ok(ReaderBookmark {
        row: row.into_info(),
        total,
        revision: hex_digest(&hash.finalize()),
    })
}

pub fn review_reader_bookmark(
    db: &str,
    book_id: u32,
    index: u32,
) -> Result<ReaderBookmark, String> {
    if book_id == 0 || index >= MAX_CATALOG {
        return Err(INVALID.into());
    }
    read(db, |conn| reader_bookmark(conn, book_id, index)).map_err(|_| UNAVAILABLE.into())
}

pub fn change_reader_bookmark(
    db: &str,
    book_id: u32,
    index: u32,
    value: bool,
    revision: &str,
) -> Result<ReaderBookmark, String> {
    if book_id == 0 || index >= MAX_CATALOG || !valid_position_revision(revision) {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| UNAVAILABLE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| UNAVAILABLE)?;
    let current = reader_bookmark(&tx, book_id, index).map_err(guarded_error)?;
    if current.revision != revision || current.row.bookmarked == value {
        return Err(STALE.into());
    }
    let changed = tx
        .execute(
            "UPDATE chapters SET bookmarked=?1
             WHERE book_id=?2 AND ordinal=?3 AND available=1 AND bookmarked=?4",
            params![value, book_id, index, !value],
        )
        .map_err(|_| UNAVAILABLE)?;
    if changed != 1 {
        return Err(STALE.into());
    }
    let saved = reader_bookmark(&tx, book_id, index).map_err(guarded_error)?;
    if saved.row.bookmarked != value {
        return Err(STALE.into());
    }
    tx.commit().map_err(|_| UNAVAILABLE)?;
    Ok(saved)
}

pub fn chapter_catalog_page(
    db: &str,
    book_id: u32,
    start: u32,
    stamp: &str,
) -> Result<Vec<ChapterInfo>, String> {
    catalog_pages(db, book_id, start, &[stamp])
}

pub fn chapter_catalog_batch(
    db: &str,
    book_id: u32,
    start: u32,
    stamps: &[String],
) -> Result<Vec<ChapterInfo>, String> {
    catalog_pages(db, book_id, start, stamps)
}

fn catalog_pages(
    db: &str,
    book_id: u32,
    start: u32,
    stamps: &[impl AsRef<str>],
) -> Result<Vec<ChapterInfo>, String> {
    if book_id == 0
        || start == 0
        || start >= MAX_CATALOG
        || !start.is_multiple_of(PAGE)
        || !(1..=MAX_PAGES).contains(&stamps.len())
        || stamps
            .iter()
            .any(|stamp| !valid_position_revision(stamp.as_ref()))
    {
        return Err(INVALID.into());
    }
    let span = stamps.len() as u32 * PAGE;
    let last = start + span - PAGE;
    if last >= MAX_CATALOG {
        return Err(INVALID.into());
    }
    read(db, |conn| {
        let (base, total) = edition(conn, book_id)?;
        if last >= total {
            return Err(MISSING.into());
        }
        let mut rows = Vec::with_capacity(span.min(total - start) as usize);
        let mut bytes = 0;
        for (page, stamp) in stamps.iter().enumerate() {
            let offset = start + page as u32 * PAGE;
            let count = PAGE.min(total - offset);
            let mut hash = page_hash(&base, offset);
            visit(conn, book_id, offset, count, false, |ordinal, item| {
                stamp_row(&mut hash, ordinal, &item);
                bytes += item.title.len();
                rows.push(item.into_info());
            })?;
            if hex_digest(&hash.finalize()) != stamp.as_ref() {
                return Err(MISSING.into());
            }
            // A continuation always begins at a reviewed page boundary,
            // even when one page alone exceeds the preferred payload size.
            if bytes >= TITLE_TARGET {
                break;
            }
        }
        Ok(rows)
    })
    .map_err(guarded_error)
}

pub fn review_chapter_flags(
    db: &str,
    book_id: u32,
    indices: &[u32],
    bookmark: bool,
    value: bool,
) -> Result<(String, u32), String> {
    check_batch(indices.len()).map_err(|_| INVALID)?;
    let mut ordered = indices.to_vec();
    ordered.sort_unstable();
    if ordered.windows(2).any(|p| p[0] == p[1]) || ordered.last().is_some_and(|&i| i >= MAX_CATALOG)
    {
        return Err(INVALID.into());
    }
    let current = load(db, book_id, Projection::Flags)?;
    let flags = current.flags(bookmark);
    let mut pending = 0;
    for index in ordered {
        let before = flags.get(index as usize).ok_or(INVALID)?;
        pending += u32::from(*before != u8::from(value));
    }
    Ok((current.revision(bookmark), pending))
}

pub fn change_chapter_flags(
    db: &str,
    book_id: u32,
    mut indices: Vec<u32>,
    bookmark: bool,
    value: bool,
    revision: &str,
) -> Result<ChapterFlagChange, String> {
    if book_id == 0 || !valid_position_revision(revision) {
        return Err(INVALID.into());
    }
    check_batch(indices.len()).map_err(|_| INVALID)?;
    indices.sort_unstable();
    indices.dedup();

    let mut library = SqliteLibrary::open_existing(db).map_err(|_| UNAVAILABLE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| UNAVAILABLE)?;
    let mut current = snapshot(&tx, book_id, Projection::Flags).map_err(guarded_error)?;
    if current.revision(bookmark) != revision {
        return Err(STALE.into());
    }
    let (field, flags) = if bookmark {
        ("bookmarked", &mut current.bookmarks)
    } else {
        ("was_read", &mut current.read)
    };
    if indices
        .last()
        .is_some_and(|&index| index as usize >= flags.len())
    {
        return Err(INVALID.into());
    }
    indices.retain(|&index| flags[index as usize] != u8::from(value));
    // Keep batches below SQLite's historical variable limit. Only the chosen
    // column is updated, preserving normal shelf and sync triggers.
    for batch in indices.chunks(500) {
        let slots = std::iter::repeat_n("?", batch.len())
            .collect::<Vec<_>>()
            .join(",");
        let sql = format!(
            "UPDATE chapters SET {field}=?1
             WHERE book_id=?2 AND {field}<>?1 AND ordinal IN ({slots})"
        );
        let args = [u32::from(value), book_id]
            .into_iter()
            .chain(batch.iter().copied());
        let changed = tx
            .prepare_cached(&sql)
            .and_then(|mut stmt| stmt.execute(params_from_iter(args)))
            .map_err(|_| UNAVAILABLE)?;
        if changed != batch.len() {
            return Err(STALE.into());
        }
        for &index in batch {
            flags[index as usize] = u8::from(value);
        }
    }
    tx.commit().map_err(|_| UNAVAILABLE)?;
    Ok(ChapterFlagChange {
        changed: indices,
        revision: current.revision(bookmark),
    })
}
