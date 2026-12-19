use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::health::{ChapterHealthPage, finding};
use rusqlite::params;

const PAGE_ROWS: u32 = 64;
const PAGE_BYTES: u32 = 2 * 1024 * 1024;
const MAX_CHAPTER_BYTES: u32 = 32 * 1024 * 1024;

/// Stream downloaded chapters in ordinal order. The extra row provides the
/// next cursor even when offline coverage is sparse. The uncorrelated count
/// uses the availability index once, without reading missing chapter bodies.
const SCAN: &str = "
SELECT b.chapter_count,
       (SELECT count(*) FROM chapters WHERE book_id=?1 AND available=0),
       c.ordinal,
       CASE WHEN octet_length(c.title)<=4096 THEN c.title END,
       CASE WHEN octet_length(c.body)<=?4 THEN c.body END,
       l.ordinal IS NOT NULL, octet_length(c.body)
FROM books b
LEFT JOIN chapters c INDEXED BY offline_chapters
    ON c.book_id=b.id AND c.available=1 AND c.ordinal>=?2
LEFT JOIN linked_chapters l ON l.book_id=c.book_id AND l.ordinal=c.ordinal
WHERE b.id=?1 ORDER BY c.ordinal LIMIT ?3+1";

pub fn scan(db: &str, id: u32, start: u32) -> Result<ChapterHealthPage, String> {
    let mut library = SqliteLibrary::open(db)?;
    let mut stmt = library.connection().prepare(SCAN).map_err(db_error)?;
    let mut rows = stmt
        .query(params![id, start, PAGE_ROWS, MAX_CHAPTER_BYTES])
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
    while let Some(index) = row.get::<_, Option<u32>>(2).map_err(db_error)? {
        bytes += u64::from(row.get::<_, u32>(6).map_err(db_error)?);
        // Let one large document occupy its own page so a resume always advances.
        if page.scanned_chapters == PAGE_ROWS
            || (page.scanned_chapters > 0 && bytes > u64::from(PAGE_BYTES))
        {
            page.next_index = Some(index);
            break;
        }
        let title = row
            .get_ref(3)
            .map_err(db_error)?
            .as_str()
            .unwrap_or_default();
        let body = row.get_ref(4).map_err(db_error)?.as_str().ok();
        let can_repair = row.get(5).map_err(db_error)?;
        if let Some(issue) = finding(index, title, body, can_repair) {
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
            .prepare(&format!("EXPLAIN QUERY PLAN {SCAN}"))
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
