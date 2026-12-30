//! Import a verified IReader backup without replacing existing library records.
mod consent;
pub mod job;
mod recovery;
pub(super) use consent::Guard;
pub use recovery::ApprovedRecovery;

use super::legacy::{self, LegacyBackup, LegacyBook};
use super::sqlite::{SqliteLibrary, db_error};
use rusqlite::{
    Connection, OpenFlags, OptionalExtension, Transaction, TransactionBehavior, params,
};
use sha2::{Digest, Sha256};
use std::{fs::File, path::Path};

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
    ProviderLinks,
    SavedMedia,
    ExistingMedia,
    IllustratedResume,
    IllustratedBookmarks,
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

fn read_backup(
    file: File,
    digest: &mut Sha256,
    scratch: Option<&Path>,
) -> Result<legacy::Decoded, String> {
    legacy::decode_file(file, digest, scratch)
}

/// The server must validate the entire archive before taking its preferences
/// lock. The snapshot owns decoded records, never a path that can change.
pub struct PreparedRestore {
    archive: Archive,
    input: [u8; 32],
}

/// A preview ID detects changes. It never grants access or counts as consent.
#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RestorePreview {
    pub report: RestoreReport,
    pub preview_id: String,
}

/// Existing library books and missing chapters eligible for this recovery.
/// The same counts are returned after a successful checked apply.
#[derive(Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LegacyRecoveryReview {
    pub books: u32,
    pub chapters: u32,
    pub preview_id: String,
}

/// One eligible destination in the current library. The slot is an index
/// into this exact archive, never a database ID or a source key.
#[derive(Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LegacyRecoveryBook {
    pub slot: u32,
    pub title: String,
    pub author: String,
    pub chapters: u32,
}

#[derive(Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LegacyRecoveryOptions {
    pub books: u32,
    pub chapters: u32,
    pub preview_id: String,
    /// Older hosts can report totals only. Current hosts always supply a list.
    #[serde(default)]
    pub choices: Option<Vec<LegacyRecoveryBook>>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum PortableRecovery {
    Text,
    Illustrated,
}

// Missing entries in the book and chapter vectors preserve original archive
// positions for consent. Pictures remain keyed by their archive ordinal.
pub(super) enum RecoverySource {
    Legacy(i64),
    Linked(String),
}

pub(super) struct RecoveryBook {
    pub(super) source: RecoverySource,
    pub(super) key: String,
    pub(super) chapters: Vec<Option<RecoveryChapter>>,
    pub(super) images:
        std::collections::BTreeMap<u32, Vec<super::wasm_sources::parts::ChapterImage>>,
}

pub(super) struct RecoveryChapter {
    pub(super) key: String,
    pub(super) text: String,
    pub(super) staged: Option<legacy::StagedText>,
}

/// Own the decoded input across the server's preference migration and lock.
/// Final verification still takes place in the write transaction.
pub struct ApprovedRestore {
    input: PreparedRestore,
    db: String,
    expected: Option<String>,
}

impl ApprovedRestore {
    pub fn apply(self) -> Result<RestoreReport, String> {
        let queue = matches!(&self.input.archive, Archive::Portable(snapshot) if snapshot.restores_downloads());
        let commit = || self.input.commit(&self.db, self.expected.as_deref());
        if !queue {
            return commit();
        }
        super::downloads::coordinated_edit(&self.db, commit).map_err(|error| match error.as_str() {
            "downloads.busy" => "profile.busy".into(),
            "downloads.storage" => "profile.storage".into(),
            _ => error,
        })
    }
}

enum Archive {
    Legacy(legacy::Decoded),
    Portable(Box<super::backup::Snapshot>),
}

pub fn legacy_path(path: &Path) -> bool {
    !path
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("nrb"))
}

/// Public checked operations expose stable codes, never parser diagnostics.
pub fn checked_error(error: String) -> String {
    match error.as_str() {
        "restore.stale"
        | "restore.cancelled"
        | "restore.invalid"
        | "restore.limit"
        | "profile.busy"
        | "profile.unsafe"
        | "profile.storage"
        | "profile.damaged"
        | "transfer.storage"
        | "diagnostics.timeout" => error,
        super::backup::LIMIT => "restore.limit".into(),
        _ if error.starts_with("Could not access the library:") => "profile.storage".into(),
        _ => "restore.invalid".into(),
    }
}

pub fn validate_preview_id(id: &str) -> Result<(), String> {
    if id.len() != 64
        || !id
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
    {
        return Err("restore.invalid".into());
    }
    Ok(())
}

fn inspect_target<T>(
    db: &str,
    plan: impl FnOnce(&Transaction<'_>) -> Result<T, String>,
) -> Result<T, String> {
    let mut reader = preview_library(db)?;
    let txn = reader.transaction().map_err(db_error)?;
    // A missing library is represented by preview_library's empty in-memory
    // connection. Check every on-disk snapshot before reading the merge plan.
    if txn.path() != Some("") {
        super::diagnostics::require_restore(&txn)?;
    }
    let result = plan(&txn)?;
    txn.rollback().map_err(db_error)?;
    Ok(result)
}

impl PreparedRestore {
    pub fn path(path: &Path) -> Result<Self, String> {
        let file = super::ownership::open_guarded(path, std::fs::OpenOptions::new().read(true))
            .map_err(|_| "transfer.storage")?;
        // Mobile pickers supply a private snapshot. Android has no writable
        // process-wide temp directory. Keep scratch in that same private cache.
        let scratch = if cfg!(any(target_os = "android", target_os = "ios")) {
            path.parent()
        } else {
            None
        };
        Self::read_in(file, legacy_path(path), scratch)
    }

    pub fn read(file: File, legacy: bool) -> Result<Self, String> {
        Self::read_in(file, legacy, None)
    }

    fn read_in(file: File, legacy: bool, scratch: Option<&Path>) -> Result<Self, String> {
        let mut digest = Sha256::new().chain_update([u8::from(legacy)]);
        let archive = if legacy {
            Archive::Legacy(read_backup(file, &mut digest, scratch)?)
        } else {
            Archive::Portable(Box::new(super::backup::read_snapshot(file, &mut digest)?))
        };
        Ok(Self {
            archive,
            input: digest.finalize().into(),
        })
    }

    pub fn preview(self, db: &str) -> Result<RestorePreview, String> {
        inspect_target(db, |txn| {
            let preview_id = self.preview_id(txn, db)?;
            let report = self.merge_in(txn, false)?;
            Ok(RestorePreview { report, preview_id })
        })
    }

    /// Check before initializing storage or migrating any old preferences.
    pub fn confirm(self, db: &str, expected: &str) -> Result<ApprovedRestore, String> {
        validate_preview_id(expected)?;
        inspect_target(db, |txn| self.verify(txn, db, expected))?;
        // Stop here before the server takes its preferences migration lock.
        job::check()?;
        Ok(ApprovedRestore {
            input: self,
            db: db.to_owned(),
            expected: Some(expected.to_owned()),
        })
    }

    /// Check the target before an older client's additive restore is allowed
    /// to initialize storage or migrate preferences without a preview ID.
    pub fn replan(self, db: &str) -> Result<ApprovedRestore, String> {
        inspect_target(db, |_| Ok(()))?;
        Ok(ApprovedRestore {
            input: self,
            db: db.to_owned(),
            expected: None,
        })
    }

    fn verify(&self, conn: &Connection, db: &str, expected: &str) -> Result<(), String> {
        if self.preview_id(conn, db)? != expected {
            return Err("restore.stale".into());
        }
        Ok(())
    }

    fn preview_id(&self, conn: &Connection, db: &str) -> Result<String, String> {
        let mut guard = Guard::new(db, &self.input)?;
        match &self.archive {
            Archive::Legacy(_) => guard.catalog(conn)?,
            Archive::Portable(snapshot) => snapshot.bind(conn, &mut guard)?,
        }
        Ok(guard.finish())
    }

    /// Older callers retain additive re-planning without a required preview.
    pub fn merge(self, db: &str, apply: bool) -> Result<RestoreReport, String> {
        if apply {
            return self.replan(db)?.apply();
        }
        inspect_target(db, |txn| self.merge_in(txn, false))
    }

    fn commit(self, db: &str, expected: Option<&str>) -> Result<RestoreReport, String> {
        // Cancellation can arrive after confirmation while waiting for the writer.
        // Opening the library may already create or migrate its schema.
        job::check()?;
        if let Archive::Portable(snapshot) = &self.archive {
            snapshot.migrate_before_merge(db)?;
        }
        let mut library = SqliteLibrary::open(db)?;
        let txn = library
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(db_error)?;
        super::diagnostics::require_restore(&txn)?;
        if let Some(expected) = expected {
            self.verify(&txn, db, expected)?;
        }
        let report = self.merge_in(&txn, true)?;
        job::before_commit()?;
        txn.commit().map_err(db_error)?;
        Ok(report)
    }

    fn merge_in(self, txn: &Transaction<'_>, apply: bool) -> Result<RestoreReport, String> {
        match self.archive {
            Archive::Legacy(input) => merge_legacy(txn, input.backup, apply),
            Archive::Portable(snapshot) => super::backup::merge_snapshot(txn, *snapshot, apply),
        }
    }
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
            report.unavailable += book.chapters.iter().filter(|c| !c.has_text()).count() as u32;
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
                              description,cover_url,category_names,publication_status,last_updated,
                              legacy_genres)
             VALUES(?,?,?,?,?,?,?,?,?,?,?)
             ON CONFLICT(source_id,book_key) DO UPDATE SET book_id=excluded.book_id,
                 publication_status=0,last_updated=0,
                 author=CASE WHEN trim(legacy_books.author,char(9,10,13,32))=''
                             THEN excluded.author ELSE legacy_books.author END,
                 description=CASE WHEN trim(legacy_books.description,char(9,10,13,32))=''
                                  THEN excluded.description ELSE legacy_books.description END,
                 legacy_genres=coalesce(legacy_books.legacy_genres,excluded.legacy_genres)
             WHERE legacy_books.book_id IS NULL AND excluded.book_id IS NOT NULL";
pub(super) const INSERT_SOURCE_CHAPTER: &str =
    "INSERT INTO legacy_chapters(book_id,ordinal,chapter_key,source_order,chapter_number,
         last_page_read,last_read_ms,progress) VALUES(?,?,?,?,?,?,?,?)";
pub(super) const INSERT_CHAPTER: &str =
    "INSERT INTO chapters(book_id,ordinal,title,body,bookmarked,available,was_read,added_at,visited_at,
         imported_upload_ms) VALUES(?,?,?,?,?,?,?,?,?,?)";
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
    publication_status INTEGER NOT NULL DEFAULT 0,
    last_updated REAL NOT NULL DEFAULT 0,
    legacy_genres TEXT,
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
        .chain_update(b"omnira/ireader/v1\0")
        .chain_update(source_id.to_be_bytes())
        .chain_update(key.as_bytes())
        .finalize()
        .into()
}

pub(super) fn valid_publication(status: i64, updated: f64) -> bool {
    (0..=6).contains(&status) && updated.is_finite() && updated >= 0.0
}

// A pending book has no shelf row until chapters arrive. Both backup
// formats promote it here, preferring each known value from the new archive.
pub(super) fn publication_on_promotion(
    conn: &Connection,
    source_id: i64,
    key: &str,
    status: i64,
    last_updated: f64,
) -> rusqlite::Result<(i64, f64)> {
    let pending = conn
        .prepare_cached(
            "SELECT publication_status,last_updated FROM legacy_books
             WHERE source_id=? AND book_key=? AND book_id IS NULL",
        )?
        .query_row(params![source_id, key], |row| {
            Ok((row.get::<_, i64>(0)?, row.get::<_, f64>(1)?))
        })
        .optional()?;
    let Some((old_status, old_updated)) = pending else {
        return Ok((status, last_updated));
    };
    if !valid_publication(old_status, old_updated) {
        return Err(rusqlite::Error::InvalidQuery);
    }
    Ok((
        if status == 0 { old_status } else { status },
        if last_updated == 0.0 {
            old_updated
        } else {
            last_updated
        },
    ))
}

fn add_book(
    txn: &Connection,
    book: &LegacyBook,
    done: &mut u64,
    total: u64,
) -> Result<i64, String> {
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
    let last_read = chapter.last_read as f64 / 1000.0;
    let (status, last_updated) = publication_on_promotion(
        txn,
        book.source_id,
        &book.key,
        book.publication_status,
        book.last_updated,
    )
    .map_err(db_error)?;
    txn.execute(
        "INSERT INTO books(digest,title,author,chapter_count,chapter,progress,favorite,last_read,
                           publication_status,last_updated)
         VALUES(?,?,COALESCE(?,(SELECT author FROM legacy_books
                                 WHERE source_id=? AND book_key=? AND book_id IS NULL),''),
                ?,?,?,1,?,?,?)",
        params![
            &digest[..],
            book.title,
            (!book.author.trim().is_empty()).then_some(book.author.as_str()),
            book.source_id,
            book.key,
            book.chapters.len() as i64,
            current as i64,
            chapter.progress,
            last_read,
            status,
            last_updated
        ],
    )
    .map_err(db_error)?;
    let book_id = txn.last_insert_rowid();
    let mut add = txn.prepare_cached(INSERT_CHAPTER).map_err(db_error)?;
    let mut restore_activity = txn
        .prepare_cached("UPDATE chapters SET added_at=0,visited_at=? WHERE book_id=? AND ordinal=?")
        .map_err(db_error)?;
    let mut source = txn
        .prepare_cached(INSERT_SOURCE_CHAPTER)
        .map_err(db_error)?;
    for (ordinal, c) in book.chapters.iter().enumerate() {
        job::progress(72, 98, *done, total)?;
        *done += 1;
        let body = c.body()?;
        let visited_at = c.last_read as f64 / 1000.0;
        add.execute(params![
            book_id,
            ordinal as i64,
            c.title,
            body.as_ref(),
            c.bookmark,
            c.has_text(),
            c.read,
            c.added_at,
            visited_at,
            c.uploaded_at_ms,
        ])
        .map_err(db_error)?;
        // remember_addition assigns both dates for a new chapter with no fetch date.
        // Keep unknown fetch dates unset and restore this chapter's own visit.
        if c.added_at == 0.0 {
            restore_activity
                .execute(params![visited_at, book_id, ordinal as i64])
                .map_err(db_error)?;
        }
        source
            .execute(params![
                book_id,
                ordinal as i64,
                c.key,
                c.source_order,
                c.number,
                c.last_page_read,
                c.last_read,
                c.progress
            ])
            .map_err(db_error)?;
    }
    let mut category = txn.prepare_cached(ENSURE_COLLECTION).map_err(db_error)?;
    let mut membership = txn.prepare_cached(LINK_COLLECTION).map_err(db_error)?;
    for name in &book.categories {
        let name = name.trim();
        if name.is_empty() {
            continue;
        }
        category.execute([name]).map_err(db_error)?;
        membership
            .execute(params![book_id, name])
            .map_err(db_error)?;
    }
    Ok(book_id)
}

pub(super) fn merge_legacy(
    txn: &Connection,
    backup: LegacyBackup,
    apply: bool,
) -> Result<RestoreReport, String> {
    // DDL and all records share the same writer reservation.
    let (report, additions) = plan(txn, backup).map_err(db_error)?;
    if apply && !additions.is_empty() {
        if report.added != 0 {
            super::tracking::before_book_restore(txn)?;
        }
        txn.execute_batch(LEGACY_SCHEMA).map_err(db_error)?;
        let mut source = txn.prepare(INSERT_SOURCE_BOOK).map_err(db_error)?;
        let total = additions.iter().map(|b| b.chapters.len() as u64).sum();
        let mut done = 0;
        for book in additions {
            job::check()?;
            let (id, status, updated) = if book.chapters.is_empty() {
                (None, book.publication_status, book.last_updated)
            } else {
                (Some(add_book(txn, &book, &mut done, total)?), 0, 0.0)
            };
            let categories =
                serde_json::to_string(&book.categories).map_err(|_| "Cannot encode categories.")?;
            let genres = (!book.genres.is_empty())
                .then(|| serde_json::to_string(&book.genres))
                .transpose()
                .map_err(|_| "import.details")?;
            source
                .execute(params![
                    book.source_id,
                    book.key,
                    id,
                    book.title,
                    book.author,
                    book.description,
                    book.cover,
                    categories,
                    status,
                    updated,
                    genres,
                ])
                .map_err(db_error)?;
        }
    }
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
    let path = Path::new(db);
    if db == ":memory:" || super::ownership::database_files(path)?.is_none() {
        return Connection::open_in_memory().map_err(db_error);
    }
    let reader =
        Connection::open_with_flags(db, OpenFlags::SQLITE_OPEN_READ_ONLY).map_err(db_error)?;
    super::sqlite::schema_version(&reader, false)?;
    Ok(reader)
}

pub fn restore(db: &str, path: &str, apply: bool) -> Result<RestoreReport, String> {
    let file = File::open(path).map_err(|_| "Could not open the selected backup.")?;
    restore_file(db, file, apply)
}

/// Validate an IReader archive independently of the selected library.
pub fn inspect_file(file: File) -> Result<RestoreReport, String> {
    let empty = Connection::open_in_memory().map_err(db_error)?;
    plan(&empty, read_backup(file, &mut Sha256::new(), None)?.backup)
        .map(|(report, _)| report)
        .map_err(db_error)
}

pub fn restore_file(db: &str, file: File, apply: bool) -> Result<RestoreReport, String> {
    PreparedRestore::read(file, true)?.merge(db, apply)
}
