use crate::domain::{BookSummary, Chapter, ChapterInfo, LibraryRepository, Manuscript};
use rusqlite::{Connection, Row, params};

pub(crate) struct SqliteLibrary(Connection);

fn db_error(error: rusqlite::Error) -> String {
    format!("Could not access the library: {error}")
}

fn summary(row: &Row<'_>) -> rusqlite::Result<BookSummary> {
    Ok(BookSummary {
        id: row.get(0)?,
        title: row.get(1)?,
        author: row.get(2)?,
        chapter_count: row.get(3)?,
        chapter: row.get(4)?,
        progress: row.get(5)?,
        has_cover: row.get(6)?,
        favorite: row.get(7)?,
        last_read: row.get(8)?,
    })
}

const FIELDS: &str = "SELECT id,title,author,chapter_count,chapter,progress,cover IS NOT NULL,favorite,last_read FROM books";

impl SqliteLibrary {
    pub fn open(path: &str) -> Result<Self, String> {
        let conn = Connection::open(path).map_err(db_error)?;
        conn.busy_timeout(std::time::Duration::from_secs(5))
            .map_err(db_error)?;
        conn.execute_batch("PRAGMA foreign_keys=ON;")
            .map_err(db_error)?;
        let version: u32 = conn
            .query_row("PRAGMA user_version", [], |r| r.get(0))
            .map_err(db_error)?;
        match version {
            0 => conn
                .execute_batch(include_str!("library.sql"))
                .map_err(db_error)?,
            1 => (),
            _ => return Err("This library requires a newer NextReader version.".into()),
        }
        Ok(Self(conn))
    }
}

impl LibraryRepository for SqliteLibrary {
    fn insert(&mut self, digest: &[u8], book: &Manuscript) -> Result<BookSummary, String> {
        let txn = self.0.transaction().map_err(db_error)?;
        let created=txn.execute("INSERT INTO books(digest,title,author,chapter_count,cover) VALUES(?,?,?,?,?) ON CONFLICT(digest) DO NOTHING",
            params![digest,book.title,book.author, book.chapters.len() as i64,book.cover]).map_err(db_error)?;
        if created == 1 {
            let id = txn.last_insert_rowid();
            let mut add = txn
                .prepare("INSERT INTO chapters(book_id,ordinal,title,body) VALUES(?,?,?,?)")
                .map_err(db_error)?;
            for (index, chapter) in book.chapters.iter().enumerate() {
                add.execute(params![id, index as i64, chapter.title, chapter.text])
                    .map_err(db_error)?;
            }
        }
        let result = txn
            .query_row(&format!("{FIELDS} WHERE digest=?"), [digest], summary)
            .map_err(db_error)?;
        txn.commit().map_err(db_error)?;
        Ok(result)
    }
    fn list(&self) -> Result<Vec<BookSummary>, String> {
        let mut query = self
            .0
            .prepare(&format!("{FIELDS} ORDER BY last_read DESC,id DESC"))
            .map_err(db_error)?;
        query
            .query_map([], summary)
            .map_err(db_error)?
            .collect::<Result<_, _>>()
            .map_err(db_error)
    }
    fn chapter(&self, id: u32, index: u32) -> Result<Chapter, String> {
        self.0
            .query_row(
                "SELECT title,body FROM chapters WHERE book_id=? AND ordinal=?",
                [id, index],
                |r| {
                    Ok(Chapter {
                        title: r.get(0)?,
                        text: r.get(1)?,
                    })
                },
            )
            .map_err(db_error)
    }
    fn position(&self, id: u32, index: u32, progress: f64) -> Result<(), String> {
        let changed=self.0.execute("UPDATE books SET chapter=?, progress=?, last_read=unixepoch('subsec') WHERE id=? AND chapter_count>?",
             params![index,progress,id,index]).map_err(db_error)?;
        if changed == 0 {
            return Err("No such book or chapter.".into());
        }
        Ok(())
    }
    fn contents(&self, id: u32) -> Result<Vec<ChapterInfo>, String> {
        let mut stmt = self
            .0
            .prepare("SELECT title,bookmarked FROM chapters WHERE book_id=? ORDER BY ordinal")
            .map_err(db_error)?;
        stmt.query_map([id], |r| {
            Ok(ChapterInfo {
                title: r.get(0)?,
                bookmarked: r.get(1)?,
            })
        })
        .map_err(db_error)?
        .collect::<Result<_, _>>()
        .map_err(db_error)
    }

    fn set_favorite(&self, id: u32, value: bool) -> Result<(), String> {
        changed(
            self.0
                .execute("UPDATE books SET favorite=? WHERE id=?", params![value, id]),
        )
    }

    fn bookmark(&self, id: u32, index: u32, value: bool) -> Result<(), String> {
        changed(self.0.execute(
            "UPDATE chapters SET bookmarked=? WHERE book_id=? AND ordinal=?",
            params![value, id, index],
        ))
    }

    fn cover(&self, id: u32) -> Result<Option<Vec<u8>>, String> {
        self.0
            .query_row("SELECT cover FROM books WHERE id=?", [id], |r| r.get(0))
            .map_err(db_error)
    }

    fn remove(&self, id: u32) -> Result<(), String> {
        changed(self.0.execute("DELETE FROM books WHERE id=?", [id]))
    }

    fn manuscript(&mut self, id: u32) -> Result<Manuscript, String> {
        let txn = self.0.transaction().map_err(db_error)?;
        let (title, author, cover) = txn
            .query_row(
                "SELECT title,author,cover FROM books WHERE id=?",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .map_err(db_error)?;
        let chapters = txn
            .prepare("SELECT title,body FROM chapters WHERE book_id=? ORDER BY ordinal")
            .map_err(db_error)?
            .query_map([id], |r| {
                Ok(Chapter {
                    title: r.get(0)?,
                    text: r.get(1)?,
                })
            })
            .map_err(db_error)?
            .collect::<Result<_, _>>()
            .map_err(db_error)?;
        txn.commit().map_err(db_error)?;
        Ok(Manuscript {
            title,
            author,
            cover,
            chapters,
        })
    }
}

fn changed(result: rusqlite::Result<usize>) -> Result<(), String> {
    if result.map_err(db_error)? == 1 {
        Ok(())
    } else {
        Err("No matching book or chapter.".into())
    }
}
