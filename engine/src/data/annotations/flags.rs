//! Reviewed chapter flags for Book Details. The same guarded change is used
//! for Undo with the returned ordinals, revision and opposite value.
use crate::{
    data::{
        collection_page::{MISSING, STORAGE, check_heading_budget, read, storage},
        sqlite::{SqliteLibrary, chapter_info, contents_query},
    },
    domain::{
        ChapterInfo,
        annotations::{ChapterCatalog, ChapterFlagChange, check_batch},
        hex_digest, linked::MAX_CHAPTERS, valid_position_revision,
    },
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params_from_iter};
use sha2::{Digest, Sha256};

const STALE: &str = "chapterFlags.stale";
const INVALID: &str = "chapterFlags.invalid";
const UNAVAILABLE: &str = "chapterFlags.unavailable";

struct Snapshot {
    headings: Sha256,
    read: Vec<u8>,
    bookmarks: Vec<u8>,
    rows: Vec<ChapterInfo>,
}

impl Snapshot {
    fn revision(&self, bookmark: bool) -> String {
        // Hash large headings once. Availability, timestamps and the other
        // flag are deliberately independent of the operation being reviewed.
        let flags = if bookmark { &self.bookmarks } else { &self.read };
        let stamp = self.headings.clone()
            .chain_update([u8::from(bookmark)])
            .chain_update(flags)
            .finalize();
        hex_digest(&stamp)
    }
}

fn snapshot(conn: &Connection, id: u32, include_rows: bool) -> Result<Snapshot, String> {
    let (mut headings, count) = conn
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
                Ok((hash, count as usize))
            },
        )
        .optional()
        .map_err(storage)?
        .ok_or(MISSING)?;
    if !(1..=MAX_CHAPTERS).contains(&count) {
        return Err(STORAGE.into());
    }
    check_heading_budget(conn, id)?;
    let mut statement = if include_rows {
        contents_query(conn)
    } else {
        // Same first four fields as contents_query. A write does not need
        // linked publication dates, downloaded flags or owned heading strings.
        conn.prepare_cached(
            "SELECT ordinal,title,bookmarked,was_read FROM chapters
             WHERE book_id=? ORDER BY ordinal",
        )
    }
    .map_err(storage)?;
    let mut cursor = statement.query([id]).map_err(storage)?;
    let mut rows = Vec::with_capacity(if include_rows { count } else { 0 });
    let mut read = Vec::with_capacity(count);
    let mut bookmarks = Vec::with_capacity(count);
    while let Some(row) = cursor.next().map_err(storage)? {
        let ordinal: u32 = row.get(0).map_err(storage)?;
        if ordinal as usize != read.len() || read.len() >= count {
            return Err(MISSING.into());
        }
        let title = row.get_ref(1).map_err(storage)?.as_str().map_err(|_| STORAGE)?;
        headings.update(ordinal.to_be_bytes());
        headings.update((title.len() as u32).to_be_bytes());
        headings.update(title.as_bytes());
        if include_rows {
            let item = chapter_info(row).map_err(storage)?;
            bookmarks.push(u8::from(item.bookmarked));
            read.push(u8::from(item.was_read));
            rows.push(item);
        } else {
            bookmarks.push(u8::from(row.get::<_, bool>(2).map_err(storage)?));
            read.push(u8::from(row.get::<_, bool>(3).map_err(storage)?));
        }
    }
    if read.len() != count {
        return Err(MISSING.into());
    }
    Ok(Snapshot { headings, read, bookmarks, rows })
}

pub fn chapter_catalog(db: &str, book_id: u32) -> Result<ChapterCatalog, String> {
    if book_id == 0 {
        return Err(INVALID.into());
    }
    let current = read(db, |conn| snapshot(conn, book_id, true)).map_err(|_| UNAVAILABLE)?;
    Ok(ChapterCatalog {
        read_revision: current.revision(false),
        bookmark_revision: current.revision(true),
        rows: current.rows,
    })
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
    let mut current = snapshot(&tx, book_id, false).map_err(|error| {
        if error == MISSING { STALE } else { UNAVAILABLE }
    })?;
    if current.revision(bookmark) != revision {
        return Err(STALE.into());
    }
    let (field, flags) = if bookmark {
        ("bookmarked", &mut current.bookmarks)
    } else {
        ("was_read", &mut current.read)
    };
    if indices.last().is_some_and(|&index| index as usize >= flags.len()) {
        return Err(INVALID.into());
    }
    indices.retain(|&index| flags[index as usize] != u8::from(value));
    // Keep batches below SQLite's historical variable limit. Only the chosen
    // column is updated, preserving normal shelf and sync triggers.
    for batch in indices.chunks(500) {
        let slots = std::iter::repeat_n("?", batch.len()).collect::<Vec<_>>().join(",");
        let sql = format!(
            "UPDATE chapters SET {field}=?1
             WHERE book_id=?2 AND {field}<>?1 AND ordinal IN ({slots})"
        );
        let args = [u32::from(value), book_id].into_iter().chain(batch.iter().copied());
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
