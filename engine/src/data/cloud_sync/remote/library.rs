//! Library sync captures bounded outgoing metadata once. Unqueued books do
//! not advance cloud_state.revision on edits. Recheck each outgoing batch,
//! the complete manifest and the final report against their exact inputs.
use super::{
    BATCH, Client, CloudSyncState, LIMIT, MAX_CHANGES, MAX_DATA, STORAGE, db_error, transaction,
    valid_text,
};
use crate::{
    data::cloud_sync::{STALE, now},
    domain::hex_digest,
};
use rusqlite::{Connection, TransactionBehavior, params};
use serde_json::{Value, json};

#[derive(PartialEq, Eq)]
struct Book {
    id: u32,
    digest: [u8; 32],
    title: String,
    author: String,
    favorite: bool,
    last_read: i64,
}

impl Book {
    fn key(&self) -> String {
        format!("nr1-{}", hex_digest(&self.digest))
    }

    fn payload(&self, user: &str) -> Value {
        json!({
            "user_id":user, "book_id":self.key(), "source_id":0,
            "title":self.title, "book_url":format!("nextreader://book/{}", self.id),
            "last_read":self.last_read, "author":self.author, "favorite":self.favorite
        })
    }
}

// One primary-key range per batch. Do not fetch chapter bodies or covers,
// or retain a second full projection when checking a large selection.
fn scan(
    conn: &Connection,
    first: i64,
    limit: usize,
    mut accept: impl FnMut(Book) -> Result<(), String>,
) -> Result<(), String> {
    let mut query = conn
        .prepare_cached(
            "SELECT id,digest,title,author,favorite,CAST(round(last_read*1000) AS INTEGER)
         FROM books WHERE id >= ?1 ORDER BY id LIMIT ?2",
        )
        .map_err(db_error)?;
    let limit = i64::try_from(limit).map_err(|_| LIMIT)?;
    let mut rows = query.query(params![first, limit]).map_err(db_error)?;
    while let Some(row) = rows.next().map_err(db_error)? {
        let text = |column: usize| -> Result<String, String> {
            let value = row
                .get_ref(column)
                .map_err(db_error)?
                .as_str()
                .map_err(|_| STORAGE)?;
            if value.len() > 4096 {
                return Err(STORAGE.into());
            }
            Ok(value.to_owned())
        };
        accept(Book {
            id: row.get(0).map_err(db_error)?,
            digest: row.get(1).map_err(db_error)?,
            title: text(2)?,
            author: text(3)?,
            favorite: row.get(4).map_err(db_error)?,
            last_read: row.get(5).map_err(db_error)?,
        })?;
    }
    Ok(())
}

fn capture(conn: &Connection) -> Result<Vec<Book>, String> {
    let mut books = Vec::new();
    let mut size = 0;
    scan(conn, i64::MIN, MAX_CHANGES + 1, |book| {
        if book.title.trim().is_empty()
            || !valid_text(&book.title, 4096)
            || !valid_text(&book.author, 4096)
            || book.last_read < 0
        {
            return Err(STORAGE.into());
        }
        size += book.title.len() + book.author.len() + 512;
        if books.len() == MAX_CHANGES || size > MAX_DATA {
            return Err(LIMIT.into());
        }
        books.push(book);
        Ok(())
    })?;
    Ok(books)
}

fn verify(conn: &Connection, expected: &[Book], first: Option<u32>) -> Result<(), String> {
    // For a full selection also look for one unexpected row, even when the
    // approved library was empty. A batch excludes the next batch's head.
    let limit = expected.len() + usize::from(first.is_none());
    let mut remaining = expected.iter();
    scan(conn, first.map_or(i64::MIN, i64::from), limit, |actual| {
        if remaining.next() != Some(&actual) {
            return Err(STALE.into());
        }
        Ok(())
    })?;
    if remaining.next().is_some() {
        return Err(STALE.into());
    }
    Ok(())
}

impl Client<'_> {
    fn upsert(
        &self,
        table: &str,
        keys: &str,
        value: &Value,
        verify: impl FnOnce(&Connection) -> Result<(), String>,
    ) -> Result<(), String> {
        let mut url = self.url(table)?;
        url.query_pairs_mut().append_pair("on_conflict", keys);
        let bytes = serde_json::to_vec(value).map_err(|_| LIMIT)?;
        self.send_checked(
            "POST",
            &url,
            "resolution=merge-duplicates,return=minimal",
            Some(bytes),
            64 * 1024,
            verify,
        )?
        .success()
    }

    pub(super) fn library(&self, include_manifest: bool) -> Result<CloudSyncState, String> {
        let books = transaction(self.db, TransactionBehavior::Deferred, |conn| {
            self.account.check(conn, self.revision)?;
            capture(conn)
        })?;
        for chunk in books.chunks(BATCH) {
            let body = if let [one] = chunk {
                one.payload(&self.account.user)
            } else {
                Value::Array(
                    chunk
                        .iter()
                        .map(|b| b.payload(&self.account.user))
                        .collect(),
                )
            };
            self.upsert("synced_books", "user_id,book_id", &body, |conn| {
                verify(conn, chunk, Some(chunk[0].id))
            })?;
        }
        if include_manifest {
            let ids: Vec<_> = books.iter().map(Book::key).collect();
            self.upsert(
                "sync_manifest",
                "user_id",
                &json!({"user_id":self.account.user,
                "manifest":{"version":1,"books":ids},"updated_at":now()?}),
                |conn| verify(conn, &books, None),
            )?;
        }
        let pulled = self.pull(true)?.len();
        self.finish("library", books.len() as u32, pulled as u32, 0, |conn| {
            verify(conn, &books, None)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        api,
        data::{cloud_sync, sync_config},
        domain::Chapter,
    };

    #[test]
    fn a_writer_between_validation_and_report_preserves_the_local_edit() {
        let directory = tempfile::tempdir().expect("temporary home");
        let db = directory.path().join("test.db").display().to_string();
        let state = cloud_sync::load(&db, "test".into()).expect("device");
        let config = sync_config::load(&db, None).expect("config");
        let project = "http://127.0.0.1:8080";
        sync_config::project(
            &db,
            config.revision,
            project.into(),
            Some("test-key".into()),
        )
        .expect("configure");
        let client = Client {
            db: &db,
            account: super::super::Account::open(&db, project, "test-key".into(), true)
                .expect("guest"),
            revision: state.revision,
            started: std::time::Instant::now(),
        };
        let result = client.finish("library", 0, 0, 0, |conn| {
            verify(conn, &[], None)?;
            // A second SQLite connection must still be able to commit here.
            api::save_book(
                db.clone(),
                "Arrived".into(),
                "Author".into(),
                vec![Chapter {
                    title: "Test".into(),
                    text: "Synthetic body".into(),
                }],
            )
            .expect("concurrent insert");
            Ok(())
        });
        assert_eq!(result.expect_err("changed during promotion"), STALE);
        assert_eq!(cloud_sync::status(&db).expect("no false success"), state);
        assert_eq!(api::list_books(db.clone()).expect("local edit").len(), 1);
        api::release_idle_library(db);
    }

    #[test]
    fn a_full_library_is_checked_by_key_range_with_the_existing_record_and_byte_limits() {
        let conn = Connection::open_in_memory().expect("memory");
        conn.execute_batch(include_str!("../../library.sql"))
            .expect("schema");
        // 8,370,000 bytes under the existing metadata budget of 8 MiB.
        conn.execute(
            "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<?1)
             INSERT INTO books(digest,title,author,chapter_count)
             SELECT CAST(printf('%032d',i) AS BLOB),printf('%0324d',i),'Y',1 FROM n",
            [MAX_CHANGES as i64],
        )
        .expect("books");
        let approved = capture(&conn).expect("maximum valid library");
        assert_eq!(approved.len(), MAX_CHANGES);
        for chunk in approved.chunks(BATCH) {
            verify(&conn, chunk, Some(chunk[0].id)).expect("range");
        }
        verify(&conn, &approved, None).expect("manifest");
        conn.execute(
            "INSERT INTO books(digest,title,author,chapter_count) VALUES(zeroblob(32),'New','Y',1)",
            [],
        )
        .expect("late insertion");
        assert_eq!(
            verify(&conn, &approved, None).expect_err("extra book"),
            STALE
        );
        assert!(matches!(capture(&conn), Err(e) if e == LIMIT));
        conn.execute("DELETE FROM books WHERE id=101", [])
            .expect("hole");
        assert_eq!(
            verify(&conn, &approved[100..200], Some(101)).expect_err("changed range"),
            STALE
        );
        conn.execute("UPDATE books SET title=printf('%0400d',id)", [])
            .expect("larger titles");
        assert!(matches!(capture(&conn), Err(e) if e == LIMIT));
    }
}
