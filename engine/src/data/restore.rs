//! Import a verified IReader backup without replacing existing library records.
use super::legacy::{self, LegacyBackup, LegacyBook};
use super::sqlite::{SqliteLibrary, db_error};
use rusqlite::{
    Connection, OpenFlags, OptionalExtension, Transaction, TransactionBehavior, params,
};
use sha2::{Digest, Sha256};
use std::{fs::File, io::Read, path::Path};

/// The UI localizes these notices, including the number and plural form.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RestoreNoticeKind {
    UnmatchedHistory,
    MissingOfflineText,
    BooksWithoutChapters,
    SkippedPages,
    NumericHistory,
    UnsupportedFields,
    ExcludedTrackers,
    ExcludedThemes,
    ExcludedStatistics,
    ExcludedSettings,
    PendingBooks,
    Collections,
    Annotations,
    KeepGoals,
    ImportGoals,
    ReadingSessions,
    CategoryRules,
    ReadingRules,
    Downloads,
    CloudStrategy,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RestoreNotice {
    pub kind: RestoreNoticeKind,
    /// Zero for informational notices with no count.
    pub count: u32,
}

impl RestoreNotice {
    pub(super) fn new(kind: RestoreNoticeKind, count: u32) -> Self {
        Self { kind, count }
    }
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RestoreReport {
    /// Visible books to be added, excluding books with no chapter records.
    pub added: u32,
    pub duplicates: u32,
    /// Newly added chapters with metadata but no offline text.
    pub unavailable: u32,
    /// Library-wide saved items in the archive, including existing IDs.
    pub quotes: u32,
    pub reviews: u32,
    pub translations: u32,
    pub warnings: Vec<RestoreNotice>,
}

fn read_backup(file: File) -> Result<LegacyBackup, String> {
    let limit = legacy::MAX_FILE_BYTES as u64;
    let info = file.metadata().map_err(|_| "Cannot inspect backup file.")?;
    if !info.is_file() || info.len() > limit {
        return Err("Select a backup file no larger than 128 MiB.".into());
    }
    let mut bytes = Vec::with_capacity(info.len() as usize);
    file.take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "Could not read the selected backup.")?;
    legacy::decode(&bytes)
}

/// Plan against a single snapshot. Applying always replans inside the write transaction.
fn plan(
    conn: &Connection,
    backup: LegacyBackup,
) -> rusqlite::Result<(RestoreReport, Vec<LegacyBook>)> {
    let mut report = RestoreReport {
        added: 0,
        duplicates: 0,
        unavailable: 0,
        quotes: 0,
        reviews: 0,
        translations: 0,
        warnings: backup.warnings,
    };
    let mut additions = Vec::new();
    let has_legacy = table_exists(conn, "legacy_books")?;
    let mut find = if has_legacy {
        Some(conn.prepare(
            "SELECT book_id IS NOT NULL FROM legacy_books WHERE source_id=? AND book_key=?",
        )?)
    } else {
        None
    };
    let mut pending = 0;
    for book in backup.books {
        if let Some(find) = find.as_mut()
            && let Some(on_shelf) = find
                .query_row(params![book.source_id, book.key], |row| {
                    row.get::<_, bool>(0)
                })
                .optional()?
            && (on_shelf || book.chapters.is_empty())
        {
            report.duplicates += 1;
            continue;
        }
        if book.chapters.is_empty() {
            pending += 1;
        } else {
            report.added += 1;
            report.unavailable += book.chapters.iter().filter(|c| c.text.is_none()).count() as u32;
        }
        additions.push(book);
    }
    if pending > 0 {
        report
            .warnings
            .push(RestoreNotice::new(RestoreNoticeKind::PendingBooks, pending));
    }
    Ok((report, additions))
}

pub(super) const INSERT_SOURCE_BOOK: &str =
    "INSERT INTO legacy_books(source_id,book_key,book_id,title,author,
                              description,cover_url,category_names)
             VALUES(?,?,?,?,?,?,?,?)
             ON CONFLICT(source_id,book_key) DO UPDATE SET book_id=excluded.book_id
             WHERE legacy_books.book_id IS NULL";
pub(super) const INSERT_SOURCE_CHAPTER: &str =
    "INSERT INTO legacy_chapters(book_id,ordinal,chapter_key,source_order,chapter_number,
         last_page_read,last_read_ms,progress) VALUES(?,?,?,?,?,?,?,?)";
pub(super) const INSERT_CHAPTER: &str =
    "INSERT INTO chapters(book_id,ordinal,title,body,bookmarked,available,was_read,added_at,visited_at)
         VALUES(?,?,?,?,?,?,?,?,?)";
pub(super) const LINK_COLLECTION: &str =
    "INSERT INTO membership(book_id,category_id) SELECT ?,id FROM categories WHERE name=?
         ON CONFLICT(book_id,category_id) DO NOTHING";
pub(super) const ENSURE_COLLECTION: &str = "INSERT INTO categories(name) SELECT ?1 WHERE NOT EXISTS(SELECT 1 FROM categories WHERE name=?1)";

pub(super) const LEGACY_SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS legacy_books (
    source_id INTEGER NOT NULL,
    book_key TEXT NOT NULL,
    book_id INTEGER UNIQUE REFERENCES books(id) ON DELETE CASCADE,
    title TEXT NOT NULL,
    author TEXT NOT NULL,
    description TEXT NOT NULL,
    cover_url TEXT NOT NULL,
    category_names TEXT NOT NULL,
    PRIMARY KEY(source_id,book_key)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS legacy_chapters (
    book_id INTEGER NOT NULL,
    ordinal INTEGER NOT NULL,
    chapter_key TEXT NOT NULL,
    source_order INTEGER NOT NULL,
    chapter_number REAL,
    last_page_read INTEGER NOT NULL,
    last_read_ms INTEGER NOT NULL,
    progress REAL NOT NULL,
    PRIMARY KEY(book_id,ordinal),
    UNIQUE(book_id,chapter_key),
    FOREIGN KEY(book_id,ordinal) REFERENCES chapters(book_id,ordinal) ON DELETE CASCADE
) WITHOUT ROWID;";

pub(super) fn legacy_digest(source_id: i64, key: &str) -> [u8; 32] {
    // Namespace imported identities separately from content hashes used by local files.
    Sha256::new()
        .chain_update(b"nextreader/ireader/v1\0")
        .chain_update(source_id.to_be_bytes())
        .chain_update(key.as_bytes())
        .finalize()
        .into()
}

fn add_book(txn: &Transaction<'_>, book: &LegacyBook) -> rusqlite::Result<i64> {
    let digest = legacy_digest(book.source_id, &book.key);
    let current = book
        .chapters
        .iter()
        .enumerate()
        .filter(|(_, c)| c.last_read > 0)
        .max_by_key(|(_, c)| c.last_read)
        .map_or_else(
            || book.chapters.iter().position(|c| !c.read).unwrap_or(0),
            |(i, _)| i,
        );
    let chapter = &book.chapters[current];
    txn.execute(
        "INSERT INTO books(digest,title,author,chapter_count,chapter,progress,favorite,last_read)
         VALUES(?,?,?,?,?,?,1,?)",
        params![
            &digest[..],
            book.title,
            book.author,
            book.chapters.len() as i64,
            current as i64,
            chapter.progress,
            chapter.last_read as f64 / 1000.0
        ],
    )?;
    let book_id = txn.last_insert_rowid();
    let mut add = txn.prepare_cached(INSERT_CHAPTER)?;
    let mut source = txn.prepare_cached(INSERT_SOURCE_CHAPTER)?;
    for (ordinal, c) in book.chapters.iter().enumerate() {
        add.execute(params![
            book_id,
            ordinal as i64,
            c.title,
            c.text.as_deref().unwrap_or_default(),
            c.bookmark,
            c.text.is_some(),
            c.read,
            0,
            0
        ])?;
        source.execute(params![
            book_id,
            ordinal as i64,
            c.key,
            c.source_order,
            c.number,
            c.last_page_read,
            c.last_read,
            c.progress
        ])?;
    }
    let mut category = txn.prepare_cached(ENSURE_COLLECTION)?;
    let mut membership = txn.prepare_cached(LINK_COLLECTION)?;
    for name in &book.categories {
        let name = name.trim();
        if name.is_empty() {
            continue;
        }
        category.execute([name])?;
        membership.execute(params![book_id, name])?;
    }
    Ok(book_id)
}

fn apply_backup(conn: &mut Connection, backup: LegacyBackup) -> Result<RestoreReport, String> {
    // The unique identity constraint and writer reservation prevent racing imports from
    // adding the same book twice. DDL belongs to the same transaction as all records.
    let txn = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    let (report, additions) = plan(&txn, backup).map_err(db_error)?;
    if !additions.is_empty() {
        txn.execute_batch(LEGACY_SCHEMA).map_err(db_error)?;
        let mut source = txn.prepare(INSERT_SOURCE_BOOK).map_err(db_error)?;
        for book in additions {
            let id = if book.chapters.is_empty() {
                None
            } else {
                Some(add_book(&txn, &book).map_err(db_error)?)
            };
            let categories =
                serde_json::to_string(&book.categories).map_err(|_| "Cannot encode categories.")?;
            source
                .execute(params![
                    book.source_id,
                    book.key,
                    id,
                    book.title,
                    book.author,
                    book.description,
                    book.cover,
                    categories
                ])
                .map_err(db_error)?;
        }
    }
    txn.commit().map_err(db_error)?;
    Ok(report)
}

pub(super) fn table_exists(conn: &Connection, name: &str) -> rusqlite::Result<bool> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name=?)",
        [name],
        |row| row.get(0),
    )
}

pub(super) fn preview_library(db: &str) -> Result<Connection, String> {
    if Path::new(db)
        .try_exists()
        .map_err(|_| "Cannot inspect library.")?
    {
        Connection::open_with_flags(db, OpenFlags::SQLITE_OPEN_READ_ONLY)
    } else {
        Connection::open_in_memory()
    }
    .map_err(db_error)
}

pub fn restore(db: &str, path: &str, apply: bool) -> Result<RestoreReport, String> {
    let file = File::open(path).map_err(|_| "Could not open the selected backup.")?;
    restore_file(db, file, apply)
}

/// Validate an IReader archive independently of the selected library.
pub fn inspect_file(file: File) -> Result<RestoreReport, String> {
    let empty = Connection::open_in_memory().map_err(db_error)?;
    plan(&empty, read_backup(file)?)
        .map(|(report, _)| report)
        .map_err(db_error)
}

pub fn restore_file(db: &str, file: File, apply: bool) -> Result<RestoreReport, String> {
    let backup = read_backup(file)?;
    if apply {
        return apply_backup(SqliteLibrary::open(db)?.connection(), backup);
    }
    let mut reader = preview_library(db)?;
    let txn = reader.transaction().map_err(db_error)?;
    let (report, _) = plan(&txn, backup).map_err(db_error)?;
    txn.rollback().map_err(db_error)?;
    Ok(report)
}
