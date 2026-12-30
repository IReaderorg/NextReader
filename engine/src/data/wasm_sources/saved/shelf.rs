//! Local presentation data for approved saved works. Episode keys refer to
//! the player's own progress row. No stream URLs, credentials or page responses.
use super::super::{
    SourceInstaller, WasmLibraryMediaItem, WasmLibraryMediaPage, WasmSavedMedia,
    WasmSourceSelection, cover_preview, selected_install, source_guard,
};
use super::{DENIED, INVALID, LIMIT, STORAGE, display_title, public_work, valid_entry};
use crate::data::{cover, sqlite::SqliteLibrary};
use rusqlite::{Connection, OptionalExtension, params};

#[cfg(test)]
mod tests;

pub(in crate::data) const SCHEMA: &str = "
CREATE TABLE saved_media_activity(
    book_id INTEGER PRIMARY KEY REFERENCES saved_media(id) ON DELETE CASCADE,
    updated_ms INTEGER NOT NULL,
    episode TEXT REFERENCES media_positions(episode) ON DELETE CASCADE,
    pages INTEGER CHECK(pages BETWEEN 1 AND 1024),
    position_title TEXT,
    next_title TEXT,
    CHECK((episode IS NULL) <> (pages IS NULL))
);
CREATE INDEX saved_media_episode ON saved_media_activity(episode) WHERE episode IS NOT NULL;
CREATE INDEX saved_media_recent ON saved_media_activity(updated_ms DESC,book_id DESC);
CREATE INDEX saved_media_current_page ON media_illustrated_positions(book_id,revision DESC) WHERE slot='';
CREATE TRIGGER saved_media_forget_reading AFTER DELETE ON media_illustrated_positions
WHEN OLD.slot='' BEGIN
    DELETE FROM saved_media_activity WHERE book_id=OLD.book_id AND pages IS NOT NULL;
END;
CREATE TABLE saved_media_artwork(
    book_id INTEGER PRIMARY KEY REFERENCES saved_media(id) ON DELETE CASCADE,
    thumbnail BLOB NOT NULL CHECK(length(thumbnail) BETWEEN 1 AND 131072)
);";

const MAX_ITEMS: u32 = 24;
const ARTWORK_BYTES: usize = 128 * 1024;

pub fn cache_artwork(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    url: &str,
    saved_id: u32,
    image: &str,
) -> Result<(), String> {
    if db.is_empty() || saved_id == 0 || !public_work(url) || image.len() > 4096 {
        return Err(INVALID.into());
    }
    let cached = || {
        let source = selected_install(&SourceInstaller::new(dir), selection)?;
        if source.nsfw || !source.enabled {
            return Err(DENIED.into());
        }
        cover_preview::cached_artwork(db, dir, selection, image)
    };
    let original = {
        let _guard = source_guard();
        let Some(bytes) = cached()? else {
            return Ok(());
        };
        bytes
    };
    // Keep decoding off the source lock, and only copy reviewed pixels.
    let thumbnail = cover::shelf_preview(original.clone(), 128);
    if thumbnail.is_empty() || thumbnail.len() > ARTWORK_BYTES {
        return Ok(());
    }
    let _guard = source_guard();
    if cached()?.as_deref() != Some(original.as_slice()) {
        return Ok(());
    }
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    store
        .connection()
        .execute(
            "INSERT OR IGNORE INTO saved_media_artwork(book_id,thumbnail)
         SELECT id,?4 FROM saved_media WHERE id=?1 AND source_id=?2 AND book_url=?3",
            params![saved_id, &selection.source_id, url, thumbnail],
        )
        .map_err(|_| STORAGE)?;
    Ok(())
}

fn title(value: Option<&str>) -> Option<&str> {
    value.filter(|value| display_title(value))
}

pub(in crate::data) fn reading(
    conn: &Connection,
    id: u32,
    count: usize,
    current: &str,
    next: Option<&str>,
) -> Result<(), String> {
    let count = u32::try_from(count).map_err(|_| LIMIT)?;
    conn.execute(
        "INSERT INTO saved_media_activity(book_id,updated_ms,pages,position_title,next_title)
         VALUES(?1,CAST(unixepoch('subsec')*1000 AS INTEGER),?2,?3,?4)
         ON CONFLICT(book_id) DO UPDATE SET updated_ms=excluded.updated_ms,episode=NULL,part_digest=NULL,
            pages=excluded.pages,position_title=excluded.position_title,next_title=excluded.next_title",
        params![id, count, title(Some(current)), title(next)],
    ).map_err(|_| STORAGE)?;
    Ok(())
}

pub(in crate::data) fn playback(
    conn: &Connection,
    source: &str,
    url: &str,
    episode: (&str, &str),
    current: Option<&str>,
    next: Option<&str>,
) -> Result<bool, String> {
    if !public_work(url) {
        return Ok(false);
    }
    let updated = conn.execute(
        "INSERT INTO saved_media_activity(book_id,updated_ms,episode,position_title,next_title,part_digest)
         SELECT id,CAST(unixepoch('subsec')*1000 AS INTEGER),?3,?4,?5,?6 FROM saved_media
         WHERE source_id=?1 AND book_url=?2
         ON CONFLICT(book_id) DO UPDATE SET updated_ms=excluded.updated_ms,pages=NULL,
            episode=excluded.episode,part_digest=excluded.part_digest,
            position_title=excluded.position_title,next_title=excluded.next_title",
        params![source, url, episode.0, title(current), title(next), episode.1],
    ).map_err(|_| STORAGE)?;
    Ok(updated != 0)
}

fn read_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<WasmLibraryMediaItem> {
    Ok(WasmLibraryMediaItem {
        media: WasmSavedMedia {
            id: row.get(0)?,
            source_id: row.get(1)?,
            book_url: row.get(2)?,
            title: row.get(3)?,
            kind: row.get(4)?,
            position_revision: row.get(5)?,
        },
        progress: row.get(6)?,
        position_title: row.get(7)?,
        next_title: row.get(8)?,
        artwork: row.get(9)?,
    })
}

fn checked(row: &WasmLibraryMediaItem) -> bool {
    let item = &row.media;
    valid_entry(&item.source_id, &item.book_url, &item.title, &item.kind)
        && row.position_title.as_deref().is_none_or(display_title)
        && row.next_title.as_deref().is_none_or(display_title)
        && row.progress.is_none_or(|v| (0.0..=1.0).contains(&v))
        && row
            .artwork
            .as_ref()
            .is_none_or(|v| v.len() <= ARTWORK_BYTES)
}

pub fn page(
    db: &str,
    mode: &str,
    search: &str,
    before: Option<u32>,
    limit: u32,
) -> Result<WasmLibraryMediaPage, String> {
    if !(1..=MAX_ITEMS).contains(&limit)
        || before == Some(0)
        || search.len() > 512
        || search.chars().any(char::is_control)
    {
        return Err(LIMIT.into());
    }
    let history = matches!(mode, "history" | "latest");
    let filter = match mode {
        "universal" => "1",
        "history" => "a.updated_ms>0",
        // For the History shortcut only. Compare in SQLite, without sending
        // timestamps through the shelf API or guessing from the displayed ID.
        "latest" if search.is_empty() && before.is_none() && limit == 1 => {
            "a.updated_ms>coalesce((
               SELECT CAST(visited_at*1000 AS INTEGER) FROM chapters
               WHERE visited_at>0 ORDER BY visited_at DESC LIMIT 1),0)"
        }
        "manga" => "m.kind IN ('manga','manhwa','manhua','comic','webtoon','cbz')",
        "movies" => "m.kind IN ('movie','film','video')",
        "series" => "m.kind IN ('series','serial','anime','tv','tv_series')",
        "audio" => "m.kind IN ('audio','podcast','audiobook','radio')",
        _ => return Err(INVALID.into()),
    };
    let search = search.trim().to_lowercase();
    // History uses the same opaque work cursor, but orders by visits. A
    // removed cursor cannot silently restart the list from its first page.
    let (range, order) = if history {
        (
            "(?1 IS NULL OR (a.updated_ms,a.book_id)<(
              SELECT updated_ms,book_id FROM saved_media_activity WHERE book_id=?1))",
            "a.updated_ms DESC,a.book_id DESC",
        )
    } else {
        ("m.id<coalesce(?1,4294967296)", "m.id DESC")
    };
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = store.connection().transaction().map_err(|_| STORAGE)?;
    // The main list is ordered by work ID. The resume card instead starts at
    // the newest local checkpoint, without sorting or decoding shelf artwork.
    let select =
        "SELECT m.id,m.source_id,m.book_url,m.title,m.kind,coalesce(p.revision,0),
          CASE WHEN v.duration_ms>0 THEN CAST(v.position_ms AS REAL)/v.duration_ms
               WHEN a.pages>p.page THEN (p.page + p.[offset]/1000000.0)/a.pages END,
          a.position_title,a.next_title,
          (SELECT thumbnail FROM saved_media_artwork WHERE book_id=m.id AND length(thumbnail)<=131072)
         FROM saved_media m
         LEFT JOIN media_illustrated_positions p ON p.book_id=m.id AND p.slot=''
           AND p.work_key=(SELECT work_key FROM media_illustrated_positions
                           WHERE book_id=m.id AND slot='' ORDER BY revision DESC LIMIT 1)
         LEFT JOIN saved_media_activity a ON a.book_id=m.id
         LEFT JOIN media_positions v ON v.episode=a.episode";
    let mut items = Vec::with_capacity(limit as usize);
    let mut has_more = false;
    {
        let mut stmt = tx
            .prepare_cached(&format!(
                "{select} WHERE {filter} AND {range} AND (?2='' OR instr(m.search_title,?2)>0)
             ORDER BY {order} LIMIT ?3"
            ))
            .map_err(|_| STORAGE)?;
        let mut rows = stmt
            .query(params![before, search, limit + u32::from(mode != "latest")])
            .map_err(|_| STORAGE)?;
        while let Some(row) = rows.next().map_err(|_| STORAGE)? {
            // Only the presence of the extra row matters. Don't copy its
            // thumbnail and metadata into a Rust item just to discard them.
            if items.len() == limit as usize {
                has_more = true;
                break;
            }
            items.push(read_row(row).map_err(|_| STORAGE)?);
        }
    }
    let resume = if !history && before.is_none() && search.is_empty() {
        tx.query_row(
            &format!(
                "{select} WHERE m.id=(
                SELECT a.book_id FROM saved_media_activity a
                JOIN saved_media m ON m.id=a.book_id
                LEFT JOIN media_positions v ON v.episode=a.episode
                WHERE {filter} AND a.updated_ms>0 AND (
                  (a.pages IS NOT NULL AND EXISTS (
                    SELECT 1 FROM media_illustrated_positions p
                    WHERE p.book_id=a.book_id AND p.slot='' AND p.page<a.pages
                  )) OR v.position_ms>0 OR (v.position_ms=0 AND a.next_title IS NOT NULL))
                ORDER BY a.updated_ms DESC,a.book_id DESC LIMIT 1)"
            ),
            [],
            read_row,
        )
        .optional()
        .map_err(|_| STORAGE)?
    } else {
        None
    };
    if !items.iter().chain(resume.iter()).all(checked) {
        return Err(STORAGE.into());
    }
    Ok(WasmLibraryMediaPage {
        items,
        has_more,
        resume,
    })
}
