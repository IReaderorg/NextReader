//! Selection and write share one SQL predicate. Never collect bodies or URLs.
use super::{INVALID, LIMIT, STALE, STORAGE};
use crate::{
    data::{chapter_images, linked::linked_digest, sqlite::db_error},
    domain::{linked, storage::StoragePreview},
};
use rusqlite::{Connection, Row, params};
use sha2::{Digest, Sha256};

fn eligible(tx: &Connection) -> Result<String, String> {
    Ok(format!(
        include_str!("eligible.sql"),
        copies = super::unreserved(tx)?
    ))
}
const MAX_TARGETS: u32 = 100_000;
const MAX_HASH_BYTES: usize = 512 * 1024 * 1024;

fn projection(filter: &str) -> String {
    // The mapping primary key supplies the sort order before any chapter
    // body is examined. Keep oversized legacy or damaged bodies in place.
    format!(
        "SELECT m.book_id,m.ordinal,b.link_revision,b.chapter_count,
          CASE WHEN octet_length(b.digest)=32 THEN b.digest END,
          CASE WHEN octet_length(lb.source_id)<=512 THEN lb.source_id END,
          CASE WHEN octet_length(lb.book_url)<=4096 THEN lb.book_url END,
          CASE WHEN octet_length(b.title)<=4096 THEN b.title END,
          CASE WHEN octet_length(m.chapter_url)<=4096 THEN m.chapter_url END,
          c.was_read,CASE WHEN octet_length(c.body)<={maximum} THEN c.body END,
          CASE WHEN octet_length(c.title)<=4096 THEN c.title END,
          EXISTS(SELECT 1 FROM chapter_image_sets i WHERE i.book_id=c.book_id AND i.ordinal=c.ordinal)
          {filter} ORDER BY m.book_id,m.ordinal LIMIT ?3",
        maximum = linked::MAX_DOWNLOAD_BYTES
    )
}

fn text<'a>(row: &'a Row<'_>, index: usize) -> Result<&'a str, String> {
    row.get_ref(index)
        .map_err(db_error)?
        .as_str()
        .map_err(|_| INVALID.into())
}

fn field(digest: &mut Sha256, value: &str) {
    digest.update((value.len() as u64).to_be_bytes());
    digest.update(value.as_bytes());
}

pub(super) struct Scope {
    book_id: Option<u32>,
    only_read_chapters: bool,
}

impl Scope {
    pub(super) const ALL_DOWNLOADS: Self = Self {
        book_id: None,
        only_read_chapters: false,
    };

    fn filter(&self, tx: &Connection) -> Result<String, String> {
        let mut filter = eligible(tx)?;
        if self.book_id.is_none() && !self.only_read_chapters {
            // Exclude mixed editions and chapters anchoring a reading position
            // or user-created content. Never rely on a remote copy for those.
            filter.push_str(
                " AND b.link_revision=0 AND c.bookmarked=0
                  AND (b.chapter<>m.ordinal OR (b.chapter=0 AND b.last_read=0 AND b.progress=0))
                  AND NOT EXISTS(SELECT 1 FROM annotations a
                                 WHERE a.book_id=m.book_id AND a.ordinal=m.ordinal)
                  AND NOT EXISTS(SELECT 1 FROM saved_translations t
                                 WHERE t.book_id=m.book_id AND t.ordinal=m.ordinal)
                  AND NOT EXISTS(SELECT 1 FROM translation_jobs j
                                 WHERE j.book_id=m.book_id AND j.status IN ('queued','running')
                                   AND (j.ordinal IS NULL OR j.ordinal=m.ordinal))",
            );
        }
        Ok(filter)
    }

    pub(super) fn new(book_id: Option<u32>, only_read_chapters: bool) -> Result<Self, String> {
        if book_id == Some(0) || (book_id.is_none() && !only_read_chapters) {
            return Err(INVALID.into());
        }
        Ok(Self {
            book_id,
            only_read_chapters,
        })
    }

    pub(super) fn inspect(&self, tx: &Connection) -> Result<StoragePreview, String> {
        let mut digest = Sha256::new().chain_update(b"nextreader/storage-preview/1\0");
        digest.update(self.book_id.unwrap_or(0).to_be_bytes());
        digest.update([u8::from(self.only_read_chapters)]);
        let mut query = tx
            .prepare(&projection(&self.filter(tx)?))
            .map_err(db_error)?;
        let mut rows = query
            .query(params![
                self.only_read_chapters,
                self.book_id,
                MAX_TARGETS + 1
            ])
            .map_err(db_error)?;
        let (mut books, mut chapters, mut bytes) = (0, 0, 0);
        let mut book_title = None;
        let mut prior = None;
        let mut website = None;
        while let Some(row) = rows.next().map_err(db_error)? {
            if chapters == MAX_TARGETS {
                return Err(LIMIT.into());
            }
            let id: u32 = row.get(0).map_err(db_error)?;
            let ordinal: u32 = row.get(1).map_err(db_error)?;
            let total: u32 = row.get(3).map_err(db_error)?;
            if ordinal >= total {
                return Err(INVALID.into());
            }
            if prior != Some(id) {
                let revision: u32 = row.get(2).map_err(db_error)?;
                let identity = row
                    .get_ref(4)
                    .map_err(db_error)?
                    .as_blob()
                    .map_err(|_| INVALID)?;
                let source = text(row, 5)?;
                let url = text(row, 6)?;
                let title = text(row, 7)?;
                let book = linked::validate_book(source, url, title, "", "", total as usize)
                    .map_err(|_| INVALID)?;
                if identity != linked_digest(source, url).as_slice() {
                    return Err(INVALID.into());
                }
                digest.update(b"B");
                digest.update(id.to_be_bytes());
                digest.update(total.to_be_bytes());
                digest.update(revision.to_be_bytes());
                digest.update(identity);
                field(&mut digest, title);
                if self.book_id.is_some() {
                    book_title = Some(title.to_owned());
                }
                website = Some(book.origin());
                prior = Some(id);
                books += 1;
            }
            let url = text(row, 8)?;
            let chapter = linked::parse_url(url).map_err(|_| INVALID)?;
            let was_read: u8 = row.get(9).map_err(db_error)?;
            if Some(chapter.origin()) != website || was_read > 1 {
                return Err(INVALID.into());
            }
            let body = row
                .get_ref(10)
                .map_err(db_error)?
                .as_str()
                .map_err(|_| LIMIT)?;
            let heading = text(row, 11)?;
            bytes += url.len() + heading.len() + body.len();
            if bytes > MAX_HASH_BYTES {
                return Err(LIMIT.into());
            }
            if row.get::<_, bool>(12).map_err(db_error)? {
                let manifest = chapter_images::manifest_in(tx, id, ordinal, body)
                    .map_err(|_| INVALID)?
                    .ok_or(INVALID)?;
                // Include every referenced byte in the existing selection
                // budget. Protect damaged copies even if metadata is intact.
                for page in manifest.images {
                    bytes += page.bytes as usize + page.alt.as_ref().map_or(0, String::len);
                    if bytes > MAX_HASH_BYTES {
                        return Err(LIMIT.into());
                    }
                    chapter_images::page_in(tx, id, ordinal, page.sequence, &manifest.revision)
                        .map_err(|_| INVALID)?;
                }
                digest.update(b"I");
                field(&mut digest, &manifest.revision);
            } else {
                linked::validate_text(body).map_err(|_| INVALID)?;
            }
            digest.update(b"C");
            digest.update(ordinal.to_be_bytes());
            digest.update([was_read]);
            field(&mut digest, url);
            field(&mut digest, heading);
            field(&mut digest, body);
            chapters += 1;
        }
        if chapters == 0
            && let Some(id) = self.book_id
        {
            let linked: bool = tx
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM linked_books WHERE book_id=?)",
                    [id],
                    |r| r.get(0),
                )
                .map_err(db_error)?;
            if !linked {
                return Err(super::super::UNAVAILABLE.into());
            }
        }
        Ok(StoragePreview {
            book_title,
            books,
            chapters,
            preview_id: crate::domain::hex_digest(&digest.finalize()),
        })
    }

    pub(super) fn apply(&self, tx: &Connection, preview_id: &str) -> Result<u32, String> {
        let expected = self.inspect(tx).map_err(|error| {
            if error == super::super::UNAVAILABLE {
                STALE.into()
            } else {
                error
            }
        })?;
        if expected.preview_id != preview_id {
            return Err(STALE.into());
        }
        if expected.chapters == 0 {
            return Ok(0);
        }
        // The same write transaction excludes every pending selection,
        // including a repair admitted after the original review.
        let filter = self.filter(tx)?;
        let changed = tx
            .execute(
                &format!(
                    "UPDATE chapters SET body='',available=0
           WHERE (book_id,ordinal) IN (SELECT m.book_id,m.ordinal {filter})"
                ),
                params![self.only_read_chapters, self.book_id],
            )
            .map_err(db_error)?;
        if changed != expected.chapters as usize {
            return Err(STORAGE.into());
        }
        Ok(expected.chapters)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn inspect_does_not_sort_text_or_build_a_temporary_table_of_bodies() {
        let mut library = crate::data::sqlite::SqliteLibrary::open(":memory:").expect("memory");
        let filter = eligible(library.connection()).expect("query");
        let mut statement = library
            .connection()
            .prepare(&format!("EXPLAIN QUERY PLAN {}", projection(&filter)))
            .expect("plan");
        let mut plan = statement.raw_query();
        while let Some(row) = plan.next().expect("next") {
            assert!(
                !row.get::<_, String>(3)
                    .expect("detail")
                    .contains("TEMP B-TREE")
            );
        }
    }
}
