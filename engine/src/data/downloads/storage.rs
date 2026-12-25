//! Shared local storage report and explicit cleanup of linked offline copies.
#[cfg(test)]
mod all_downloads_tests;
mod selection;

use super::{INVALID, LIMIT, STORAGE, coordinated_edit, public_error, replaceable_links, write};
use crate::{
    data::{
        shelf_query::hydrate,
        sqlite::{SqliteLibrary, db_error},
    },
    domain::{
        shelf_query::MAX_PAGE,
        storage::{StorageItem, StoragePage, StoragePreview},
    },
};
use rusqlite::Connection;
use sha2::{Digest, Sha256};

const STALE: &str = "downloads.stale";

/// Rebuild only named derived indexes. Never try to repair an unreadable
/// archive, create a missing database or infer lost category membership.
pub fn reindex(db: &str, categories: bool, approved: bool) -> Result<(), String> {
    use crate::{data::diagnostics::library_diagnostics, domain::diagnostics::LibraryHealth};
    if !approved {
        return Err(INVALID.into());
    }
    let report = library_diagnostics(db, true).map_err(|_| STORAGE)?;
    if !matches!(report.status, LibraryHealth::Healthy) {
        return Err(STORAGE.into());
    }
    coordinated_edit(db, || {
        let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
        let tx = library
            .connection()
            .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|_| STORAGE)?;
        let version: u32 = tx
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .map_err(|_| STORAGE)?;
        if version != report.schema_version {
            return Err(STALE.into());
        }
        if categories {
            tx.execute_batch("REINDEX main.membership_by_category;")
        } else {
            tx.execute_batch("REINDEX main.offline_chapters; REINDEX main.chapter_read_flags;")
        }
        .map_err(|_| STORAGE)?;
        tx.commit().map_err(|_| STORAGE.into())
    })
}

// A pending repair protects its readable copy from bulk deletion. Joining
// the same subquery in counts, review and apply keeps the displayed scope exact.
fn unreserved(tx: &Connection) -> Result<String, String> {
    Ok(format!(
        "(SELECT l.book_id,l.ordinal,l.chapter_url FROM {} l
          WHERE NOT EXISTS(SELECT 1 FROM download_pending p
                            WHERE p.book_id=l.book_id AND p.ordinal=l.ordinal))",
        replaceable_links(tx, None)?
    ))
}

fn scan(tx: &Connection) -> Result<String, String> {
    Ok(format!(
        include_str!("storage/scan.sql"),
        copies = unreserved(tx)?
    ))
}

fn boundary(cursor: Option<&str>) -> Result<(u32, Option<&str>), String> {
    let Some(value) = cursor else {
        return Ok((0, None));
    };
    if value.len() > 78 {
        return Err(INVALID.into());
    }
    let (offset, key) = value
        .strip_prefix("1.")
        .and_then(|s| s.split_once('.'))
        .ok_or(INVALID)?;
    let count = offset.parse::<u32>().map_err(|_| INVALID)?;
    if count == 0 || count.to_string() != offset || !super::valid_review_id(key) {
        return Err(INVALID.into());
    }
    Ok((count, Some(key)))
}

fn read<T>(db: &str, action: impl FnOnce(&Connection) -> Result<T, String>) -> Result<T, String> {
    let mut library = SqliteLibrary::open(db).map_err(public_error)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    let result = action(&tx).map_err(public_error)?;
    tx.commit().map_err(|_| STORAGE)?;
    Ok(result)
}

pub fn list(db: &str, cursor: Option<&str>, limit: u32) -> Result<StoragePage, String> {
    if !(1..=MAX_PAGE).contains(&(limit as usize)) {
        return Err(INVALID.into());
    }
    let (offset, previous) = boundary(cursor)?;
    read(db, |tx| {
        let mut result = StoragePage::default();
        let mut checksum = Sha256::new().chain_update(b"nextreader/storage-page/1\0");
        let mut ids = Vec::new();
        let mut counts = Vec::new();
        let mut query = tx.prepare(&scan(tx)?).map_err(db_error)?;
        let mut rows = query.query([]).map_err(db_error)?;
        while let Some(row) = rows.next().map_err(db_error)? {
            let id: u32 = row.get(0).map_err(db_error)?;
            let revision: u32 = row.get(1).map_err(db_error)?;
            let chapters: u32 = row.get(2).map_err(db_error)?;
            let identity: Vec<u8> = row.get(3).map_err(db_error)?;
            let linked: bool = row.get(4).map_err(db_error)?;
            let offline: u32 = row.get(5).map_err(db_error)?;
            let removable: u32 = row.get(6).map_err(db_error)?;
            let read_removable: u32 = row.get(7).map_err(db_error)?;
            if id == 0
                || identity.len() != 32
                || offline > chapters
                || removable > offline
                || read_removable > removable
            {
                return Err(STORAGE.into());
            }
            checksum.update(&identity);
            for count in [
                id,
                revision,
                chapters,
                u32::from(linked),
                offline,
                removable,
                read_removable,
            ] {
                checksum.update(count.to_be_bytes());
            }
            if result.books >= offset && ids.len() < limit as usize {
                if !row.get::<_, bool>(8).map_err(db_error)? {
                    return Err(LIMIT.into());
                }
                ids.push(id);
                counts.push((linked, removable, read_removable));
            }
            result.books = result.books.checked_add(1).ok_or(LIMIT)?;
            result.chapters = result.chapters.checked_add(chapters).ok_or(LIMIT)?;
            result.protected_chapters = result
                .protected_chapters
                .checked_add(offline - removable)
                .ok_or(LIMIT)?;
            result.linked += u32::from(linked);
            result.offline = result.offline.checked_add(offline).ok_or(LIMIT)?;
            result.reclaimable = result
                .reclaimable
                .checked_add(read_removable)
                .ok_or(LIMIT)?;
        }
        let current = crate::domain::hex_digest(&checksum.finalize());
        if previous.is_some_and(|expected| expected != current || offset >= result.books) {
            return Err(STALE.into());
        }
        let end = offset + ids.len() as u32;
        if end < result.books {
            result.next_cursor = Some(format!("1.{end}.{current}"));
        }
        // Reuse shelf hydration under the same read transaction, once per page.
        result.items = hydrate(tx, &ids, None)?
            .into_iter()
            .zip(counts)
            .map(|(book, (linked, removable, read_removable))| StorageItem {
                book,
                linked,
                removable,
                read_removable,
            })
            .collect();
        Ok(result)
    })
}

pub fn preview(
    db: &str,
    book_id: Option<u32>,
    only_read_chapters: bool,
) -> Result<StoragePreview, String> {
    let scope = selection::Scope::new(book_id, only_read_chapters)?;
    read(db, |tx| scope.inspect(tx))
}

pub fn cleanup(
    db: &str,
    book_id: Option<u32>,
    only_read_chapters: bool,
    preview_id: &str,
) -> Result<u32, String> {
    let scope = selection::Scope::new(book_id, only_read_chapters)?;
    apply_scope(db, scope, preview_id)
}

/// This wider operation has a distinct review entry point. An omitted book
/// in the original per-book operation must never select unread chapters.
pub fn all_preview(db: &str) -> Result<StoragePreview, String> {
    read(db, |tx| selection::Scope::ALL_DOWNLOADS.inspect(tx))
}

pub fn clear_all(db: &str, preview_id: &str) -> Result<u32, String> {
    apply_scope(db, selection::Scope::ALL_DOWNLOADS, preview_id)
}

fn apply_scope(db: &str, scope: selection::Scope, preview_id: &str) -> Result<u32, String> {
    if !super::valid_review_id(preview_id) {
        return Err(INVALID.into());
    }
    coordinated_edit(db, || write(db, |tx| scope.apply(tx, preview_id))).map_err(public_error)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn aggregate_uses_covering_indexes_for_both_chapter_counts() {
        let mut library = SqliteLibrary::open(":memory:").expect("memory");
        let sql = scan(library.connection()).expect("query");
        let mut statement = library
            .connection()
            .prepare(&format!("EXPLAIN QUERY PLAN {sql}"))
            .expect("plan");
        let plan = statement
            .query_map([], |row| row.get::<_, String>(3))
            .expect("steps")
            .collect::<Result<Vec<_>, _>>()
            .expect("query plan")
            .join("\n");
        assert!(plan.contains("COVERING INDEX offline_chapters"));
        assert!(plan.contains("COVERING INDEX chapter_read_flags"));
    }
}
