//! One read snapshot for tab counts and ordered IDs, then bounded metadata
//! pages in the caller's captured order. No connection-local snapshot cache.
use super::categories;
use super::sqlite::{
    SqliteLibrary, db_error, shelf_fields_with_legacy, shelf_values, summary,
};
use crate::domain::{
    BookSummary,
    category_rules::CategoryEntry,
    collection_page::{INVALID, LIMIT, MAX_BOOK_METADATA_BYTES, normalized, validate_page},
    shelf,
    shelf_query::{
        BookOrganization, LOCAL_SOURCE, MAX_PAGE, ShelfFilter, ShelfInfo, ShelfOrder, ShelfQuery,
        ShelfScope, ShelfSnapshot,
    },
};
use rusqlite::{
    Connection, OptionalExtension, Row, Rows, TransactionBehavior, params, params_from_iter,
};
use std::collections::HashMap;
use std::path::Path;

pub(super) const STALE: &str = "shelf.stale";

#[test]
fn shelf_pages_keep_pin_and_archive_status_independent() {
    let temp = tempfile::tempdir().expect("temporary library directory");
    let path = temp.path().join("library.db");
    let db = path.to_str().expect("UTF-8 test path");
    let add = |title: &str| {
        crate::api::save_book(
            db.into(),
            title.into(),
            "Synthetic".into(),
            vec![crate::domain::Chapter {
                title: "Opening".into(),
                text: title.into(),
            }],
        )
        .expect("save book")
        .id
    };
    let first = add("First book");
    let second = add("Second book");
    organize(db, vec![first], Some(true), Some(true)).expect("organize selected books");
    let books = page(db, vec![second, first]).expect("read page");
    assert!(!books[0].pinned && !books[0].archived);
    assert!(books[1].pinned && books[1].archived);
    organize(db, vec![first], Some(false), None).expect("organize selected books");
    let books = page(db, vec![first]).expect("read page");
    assert!(books[0].pinned && !books[0].archived);
    let mut previous = serde_json::to_value(&books[0]).expect("serialize fixture");
    previous
        .as_object_mut()
        .expect("mutable object")
        .remove("archived");
    previous
        .as_object_mut()
        .expect("mutable object")
        .remove("pinned");
    let old: BookSummary = serde_json::from_value(previous).expect("deserialize fixture");
    assert!(!old.pinned && !old.archived);
}

const ORGANIZATION: &str = "SELECT coalesce(o.archived,0),coalesce(o.pinned_order,0)
    FROM books b LEFT JOIN book_organization o ON o.book_id=b.id WHERE b.id=?1";

pub fn organization(db: &str, book_id: u32) -> Result<BookOrganization, String> {
    if book_id == 0 {
        return Err(INVALID.into());
    }
    SqliteLibrary::open(db)?
        .connection()
        .query_row(ORGANIZATION, [book_id], |row| {
            Ok(BookOrganization {
                book_id,
                archived: row.get(0)?,
                pinned: row.get::<_, i64>(1)? > 0,
            })
        })
        .optional()
        .map_err(db_error)?
        .ok_or_else(|| STALE.into())
}

pub fn organize(
    db: &str,
    book_ids: Vec<u32>,
    archived: Option<bool>,
    pinned: Option<bool>,
) -> Result<(), String> {
    // Keep the same bulk limit as shelf filing. Preserve the user's selection
    // order for newly pinned titles. Repeating an edit never moves an old pin.
    if book_ids.len() > 10_000 {
        return Err(LIMIT.into());
    }
    if archived.is_none() && pinned.is_none() {
        return Err(INVALID.into());
    }
    shelf::validate(&book_ids).map_err(|_| INVALID)?;
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    {
        let mut last =
            if pinned == Some(true) {
                tx.query_row(
                "SELECT coalesce(max(pinned_order),0) FROM book_organization WHERE pinned_order>0",
                [], |row| row.get::<_,i64>(0),
            ).map_err(db_error)?
            } else {
                0
            };
        let mut current = tx.prepare(ORGANIZATION).map_err(db_error)?;
        let mut clear = tx
            .prepare("DELETE FROM book_organization WHERE book_id=?1")
            .map_err(db_error)?;
        let mut save = tx.prepare(
            "INSERT INTO book_organization(book_id,archived,pinned_order) VALUES(?1,?2,?3)
             ON CONFLICT(book_id) DO UPDATE SET archived=excluded.archived,pinned_order=excluded.pinned_order"
        ).map_err(db_error)?;
        for id in book_ids {
            let (prior, order): (bool, i64) = current
                .query_row([id], |r| Ok((r.get(0)?, r.get(1)?)))
                .optional()
                .map_err(db_error)?
                .ok_or(STALE)?;
            let archive = archived.unwrap_or(prior);
            let position = match pinned {
                Some(false) => 0,
                Some(true) if order == 0 => {
                    last = last.checked_add(1).ok_or(LIMIT)?;
                    last
                }
                _ => order,
            };
            if archive == prior && position == order {
                continue;
            }
            if !archive && position == 0 {
                clear.execute([id]).map_err(db_error)?;
            } else {
                save.execute(params![id, archive, position])
                    .map_err(db_error)?;
            }
        }
    }
    tx.commit().map_err(db_error)
}

fn next_pair(rows: &mut Rows<'_>) -> Result<Option<(u32, u32)>, String> {
    rows.next()
        .and_then(|row| row.map(|r| Ok((r.get(0)?, r.get(1)?))).transpose())
        .map_err(db_error)
}

// A visible page needs every badge. The ID scan discards the summary after
// filtering and sorting, so only project the inputs used by ShelfScope.
fn with_info(
    conn: &Connection,
    sql: &str,
    scan: Option<(ShelfOrder, bool)>,
) -> Result<String, String> {
    let source = scan.is_none_or(|(order, _)| order == ShelfOrder::Source);
    let updated = scan.is_none_or(|(order, _)| order == ShelfOrder::LastUpdated);
    let status = scan.is_none_or(|(_, completed)| completed);
    let linked = if source {
        "(SELECT source_id FROM linked_books WHERE book_id=b.id)"
    } else {
        "NULL"
    };
    let legacy =
        if source && super::restore::table_exists(conn, "legacy_books").map_err(db_error)? {
            "(SELECT source_id FROM legacy_books WHERE book_id=b.id)"
        } else {
            "NULL"
        };
    let fetched = if scan.is_none_or(|(order, _)| order == ShelfOrder::DateFetched) {
        "COALESCE((SELECT MAX(added_at) FROM chapters WHERE book_id=b.id),0)"
    } else {
        "0"
    };
    // One indexed successor lookup on the visible page only. An unmatched
    // chapter restored without its text is not a valid navigation target.
    let next = if scan.is_none() {
        "(SELECT c.ordinal FROM chapters c
          WHERE c.book_id=b.id AND c.ordinal=b.chapter+1
            AND (c.available=1 OR EXISTS(
                SELECT 1 FROM linked_chapters l
                WHERE l.book_id=c.book_id AND l.ordinal=c.ordinal)))"
    } else {
        "NULL"
    };
    let join = if status || updated {
        "JOIN books metadata USING(id)"
    } else {
        ""
    };
    let publication = if status {
        "metadata.publication_status"
    } else {
        "0"
    };
    let last_updated = if updated {
        "metadata.last_updated"
    } else {
        "0"
    };
    Ok(format!(
        "SELECT b.*, {publication} AS publication_status, {last_updated} AS last_updated,
        {linked} AS linked_source, {legacy} AS legacy_source, {fetched} AS fetched_at,
        {next} AS next_chapter
        FROM ({sql}) b {join}"
    ))
}

fn shelf_info(row: &Row<'_>, linked: impl FnOnce(&str)) -> rusqlite::Result<ShelfInfo> {
    let link: Option<String> = row.get("linked_source")?;
    let old: Option<i64> = row.get("legacy_source")?;
    if let Some(id) = link.as_deref() {
        linked(id);
    }
    Ok(ShelfInfo {
        is_local: link.is_none() && old.is_none_or(|id| id == LOCAL_SOURCE),
        next_chapter: row.get("next_chapter")?,
        source_language: None,
        source_id: link.or_else(|| old.map(|id| id.to_string())),
        fetched_at: row.get("fetched_at")?,
        publication_status: row.get("publication_status")?,
        last_updated: row.get("last_updated")?,
    })
}

fn labels<'a>(row: &'a Row<'_>) -> rusqlite::Result<(&'a str, &'a str)> {
    Ok((row.get_ref(1)?.as_str()?, row.get_ref(2)?.as_str()?))
}

// Missing, stale or corrupt optional catalog metadata never blocks reading.
// Group only visible links. A numeric legacy ID can coincide with an installed
// source ID and must never acquire that source's badge.
fn fill_languages(
    db: &str,
    mut links: HashMap<String, Vec<u32>>,
    books: &mut HashMap<u32, BookSummary>,
) {
    if links.is_empty() {
        return;
    }
    let Some(dir) = Path::new(db).parent().map(|root| root.join("wasm_sources")) else {
        return;
    };
    let Some(sources) = dir
        .to_str()
        .and_then(|path| super::wasm_sources::installed_languages(path).ok())
    else {
        return;
    };
    for (id, lang) in sources {
        let Some(ids) = links.remove(&id) else {
            continue;
        };
        // A multilingual catalog is not an edition language. In particular
        // "multi" must not prefill a provider link or a shelf badge as MU.
        if let Some(code) = lang.split(['-', '_']).next().filter(|code| {
            (2..=3).contains(&code.len()) && code.bytes().all(|c| c.is_ascii_alphabetic())
        }) {
            for id in ids {
                if let Some(info) = books.get_mut(&id).and_then(|book| book.shelf.as_mut()) {
                    info.source_language = Some(code.to_ascii_uppercase());
                }
            }
        }
        if links.is_empty() {
            break;
        }
    }
}

pub(super) fn scan(
    conn: &Connection,
    query: ShelfQuery,
) -> Result<(ShelfSnapshot, Option<u32>), String> {
    let grouped = query.search.is_none();
    let order = query.order;
    let completed = query
        .filters
        .iter()
        .any(|constraint| constraint.filter == ShelfFilter::Completed);
    let needs_info = completed
        || matches!(
            order,
            ShelfOrder::Source | ShelfOrder::DateFetched | ShelfOrder::LastUpdated
        );
    let categories = if grouped {
        let archived = query
            .filters
            .iter()
            .any(|item| item.filter == ShelfFilter::Archived && item.include);
        categories::shelf_in(conn, archived)?
    } else {
        Vec::new()
    };
    let fields = super::sqlite::shelf_scan_fields(conn, &query)?;
    let mut scope = ShelfScope::new(query, categories);
    // Both scans follow their primary keys. A streaming merge only holds the
    // memberships for a single book, even if thousands of categories exist.
    let mut groups = conn
        .prepare_cached(
            "SELECT book_id,category_id FROM membership WHERE ?1 ORDER BY book_id,category_id",
        )
        .map_err(db_error)?;
    let mut pairs = groups.query([grouped]).map_err(db_error)?;
    let mut next = next_pair(&mut pairs)?;
    let mut ids = Vec::new();
    let projection = if needs_info {
        with_info(conn, &fields, Some((order, completed)))?
    } else {
        fields
    };
    let sql = format!("{projection} ORDER BY id");
    let mut books = conn.prepare_cached(&sql).map_err(db_error)?;
    let mut rows = books.query([]).map_err(db_error)?;
    while let Some(row) = rows.next().map_err(db_error)? {
        let (mut book, pinned) = shelf_values(row).map_err(db_error)?;
        if needs_info {
            book.shelf = Some(shelf_info(row, |_| {}).map_err(db_error)?);
        }
        ids.clear();
        while let Some((book_id, category_id)) = next
            && book_id <= book.id
        {
            if book_id == book.id {
                ids.push(category_id);
            }
            next = next_pair(&mut pairs)?;
        }
        scope.observe_organized(&book, &ids, pinned, labels(row).map_err(db_error)?);
    }
    Ok(scope.finish())
}

pub(super) fn hydrate(
    conn: &Connection,
    ids: &[u32],
    shelf_db: Option<&str>,
) -> Result<Vec<BookSummary>, String> {
    if ids.is_empty() {
        return Ok(Vec::new());
    }
    let mut sql = format!(
        "{} WHERE id IN ({})",
        shelf_fields_with_legacy(conn)?,
        placeholders(ids.len())
    );
    if shelf_db.is_some() {
        sql = with_info(conn, &sql, None)?;
    }
    let mut links = HashMap::<String, Vec<u32>>::new();
    let mut by_id = HashMap::with_capacity(ids.len());
    let mut statement = conn.prepare_cached(&sql).map_err(db_error)?;
    let mut rows = statement.query(params_from_iter(ids)).map_err(db_error)?;
    while let Some(row) = rows.next().map_err(db_error)? {
        let mut book = summary(row).map_err(db_error)?;
        if shelf_db.is_some() {
            let info = shelf_info(row, |source| {
                if let Some(ids) = links.get_mut(source) {
                    ids.push(book.id);
                } else {
                    links.insert(source.to_owned(), vec![book.id]);
                }
            })
            .map_err(db_error)?;
            book.shelf = Some(info);
        }
        by_id.insert(book.id, book);
    }
    if let Some(db) = shelf_db {
        fill_languages(db, links, &mut by_id);
    }
    ids.iter()
        .map(|id| by_id.remove(id).ok_or_else(|| STALE.into()))
        .collect()
}

pub(super) fn placeholders(count: usize) -> String {
    let mut values = "?,".repeat(count);
    values.pop();
    values
}

pub fn query(db: &str, query: ShelfQuery) -> Result<ShelfSnapshot, String> {
    query.validate()?;
    let limit = query.limit as usize;
    let mut library = SqliteLibrary::open(db)?;
    let tx = library.connection().transaction().map_err(db_error)?;
    let (mut snapshot, recent) = scan(&tx, query)?;
    let ids = &snapshot.ids[..limit.min(snapshot.ids.len())];
    if let Some(extra) = recent.filter(|id| !ids.contains(id)) {
        let mut combined = Vec::with_capacity(ids.len() + 1);
        combined.extend_from_slice(ids);
        combined.push(extra);
        snapshot.items = hydrate(&tx, &combined, Some(db))?;
        snapshot.resume = snapshot.items.pop();
    } else {
        snapshot.items = hydrate(&tx, ids, Some(db))?;
        snapshot.resume = recent.and_then(|id| snapshot.items.iter().find(|b| b.id == id).cloned());
    }
    tx.commit().map_err(db_error)?;
    Ok(snapshot)
}

/// Match a reviewed author label, never a partial name or a book title.
pub fn by_author(
    db: &str,
    book_id: u32,
    author: &str,
    archived: bool,
    limit: u32,
) -> Result<ShelfSnapshot, String> {
    use super::collection_page::{read, storage};

    validate_page(0, limit)?;
    if author.len() > MAX_BOOK_METADATA_BYTES {
        return Err(LIMIT.into());
    }
    if book_id == 0 || author.contains('\0') {
        return Err(INVALID.into());
    }
    let target = normalized(author);
    if target.is_empty() {
        return Err(STALE.into());
    }
    read(db, |conn| {
        // Check the exact label before applying Unicode normalization to peers.
        let library_count = conn
            .query_row(
                "SELECT (SELECT count(*) FROM books)
                 FROM books b LEFT JOIN book_organization o ON o.book_id=b.id
                 WHERE b.id=?1 AND b.author=?2 COLLATE BINARY AND coalesce(o.archived,0)=?3",
                params![book_id, author, archived],
                |row| row.get::<_, u32>(0),
            )
            .optional()
            .map_err(storage)?
            .ok_or(STALE)?;
        // The normal summary projection counts chapters. Defer that work to
        // the visible page and keep only matching shelf title keys in memory.
        let mut query = conn
            .prepare(
                "SELECT b.id, b.author, nullif(o.pinned_order,0),
                        CASE WHEN octet_length(b.title)+octet_length(b.author)<=?3 THEN b.title END
                 FROM books b LEFT JOIN book_organization o ON o.book_id=b.id
                 WHERE b.id<>?1 AND coalesce(o.archived,0)=?2 AND octet_length(b.author)<=?3",
            )
            .map_err(storage)?;
        let mut rows = query
            .query(params![book_id, archived, MAX_BOOK_METADATA_BYTES as i64])
            .map_err(storage)?;
        let mut matches = Vec::new();
        while let Some(row) = rows.next().map_err(storage)? {
            // Keep the row borrowed. On a large shelf most bylines are discarded,
            // and an exact copy of the reviewed author needs no normalization.
            let label = row
                .get_ref(1)
                .map_err(storage)?
                .as_str()
                .map_err(|_| super::collection_page::STORAGE)?;
            if label != author && normalized(label) != target {
                continue;
            }
            let id: u32 = row.get(0).map_err(storage)?;
            let pin = row
                .get::<_, Option<i64>>(2)
                .map_err(storage)?
                .map(u64::try_from)
                .transpose()
                .map_err(|_| super::collection_page::STORAGE)?
                .unwrap_or(u64::MAX);
            let title = match row.get_ref(3).map_err(storage)? {
                rusqlite::types::ValueRef::Null => return Err(LIMIT.into()),
                value => value
                    .as_str()
                    .map_err(|_| super::collection_page::STORAGE)?,
            };
            matches.push((
                pin,
                title.to_lowercase().encode_utf16().collect::<Vec<_>>(),
                id,
            ));
        }
        matches.sort_unstable();
        let ids: Vec<_> = matches.into_iter().map(|(_, _, id)| id).collect();
        let items = hydrate(conn, &ids[..ids.len().min(limit as usize)], Some(db))?;
        Ok(ShelfSnapshot {
            category: 0,
            library_count,
            tabs: Vec::new(),
            ids,
            items,
            resume: None,
        })
    })
}

pub fn page(db: &str, ids: Vec<u32>) -> Result<Vec<BookSummary>, String> {
    if ids.len() > MAX_PAGE {
        return Err("Shelf page too large.".into());
    }
    shelf::validate(&ids)?;
    hydrate(SqliteLibrary::open(db)?.connection(), &ids, Some(db))
}

/// Pick a global random book independently of the current search and filters.
/// Only the chosen row needs cover availability and chapter counts.
pub fn random(db: &str) -> Result<Option<BookSummary>, String> {
    let mut library = SqliteLibrary::open(db)?;
    let conn = library.connection();
    let fields = shelf_fields_with_legacy(conn)?;
    conn.query_row(
        &format!(
            "{fields} WHERE id=(SELECT b.id FROM books b
                WHERE NOT EXISTS(SELECT 1 FROM book_organization o WHERE o.book_id=b.id AND o.archived)
                ORDER BY random() LIMIT 1)"
        ),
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
