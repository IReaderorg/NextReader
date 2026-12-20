//! One-time import of the original native and Windows-server JSON files.
//! Traverse only the expected two directory levels. A run examines at most
//! 100,000 entries and reads at most 512 MiB of translation files, each no
//! larger than 2 MiB plus 16 KiB of JSON metadata. Cleanup rechecks the exact
//! bytes after commit. Corrupt, unrelated, stale and redirected files stay put.
use super::{MAX_ORIGINAL_BYTES, TranslationRecord, db_error, source_hash};
use crate::domain::translations::MAX_TEXT_BYTES;
use rusqlite::{Connection, params};
use sha2::{Digest, Sha256};
use std::{
    fs::{self, Metadata, OpenOptions},
    io::{ErrorKind, Read},
    path::Path,
};

const MAX_BYTES: u64 = (MAX_TEXT_BYTES + 16 * 1024) as u64;
const TOTAL_BYTES: u64 = 512 * 1024 * 1024;
const MAX_ENTRIES: usize = 100_000;
const IO_ERROR: &str = "Cannot read old translations. Check access and retry.";
const LIMIT: &str = "The old translations folder exceeds the migration limit.";

fn regular(meta: &Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
        if meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return false;
        }
    }
    !meta.is_symlink()
}

fn metadata(path: &Path) -> Result<Option<Metadata>, String> {
    match path.symlink_metadata() {
        Ok(meta) if regular(&meta) => Ok(Some(meta)),
        Ok(_) => Ok(None),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(None),
        Err(_) => Err(IO_ERROR.into()),
    }
}

fn directory(path: &Path) -> Result<bool, String> {
    Ok(metadata(path)?.is_some_and(|meta| meta.is_dir()))
}

fn read_file(path: &Path, budget: &mut u64) -> Result<Option<Vec<u8>>, String> {
    let Some(info) = metadata(path)? else {
        return Ok(None);
    };
    if !info.is_file() || info.len() > MAX_BYTES {
        return Ok(None);
    }
    if info.len() > *budget {
        return Err(LIMIT.into());
    }
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x00200000;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    let file = options.open(path).map_err(|_| IO_ERROR)?;
    let opened = file.metadata().map_err(|_| IO_ERROR)?;
    if !regular(&opened) || !opened.is_file() {
        return Ok(None);
    }
    let mut raw = Vec::with_capacity(info.len() as usize);
    file.take(MAX_BYTES.min(*budget) + 1)
        .read_to_end(&mut raw)
        .map_err(|_| IO_ERROR)?;
    *budget = budget.checked_sub(raw.len() as u64).ok_or(LIMIT)?;
    if raw.len() as u64 != info.len() {
        return Err(IO_ERROR.into());
    }
    Ok(Some(raw))
}

fn number(value: &str) -> Option<u32> {
    let parsed = value.parse::<u32>().ok()?;
    (parsed.to_string() == value).then_some(parsed)
}

struct Imported {
    book: u32,
    index: u32,
    digest: [u8; 32],
}

impl Imported {
    fn cleanup(self, root: &Path, budget: &mut u64) -> Result<(), String> {
        let dir = root.join(self.book.to_string());
        if directory(root)? && directory(&dir)? {
            let path = dir.join(format!("{}.json", self.index));
            if let Some(bytes) = read_file(&path, budget)?
                && <[u8; 32]>::from(Sha256::digest(&bytes)) == self.digest
                && directory(root)?
                && directory(&dir)?
                && metadata(&path)?.is_some_and(|m| m.is_file())
            {
                fs::remove_file(path).map_err(|_| IO_ERROR)?;
            }
        }
        Ok(())
    }
}

fn stage(conn: &Connection, mut entry: TranslationRecord) -> Result<bool, String> {
    // A stale numeric ID by itself cannot establish chapter identity. Check
    // fingerprints when possible and require a matching title otherwise.
    let mut stmt = conn
        .prepare_cached(
            "SELECT title,available,CASE WHEN available=1 AND octet_length(body)<=?4 THEN body END
         FROM chapters WHERE book_id=?1 AND ordinal=?2 AND NOT EXISTS(
             SELECT 1 FROM saved_translations WHERE book_id=?1 AND ordinal=?2 AND updated_at_ms>=?3
         )",
        )
        .map_err(db_error)?;
    let mut rows = stmt
        .query(params![
            entry.book_id,
            entry.chapter_index,
            entry.updated_at_ms,
            MAX_ORIGINAL_BYTES as u32
        ])
        .map_err(db_error)?;
    let Some(row) = rows.next().map_err(db_error)? else {
        return Ok(false);
    };
    let title_matches =
        row.get_ref(0).map_err(db_error)?.as_str().ok() == Some(entry.title.as_str());
    if row.get::<_, bool>(1).map_err(db_error)? {
        let Ok(source) = row.get_ref(2).map_err(db_error)?.as_str() else {
            return Ok(false);
        };
        if entry.known_hash() {
            if !entry.matches(source) {
                return Ok(false);
            }
        } else if !title_matches {
            return Ok(false);
        } else if entry.source_hash.is_empty() {
            entry.source_hash = source_hash(source);
        }
    } else if !title_matches {
        return Ok(false);
    }
    conn.prepare_cached(
        "INSERT INTO temp.pending_translations(book_id,ordinal,title,source_lang,target_lang,source_hash,text,updated_at_ms,char_count)
         VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)"
    ).map_err(db_error)?.execute(params![entry.book_id,entry.chapter_index,entry.title,entry.source_lang,
        entry.target_lang,entry.source_hash,entry.text,entry.updated_at_ms,entry.char_count()]).map_err(db_error)?;
    Ok(true)
}

fn collect(conn: &Connection, root: &Path) -> Result<Vec<Imported>, String> {
    let mut imported = Vec::new();
    let mut remaining = MAX_ENTRIES;
    let mut budget = TOTAL_BYTES;
    for book_dir in fs::read_dir(root).map_err(|_| IO_ERROR)? {
        remaining = remaining.checked_sub(1).ok_or(LIMIT)?;
        let book_dir = book_dir.map_err(|_| IO_ERROR)?;
        let Some(book) = book_dir.file_name().to_str().and_then(number) else {
            continue;
        };
        if book == 0 || !directory(&book_dir.path())? {
            continue;
        }
        for file in fs::read_dir(book_dir.path()).map_err(|_| IO_ERROR)? {
            remaining = remaining.checked_sub(1).ok_or(LIMIT)?;
            let file = file.map_err(|_| IO_ERROR)?;
            let Some(index) = file
                .file_name()
                .to_str()
                .and_then(|name| name.strip_suffix(".json"))
                .and_then(number)
            else {
                continue;
            };
            let Some(bytes) = read_file(&file.path(), &mut budget)? else {
                continue;
            };
            let Ok(entry) = serde_json::from_slice::<TranslationRecord>(&bytes) else {
                continue;
            };
            if entry.book_id == book
                && entry.chapter_index == index
                && entry.validate().is_ok()
                && stage(conn, entry)?
            {
                imported.push(Imported {
                    book,
                    index,
                    digest: Sha256::digest(&bytes).into(),
                });
            }
        }
    }
    Ok(imported)
}

fn completed(conn: &Connection) -> Result<bool, String> {
    conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM translation_import)",
        [],
        |row| row.get(0),
    )
    .map_err(db_error)
}

fn mark_completed(conn: &Connection) -> Result<(), String> {
    let written = conn
        .execute("INSERT INTO translation_import(singleton) VALUES(1)", [])
        .map_err(db_error)?;
    if written != 1 {
        return Err("Could not mark translation import as complete.".into());
    }
    Ok(())
}

/// A freshly created library has no matching books. If a directory already
/// exists, its IDs belong to another database and may soon be reused here.
pub(in crate::data) fn protect_new_library(conn: &Connection, db: &str) -> Result<(), String> {
    if db.is_empty() || db == ":memory:" || db.starts_with("file::memory:") {
        return Ok(());
    }
    let root = Path::new(db).with_file_name("translations");
    if !matches!(root.symlink_metadata(), Err(error) if error.kind() == ErrorKind::NotFound) {
        mark_completed(conn)?;
    }
    Ok(())
}

fn run(conn: &mut Connection, root: &Path) -> Result<Vec<Imported>, String> {
    // Stage one file at a time in a private SQLite temp table. A deferred
    // transaction holds a stable read snapshot without taking the main writer
    // lock until the final insert. A concurrent change aborts the upgrade
    // instead of associating a translation with a changed chapter.
    let tx = conn.transaction().map_err(db_error)?;
    if completed(&tx)? {
        return Ok(Vec::new());
    }
    tx.execute_batch(
        "CREATE TEMP TABLE pending_translations AS SELECT * FROM saved_translations WHERE 0;",
    )
    .map_err(db_error)?;
    let imported = collect(&tx, root)?;
    let written = tx.execute(
        "INSERT INTO saved_translations SELECT * FROM temp.pending_translations WHERE true
            ON CONFLICT(book_id,ordinal) DO UPDATE SET
                title=excluded.title, source_lang=excluded.source_lang, target_lang=excluded.target_lang,
                source_hash=excluded.source_hash,text=excluded.text,
                updated_at_ms=excluded.updated_at_ms,char_count=excluded.char_count
            WHERE excluded.updated_at_ms>saved_translations.updated_at_ms",
        [],
    ).map_err(db_error)?;
    if written != imported.len() {
        return Err("Translation import was incomplete. Original files were retained.".into());
    }
    mark_completed(&tx)?;
    tx.execute_batch("DROP TABLE temp.pending_translations;")
        .map_err(db_error)?;
    tx.commit().map_err(db_error)?;
    Ok(imported)
}

pub(in crate::data) fn migrate(conn: &mut Connection, db: &str) -> Result<(), String> {
    if completed(conn)? || db == ":memory:" || db.is_empty() {
        return Ok(());
    }
    let root = Path::new(db).with_file_name("translations");
    if !directory(&root)? {
        return Ok(());
    }
    let files = match run(conn, &root) {
        Ok(files) => files,
        Err(_) if completed(conn)? => return Ok(()),
        Err(error) => return Err(error),
    };
    // A locked or concurrently replaced original can safely remain. The
    // completion marker prevents replay after a future delete or sign-out.
    let mut budget = TOTAL_BYTES;
    for file in files {
        let _ = file.cleanup(&root, &mut budget);
    }
    Ok(())
}
