//! Disposable public page previews. The caller owns authorization and supplies
//! only hashed keys, a sanitized partial index and an already bounded raster.
use crate::data::{cover::MAX_RASTER_BYTES, ownership};
use nextreader_source_host::repository::releases::hex;
use rusqlite::{Connection, OpenFlags, OptionalExtension, TransactionBehavior, params};
use sha2::{Digest, Sha256};
use std::{
    path::Path,
    sync::{
        Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

const FILE: &str = "illustrated-pages-v1.sqlite3";
const MAX_INDEX: usize = 1024 * 1024;
const MAX_BYTES: i64 = 64 * 1024 * 1024;
const MAX_PAGES: i64 = 512;
const MAX_FILE: u64 = 80 * 1024 * 1024;
const INDEX: &[u8] = &[];
type Key = [u8; 32];

// Serialize publication and explicit invalidation, never network or decoding.
static WRITER: Mutex<()> = Mutex::new(());

// An empty page key is reserved for the chapter index. Keep LRU updates
// on small rows so a cache hit never rewrites the raster.
const SCHEMA: &str = "
    PRAGMA page_size=4096;
    BEGIN;
    PRAGMA application_id=0x4f495047;
    PRAGMA user_version=1;
    CREATE TABLE entries(
        id INTEGER PRIMARY KEY,
        scope BLOB NOT NULL CHECK(length(scope)=32),
        chapter BLOB NOT NULL CHECK(length(chapter)=32),
        page BLOB NOT NULL CHECK(length(page) IN (0,32)),
        digest BLOB NOT NULL CHECK(length(digest)=32),
        size INTEGER NOT NULL CHECK(size>=0),
        used INTEGER NOT NULL CHECK((used=0 AND length(page)=0) OR
                                    (used>0 AND length(page)=32)),
        UNIQUE(scope,chapter,page)
    ) STRICT;
    CREATE INDEX recency ON entries(used,size);
    CREATE TABLE payloads(
        id INTEGER PRIMARY KEY REFERENCES entries(id) ON DELETE CASCADE,
        body BLOB NOT NULL
    ) STRICT;
    COMMIT;";

fn active(cancelled: &AtomicBool) -> Option<()> {
    (!cancelled.load(Ordering::Acquire)).then_some(())
}

fn connect(path: &Path) -> Option<Connection> {
    let db = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE
            | OpenFlags::SQLITE_OPEN_NO_MUTEX
            | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )
    .ok()?;
    db.busy_timeout(Duration::from_millis(80)).ok()?;
    db.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON; PRAGMA cache_size=-512;")
        .ok()?;
    Some(db)
}

fn open(dir: &str, create: Option<&AtomicBool>) -> Option<Connection> {
    let path = Path::new(dir).join(FILE);
    let root = path.parent()?;
    let meta = root.symlink_metadata().ok()?;
    if !meta.is_dir() || ownership::link(&meta) {
        return None;
    }
    #[cfg(unix)]
    let path = ownership::anchored_entry(&path).ok()?;
    let mut file = ownership::database_files(&path).ok()?;
    if file.is_none() {
        // Publish only a complete, empty cache. Never initialize an existing
        // file or open the destination with CREATE, even on a first-open race.
        let flag = create?;
        active(flag)?;
        let stage = tempfile::NamedTempFile::new_in(path.parent()?)
            .ok()?
            .into_temp_path();
        let db = connect(&stage)?;
        active(flag)?;
        db.execute_batch(SCHEMA).ok()?;
        db.close().ok()?;
        active(flag)?;
        stage.persist_noclobber(&path).ok()?;
        file = ownership::database_files(&path).ok()?;
    }
    if !(1..=MAX_FILE).contains(&file?.len()) {
        return None;
    }
    if let Some(flag) = create {
        active(flag)?;
    }
    let db = connect(&path)?;
    let pragma = |name| {
        db.pragma_query_value(None, name, |row| row.get::<_, i64>(0))
            .ok()
    };
    if pragma("application_id")? != 0x4f495047
        || pragma("user_version")? != 1
        || pragma("page_size")? != 4096
    {
        return None;
    }
    // Physical headroom for the new page and index before LRU eviction.
    db.execute_batch("PRAGMA secure_delete=ON; PRAGMA max_page_count=20480;")
        .ok()?;
    Some(db)
}

fn digest(scope: &Key, chapter: &Key, page: &[u8], data: &[u8]) -> Key {
    Sha256::new()
        .chain_update(b"illustrated-page-v1")
        .chain_update(scope)
        .chain_update(chapter)
        .chain_update([u8::from(!page.is_empty())])
        .chain_update(page)
        .chain_update(data)
        .finalize()
        .into()
}

pub(super) fn load_index(dir: &str, scope: &str, chapter: &str) -> Option<Vec<u8>> {
    lookup(dir, scope, chapter, INDEX)
}

pub(super) fn read(dir: &str, scope: &str, chapter: &str, page: &str) -> Option<Vec<u8>> {
    lookup(dir, scope, chapter, &hex::<32>(page)?)
}

fn lookup(dir: &str, scope: &str, chapter: &str, page: &[u8]) -> Option<Vec<u8>> {
    let scope = hex::<32>(scope)?;
    let chapter = hex::<32>(chapter)?;
    let limit = if page.is_empty() {
        MAX_INDEX
    } else {
        MAX_RASTER_BYTES
    };
    let db = open(dir, None)?;
    // SQLite can test the byte length of a blob without loading its contents.
    let (id, hash, body): (i64, Vec<u8>, Vec<u8>) = db
        .query_row(
            "SELECT e.id,e.digest,p.body FROM entries e JOIN payloads p ON p.id=e.id
             WHERE e.scope=?1 AND e.chapter=?2 AND e.page=?3
               AND e.size BETWEEN (CASE WHEN ?3=x'' THEN 0 ELSE 1 END) AND ?4
               AND typeof(e.digest)='blob' AND length(e.digest)=32
               AND typeof(p.body)='blob' AND length(p.body)=e.size",
            params![scope.as_slice(), chapter.as_slice(), page, limit as i64],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
        )
        .ok()?;
    if hash.as_slice() != digest(&scope, &chapter, page, &body).as_slice() {
        return None;
    }
    if !page.is_empty() {
        // A replacement or purge while hashing must not touch a reused row.
        let _guard = WRITER.lock().ok()?;
        let touched = db
            .execute(
                "UPDATE entries SET used=(SELECT MAX(used)+1 FROM entries)
                 WHERE id=?1 AND digest=?2",
                params![id, hash],
            )
            .ok()?;
        if touched != 1 {
            return None;
        }
    }
    Some(body)
}

// Account for the index once, removing it only with its last cached page.
fn trim(db: &Connection, cancelled: &AtomicBool) -> Option<()> {
    let (mut count, mut total): (i64, i64) = db
        .query_row(
            "SELECT COUNT(*) FILTER (WHERE used>0), SUM(size) FROM entries",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )
        .ok()?;
    if count > MAX_PAGES + 1 {
        return None;
    }
    while count > MAX_PAGES || total > MAX_BYTES {
        active(cancelled)?;
        let (scope, chapter, size): (Vec<u8>, Vec<u8>, i64) = db
            .query_row(
                "DELETE FROM entries WHERE id=(
                    SELECT id FROM entries WHERE used>0 ORDER BY used LIMIT 1
                 ) RETURNING scope,chapter,size",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .ok()?;
        active(cancelled)?;
        let extra: Option<i64> = db
            .query_row(
                "DELETE FROM entries WHERE scope=?1 AND chapter=?2 AND page=x''
                 AND NOT EXISTS(SELECT 1 FROM entries WHERE scope=?1 AND chapter=?2 AND used>0)
                 RETURNING size",
                params![scope, chapter],
                |row| row.get(0),
            )
            .optional()
            .ok()?;
        count -= 1;
        total -= size + extra.unwrap_or_default();
    }
    Some(())
}

pub(super) fn save(
    dir: &str,
    scope: &str,
    chapter: &str,
    page: &str,
    index: &[u8],
    bytes: &[u8],
    cancelled: &AtomicBool,
) {
    if cancelled.load(Ordering::Acquire)
        || index.len() > MAX_INDEX
        || bytes.is_empty()
        || bytes.len() > MAX_RASTER_BYTES
    {
        return;
    }
    let (Some(scope), Some(chapter), Some(page)) =
        (hex::<32>(scope), hex::<32>(chapter), hex::<32>(page))
    else {
        return;
    };
    // Hash outside the transaction and borrow both buffers throughout.
    let records = [(INDEX, index), (page.as_slice(), bytes)]
        .map(|(key, body)| (key, body, digest(&scope, &chapter, key, body)));
    let _ = publish(dir, &scope, &chapter, records, cancelled);
}

fn publish(
    dir: &str,
    scope: &Key,
    chapter: &Key,
    records: [(&[u8], &[u8], Key); 2],
    cancelled: &AtomicBool,
) -> Option<()> {
    let _guard = WRITER.lock().ok()?;
    active(cancelled)?;
    let mut db = open(dir, Some(cancelled))?;
    active(cancelled)?;
    let tx = db
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .ok()?;
    for (key, body, hash) in records {
        active(cancelled)?;
        tx.execute(
            "INSERT OR REPLACE INTO entries(scope,chapter,page,digest,size,used)
             VALUES(?1,?2,?3,?4,?5,CASE WHEN ?3=x'' THEN 0 ELSE
                (SELECT COALESCE(MAX(used),0)+1 FROM entries) END)",
            params![
                scope.as_slice(),
                chapter.as_slice(),
                key,
                hash.as_slice(),
                body.len() as i64
            ],
        )
        .ok()?;
        active(cancelled)?;
        tx.execute(
            "INSERT INTO payloads(id,body) VALUES(?1,?2)",
            params![tx.last_insert_rowid(), body],
        )
        .ok()?;
    }
    active(cancelled)?;
    trim(&tx, cancelled)?;
    active(cancelled)?;
    tx.commit().ok()
}

pub(super) fn purge(dir: &str, scope: Option<&str>) {
    let key = match scope {
        Some(raw) => {
            let Some(key) = hex::<32>(raw) else { return };
            Some(key)
        }
        None => None,
    };
    let Ok(_guard) = WRITER.lock() else { return };
    let Some(db) = open(dir, None) else {
        return;
    };
    if let Some(key) = key {
        let _ = db.execute("DELETE FROM entries WHERE scope=?1", [key.as_slice()]);
    } else {
        let _ = db.execute("DELETE FROM entries", []);
    }
}
