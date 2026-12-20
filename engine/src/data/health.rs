use super::{
    chapter_images,
    collection_page::STORAGE,
    downloads::replaceable_links,
    sqlite::{SqliteLibrary, db_error},
    wasm_sources::parts::MAX_IMAGES,
};
use crate::domain::health::{ChapterHealthPage, finding};
use rusqlite::{Connection, Row, params};
use sha2::{Digest, Sha256};

const PAGE_ROWS: u32 = 64;
const PAGE_BYTES: u32 = 2 * 1024 * 1024;
const MAX_CHAPTER_BYTES: u32 = 32 * 1024 * 1024;

// Identical bounded fields for the health page, admission and final commit.
// The repair fingerprint is local optimistic concurrency data, never a grant.
const COPY: &str = "
    CASE WHEN octet_length(c.title)<=4096 THEN c.title END AS heading,
    CASE WHEN octet_length(c.body)<=?3 THEN c.body END AS original,
    octet_length(c.body) AS bytes,
    b.link_revision,
    CASE WHEN octet_length(s.source_id)<=512 THEN s.source_id END AS source,
    CASE WHEN octet_length(s.book_url)<=4096 THEN s.book_url END AS book_key,
    CASE WHEN octet_length(l.chapter_url)<=4096 THEN l.chapter_url END AS chapter_key,
    EXISTS(SELECT 1 FROM chapter_image_sets i WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal) AS illustrated";

/// Stream downloaded chapters in ordinal order. The extra row provides the
/// next cursor even when offline coverage is sparse. The uncorrelated count
/// uses the availability index once, without reading missing chapter bodies.
fn scan_query(links: &str) -> String {
    format!(
        "SELECT b.chapter_count,
          (SELECT count(*) FROM chapters WHERE book_id=?1 AND available=0),
          c.ordinal, {COPY}
         FROM books b
         LEFT JOIN chapters c INDEXED BY offline_chapters
            ON c.book_id=b.id AND c.available=1 AND c.ordinal>=?2
         LEFT JOIN {links} l ON l.book_id=c.book_id AND l.ordinal=c.ordinal
         LEFT JOIN linked_books s ON s.book_id=l.book_id
         WHERE b.id=?1 ORDER BY c.ordinal LIMIT ?4+1"
    )
}

fn fingerprint(row: &Row<'_>, id: u32, index: u32) -> Result<Option<String>, String> {
    let revision: u32 = row.get("link_revision").map_err(db_error)?;
    let mut digest = Sha256::new()
        .chain_update(b"nextreader/chapter-repair/v1\0")
        .chain_update(id.to_be_bytes())
        .chain_update(index.to_be_bytes())
        .chain_update(revision.to_be_bytes());
    for name in ["source", "book_key", "chapter_key", "heading", "original"] {
        let Ok(value) = row.get_ref(name).map_err(db_error)?.as_str() else {
            return Ok(None);
        };
        digest.update((value.len() as u64).to_be_bytes());
        digest.update(value.as_bytes());
    }
    Ok(Some(crate::domain::hex_digest(&digest.finalize())))
}

/// Recheck one snapshot with the write transaction held. Reuse one statement
/// across the selection, with a total byte budget for the whole transaction.
pub(super) fn matches(
    conn: &Connection,
    id: u32,
    index: u32,
    token: &str,
    admission_bytes: Option<&mut u32>,
) -> Result<bool, String> {
    let links = replaceable_links(conn, Some(id))?;
    let remaining = MAX_CHAPTER_BYTES - admission_bytes.as_deref().copied().unwrap_or_default();
    let mut statement = conn
        .prepare_cached(&format!(
            "SELECT {COPY} FROM chapters c
             JOIN {links} l USING(book_id,ordinal)
             JOIN linked_books s USING(book_id)
             JOIN books b ON b.id=c.book_id
             WHERE c.book_id=?1 AND c.ordinal=?2 AND c.available=1"
        ))
        .map_err(db_error)?;
    let mut rows = statement
        .query(params![id, index, remaining])
        .map_err(db_error)?;
    let Some(row) = rows.next().map_err(db_error)? else {
        return Ok(false);
    };
    // Text heuristics cannot authorize replacement of a sequence of pages.
    if row.get::<_, bool>("illustrated").map_err(db_error)? {
        return Ok(false);
    }
    let size = row.get::<_, u32>("bytes").map_err(db_error)?;
    if let Some(bytes) = admission_bytes {
        if size > remaining {
            return Err("downloads.limit".into());
        }
        *bytes += size;
        // Never allow a hand-built request to replace healthy offline text.
        if !row
            .get_ref("original")
            .map_err(db_error)?
            .as_str()
            .is_ok_and(crate::domain::health::suspicious)
        {
            return Ok(false);
        }
    }
    Ok(fingerprint(row, id, index)?.as_deref() == Some(token))
}

/// False defers the whole chapter to the next scan. Reuse the reader's
/// validation without decoding images or retaining their payloads.
fn check_images(
    conn: &Connection,
    id: u32,
    index: u32,
    body: Option<&str>,
    bytes: &mut u64,
    remaining: &mut usize,
    first: bool,
) -> Result<bool, String> {
    if *remaining == 0 {
        return Ok(false);
    }
    let manifest =
        chapter_images::manifest_in(conn, id, index, body.ok_or(STORAGE)?)?.ok_or(STORAGE)?;
    for image in &manifest.images {
        *bytes += u64::from(image.bytes) + image.alt.as_ref().map_or(0, String::len) as u64;
    }
    if manifest.images.len() > *remaining || !first && *bytes > u64::from(PAGE_BYTES) {
        return Ok(false);
    }
    *remaining -= manifest.images.len();
    for image in manifest.images {
        chapter_images::page_in(conn, id, index, image.sequence, &manifest.revision)?;
    }
    Ok(true)
}

pub fn scan(db: &str, id: u32, start: u32) -> Result<ChapterHealthPage, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let links = replaceable_links(&tx, Some(id))?;
    let mut stmt = tx.prepare(&scan_query(links)).map_err(db_error)?;
    let mut rows = stmt
        .query(params![id, start, MAX_CHAPTER_BYTES, PAGE_ROWS])
        .map_err(db_error)?;
    let mut row = rows.next().map_err(db_error)?.ok_or("No such book.")?;
    let mut page = ChapterHealthPage {
        total_chapters: row.get(0).map_err(db_error)?,
        missing_offline: row.get(1).map_err(db_error)?,
        scanned_chapters: 0,
        next_index: None,
        issues: Vec::new(),
    };
    let mut bytes = 0u64;
    let mut remaining_images = MAX_IMAGES;
    while let Some(index) = row.get::<_, Option<u32>>(2).map_err(db_error)? {
        bytes += u64::from(row.get::<_, u32>("bytes").map_err(db_error)?);
        // Let one large document occupy its own page so a resume always advances.
        if page.scanned_chapters == PAGE_ROWS
            || (page.scanned_chapters > 0 && bytes > u64::from(PAGE_BYTES))
        {
            page.next_index = Some(index);
            break;
        }
        let title = row
            .get_ref("heading")
            .map_err(db_error)?
            .as_str()
            .unwrap_or_default();
        let body = row.get_ref("original").map_err(db_error)?.as_str().ok();
        if row.get::<_, bool>("illustrated").map_err(db_error)? {
            match check_images(
                &tx,
                id,
                index,
                body,
                &mut bytes,
                &mut remaining_images,
                page.scanned_chapters == 0,
            ) {
                Ok(true) => {}
                Ok(false) => {
                    page.next_index = Some(index);
                    break;
                }
                Err(error) if matches!(error.as_str(), STORAGE | "collection.unavailable") => {
                    // A broken manifest cannot reliably report its own cost.
                    // Text-only repair must never replace a surviving page.
                    remaining_images = 0;
                    page.issues.extend(finding(index, title, None));
                }
                Err(error) => return Err(error),
            }
        } else if let Some(mut issue) = finding(index, title, body) {
            issue.repair_token = fingerprint(row, id, index)?;
            issue.can_repair = issue.repair_token.is_some();
            page.issues.push(issue);
        }
        page.scanned_chapters += 1;
        let Some(next) = rows.next().map_err(db_error)? else {
            break;
        };
        row = next;
    }
    Ok(page)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn health_pages_stream_in_ordinal_order_without_sorting_bodies() {
        let mut db = SqliteLibrary::open(":memory:").expect("test database");
        let mut statement = db
            .connection()
            .prepare(&format!(
                "EXPLAIN QUERY PLAN {}",
                scan_query("linked_chapters")
            ))
            .expect("query plan");
        let mut rows = statement.raw_query();
        let mut indexed = false;
        while let Some(row) = rows.next().expect("plan step") {
            let step: String = row.get(3).expect("plan detail");
            assert!(
                !step.contains("TEMP B-TREE"),
                "scan must not materialize bodies: {step}"
            );
            indexed |= step.contains("offline_chapters");
        }
        assert!(indexed, "offline page must use the availability index");
    }
}
