use super::sqlite::{SqliteLibrary, changed, db_error};
use crate::domain::{Category, CollectionRepository};
use rusqlite::Connection;

pub(super) fn list_in(conn: &Connection) -> Result<Vec<Category>, String> {
    ordered(conn, None)
}

pub(super) fn shelf_in(conn: &Connection, archived: bool) -> Result<Vec<Category>, String> {
    let hide = !super::category_rules::order::show_empty(conn)?;
    ordered(conn, hide.then_some(archived))
}

fn ordered(conn: &Connection, populated: Option<bool>) -> Result<Vec<Category>, String> {
    let sort = super::category_rules::order::sort(conn)?;
    // Category editing and filing always see every row. Only hide tabs with
    // no actual members, independently of temporary searches and read filters.
    let scope = match populated {
        None => "",
        Some(false) => {
            "WHERE EXISTS(SELECT 1 FROM membership m
            LEFT JOIN book_organization o USING(book_id)
            WHERE m.category_id=c.id AND coalesce(o.archived,0)=0)"
        }
        Some(true) => {
            "WHERE EXISTS(SELECT 1 FROM membership m
            JOIN book_organization o USING(book_id)
            WHERE m.category_id=c.id AND o.archived=1)"
        }
    };
    conn.prepare(&format!(
        "SELECT c.id,c.name FROM categories c {scope} ORDER BY {sort}"
    ))
    .map_err(db_error)?
    .query_map([], |row| {
        Ok(Category {
            id: row.get(0)?,
            name: row.get(1)?,
        })
    })
    .map_err(db_error)?
    .collect::<rusqlite::Result<_>>()
    .map_err(db_error)
}

impl CollectionRepository for SqliteLibrary {
    fn create(&mut self, name: &str, book_id: Option<u32>) -> Result<u32, String> {
        let txn = self.connection().transaction().map_err(db_error)?;
        let category: u32 = txn
            .query_row(
                "INSERT INTO categories(name) VALUES(?) RETURNING id",
                [name],
                |r| r.get(0),
            )
            .map_err(db_error)?;
        if let Some(id) = book_id {
            txn.execute(
                "INSERT INTO membership(category_id,book_id) VALUES(?,?)",
                [category, id],
            )
            .map_err(db_error)?;
        }
        txn.commit().map_err(db_error)?;
        Ok(category)
    }
    fn categories_for_book(&mut self, id: u32) -> Result<Vec<u32>, String> {
        self.connection()
            .prepare("SELECT category_id FROM membership WHERE book_id=? ORDER BY category_id")
            .map_err(db_error)?
            .query_map([id], |r| r.get(0))
            .map_err(db_error)?
            .collect::<Result<_, _>>()
            .map_err(db_error)
    }

    fn categories(&mut self) -> Result<Vec<Category>, String> {
        list_in(self.connection())
    }

    fn category_books(&mut self, category: u32) -> Result<Vec<u32>, String> {
        self.connection()
            .prepare("SELECT book_id FROM membership WHERE category_id=? ORDER BY book_id")
            .map_err(db_error)?
            .query_map([category], |r| r.get(0))
            .map_err(db_error)?
            .collect::<Result<_, _>>()
            .map_err(db_error)
    }

    fn set_membership(&mut self, category: u32, id: u32, value: bool) -> Result<(), String> {
        let sql = if value {
            "INSERT INTO membership(category_id,book_id) VALUES(?,?) ON CONFLICT DO NOTHING"
        } else {
            "DELETE FROM membership WHERE category_id=? AND book_id=?"
        };
        self.connection()
            .execute(sql, [category, id])
            .map_err(db_error)?;
        Ok(())
    }

    fn delete(&mut self, category: u32) -> Result<(), String> {
        changed(
            self.connection()
                .execute("DELETE FROM categories WHERE id=?", [category]),
        )
    }
}
