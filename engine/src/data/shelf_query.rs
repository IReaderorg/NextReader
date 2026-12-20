//! One read snapshot for tab counts and ordered IDs, then bounded metadata
//! pages in the caller's captured order. No connection-local snapshot cache.
use super::categories;
use super::sqlite::{FIELDS, SqliteLibrary, db_error, summary};
use crate::domain::{
    BookSummary,
    category_rules::CategoryEntry,
    shelf,
    shelf_query::{MAX_PAGE, ShelfQuery, ShelfScope, ShelfSnapshot},
};
use rusqlite::{Connection, OptionalExtension, Rows, params_from_iter};
use std::collections::HashMap;

pub(super) const STALE: &str = "shelf.stale";

fn next_pair(rows: &mut Rows<'_>) -> Result<Option<(u32, u32)>, String> {
    rows.next()
        .and_then(|row| row.map(|r| Ok((r.get(0)?, r.get(1)?))).transpose())
        .map_err(db_error)
}

pub(super) fn scan(
    conn: &Connection,
    query: ShelfQuery,
) -> Result<(ShelfSnapshot, Option<u32>), String> {
    let grouped = query.search.is_none();
    let categories = if grouped {
        categories::list_in(conn)?
    } else {
        Vec::new()
    };
    let mut scope = ShelfScope::new(query, categories);
    // Both scans follow their primary keys. A streaming merge only holds the
    // memberships for a single book, even if thousands of categories exist.
    let mut groups = conn
        .prepare("SELECT book_id,category_id FROM membership WHERE ?1 ORDER BY book_id,category_id")
        .map_err(db_error)?;
    let mut pairs = groups.query([grouped]).map_err(db_error)?;
    let mut next = next_pair(&mut pairs)?;
    let mut ids = Vec::new();
    let mut books = conn
        .prepare(&format!("{FIELDS} ORDER BY id"))
        .map_err(db_error)?;
    let rows = books.query_map([], summary).map_err(db_error)?;
    for row in rows {
        let book = row.map_err(db_error)?;
        ids.clear();
        while let Some((book_id, category_id)) = next
            && book_id <= book.id
        {
            if book_id == book.id {
                ids.push(category_id);
            }
            next = next_pair(&mut pairs)?;
        }
        scope.observe(book, &ids);
    }
    Ok(scope.finish())
}

pub(super) fn hydrate(conn: &Connection, ids: &[u32]) -> Result<Vec<BookSummary>, String> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let sql = format!("{FIELDS} WHERE id IN ({})", placeholders(ids.len()));
    let mut by_id = conn
        .prepare_cached(&sql)
        .map_err(db_error)?
        .query_map(params_from_iter(ids), |r| summary(r).map(|b| (b.id, b)))
        .map_err(db_error)?
        .collect::<rusqlite::Result<HashMap<_, _>>>()
        .map_err(db_error)?;
    ids.iter()
        .map(|id| by_id.remove(id).ok_or_else(|| STALE.into()))
        .collect()
}

pub(super) fn placeholders(count: usize) -> String {
    std::iter::repeat_n("?", count)
        .collect::<Vec<_>>()
        .join(",")
}

pub fn query(db: &str, query: ShelfQuery) -> Result<ShelfSnapshot, String> {
    query.validate()?;
    let limit = query.limit as usize;
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let (mut snapshot, recent) = scan(&tx, query)?;
    snapshot.items = hydrate(&tx, &snapshot.ids[..limit.min(snapshot.ids.len())])?;
    if let Some(id) = recent {
        snapshot.resume = if let Some(book) = snapshot.items.iter().find(|b| b.id == id) {
            Some(book.clone())
        } else {
            hydrate(&tx, &[id])?.pop()
        };
    }
    tx.commit().map_err(db_error)?;
    Ok(snapshot)
}

pub fn page(db: &str, ids: Vec<u32>) -> Result<Vec<BookSummary>, String> {
    if ids.len() > MAX_PAGE {
        return Err("Shelf page too large.".into());
    }
    shelf::validate(&ids)?;
    hydrate(SqliteLibrary::open(db)?.connection(), &ids)
}

/// Pick a global random book independently of the current search and filters.
/// Only the chosen row needs cover availability and chapter counts.
pub fn random(db: &str) -> Result<Option<BookSummary>, String> {
    SqliteLibrary::open(db)?
        .connection()
        .query_row(
            &format!("{FIELDS} WHERE id=(SELECT id FROM books ORDER BY random() LIMIT 1)"),
            [],
            summary,
        )
        .optional()
        .map_err(db_error)
}

/// Report zero, partial or full membership of the selected books only.
/// Bound each IN list and also count unfiled books so stale IDs are detected.
pub fn selection_categories(db: &str, ids: Vec<u32>) -> Result<Vec<CategoryEntry>, String> {
    shelf::validate(&ids)?;
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let entries = selection_in(&tx, &ids, |_, _| Ok(()))?;
    tx.commit().map_err(db_error)?;
    Ok(entries)
}

/// Count and observe the same pairs. Reviews pass sorted IDs so changing
/// selection order or crossing a query chunk never changes the revision.
pub(super) fn selection_in(
    conn: &Connection,
    ids: &[u32],
    mut observe: impl FnMut(u32, u32) -> Result<(), String>,
) -> Result<Vec<CategoryEntry>, String> {
    let categories = categories::list_in(conn)?;
    let mut counts = HashMap::<u32, u32>::new();
    for chunk in ids.chunks(400) {
        let sql = format!(
            "SELECT b.id,m.category_id FROM books b LEFT JOIN membership m ON m.book_id=b.id
             WHERE b.id IN ({}) ORDER BY b.id,m.category_id",
            placeholders(chunk.len())
        );
        let mut stmt = conn.prepare_cached(&sql).map_err(db_error)?;
        let rows = stmt
            .query_map(params_from_iter(chunk), |r| {
                Ok((r.get::<_, u32>(0)?, r.get::<_, Option<u32>>(1)?))
            })
            .map_err(db_error)?;
        let mut seen = 0;
        let mut last = None;
        for row in rows {
            let (id, category) = row.map_err(db_error)?;
            if last != Some(id) {
                seen += 1;
                last = Some(id);
            }
            if let Some(category) = category {
                observe(id, category)?;
                *counts.entry(category).or_default() += 1;
            }
        }
        if seen != chunk.len() {
            return Err(STALE.into());
        }
    }
    Ok(categories
        .into_iter()
        .map(|cat| {
            let member_count = counts.get(&cat.id).copied().unwrap_or_default();
            CategoryEntry {
                id: cat.id,
                name: cat.name,
                member_count,
                checked: member_count as usize == ids.len(),
            }
        })
        .collect())
}
