//! A confirmation covers only the reviewed edition and its dependent reader data.
use super::SqliteLibrary;
use crate::{
    data::{
        collection_page::{STORAGE, storage},
        downloads,
        restore::Guard,
    },
    domain::{collection_page::LIMIT, valid_position_revision},
};
use rusqlite::{Connection, TransactionBehavior};
use sha2::{Digest, Sha256};

const CHANGED: &str = "bookRemoval.changed";

fn fingerprint(conn: &Connection, id: u32) -> Result<String, String> {
    let present: bool = conn
        .query_row("SELECT EXISTS(SELECT 1 FROM books WHERE id=?)", [id], |r| {
            r.get(0)
        })
        .map_err(storage)?;
    if !present {
        return Err(CHANGED.into());
    }

    // Guard binds the database path and frames typed, borrowed row values with
    // a cumulative byte and row limit. Equal-length body changes matter, even
    // when the linked book's digest only identifies its source and URL.
    let domain = Sha256::digest(b"nextreader/book-removal/v1\0");
    let db = conn.path().filter(|s| !s.is_empty()).unwrap_or(".");
    let mut guard = Guard::new(db, &domain.into()).map_err(|_| STORAGE)?;
    // Only the u32 primary key varies at runtime. Scan in index order and use
    // the stored image-set revision instead of reading any image payloads.
    for (table, order) in [
        ("books", "id"),
        ("book_organization", "book_id"),
        ("membership", "category_id"),
        ("linked_books", "book_id"),
        ("linked_chapters", "ordinal"),
        ("chapters", "ordinal"),
        ("chapter_image_sets", "ordinal"),
        ("annotations", "ordinal,start_utf16,id"),
        ("book_reviews", "book_id"),
        ("chapter_reviews", "ordinal"),
        ("saved_translations", "ordinal"),
        ("reading_rules", "ordinal,id"),
        ("image_book_layout", "book_id"),
        ("imported_book_details", "book_id"),
        ("legacy_books", "book_id"),
        ("legacy_chapters", "ordinal"),
        ("migration_undo", "book_id"),
        ("migration_undo_chapters", "ordinal"),
        ("download_jobs", "book_id"),
        ("download_pending", "position"),
        ("translation_jobs", "sequence"),
        ("provider_works", "book_id"),
    ] {
        let selection = match table {
            "books" => format!("id={id}"),
            // Removing a local edition also detaches it from other works.
            // Every edit to a work's choices advances its owning revision.
            "provider_works" => format!(
                "book_id={id} OR book_id IN (SELECT book_id FROM provider_editions WHERE local_book_id={id})"
            ),
            _ => format!("book_id={id}"),
        };
        let sql = format!("SELECT * FROM {table} WHERE {selection} ORDER BY {order}");
        guard.scan(conn, table, &sql).map_err(|error| {
            if error == "restore.limit" {
                LIMIT
            } else {
                STORAGE
            }
        })?;
    }
    Ok(guard.finish())
}

impl SqliteLibrary {
    pub(crate) fn review_removal(&mut self, id: u32) -> Result<String, String> {
        let tx = self.connection().transaction().map_err(storage)?;
        let review = fingerprint(&tx, id)?;
        tx.commit().map_err(storage)?;
        Ok(review)
    }

    pub(crate) fn remove_reviewed(&mut self, id: u32, review: &str) -> Result<(), String> {
        if !valid_position_revision(review) {
            return Err(CHANGED.into());
        }
        let db = self
            .conn()
            .path()
            .filter(|s| !s.is_empty())
            .map(str::to_owned);
        let mut commit = || {
            let tx = self
                .connection()
                .transaction_with_behavior(TransactionBehavior::Immediate)
                .map_err(storage)?;
            if fingerprint(&tx, id)? != review {
                return Err(CHANGED.into());
            }
            if tx
                .execute("DELETE FROM books WHERE id=?", [id])
                .map_err(storage)?
                != 1
            {
                return Err(CHANGED.into());
            }
            tx.commit().map_err(storage)
        };

        // Job and pending rows cascade inside the transaction. Only wake the
        // worker to abandon a stale request after a successful disk commit.
        let Some(db) = db else {
            return commit();
        };
        downloads::coordinated_edit(&db, commit).map_err(|error| match error.as_str() {
            "downloads.busy" => "collection.busy".into(),
            "downloads.storage" => STORAGE.into(),
            _ => error,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn library(db: &str) -> SqliteLibrary {
        let mut library = SqliteLibrary::open(db).expect("library");
        library
            .connection()
            .execute_batch(
                "INSERT INTO books(id,digest,title,author,chapter_count)
                   VALUES(1,zeroblob(32),'Port','Author',2),
                         (2,randomblob(32),'Sea','Author',1);
                 INSERT INTO chapters(book_id,ordinal,title,body,available)
                   VALUES(1,0,'One','Sail',1),(1,1,'Two','',0),(2,0,'Other','Wind',1);
                 INSERT INTO linked_books(book_id,source_id,book_url,synopsis)
                   VALUES(1,'fixture','https://example.invalid/book','');
                 INSERT INTO linked_chapters(book_id,ordinal,chapter_url)
                   VALUES(1,1,'https://example.invalid/two');
                 INSERT INTO download_jobs(book_id,link_revision,state) VALUES(1,0,'paused');
                 INSERT INTO download_pending(book_id,ordinal) VALUES(1,1);",
            )
            .expect("offline selection");
        library
    }

    #[test]
    fn unchanged_removal_cascades_only_the_reviewed_book_and_its_queue() {
        let mut library = library(":memory:");
        let review = library.review_removal(1).expect("review");
        library
            .connection()
            .execute("UPDATE chapters SET bookmarked=1 WHERE book_id=2", [])
            .expect("unrelated edit");
        assert_eq!(
            library.remove_reviewed(2, &review).expect_err("stale"),
            CHANGED
        );
        library.remove_reviewed(1, &review).expect("remove");
        assert_eq!(
            library.remove_reviewed(1, &review).expect_err("stale"),
            CHANGED
        );
        let retained: bool = library
            .connection()
            .query_row(
                "SELECT NOT EXISTS(SELECT 1 FROM books WHERE id=1)
                    AND NOT EXISTS(SELECT 1 FROM chapters WHERE book_id=1)
                    AND NOT EXISTS(SELECT 1 FROM download_jobs)
                    AND NOT EXISTS(SELECT 1 FROM download_pending)
                    AND EXISTS(SELECT 1 FROM chapters WHERE book_id=2 AND bookmarked=1)",
                [],
                |row| row.get(0),
            )
            .expect("remaining records");
        assert!(retained);
    }

    #[test]
    fn pending_removal_rejects_edits_to_rules_translations_providers_and_queue() {
        let mut library = library(":memory:");
        library.connection().execute_batch(
            "INSERT INTO saved_translations
                (book_id,ordinal,title,source_lang,target_lang,source_hash,updated_at_ms,char_count,text)
             VALUES(1,0,'One','en','es','prior',1000,4,'Mar.');
             INSERT INTO provider_works VALUES(2,lower(hex(randomblob(32))),1);"
        ).expect("prior translation and provider");
        for edit in [
            "UPDATE saved_translations SET text='Bar.' WHERE book_id=1",
            "UPDATE saved_translations SET title='New' WHERE book_id=1",
            "INSERT INTO reading_rules
             (id,ordinal,book_id,kind,source,target,enabled,match_case,is_regex,term_type,note)
             VALUES('term',0,1,'glossary','Port','Puerto',1,1,0,'place','')",
            "INSERT INTO provider_works VALUES(1,lower(hex(randomblob(32))),1)",
            "INSERT INTO provider_editions
                (book_id,edition_key,ordinal,kind,title,language,translation_group,preferred,local_book_id)
             VALUES(2,lower(hex(randomblob(32))),0,'local','Port','en','',1,1)",
            "UPDATE provider_works SET revision=revision+1 WHERE book_id=2",
            "UPDATE download_jobs SET generation=lower(hex(randomblob(16))) WHERE book_id=1",
        ] {
            let review = library.review_removal(1).expect("pending review");
            assert_eq!(library.connection().execute(edit, []).expect("edit"), 1);
            assert_eq!(library.remove_reviewed(1, &review).expect_err("stale review"), CHANGED);
        }
        let count: i64 = library
            .connection()
            .query_row(
                "SELECT count(*) FROM provider_editions WHERE local_book_id=1",
                [],
                |row| row.get(0),
            )
            .expect("retained edition");
        assert_eq!(count, 1);
    }

    #[test]
    fn edits_on_another_connection_reject_removal_and_keep_notes_and_downloads() {
        let folder = tempfile::tempdir().expect("folder");
        let db = folder.path().join("library.db").display().to_string();
        let mut library = library(&db);
        let mut writer = SqliteLibrary::open(&db).expect("second connection");
        for edit in [
            "INSERT INTO annotations(book_id,ordinal,start_utf16,end_utf16,quote,note,color,
                 body_hash,prefix,suffix) VALUES(1,0,0,4,'Sail','Port',1,zeroblob(32),'','')",
            "UPDATE annotations SET note='Boat',revision=revision+1 WHERE book_id=1",
            "UPDATE chapters SET bookmarked=1 WHERE book_id=1 AND ordinal=0",
            "UPDATE chapters SET body='Boat' WHERE book_id=1 AND ordinal=0",
            "UPDATE chapters SET title='New' WHERE book_id=1 AND ordinal=1",
            "UPDATE books SET digest=randomblob(32) WHERE id=1",
        ] {
            let review = library.review_removal(1).expect("review");
            assert_eq!(writer.connection().execute(edit, []).expect("edit"), 1);
            assert_eq!(
                library.remove_reviewed(1, &review).expect_err("stale"),
                CHANGED
            );
        }
        let retained: bool = writer
            .connection()
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM annotations JOIN chapters USING(book_id,ordinal)
                           WHERE book_id=1 AND note='Boat' AND bookmarked=1 AND body='Boat')
                    AND EXISTS(SELECT 1 FROM download_pending WHERE book_id=1 AND ordinal=1)",
                [],
                |row| row.get(0),
            )
            .expect("retained records");
        assert!(retained);
        drop(writer);
        drop(library);
        crate::data::sqlite::evict_path(&db);
    }
}
