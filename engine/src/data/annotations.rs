//! Persistent annotations are stored independently of the chapter download.
use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::annotations::{
    AnchorCursor, AnnotationDraft, AnnotationRepository, CHANGED_PASSAGE, ChapterVisitor,
    MAX_ANNOTATIONS, ReaderAnnotation, relocate,
};
use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use sha2::{Digest, Sha256};

pub fn open(db: &str) -> Result<impl AnnotationRepository + use<>, String> {
    SqliteLibrary::open(db)
}

const CONFLICT: &str = "This annotation changed or was deleted. Refresh and try again.";
const UNAVAILABLE: &str = "This chapter is unavailable offline.";
const SELECT_MARKS: &str =
    "SELECT id,book_id,ordinal,start_utf16,end_utf16,quote,note,color,revision,
    updated_at,body_hash,prefix,suffix FROM annotations";

struct StoredAnnotation {
    item: ReaderAnnotation,
    hash: Vec<u8>,
    prefix: String,
    suffix: String,
}

fn stored(row: &Row<'_>) -> rusqlite::Result<StoredAnnotation> {
    Ok(StoredAnnotation {
        item: ReaderAnnotation {
            id: row.get(0)?,
            book_id: row.get(1)?,
            index: row.get(2)?,
            start_utf16: row.get(3)?,
            end_utf16: row.get(4)?,
            quote: row.get(5)?,
            note: row.get(6)?,
            color: row.get(7)?,
            revision: row.get(8)?,
            updated_at: row.get(9)?,
            status: None,
        },
        hash: row.get(10)?,
        prefix: row.get(11)?,
        suffix: row.get(12)?,
    })
}

struct OriginalText {
    body: String,
    digest: [u8; 32],
}

fn chapter(conn: &Connection, book_id: u32, index: u32) -> Result<Option<OriginalText>, String> {
    conn.query_row(
        "SELECT body FROM chapters WHERE book_id=? AND ordinal=? AND available=1",
        params![book_id, index],
        |row| {
            let body: String = row.get(0)?;
            Ok(OriginalText {
                digest: Sha256::digest(body.as_bytes()).into(),
                body,
            })
        },
    )
    .optional()
    .map_err(db_error)
}

impl StoredAnnotation {
    fn resolve(
        mut self,
        text: Option<&OriginalText>,
        cursor: &mut AnchorCursor,
    ) -> ReaderAnnotation {
        match text {
            None => self.item.status = Some(UNAVAILABLE.into()),
            Some(t) if self.hash != t.digest => {
                relocate(&t.body, &mut self.item, &self.prefix, &self.suffix)
            }
            // Unavailable chapters in an imported backup could not be verified at restore time.
            Some(t) => {
                if cursor
                    .locate(&t.body, self.item.start_utf16, &self.item.quote)
                    .is_err()
                {
                    self.item.status = Some(CHANGED_PASSAGE.into());
                }
            }
        }
        self.item
    }
}

fn by_id(conn: &Connection, id: u32) -> Result<StoredAnnotation, String> {
    conn.query_row(&format!("{SELECT_MARKS} WHERE id=?"), [id], stored)
        .optional()
        .map_err(db_error)?
        .ok_or_else(|| CONFLICT.into())
}

impl AnnotationRepository for SqliteLibrary {
    fn set_flags(
        &mut self,
        book_id: u32,
        indices: &[u32],
        read: Option<bool>,
        bookmarked: Option<bool>,
    ) -> Result<(), String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        for &index in indices {
            super::sqlite::set_flags(&tx, book_id, index, read, bookmarked)?;
        }
        tx.commit().map_err(db_error)
    }

    fn evict(&mut self, book_id: u32, urls: &[String]) -> Result<(), String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        for url in urls {
            super::linked::set_download(&tx, book_id, url, None)?;
        }
        tx.commit().map_err(db_error)
    }

    fn visit_text(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        from_index: u32,
        visit: &mut ChapterVisitor<'_>,
    ) -> Result<(), String> {
        let mut query=self.connection().prepare("SELECT ordinal,title,body FROM chapters
            WHERE book_id=?1 AND ordinal>=?2 AND (?3 IS NULL OR ordinal=?3) AND available=1 ORDER BY ordinal").map_err(db_error)?;
        let mut rows = query
            .query(params![book_id, from_index, index])
            .map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let i = row.get(0).map_err(db_error)?;
            let title: String = row.get(1).map_err(db_error)?;
            let body: String = row.get(2).map_err(db_error)?;
            if !visit(i, &title, &body)? {
                break;
            }
        }
        Ok(())
    }

    fn create(&mut self, draft: AnnotationDraft) -> Result<ReaderAnnotation, String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        let text = chapter(&tx, draft.book_id, draft.index)?.ok_or(UNAVAILABLE)?;
        let (prefix, suffix) =
            AnchorCursor::default().locate(&text.body, draft.start_utf16, &draft.quote)?;
        let changed=tx.execute("INSERT INTO annotations(book_id,ordinal,start_utf16,end_utf16,quote,note,color,body_hash,prefix,suffix)
            VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(book_id,ordinal,body_hash,start_utf16,end_utf16) DO NOTHING",
            params![draft.book_id,draft.index,draft.start_utf16,draft.end_utf16,draft.quote,draft.note,draft.color,&text.digest[..],prefix,suffix]).map_err(db_error)?;
        if changed == 1 {
            let count: u32 = tx
                .query_row(
                    "SELECT COUNT(*) FROM annotations WHERE book_id=? AND ordinal=?",
                    params![draft.book_id, draft.index],
                    |row| row.get(0),
                )
                .map_err(db_error)?;
            if count > MAX_ANNOTATIONS {
                return Err("A chapter can hold up to 1,000 annotations.".into());
            }
        }
        let saved=tx.query_row(&format!("{SELECT_MARKS} WHERE book_id=? AND ordinal=? AND body_hash=? AND start_utf16=? AND end_utf16=?"),
            params![draft.book_id,draft.index,&text.digest[..],draft.start_utf16,draft.end_utf16],stored).map_err(db_error)?;
        if saved.item.color != draft.color || saved.item.note != draft.note {
            return Err("Edit the existing highlight on this passage.".into());
        }
        tx.commit().map_err(db_error)?;
        Ok(saved.item)
    }

    fn edit(
        &mut self,
        id: u32,
        revision: u32,
        note: &str,
        color: u32,
    ) -> Result<ReaderAnnotation, String> {
        let tx = self.connection().transaction().map_err(db_error)?;
        let changed=tx.execute("UPDATE annotations SET note=?,color=?,revision=revision+1,updated_at=unixepoch('subsec')
            WHERE id=? AND revision=?",params![note,color,id,revision]).map_err(db_error)?;
        if changed != 1 {
            return Err(CONFLICT.into());
        }
        let saved = by_id(&tx, id)?;
        let text = chapter(&tx, saved.item.book_id, saved.item.index)?;
        tx.commit().map_err(db_error)?;
        Ok(saved.resolve(text.as_ref(), &mut AnchorCursor::default()))
    }

    fn delete(&mut self, id: u32, revision: u32) -> Result<(), String> {
        let changed = self
            .connection()
            .execute(
                "DELETE FROM annotations WHERE id=? AND revision=?",
                params![id, revision],
            )
            .map_err(db_error)?;
        if changed != 1 {
            return Err(CONFLICT.into());
        }
        Ok(())
    }

    fn list(
        &mut self,
        book_id: u32,
        index: Option<u32>,
        offset: u32,
        limit: u32,
    ) -> Result<Vec<ReaderAnnotation>, String> {
        let conn = self.connection();
        let mut query = conn
            .prepare(&format!(
                "{SELECT_MARKS} WHERE book_id=?1 AND (?2 IS NULL OR ordinal=?2)
            ORDER BY ordinal,start_utf16,id LIMIT ?3 OFFSET ?4"
            ))
            .map_err(db_error)?;
        let rows = query
            .query_map(params![book_id, index, limit, offset], stored)
            .map_err(db_error)?;
        let mut current = None;
        let mut text = None;
        let mut cursor = AnchorCursor::default();
        let mut items = Vec::new();
        for row in rows {
            let mark = row.map_err(db_error)?;
            if current != Some(mark.item.index) {
                current = Some(mark.item.index);
                cursor = AnchorCursor::default();
                text = chapter(conn, book_id, mark.item.index)?;
            }
            items.push(mark.resolve(text.as_ref(), &mut cursor));
        }
        Ok(items)
    }
}
