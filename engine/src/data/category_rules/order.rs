//! Manual order is sparse. Unranked categories retain the original name order.
use super::{CONFLICT, FULL};
use crate::{
    data::sqlite::{SqliteLibrary, db_error, schema_version},
    domain::category_rules::CategoryOrder,
};
use rusqlite::{Connection, TransactionBehavior, params};

#[cfg(test)]
mod tests;

pub(super) const MAX_GROUPS: usize = 10_000;

pub(in crate::data) fn sort(conn: &Connection) -> Result<&'static str, String> {
    if schema_version(conn, false)? < 39 {
        return Ok("c.name COLLATE NOCASE,c.id");
    }
    Ok(
        "(SELECT position FROM category_order WHERE category_id=c.id) ASC NULLS LAST,
        c.name COLLATE NOCASE,c.id",
    )
}

pub(in crate::data) fn show_empty(conn: &Connection) -> Result<bool, String> {
    if schema_version(conn, false)? < 39 {
        return Ok(true);
    }
    conn.query_row(
        "SELECT coalesce((SELECT show_empty FROM category_display WHERE singleton=1),1)",
        [],
        |row| row.get(0),
    )
    .map_err(db_error)
}

fn read(conn: &Connection) -> Result<CategoryOrder, String> {
    let order = sort(conn)?;
    let ids = conn
        .prepare(&format!(
            "SELECT c.id FROM categories c ORDER BY {order} LIMIT ?1"
        ))
        .map_err(db_error)?
        .query_map([MAX_GROUPS as u32 + 1], |row| row.get(0))
        .map_err(db_error)?
        .collect::<rusqlite::Result<Vec<u32>>>()
        .map_err(db_error)?;
    if ids.len() > MAX_GROUPS {
        return Err(FULL.into());
    }
    Ok(CategoryOrder {
        ids,
        show_empty: show_empty(conn)?,
    })
}

pub fn load(db: &str) -> Result<CategoryOrder, String> {
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let value = read(&tx)?;
    tx.commit().map_err(db_error)?;
    Ok(value)
}

pub fn save(
    db: &str,
    expected: CategoryOrder,
    ids: Vec<u32>,
    show_empty: bool,
) -> Result<CategoryOrder, String> {
    if ids.len() > MAX_GROUPS || expected.ids.len() > MAX_GROUPS {
        return Err(FULL.into());
    }
    let mut library = SqliteLibrary::open_existing(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    if read(&tx)? != expected {
        return Err(CONFLICT.into());
    }
    if ids != expected.ids {
        let mut proposed = ids.clone();
        let mut existing = expected.ids;
        proposed.sort_unstable();
        existing.sort_unstable();
        if proposed != existing {
            return Err(CONFLICT.into());
        }
        tx.execute("DELETE FROM category_order", [])
            .map_err(db_error)?;
        let mut insert = tx
            .prepare("INSERT INTO category_order(category_id,position) VALUES(?1,?2)")
            .map_err(db_error)?;
        for (index, id) in ids.iter().enumerate() {
            insert
                .execute(params![id, index as u32 + 1])
                .map_err(db_error)?;
        }
    }
    if expected.show_empty != show_empty {
        if show_empty {
            tx.execute("DELETE FROM category_display", [])
                .map_err(db_error)?;
        } else {
            tx.execute(
                "INSERT OR REPLACE INTO category_display(singleton,show_empty) VALUES(1,0)",
                [],
            )
            .map_err(db_error)?;
        }
    }
    tx.commit().map_err(db_error)?;
    Ok(CategoryOrder { ids, show_empty })
}
