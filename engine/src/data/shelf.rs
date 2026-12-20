mod filing;
pub use filing::{file_checked, review_filing};

use super::sqlite::{SqliteLibrary, db_error};
use crate::domain::shelf::{Filing, ShelfRepository};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

pub fn open(db: &str) -> Result<impl ShelfRepository + use<>, String> {
    SqliteLibrary::open(db)
}

fn check_books(db: &Connection, books: &[u32]) -> Result<(), String> {
    let mut stmt = db
        .prepare("SELECT 1 FROM books WHERE id=?")
        .map_err(db_error)?;
    for &book in books {
        if !stmt.exists([book]).map_err(db_error)? {
            return Err("The selection changed. Refresh your library.".into());
        }
    }
    Ok(())
}

fn apply(db: &Connection, read: bool) -> Result<usize, String> {
    db.execute("UPDATE chapters SET was_read=? WHERE (book_id,ordinal) IN (SELECT book_id,ordinal FROM shelf_delta)",[read]).map_err(db_error)
}

/// Return false on a missing category before executing the first change.
fn file_in(
    tx: &rusqlite::Transaction<'_>,
    books: &[u32],
    edit: Filing<'_>,
) -> rusqlite::Result<bool> {
    match edit {
        Filing::Change { added, removed } => {
            let mut known = tx.prepare("SELECT 1 FROM categories WHERE id=?")?;
            for &category in added.iter().chain(removed) {
                if !known.exists([category])? {
                    return Ok(false);
                }
            }
            let mut add = tx.prepare(
                "INSERT INTO membership(book_id,category_id) VALUES(?,?) ON CONFLICT DO NOTHING",
            )?;
            let mut remove =
                tx.prepare("DELETE FROM membership WHERE book_id=? AND category_id=?")?;
            for &book in books {
                for &category in added {
                    add.execute([book, category])?;
                }
                for &category in removed {
                    remove.execute([book, category])?;
                }
            }
        }
        Filing::Unfile => {
            let mut clear = tx.prepare("DELETE FROM membership WHERE book_id=?")?;
            let mut favorite = tx.prepare("UPDATE books SET favorite=0 WHERE id=?")?;
            for &book in books {
                clear.execute([book])?;
                favorite.execute([book])?;
            }
        }
    }
    Ok(true)
}

impl ShelfRepository for SqliteLibrary {
    fn file(&mut self, books: &[u32], edit: Filing<'_>) -> Result<(), String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        check_books(&tx, books)?;
        if !file_in(&tx, books, edit).map_err(db_error)? {
            return Err("A category was removed. Refresh your library.".into());
        }
        tx.commit().map_err(db_error)
    }
    fn mark(&mut self, books: &[u32], read: bool) -> Result<Option<String>, String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        check_books(&tx, books)?;
        tx.execute("DELETE FROM shelf_token", [])
            .map_err(db_error)?;
        let token:String=tx.query_row(
            "INSERT INTO shelf_token(singleton,token,prior) VALUES(1,hex(randomblob(16)),?) RETURNING token",
            [!read],|row|row.get(0)).map_err(db_error)?;
        {
            let mut capture=tx.prepare(
                "INSERT INTO shelf_delta SELECT book_id,ordinal FROM chapters WHERE book_id=? AND was_read<>?"
            ).map_err(db_error)?;
            for &book in books {
                capture.execute(params![book, read]).map_err(db_error)?;
            }
        }
        if apply(&tx, read)? == 0 {
            // A no-op must leave the last useful undo intact.
            return Ok(None);
        }
        tx.execute("UPDATE shelf_token SET armed=1", [])
            .map_err(db_error)?;
        tx.commit().map_err(db_error)?;
        Ok(Some(token))
    }

    fn undo(&mut self, token: &str) -> Result<bool, String> {
        let tx = self
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        let prior: Option<bool> = tx
            .query_row(
                "UPDATE shelf_token SET armed=0 WHERE token=? AND armed=1 RETURNING prior",
                [token],
                |row| row.get(0),
            )
            .optional()
            .map_err(db_error)?;
        let Some(read) = prior else { return Ok(false) };
        apply(&tx, read)?;
        tx.execute("DELETE FROM shelf_token", [])
            .map_err(db_error)?;
        tx.commit().map_err(db_error)?;
        Ok(true)
    }
}
