mod removal;
mod startup;
#[cfg(feature = "cli-dev")]
pub(super) use startup::{create as create_fixture, publish as publish_fixture};

use crate::domain::{BookSummary, Chapter, ChapterInfo, LibraryRepository, Manuscript};
use rusqlite::{Connection, OptionalExtension, Row, params};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};

const MAX_IDLE_PER_DB: usize = 8;
const MAX_CACHED_DBS: usize = 8;

type ProfileLease = Option<std::sync::Arc<std::fs::File>>;
type Pool = Mutex<HashMap<PathBuf, Vec<(Connection, ProfileLease)>>>;
static SQLITE_POOL: OnceLock<Pool> = OnceLock::new();
static POOL_REUSES: AtomicU64 = AtomicU64::new(0);

fn pool() -> &'static Pool {
    SQLITE_POOL.get_or_init(|| Mutex::new(HashMap::new()))
}

fn take_idle(path: &Path, key: &Path) -> Option<(Connection, ProfileLease)> {
    // Cold opens already admit the database and all sidecars in startup::profile.
    // Only pay for a separate admission when there is a candidate to reuse.
    let pool = SQLITE_POOL.get()?;
    if pool.lock().ok()?.get(key)?.is_empty() {
        return None;
    }
    // A second name can appear while a connection is idle. Check before
    // removing it, without holding the pool lock across filesystem or SQL I/O.
    let file = super::ownership::database_files(path).ok()??;
    if file.len() == 0 {
        return None;
    }
    pool.lock().ok()?.get_mut(key)?.pop()
}

fn pool_key(path: &str) -> Option<PathBuf> {
    if path.is_empty() || path == ":memory:" || path.starts_with("file::memory:") {
        return None;
    }
    let raw = Path::new(path);
    Some(std::fs::canonicalize(raw).unwrap_or_else(|_| raw.to_path_buf()))
}

pub fn pool_reuse_count() -> u64 {
    POOL_REUSES.load(Ordering::Relaxed)
}

pub fn evict_path(path: &str) {
    let Some(key) = pool_key(path) else {
        return;
    };
    if let Ok(mut guard) = pool().lock() {
        guard.remove(&key);
        guard.remove(Path::new(path));
    }
}

pub(crate) struct SqliteLibrary {
    key: Option<PathBuf>,
    conn: Option<Connection>,
    lease: ProfileLease,
}

impl Drop for SqliteLibrary {
    fn drop(&mut self) {
        let Some(conn) = self.conn.take() else {
            return;
        };
        let Some(key) = self.key.take() else {
            return;
        };
        if !conn.is_autocommit() {
            return;
        }
        if let Ok(mut guard) = pool().lock() {
            if !guard.contains_key(&key)
                && guard.len() >= MAX_CACHED_DBS
                && let Some(evict) = guard.keys().next().cloned()
            {
                guard.remove(&evict);
            }
            let bucket = guard.entry(key).or_default();
            if bucket.len() < MAX_IDLE_PER_DB {
                bucket.push((conn, self.lease.take()));
            }
        }
    }
}

pub(super) fn db_error(error: rusqlite::Error) -> String {
    format!("Could not access the library: {error}")
}

fn pinned_order(row: &Row<'_>) -> rusqlite::Result<Option<u64>> {
    row.get::<_, Option<i64>>(12)?
        .map(|order| {
            u64::try_from(order).map_err(|_| rusqlite::Error::IntegralValueOutOfRange(12, order))
        })
        .transpose()
}

pub(super) fn summary(row: &Row<'_>) -> rusqlite::Result<BookSummary> {
    let (mut book, _) = shelf_values(row)?;
    book.title = row.get(1)?;
    book.author = row.get(2)?;
    book.has_cover = row.get(6)?;
    Ok(book)
}

// A shelf scan borrows both labels directly from the current SQLite row.
// Only displayed summaries need owned copies. Decode the pin rank once.
pub(super) fn shelf_values(row: &Row<'_>) -> rusqlite::Result<(BookSummary, u64)> {
    let rank = pinned_order(row)?.unwrap_or_default();
    let book = BookSummary {
        id: row.get(0)?,
        title: String::new(),
        author: String::new(),
        chapter_count: row.get(3)?,
        chapter: row.get(4)?,
        progress: row.get(5)?,
        has_cover: false,
        favorite: row.get(7)?,
        last_read: row.get(8)?,
        unread: row.get(9)?,
        downloaded: row.get(10)?,
        archived: row.get::<_, Option<bool>>(11)?.unwrap_or_default(),
        pinned: rank > 0,
        shelf: None,
    };
    Ok((book, rank))
}

macro_rules! book_projection {
    (organized $(, $field:literal)*) => {
        book_projection!(
            "o.archived,o.pinned_order FROM books LEFT JOIN book_organization o ON o.book_id=books.id"
            $(, $field)*
        )
    };
    (legacy $(, $field:literal)*) => {
        book_projection!("NULL AS archived,NULL AS pinned_order FROM books" $(, $field)*)
    };
    ($organization:literal) => {
        book_projection!(
            $organization,
            "title,author",
            "(SELECT COUNT(*) FROM chapters WHERE book_id=books.id AND was_read=0)",
            "(SELECT COUNT(*) FROM chapters WHERE book_id=books.id AND available=1)"
        )
    };
    ($organization:literal, $labels:literal, $unread:literal, $downloaded:literal) => {
        book_projection!($organization, $labels, $unread, $downloaded, "cover IS NOT NULL")
    };
    ($organization:literal, $labels:literal, $unread:literal, $downloaded:literal, $cover:literal) => {
        concat!(
            "SELECT id,", $labels, ",chapter_count,chapter,progress,", $cover, ",favorite,last_read,",
            $unread, ",", $downloaded, ",", $organization
        )
    };
}

pub(super) const FIELDS: &str = book_projection!(organized);

const FIELDS_WITH_LEGACY_COVER: &str = book_projection!(
    organized,
    "title,author",
    "(SELECT COUNT(*) FROM chapters WHERE book_id=books.id AND was_read=0)",
    "(SELECT COUNT(*) FROM chapters WHERE book_id=books.id AND available=1)",
    "(cover IS NOT NULL OR EXISTS(SELECT 1 FROM legacy_books lb WHERE lb.book_id=books.id AND (trim(lb.cover_url) LIKE 'https://%' OR trim(lb.cover_url) LIKE 'http://%' OR trim(lb.cover_url) LIKE '//%' OR (trim(lb.cover_url) LIKE '/%' AND (trim(lb.book_key) LIKE 'https://%' OR trim(lb.book_key) LIKE 'http://%')))))"
);

const LEGACY_FIELDS_WITH_LEGACY_COVER: &str = book_projection!(
    legacy,
    "title,author",
    "(SELECT COUNT(*) FROM chapters WHERE book_id=books.id AND was_read=0)",
    "(SELECT COUNT(*) FROM chapters WHERE book_id=books.id AND available=1)",
    "(cover IS NOT NULL OR EXISTS(SELECT 1 FROM legacy_books lb WHERE lb.book_id=books.id AND (trim(lb.cover_url) LIKE 'https://%' OR trim(lb.cover_url) LIKE 'http://%' OR trim(lb.cover_url) LIKE '//%' OR (trim(lb.cover_url) LIKE '/%' AND (trim(lb.book_key) LIKE 'https://%' OR trim(lb.book_key) LIKE 'http://%')))))"
);

/// Read-only libraries may predate v37. Decide once per batch.
pub(super) fn shelf_fields(conn: &Connection) -> Result<&'static str, String> {
    if schema_version(conn, false)? >= 37 {
        Ok(FIELDS)
    } else {
        Ok(book_projection!(legacy))
    }
}

/// Shelf UI queries also treat imported IReader books that have a fetchable
/// remote `legacy_books.cover_url` as having a cover so the cover loader
/// fetches and caches it into `books.cover` on demand.
pub(super) fn shelf_fields_with_legacy(conn: &Connection) -> Result<&'static str, String> {
    let has_legacy = super::restore::table_exists(conn, "legacy_books").unwrap_or(false);
    if !has_legacy {
        return shelf_fields(conn);
    }
    if schema_version(conn, false)? >= 37 {
        Ok(FIELDS_WITH_LEGACY_COVER)
    } else {
        Ok(LEGACY_FIELDS_WITH_LEGACY_COVER)
    }
}

/// The ID scan discards its summaries. Resolve exact badge counts separately
/// when hydrating the visible page, including any off-page resume book.
pub(super) fn shelf_scan_fields(
    conn: &Connection,
    query: &crate::domain::shelf_query::ShelfQuery,
) -> Result<String, String> {
    use crate::domain::shelf_query::{ShelfFilter, ShelfOrder};

    let labels = match (
        query.search.as_deref().is_some_and(|s| !s.is_empty()),
        query.order,
    ) {
        (true, _) => "title,author",
        (_, ShelfOrder::Title) => "title,''",
        (_, ShelfOrder::Author) => "'',author",
        _ => "'',''",
    };
    let smart = query.search.is_none() && query.show_smart;
    let uses = |filter| query.filters.iter().any(|entry| entry.filter == filter);
    let unread = if query.order == ShelfOrder::Unread {
        "(SELECT COUNT(*) FROM chapters WHERE book_id=books.id AND was_read=0)"
    } else if smart || uses(ShelfFilter::InProgress) {
        // ShelfScope only distinguishes none, some and all unread here. Probe
        // chapter_read_flags across the whole catalog, including offline gaps.
        "CASE WHEN NOT EXISTS (SELECT 1 FROM chapters WHERE book_id=books.id AND was_read=0) THEN 0
              WHEN EXISTS (SELECT 1 FROM chapters WHERE book_id=books.id AND was_read=1) THEN 1
              ELSE books.chapter_count END"
    } else if uses(ShelfFilter::Unread) || uses(ShelfFilter::Finished) {
        "EXISTS (SELECT 1 FROM chapters WHERE book_id=books.id AND was_read=0)"
    } else {
        "0"
    };
    let downloaded = if smart || uses(ShelfFilter::Downloaded) {
        "EXISTS (SELECT 1 FROM chapters WHERE book_id=books.id AND available=1)"
    } else {
        "0"
    };
    Ok(if schema_version(conn, false)? >= 37 {
        format!(
            book_projection!(organized, "{}", "{}", "{}", "0"),
            labels, unread, downloaded
        )
    } else {
        format!(
            book_projection!(legacy, "{}", "{}", "{}", "0"),
            labels, unread, downloaded
        )
    })
}

pub(super) fn by_digest(conn: &Connection, digest: &[u8]) -> rusqlite::Result<BookSummary> {
    conn.query_row(&format!("{FIELDS} WHERE digest=?"), [digest], summary)
}

// Bound both fields before SQLite copies them. Old local imports can exceed
// the smaller file-format limits but never the expanded manuscript budget.
const CHAPTER: &str =
    "SELECT title,body FROM chapters WHERE book_id=?1 AND ordinal=?2 AND available=1
     AND octet_length(title) + octet_length(body) <= ?3";

pub(super) fn chapter_in(conn: &Connection, id: u32, index: u32) -> Result<Chapter, String> {
    conn.prepare_cached(CHAPTER)
        .map_err(db_error)?
        .query_row(
            [id, index, crate::domain::MAX_EXPANDED_BOOK_BYTES as u32],
            |r| {
                Ok(Chapter {
                    title: r.get(0)?,
                    text: r.get(1)?,
                })
            },
        )
        .map_err(db_error)
}

#[test]
fn chapter_query_counts_heading_and_body_bytes_including_embedded_zeroes() {
    let db = Connection::open_in_memory().expect("library");
    db.execute_batch(
        "CREATE TABLE chapters(book_id,ordinal,title,body,available);
         INSERT INTO chapters VALUES(1,2,'海','a'||char(0)||'b',1);",
    )
    .expect("test chapter");
    let mut query = db.prepare(CHAPTER).expect("reader query");
    assert!(!query.exists([1, 2, 5]).expect("one byte over"));
    assert!(query.exists([1, 2, 6]).expect("exactly at limit"));
    let chapter = chapter_in(&db, 1, 2).expect("unmodified");
    assert_eq!(chapter.title, "海");
    assert_eq!(chapter.text, "a\0b");
}

/// Keep both legacy and checked saves on the same history and sync triggers.
pub(super) fn write_position(
    conn: &Connection,
    id: u32,
    index: u32,
    progress: f64,
) -> rusqlite::Result<usize> {
    update_position(conn, id, index, progress, false)
}

/// The caller has just validated the live plan and link in this transaction.
/// Reading a remote page is history, never evidence of an offline download.
pub(super) fn write_illustrated_position(
    tx: &rusqlite::Transaction<'_>,
    id: u32,
    index: u32,
    progress: f64,
) -> rusqlite::Result<usize> {
    let changed = update_position(tx, id, index, progress, true)?;
    if changed == 1 {
        remember_online_page(tx, id, index)?;
    }
    Ok(changed)
}

// The ordinary remember_visit trigger deliberately requires downloaded text.
// An actual rendered image, or its exact checkpoint adopted while linking,
// proves a read without changing the chapter's offline availability.
pub(super) fn remember_online_page(conn: &Connection, id: u32, index: u32) -> rusqlite::Result<()> {
    conn.prepare_cached(
        "UPDATE chapters SET (visited_at,was_read)=(
             SELECT last_read,was_read OR progress>=1 FROM books WHERE id=?1 AND chapter=?2)
         WHERE book_id=?1 AND ordinal=?2 AND available=0",
    )?
    .execute(params![id, index])?;
    Ok(())
}

fn update_position(
    conn: &Connection,
    id: u32,
    index: u32,
    progress: f64,
    viewed_page: bool,
) -> rusqlite::Result<usize> {
    // A rapid A -> B -> A within one SQLite tick must not revive the first
    // position revision. Order ties by a microsecond, without carrying forward
    // a future timestamp from a different clock or restored library.
    conn.prepare_cached(
        "UPDATE books SET chapter=?1, progress=?2,
         last_read=CASE
             WHEN last_read BETWEEN unixepoch('subsec') AND unixepoch('subsec') + 0.001
             THEN last_read + 0.000001
             ELSE unixepoch('subsec') END
         WHERE id=?3 AND EXISTS(
           SELECT 1 FROM chapters WHERE book_id=books.id AND ordinal=?1 AND (available=1 OR ?4))",
    )?
    .execute(params![index, progress, id, viewed_page])
}

pub const SCHEMA_VERSION: u32 = 57;

// A recovery database can have a lower version while retaining later objects.
// Run the original DDL on ordinary upgrades. On a collision, require the entire
// retained group (including indexes and triggers) to match the original SQL.
// A partial or differently shaped group must still roll back the transaction.
fn install_group(conn: &Connection, schema: &str) -> Result<(), String> {
    let Err(failure) = conn.execute_batch(schema) else {
        return Ok(());
    };
    let mut matched = conn
        .prepare(
            "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE replace(sql,char(13),'') IN (?1,?2))",
        )
        .map_err(db_error)?;
    // These static migration blocks put each CREATE on its own line. Keep
    // trigger bodies intact, including their internal semicolons.
    let statements = schema
        .lines()
        .filter(|line| !line.trim_start().starts_with("--"))
        .collect::<Vec<_>>()
        .join("\n");
    let Some(body) = statements.trim().strip_prefix("CREATE ") else {
        return Err(db_error(failure));
    };
    for definition in body.split("\nCREATE ") {
        let sql = format!("CREATE {}", definition.trim_end().trim_end_matches(';'));
        // A recovery rename of chapters away and back quotes its name
        // in dependent foreign keys and indexes. Keep all other SQL exact.
        let quoted = sql
            .replace("REFERENCES chapters(", "REFERENCES \"chapters\"(")
            .replace("ON chapters(", "ON \"chapters\"(");
        if !matched
            .query_row([sql, quoted], |row| row.get::<_, bool>(0))
            .map_err(db_error)?
        {
            return Err(db_error(failure));
        }
    }
    Ok(())
}

// Recovery copies may retain the entire v57 shelf even with a pre-v55 stamp.
// Match SQLite's ALTER TABLE spelling and check every object in that case.
fn upgrade_saved_activity(conn: &Connection, current: u32) -> Result<(), String> {
    use super::wasm_sources::saved::shelf::SCHEMA;
    const COLUMN: &str = "part_digest TEXT CHECK(part_digest IS NULL OR (episode IS NOT NULL AND length(part_digest)=64))";
    let retained: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_table_info('saved_media_activity') WHERE name='part_digest')",
            [],
            |row| row.get(0),
        )
        .map_err(db_error)?;
    if retained {
        let upgraded = SCHEMA.replacen(
            "next_title TEXT,",
            &format!("next_title TEXT, {COLUMN},"),
            1,
        );
        return install_group(conn, &upgraded);
    }
    if current < 55 {
        install_group(conn, SCHEMA)?;
    }
    // Old position keys include a segment and rendition kind. Preserve the
    // checkpoint without assigning it to a guessed catalog row.
    conn.execute_batch(&format!(
        "ALTER TABLE saved_media_activity ADD COLUMN {COLUMN};"
    ))
    .map_err(db_error)
}

fn upgrade_publication(conn: &Connection) -> Result<(), String> {
    // Older recovery fixtures can retain columns from a later schema.
    // Only the canonical, empty defaults are compatible with an upgrade.
    for table in ["books", "migration_undo", "legacy_books"] {
        if table == "legacy_books"
            && !super::restore::table_exists(conn, table).map_err(db_error)?
        {
            continue;
        }
        for (column, kind) in [("publication_status", "INTEGER"), ("last_updated", "REAL")] {
            let present = conn
                .query_row(
                    "SELECT EXISTS(SELECT 1 FROM pragma_table_info(?1) WHERE name=?2
                    AND upper(type)=?3 AND [notnull]=1 AND dflt_value='0')",
                    params![table, column, kind],
                    |row| row.get::<_, bool>(0),
                )
                .map_err(db_error)?;
            if !present {
                conn.execute_batch(&format!(
                    "ALTER TABLE {table} ADD COLUMN {column} {kind} NOT NULL DEFAULT 0;"
                ))
                .map_err(db_error)?;
            }
        }
    }
    Ok(())
}

pub(super) fn schema_version(conn: &Connection, allow_initial_schema: bool) -> Result<u32, String> {
    let version: u32 = conn
        .query_row("PRAGMA user_version", [], |row| row.get(0))
        .map_err(db_error)?;
    if version == 0 && !allow_initial_schema {
        return Err("profile.damaged".into());
    }
    if version > SCHEMA_VERSION {
        return Err("This library requires a newer version of Omnira.".into());
    }
    Ok(version)
}

// Two first-time openers can both hold a read lock when switching to WAL.
// SQLite can report a failed lock upgrade before its normal busy timeout.
fn enable_wal(conn: &Connection) -> rusqlite::Result<()> {
    use rusqlite::ErrorCode::{DatabaseBusy, DatabaseLocked};
    use std::time::{Duration, Instant};

    let start = Instant::now();
    for delay in [5, 10, 20, 40, 80, 160] {
        match conn.execute_batch("PRAGMA journal_mode=WAL;") {
            Err(error)
                if matches!(
                    error.sqlite_error_code(),
                    Some(DatabaseBusy | DatabaseLocked)
                ) && start.elapsed() < Duration::from_millis(500) =>
            {
                std::thread::sleep(Duration::from_millis(delay));
            }
            result => return result,
        }
    }
    conn.execute_batch("PRAGMA journal_mode=WAL;")
}

impl SqliteLibrary {
    pub fn open(path: &str) -> Result<Self, String> {
        Self::acquire(path, true)
    }

    pub(super) fn open_existing(path: &str) -> Result<Self, String> {
        Self::acquire(path, false)
    }

    fn acquire(path: &str, allow_create: bool) -> Result<Self, String> {
        let key = pool_key(path);
        if !allow_create && key.is_none() {
            return Err("profile.storage".into());
        }
        if let Some(ref lookup) = key
            && let Some((conn, lease)) = take_idle(Path::new(path), lookup)
            && conn.is_autocommit()
            && conn
                .query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
                .is_ok_and(|v| v == SCHEMA_VERSION)
        {
            POOL_REUSES.fetch_add(1, Ordering::Relaxed);
            return Ok(Self {
                key,
                conn: Some(conn),
                lease,
            });
        }

        let lease = super::ownership::database(path)?;
        // A recovery copy can have any name. Every on-disk database needs
        // the same no-clobber publication as the named application profile,
        // even when a separate process lease is not required.
        let in_memory = key.is_none();
        let mut conn = if !in_memory {
            startup::profile(path, allow_create)?
        } else {
            Connection::open(path).map_err(db_error)?
        };
        if allow_create {
            Self::configure(&mut conn, path, in_memory)?;
        } else {
            // Delayed operations require the current schema. Check it once
            // after connection setup and never enter the migration path.
            Self::connection_options(&conn)?;
            if schema_version(&conn, false)? != SCHEMA_VERSION {
                return Err("profile.storage".into());
            }
        }
        // Recompute canonical key now that the file exists on disk.
        let key = pool_key(path);
        Ok(Self {
            key,
            conn: Some(conn),
            lease,
        })
    }

    fn connection_options(conn: &Connection) -> Result<(), String> {
        conn.busy_timeout(std::time::Duration::from_secs(5))
            .map_err(db_error)?;
        conn.execute_batch(
            "PRAGMA foreign_keys=ON;\
             PRAGMA synchronous=NORMAL;\
             PRAGMA temp_store=MEMORY;\
             PRAGMA cache_size=-8192;\
             PRAGMA journal_size_limit=16777216;",
        )
        .map_err(db_error)
    }

    fn configure(
        conn: &mut Connection,
        path: &str,
        allow_initial_schema: bool,
    ) -> Result<(), String> {
        Self::connection_options(conn)?;
        let version = schema_version(conn, allow_initial_schema)?;
        if version < SCHEMA_VERSION {
            if version == 0 {
                enable_wal(conn).map_err(db_error)?;
            }
            let txn = conn
                .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
                .map_err(db_error)?;
            let current = schema_version(&txn, allow_initial_schema)?;
            if current == 0 {
                txn.execute_batch(include_str!("library.sql"))
                    .map_err(db_error)?;
            }
            if current < 2 {
                txn.execute_batch(include_str!("categories.sql"))
                    .map_err(db_error)?;
            }
            if current < 3 {
                txn.execute_batch(include_str!("activity.sql"))
                    .map_err(db_error)?;
            }
            if current < 4 {
                txn.execute_batch(include_str!("linked.sql"))
                    .map_err(db_error)?;
            }
            if current < 5 {
                txn.execute_batch(include_str!("annotations.sql"))
                    .map_err(db_error)?;
            }
            if current < 6 {
                txn.execute_batch(include_str!("migration.sql"))
                    .map_err(db_error)?;
            }
            if current < 7 {
                txn.execute_batch(include_str!("statistics/schema.sql"))
                    .map_err(db_error)?;
            }
            if current < 8 {
                txn.execute_batch(include_str!("shelf.sql"))
                    .map_err(db_error)?;
            }
            if current < 9 {
                txn.execute_batch(include_str!("kv.sql"))
                    .map_err(db_error)?;
            }
            if current < 10 {
                txn.execute_batch(include_str!("credentials.sql"))
                    .map_err(db_error)?;
            }
            if current < 11 {
                txn.execute_batch(include_str!("preference_imports.sql"))
                    .map_err(db_error)?;
            }
            if current < 12 {
                txn.execute_batch(include_str!("offline_chapters.sql"))
                    .map_err(db_error)?;
            }
            if current < 13 {
                txn.execute_batch(include_str!("translations.sql"))
                    .map_err(db_error)?;
                if current == 0 {
                    super::translations::protect_new_library(&txn, path)?;
                }
            }
            if current < 14 {
                txn.execute_batch(include_str!("feature_imports.sql"))
                    .map_err(db_error)?;
                txn.execute_batch(include_str!("reviews.sql"))
                    .map_err(db_error)?;
                super::feature_preferences::upgrade(&txn, super::reviews::FEATURE_KEY)?;
                txn.pragma_update(None, "user_version", 14)
                    .map_err(db_error)?;
            }
            if current < 15 {
                txn.execute_batch(include_str!("quotes.sql"))
                    .map_err(db_error)?;
                super::feature_preferences::upgrade(&txn, super::quotes::FEATURE_KEY)?;
                txn.pragma_update(None, "user_version", 15)
                    .map_err(db_error)?;
            }
            if current < 16 {
                txn.execute_batch(include_str!("category_rules.sql"))
                    .map_err(db_error)?;
                super::feature_preferences::upgrade(&txn, super::category_rules::FEATURE_KEY)?;
                txn.pragma_update(None, "user_version", 16)
                    .map_err(db_error)?;
            }
            if current < 17 {
                txn.execute_batch(include_str!("reading_rules.sql"))
                    .map_err(db_error)?;
                super::feature_preferences::upgrade(&txn, super::reading_rules::FEATURE_KEY)?;
                txn.pragma_update(None, "user_version", 17)
                    .map_err(db_error)?;
            }
            if current < 18 {
                txn.execute_batch(include_str!("downloads.sql"))
                    .map_err(db_error)?;
                super::feature_preferences::upgrade(&txn, super::downloads::FEATURE_KEY)?;
                txn.pragma_update(None, "user_version", 18)
                    .map_err(db_error)?;
            }
            if current < 19 {
                txn.execute_batch(include_str!("credentials/device.sql"))
                    .map_err(db_error)?;
                txn.execute_batch(include_str!("cloud_sync.sql"))
                    .map_err(db_error)?;
                super::feature_preferences::upgrade(&txn, super::cloud_sync::FEATURE_KEY)?;
                txn.pragma_update(None, "user_version", 19)
                    .map_err(db_error)?;
            }
            if current < 20 {
                txn.execute_batch(include_str!("translation_service/schema.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 20)
                    .map_err(db_error)?;
            }
            if current < 21 {
                txn.execute_batch(include_str!("speech_profiles.sql"))
                    .map_err(db_error)?;
                for key in [
                    super::speech_profiles::PROFILES,
                    super::speech_profiles::ACTIVE,
                ] {
                    super::feature_preferences::upgrade(&txn, key)?;
                }
                txn.pragma_update(None, "user_version", 21)
                    .map_err(db_error)?;
            }
            if current < 22 {
                txn.execute_batch(include_str!("sync_config.sql"))
                    .map_err(db_error)?;
                super::feature_preferences::upgrade(&txn, super::sync_config::FEATURE_KEY)?;
                txn.pragma_update(None, "user_version", 22)
                    .map_err(db_error)?;
            }
            if current < 23 {
                txn.execute_batch(include_str!("tracking/schema.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 23)
                    .map_err(db_error)?;
            }
            if current < 24 {
                // Older recovery fixtures may already contain the column.
                // A conflicting shape must fail the transaction, not be reset.
                let present: bool = txn
                    .query_row(
                        "SELECT EXISTS(SELECT 1 FROM pragma_table_info('download_pending')
                         WHERE name='repair_token' AND lower(type)='text' AND [notnull]=0 AND dflt_value IS NULL)",
                        [],
                        |row| row.get(0),
                    )
                    .map_err(db_error)?;
                if present {
                    let foreign: bool = txn.query_row(
                        "SELECT EXISTS(SELECT 1 FROM download_pending WHERE repair_token IS NOT NULL)",
                        [], |row| row.get(0),
                    ).map_err(db_error)?;
                    if foreign {
                        return Err("profile.damaged".into());
                    }
                } else {
                    txn.execute_batch(include_str!("downloads/repair_column.sql"))
                        .map_err(db_error)?;
                }
                // Recovery fixtures can retain the real trigger. A different trigger
                // with the same name must not suppress the replacement checkpoint.
                let schema = include_str!("downloads/repair_checkpoint.sql");
                let expected = schema.trim().trim_end_matches(';');
                let installed: bool = txn
                    .query_row(
                        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='trigger'
                         AND name='download_repair_replaced' AND tbl_name='chapters'
                         AND replace(sql,char(13),'')=?1)",
                        [expected.replace('\r', "")],
                        |row| row.get(0),
                    )
                    .map_err(db_error)?;
                if !installed {
                    txn.execute_batch(schema).map_err(db_error)?;
                }
                txn.pragma_update(None, "user_version", 24)
                    .map_err(db_error)?;
            }
            if current < 25 {
                // Recovery fixtures may retain the table when restoring an older
                // schema. A conflicting shape must fail without discarding history.
                let schema = include_str!("statistics/pending.sql");
                let present: bool = txn
                    .query_row(
                        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table'
                     AND name='reading_pending_chapters' AND replace(sql,char(13),'')=?1)",
                        [schema.trim().trim_end_matches(';').replace('\r', "")],
                        |row| row.get(0),
                    )
                    .map_err(db_error)?;
                if !present {
                    txn.execute_batch(schema).map_err(db_error)?;
                }
                txn.execute_batch(
                    "CREATE INDEX IF NOT EXISTS pending_chapters_by_book
                    ON reading_pending_chapters(book_id,identity);",
                )
                .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 25)
                    .map_err(db_error)?;
            }
            if current < 26 {
                super::chapter_images::upgrade(&txn)?;
                txn.pragma_update(None, "user_version", 26)
                    .map_err(db_error)?;
            }
            if current < 27 {
                upgrade_publication(&txn)?;
                txn.pragma_update(None, "user_version", 27)
                    .map_err(db_error)?;
            }
            if current < 28 {
                for table in ["linked_chapters", "migration_undo_chapters"] {
                    let present = txn
                        .query_row(
                            "SELECT EXISTS(SELECT 1 FROM pragma_table_info(?1)
                         WHERE name='uploaded_at_ms' AND upper(type)='INTEGER'
                         AND [notnull]=0 AND dflt_value IS NULL)",
                            [table],
                            |row| row.get::<_, bool>(0),
                        )
                        .map_err(db_error)?;
                    if !present {
                        txn.execute_batch(&format!(
                            "ALTER TABLE {table} ADD COLUMN uploaded_at_ms INTEGER;"
                        ))
                        .map_err(db_error)?;
                    }
                }
                txn.pragma_update(None, "user_version", 28)
                    .map_err(db_error)?;
            }
            if current < 29 {
                // Older profiles restrict provider names with a CHECK constraint.
                let tuned = txn.query_row(
                    "SELECT EXISTS(SELECT 1 FROM pragma_table_info('reading_server') WHERE name='tuning')",
                    [],
                    |row| row.get::<_, bool>(0),
                ).map_err(db_error)?;
                if !tuned {
                    txn.execute_batch("ALTER TABLE reading_server RENAME TO reading_server_v28;")
                        .map_err(db_error)?;
                    txn.execute_batch(include_str!("reading_rules.sql"))
                        .map_err(db_error)?;
                    txn.execute_batch(
                        "INSERT INTO reading_server(singleton,endpoint,source,target,provider,model,prompt)
                         SELECT singleton,endpoint,source,target,provider,model,prompt FROM reading_server_v28;
                         DROP TABLE reading_server_v28;",
                    ).map_err(db_error)?;
                }
                super::statistics::upgrade_local_hour(&txn)?;
                #[cfg(test)]
                const DEFAULT_PACING_MS: &str = "2000";
                #[cfg(not(test))]
                const DEFAULT_PACING_MS: &str = "250";
                txn.execute_batch(&format!(
                    "CREATE TABLE IF NOT EXISTS download_pacing (
                        singleton INTEGER PRIMARY KEY CHECK(singleton=1),
                        delay_ms INTEGER NOT NULL CHECK(delay_ms BETWEEN 0 AND 10000),
                        completed_ms INTEGER NOT NULL DEFAULT 0
                    );
                    INSERT OR IGNORE INTO download_pacing(singleton, delay_ms) VALUES(1,{DEFAULT_PACING_MS});",
                ))
                .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 29)
                    .map_err(db_error)?;
            }
            if current < 30 {
                super::similar_titles::upgrade(&txn)?;
                txn.pragma_update(None, "user_version", 30)
                    .map_err(db_error)?;
            }
            if current < 31 {
                // A saved address is a local shortcut, never an authorization.
                txn.execute_batch(
                    "CREATE TABLE IF NOT EXISTS peer_addresses(
                    address TEXT PRIMARY KEY CHECK(length(address) BETWEEN 7 AND 15)
                ) WITHOUT ROWID;",
                )
                .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 31)
                    .map_err(db_error)?;
            }
            if current < 32 {
                if current >= 29 {
                    txn.execute_batch("ALTER TABLE reading_server RENAME TO reading_server_v31;")
                        .map_err(db_error)?;
                    txn.execute_batch(include_str!("reading_rules.sql"))
                        .map_err(db_error)?;
                    txn.execute_batch(
                        "INSERT INTO reading_server(singleton,endpoint,source,target,provider,model,prompt,tuning)
                         SELECT singleton,endpoint,source,target,provider,model,prompt,tuning FROM reading_server_v31;
                         DROP TABLE reading_server_v31;"
                    ).map_err(db_error)?;
                }
                txn.pragma_update(None, "user_version", 32)
                    .map_err(db_error)?;
            }
            if current < 33 {
                if current >= 15 {
                    txn.execute_batch(
                        "ALTER TABLE saved_quotes RENAME TO saved_quotes_v32;
                        DROP INDEX IF EXISTS quotes_recent;",
                    )
                    .map_err(db_error)?;
                    txn.execute_batch(include_str!("quotes.sql"))
                        .map_err(db_error)?;
                    txn.execute_batch(
                        "INSERT INTO saved_quotes(id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms)
                         SELECT id,text,book_title,author,chapter_title,style,created_at_ms,updated_at_ms
                         FROM saved_quotes_v32;
                         DROP TABLE saved_quotes_v32;"
                    ).map_err(db_error)?;
                }
                txn.pragma_update(None, "user_version", 33)
                    .map_err(db_error)?;
            }
            if current < 34 {
                txn.execute_batch(include_str!("cloud_sync/personal.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 34)
                    .map_err(db_error)?;
            }
            if current < 35 {
                txn.execute_batch(include_str!("downloads/worker/scheduled/periodic.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 35)
                    .map_err(db_error)?;
            }
            if current < 36 {
                txn.execute_batch(include_str!("default_category.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 36)
                    .map_err(db_error)?;
            }
            if current < 37 {
                txn.execute_batch(include_str!("book_organization.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 37)
                    .map_err(db_error)?;
            }
            if current < 38 {
                txn.execute_batch(include_str!("category_rules/recovery.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 38)
                    .map_err(db_error)?;
            }
            if current < 39 {
                txn.execute_batch(include_str!("category_rules/order.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 39)
                    .map_err(db_error)?;
            }
            if current < 40 {
                txn.execute_batch(include_str!("translation_service/saved_models.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 40)
                    .map_err(db_error)?;
            }
            if current < 41 {
                txn.execute_batch(include_str!("translation_service/attribution.sql"))
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 41)
                    .map_err(db_error)?;
            }
            if current < 42 {
                install_group(&txn, include_str!("migration/provider_links.sql"))?;
                txn.pragma_update(None, "user_version", 42)
                    .map_err(db_error)?;
            }
            if current < 43 {
                txn.execute_batch(super::update_policy::SCHEMA)
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 43)
                    .map_err(db_error)?;
            }
            if current < 44 {
                install_group(&txn, super::linked::updates::SCHEMA)?;
                txn.pragma_update(None, "user_version", 44)
                    .map_err(db_error)?;
            }
            if current < 45 {
                install_group(&txn, super::wasm_sources::illustrated::progress::SCHEMA)?;
                txn.pragma_update(None, "user_version", 45)
                    .map_err(db_error)?;
            }
            if current < 46 {
                install_group(&txn, super::video_playback::progress::SCHEMA)?;
                txn.pragma_update(None, "user_version", 46)
                    .map_err(db_error)?;
            }
            if current < 47 {
                install_group(&txn, super::wasm_sources::saved::SCHEMA)?;
                install_group(
                    &txn,
                    super::wasm_sources::illustrated::progress::MEDIA_SCHEMA,
                )?;
                txn.pragma_update(None, "user_version", 47)
                    .map_err(db_error)?;
            }
            if current < 48 {
                txn.execute_batch(super::chapter_images::LAYOUT_SCHEMA)
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 48)
                    .map_err(db_error)?;
            }
            if current < 49 {
                txn.execute_batch(super::local::details::SCHEMA)
                    .map_err(db_error)?;
                txn.pragma_update(None, "user_version", 49)
                    .map_err(db_error)?;
            }
            if current < 50 {
                let added = txn
                    .query_row(
                        "SELECT EXISTS(SELECT 1 FROM pragma_table_info('translation_model_choices')
                     WHERE name='context_tokens')",
                        [],
                        |row| row.get::<_, bool>(0),
                    )
                    .map_err(db_error)?;
                if !added {
                    txn.execute_batch(include_str!("translation_service/saved_limits.sql"))
                        .map_err(db_error)?;
                }
                txn.pragma_update(None, "user_version", 50)
                    .map_err(db_error)?;
            }
            if current < 51 {
                // A local feed dismissal should never rewrite a chapter body or its
                // fetch time. A later addition at the same ordinal remains visible.
                install_group(
                    &txn,
                    "CREATE TABLE dismissed_updates (
                        book_id INTEGER NOT NULL,
                        ordinal INTEGER NOT NULL,
                        added_at REAL NOT NULL,
                        PRIMARY KEY(book_id, ordinal),
                        FOREIGN KEY(book_id, ordinal)
                            REFERENCES chapters(book_id, ordinal) ON DELETE CASCADE
                    ) WITHOUT ROWID;",
                )?;
                txn.pragma_update(None, "user_version", 51)
                    .map_err(db_error)?;
            }
            if current < 52 {
                // The global feed is ordered by time first. Shelf and activity
                // summaries need the newest addition for one book at a time.
                install_group(
                    &txn,
                    "CREATE INDEX chapter_additions_by_book
                     ON chapters(book_id, added_at DESC);",
                )?;
                txn.pragma_update(None, "user_version", 52)
                    .map_err(db_error)?;
            }
            if current < 53 {
                // Older profiles have no recorded upload time for a legacy
                // chapter. Leave it unknown even when a fetch time exists.
                for (table, field, kind) in [
                    ("chapters", "imported_upload_ms", "INTEGER"),
                    ("legacy_books", "legacy_genres", "TEXT"),
                ] {
                    if table == "legacy_books"
                        && !super::restore::table_exists(&txn, table).map_err(db_error)?
                    {
                        continue;
                    }
                    let exists = txn
                        .query_row(
                            "SELECT EXISTS(SELECT 1 FROM pragma_table_info(?1)
                         WHERE name=?2 AND upper(type)=?3 AND [notnull]=0 AND dflt_value IS NULL)",
                            params![table, field, kind],
                            |row| row.get::<_, bool>(0),
                        )
                        .map_err(db_error)?;
                    if !exists {
                        txn.execute_batch(&format!(
                            "ALTER TABLE {table} ADD COLUMN {field} {kind};"
                        ))
                        .map_err(db_error)?;
                    }
                }
                txn.pragma_update(None, "user_version", 53)
                    .map_err(db_error)?;
            }
            if current < 54 {
                // Device-only evidence of a shared mark. No profile contents
                // or remote keys are reinterpreted during the upgrade.
                install_group(
                    &txn,
                    "CREATE TABLE personal_bookmark_base(
                         singleton INTEGER PRIMARY KEY CHECK(singleton=1)
                             REFERENCES personal_sync(singleton) ON DELETE CASCADE,
                         scope BLOB NOT NULL CHECK(length(scope)=32),
                         marks BLOB NOT NULL CHECK(length(marks)<=320000 AND length(marks)%32=0),
                         conflicts INTEGER NOT NULL CHECK(conflicts BETWEEN 0 AND 10000)
                     );\n\
                     CREATE TRIGGER personal_bookmark_reset
                     AFTER UPDATE OF provider,url,public_key,shared_scope,drive_scope,dav_url,dav_session
                     ON personal_sync BEGIN
                         DELETE FROM personal_bookmark_base;
                     END;",
                )?;
                txn.pragma_update(None, "user_version", 54)
                    .map_err(db_error)?;
            }
            if current < 57 {
                upgrade_saved_activity(&txn, current)?;
            }
            if current < 56 {
                // Old episode digests carry neither an identity nor a visit time.
                install_group(&txn, super::wasm_sources::saved::visits::SCHEMA)?;
                txn.pragma_update(None, "user_version", 56)
                    .map_err(db_error)?;
            }
            if current < 57 {
                txn.pragma_update(None, "user_version", 57)
                    .map_err(db_error)?;
            }
            txn.commit().map_err(db_error)?;
        }
        Ok(())
    }

    fn conn(&self) -> &Connection {
        self.conn.as_ref().expect("active sqlite connection")
    }

    pub(crate) fn connection(&mut self) -> &mut Connection {
        self.conn.as_mut().expect("active sqlite connection")
    }
}

pub(super) fn check_export(conn: &Connection, id: u32) -> Result<(), String> {
    // The existing manuscript format cannot preserve mixed chapter pages.
    if conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM chapter_image_sets WHERE book_id=?1)
                 OR EXISTS(SELECT 1 FROM chapter_images WHERE book_id=?1)",
            [id],
            |r| r.get::<_, bool>(0),
        )
        .map_err(db_error)?
    {
        return Err("export.chapterImages".into());
    }
    export_budget(conn, id).map(|_| ())
}

/// An absent chapter row is just as incomplete as an offline placeholder.
/// A book can only be exported if its stored count and ordinal range agree.
fn export_budget(conn: &Connection, id: u32) -> Result<(u32, u32), String> {
    use super::{cover::MAX_COVER, epub};
    // Check the export budget in this read snapshot before materializing
    // chapter bodies or artwork. SQLite can count bytes from row headers.
    let (missing, fits, chapters, remaining) = conn
        .query_row(
            "SELECT count(c.ordinal)<>b.chapter_count
                    OR min(c.ordinal)<>0 OR max(c.ordinal)<>(b.chapter_count-1)
                    OR min(typeof(c.ordinal)='integer')=0
                    OR min(c.available)<>1 OR max(c.available)<>1,
                    count(c.ordinal) BETWEEN 1 AND ?2
                    AND max(octet_length(c.title))<=?3
                    AND max(octet_length(c.body))<=?4
                    AND sum(octet_length(c.title)+octet_length(c.body))<=?5
                    AND octet_length(b.title)+octet_length(b.author)<=?6
                    AND coalesce(octet_length(b.cover),0)<=?7,
                    count(c.ordinal),
                    max(0, ?5-coalesce(sum(octet_length(c.title)+octet_length(c.body)),0)
                          -octet_length(b.title)-octet_length(b.author))
                 FROM books b LEFT JOIN chapters c ON c.book_id=b.id
                 WHERE b.id=?1 GROUP BY b.id",
            params![
                id,
                epub::MAX_CHAPTERS as i64,
                epub::MAX_HEADING as i64,
                epub::MAX_CHAPTER as i64,
                epub::MAX_EXPANDED as i64,
                crate::domain::collection_page::MAX_BOOK_METADATA_BYTES as i64,
                MAX_COVER as i64
            ],
            |r| {
                Ok((
                    r.get::<_, bool>(0)?,
                    r.get::<_, bool>(1)?,
                    r.get(2)?,
                    r.get(3)?,
                ))
            },
        )
        .map_err(|error| match error {
            rusqlite::Error::QueryReturnedNoRows => "No such book.".to_owned(),
            other => db_error(other),
        })?;
    if missing {
        return Err("Cannot export a book with unavailable chapters.".into());
    }
    if !fits {
        return Err(epub::EXPORT_LIMIT.into());
    }
    Ok((chapters, remaining))
}

/// Return only illustrated ordinals in spine order. Charge every occurrence,
/// including repeated PNGs and alt text, before reading any image payload.
pub(super) fn check_epub(conn: &Connection, id: u32) -> Result<Vec<u32>, String> {
    use super::{
        collection_page::{STORAGE, storage},
        epub,
        wasm_sources::parts::MAX_IMAGES,
    };
    let (chapters, remaining) = export_budget(conn, id)?;
    // Read-only previews of a pre-image library must not migrate the file.
    if schema_version(conn, false)? < 26 {
        let retained = conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM sqlite_schema
                    WHERE name IN ('chapter_image_sets','chapter_images'))",
                [],
                |r| r.get::<_, bool>(0),
            )
            .map_err(storage)?;
        if !retained {
            return Ok(Vec::new());
        }
    }
    let slots = epub::picture_slots(chapters as usize);
    let mut ordinals = Vec::new();
    let mut expected = 0usize;
    let mut query = conn
        .prepare(
            "SELECT ordinal,image_count FROM chapter_image_sets
             WHERE book_id=? ORDER BY ordinal LIMIT ?",
        )
        .map_err(storage)?;
    let mut rows = query.query(params![id, chapters + 1]).map_err(storage)?;
    while let Some(row) = rows.next().map_err(storage)? {
        let index: u32 = row.get(0).map_err(storage)?;
        let count: u32 = row.get(1).map_err(storage)?;
        if index >= chapters || !(1..=MAX_IMAGES as u32).contains(&count) {
            return Err(STORAGE.into());
        }
        expected += count as usize;
        if expected > slots {
            return Err(epub::EXPORT_LIMIT.into());
        }
        ordinals.push(index);
    }
    let (actual, exceeds) = conn
        .query_row(
            "SELECT count(*),coalesce(sum(size),0)>?3 FROM (
                SELECT octet_length(png)+coalesce(octet_length(alt),0) AS size
                FROM chapter_images WHERE book_id=?1 LIMIT ?2
             )",
            params![id, expected as u32 + 1, remaining],
            |r| Ok((r.get::<_, u32>(0)?, r.get::<_, bool>(1)?)),
        )
        .map_err(storage)?;
    if actual as usize != expected {
        return Err(STORAGE.into());
    }
    if exceeds {
        return Err(epub::EXPORT_LIMIT.into());
    }
    Ok(ordinals)
}

impl SqliteLibrary {
    pub(super) fn insert_with_images(
        &mut self,
        (digest, legacy): (&[u8], Option<&[u8; 32]>),
        book: &Manuscript,
        images: &[(u32, Vec<super::wasm_sources::parts::ChapterImage>)],
        rtl: bool,
        details: Option<&crate::domain::ImportedBookDetails>,
        checkpoint: impl Fn() -> Result<(), String>,
    ) -> Result<BookSummary, String> {
        checkpoint()?;
        let txn = self.connection().transaction().map_err(db_error)?;
        // Resolve prior EPUB identities inside the insert so concurrent
        // imports cannot both observe an empty library before taking a write lock.
        let created = txn
            .execute(
                "INSERT INTO books(digest,title,author,chapter_count,cover)
             SELECT ?1,?2,?3,?4,?5 WHERE ?6 IS NULL OR
               NOT EXISTS (SELECT 1 FROM books WHERE digest=?6)
             ON CONFLICT(digest) DO NOTHING",
                params![
                    digest,
                    book.title,
                    book.author,
                    book.chapters.len() as i64,
                    book.cover,
                    legacy.map(|value| &value[..]),
                ],
            )
            .map_err(db_error)?;
        if created == 1 {
            let id = txn.last_insert_rowid();
            super::category_rules::file_on_add(&txn, id)?;
            let mut add = txn
                .prepare("INSERT INTO chapters(book_id,ordinal,title,body) VALUES(?,?,?,?)")
                .map_err(db_error)?;
            for (index, chapter) in book.chapters.iter().enumerate() {
                if index % 64 == 0 {
                    checkpoint()?;
                }
                add.execute(params![id, index as i64, chapter.title, chapter.text])
                    .map_err(db_error)?;
            }
            // A duplicate retains its exact local pages and reading state.
            for (index, pages) in images {
                checkpoint()?;
                let chapter = book
                    .chapters
                    .get(*index as usize)
                    .ok_or("import.chapterImages")?;
                super::chapter_images::save(
                    &txn,
                    u32::try_from(id).map_err(|_| super::collection_page::STORAGE)?,
                    *index,
                    &chapter.text,
                    pages,
                )?;
            }
            if let Some(details) = details {
                let key = u32::try_from(id).map_err(|_| super::collection_page::STORAGE)?;
                super::local::details::insert(&txn, key, details)?;
            }
            if rtl && !images.is_empty() {
                super::chapter_images::initial_rtl_layout(&txn, id)?;
            }
        }
        let result = match (by_digest(&txn, digest), legacy) {
            (Err(rusqlite::Error::QueryReturnedNoRows), Some(previous)) if created == 0 => {
                by_digest(&txn, previous)
            }
            (current, _) => current,
        }
        .map_err(db_error)?;
        checkpoint()?;
        txn.commit().map_err(db_error)?;
        Ok(result)
    }

    pub(crate) fn heading_at(&self, id: u32, index: u32) -> Result<Option<ChapterInfo>, String> {
        with_heading(self.conn(), id, index, |row| Ok(row.into_info()))
    }
}

// Keep the projection in one place without formatting SQL for every lookup.
macro_rules! heading_sql {
    ($title:literal, $selection:literal) => {
        concat!(
            "SELECT ordinal,",
            $title,
            ",bookmarked,was_read,available,NULLIF(added_at,0.0),
             CASE WHEN chapter_url IS NULL THEN imported_upload_ms ELSE uploaded_at_ms END
             FROM chapters LEFT JOIN linked_chapters USING(book_id,ordinal) ",
            $selection
        )
    };
}

/// Seek only the requested ordinal, even when the catalog has a gap.
pub(super) fn with_heading<T>(
    conn: &Connection,
    id: u32,
    index: u32,
    take: impl FnOnce(ChapterHeading<'_>) -> Result<T, String>,
) -> Result<Option<T>, String> {
    use super::collection_page::{STORAGE, storage};
    use crate::domain::collection_page::MAX_HEADING_BYTES;

    let mut query = conn
        .prepare_cached(heading_sql!(
            "CASE WHEN octet_length(title)<=?3 THEN title END",
            "WHERE book_id=?1 AND ordinal=?2"
        ))
        .map_err(storage)?;
    let mut rows = query
        .query([id, index, MAX_HEADING_BYTES as u32])
        .map_err(storage)?;
    let Some(row) = rows.next().map_err(storage)? else {
        return Ok(None);
    };
    let item = chapter_heading(row).map_err(storage)?;
    if item.added_at.is_some_and(|date| !date.is_finite()) {
        return Err(STORAGE.into());
    }
    take(item).map(Some)
}

pub(super) fn contents_query(
    conn: &Connection,
    flags_only: bool,
) -> rusqlite::Result<rusqlite::CachedStatement<'_>> {
    // Guard the heading in SQLite, before copying any untrusted string.
    conn.prepare_cached(if flags_only {
        "SELECT ordinal,CASE WHEN octet_length(title)<=?4 THEN title END,
         bookmarked,was_read,available,NULL,NULL FROM chapters
         WHERE book_id=?1 AND ordinal>=?2 ORDER BY ordinal LIMIT ?3"
    } else {
        heading_sql!(
            "CASE WHEN octet_length(title)<=?4 THEN title END",
            "WHERE book_id=?1 AND ordinal>=?2 ORDER BY ordinal LIMIT ?3"
        )
    })
}

/// Keep headings borrowed until the caller decides to return this row.
pub(super) struct ChapterHeading<'a> {
    pub title: &'a str,
    pub bookmarked: bool,
    pub was_read: bool,
    pub available: bool,
    pub added_at: Option<f64>,
    pub uploaded_at_ms: Option<i64>,
}

impl ChapterHeading<'_> {
    pub(super) fn into_info(self) -> ChapterInfo {
        ChapterInfo {
            title: self.title.to_owned(),
            bookmarked: self.bookmarked,
            was_read: self.was_read,
            available: self.available,
            added_at: self.added_at,
            uploaded_at_ms: self.uploaded_at_ms,
        }
    }
}

pub(super) fn chapter_heading<'a>(row: &'a Row<'_>) -> rusqlite::Result<ChapterHeading<'a>> {
    Ok(ChapterHeading {
        title: row.get_ref(1)?.as_str()?,
        bookmarked: row.get(2)?,
        was_read: row.get(3)?,
        available: row.get(4)?,
        added_at: row.get(5)?,
        uploaded_at_ms: row.get(6)?,
    })
}

impl LibraryRepository for SqliteLibrary {
    fn insert(&mut self, digest: &[u8], book: &Manuscript) -> Result<BookSummary, String> {
        self.insert_with_images((digest, None), book, &[], false, None, || Ok(()))
    }

    fn list(&self) -> Result<Vec<BookSummary>, String> {
        let mut query = self
            .conn()
            .prepare(&format!(
                "{} ORDER BY last_read DESC,id DESC",
                shelf_fields(self.conn())?
            ))
            .map_err(db_error)?;
        query
            .query_map([], summary)
            .map_err(db_error)?
            .collect::<Result<_, _>>()
            .map_err(db_error)
    }
    fn chapter(&self, id: u32, index: u32) -> Result<Chapter, String> {
        chapter_in(self.conn(), id, index)
    }
    fn position(&self, id: u32, index: u32, progress: f64) -> Result<(), String> {
        let changed = write_position(self.conn(), id, index, progress).map_err(db_error)?;
        if changed == 0 {
            return Err("No such book or chapter.".into());
        }
        Ok(())
    }
    fn contents(&self, id: u32) -> Result<Vec<ChapterInfo>, String> {
        let mut stmt = self
            .conn()
            .prepare_cached(heading_sql!("title", "WHERE book_id=? ORDER BY ordinal"))
            .map_err(db_error)?;
        stmt.query_map([id], |row| Ok(chapter_heading(row)?.into_info()))
            .map_err(db_error)?
            .collect::<Result<_, _>>()
            .map_err(db_error)
    }

    fn set_favorite(&self, id: u32, value: bool) -> Result<(), String> {
        changed(
            self.conn()
                .execute("UPDATE books SET favorite=? WHERE id=?", params![value, id]),
        )
    }

    fn bookmark(&self, id: u32, index: u32, value: bool) -> Result<(), String> {
        set_flags(self.conn(), id, index, None, Some(value))
    }

    fn cover(&self, id: u32) -> Result<Option<Vec<u8>>, String> {
        let mut stmt = self
            .conn()
            .prepare_cached("SELECT cover FROM books WHERE id=?")
            .map_err(db_error)?;
        let local: Option<Vec<u8>> = stmt.query_row([id], |r| r.get(0)).map_err(db_error)?;
        if local.is_some() {
            return Ok(local);
        }
        if !super::restore::table_exists(self.conn(), "legacy_books").unwrap_or(false) {
            return Ok(None);
        }
        let legacy: Option<(String, String)> = self
            .conn()
            .query_row(
                "SELECT cover_url,book_key FROM legacy_books WHERE book_id=? LIMIT 1",
                [id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()
            .map_err(db_error)?;
        let Some((cover_url, book_key)) = legacy else {
            return Ok(None);
        };
        let Some(bytes) = super::cover::fetch_legacy_cover(&cover_url, Some(&book_key)) else {
            return Ok(None);
        };
        let _ = self.conn().execute(
            "UPDATE books SET cover=? WHERE id=? AND cover IS NULL",
            params![&bytes, id],
        );
        Ok(Some(bytes))
    }

    fn remove(&self, id: u32) -> Result<(), String> {
        changed(self.conn().execute("DELETE FROM books WHERE id=?", [id]))
    }

    fn manuscript(&mut self, id: u32) -> Result<Manuscript, String> {
        let txn = self.connection().transaction().map_err(db_error)?;
        check_export(&txn, id)?;
        let book = manuscript_in(&txn, id)?;
        txn.commit().map_err(db_error)?;
        Ok(book)
    }
}

/// The caller checks the appropriate export budget in this read snapshot.
pub(super) fn manuscript_in(conn: &Connection, id: u32) -> Result<Manuscript, String> {
    let (title, author, cover) = conn
        .query_row(
            "SELECT title,author,cover FROM books WHERE id=?",
            [id],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .map_err(db_error)?;
    let chapters = conn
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
    Ok(Manuscript {
        title,
        author,
        cover,
        chapters,
    })
}

pub(super) fn set_flags(
    conn: &Connection,
    id: u32,
    index: u32,
    read: Option<bool>,
    bookmarked: Option<bool>,
) -> Result<(), String> {
    let mut update = conn
        .prepare_cached(
            "UPDATE chapters SET was_read=coalesce(?,was_read),bookmarked=coalesce(?,bookmarked)
         WHERE book_id=? AND ordinal=?",
        )
        .map_err(db_error)?;
    changed(update.execute(params![read, bookmarked, id, index]))
}

pub(super) fn changed(result: rusqlite::Result<usize>) -> Result<(), String> {
    if result.map_err(db_error)? == 1 {
        Ok(())
    } else {
        Err("No matching book or chapter.".into())
    }
}
