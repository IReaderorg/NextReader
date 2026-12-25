//! This device-local registry lives beside the source registry. Library
//! restores, account changes and sign-out cannot install or enable packages.
use super::*;
use crate::data::ownership;
use rusqlite::{Connection, OpenFlags, TransactionBehavior, params};
use std::path::Path;

const STORE: &str = "plugins.v1.sqlite3";
const SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS plugin_revision(
        singleton INTEGER PRIMARY KEY CHECK(singleton=1), revision INTEGER NOT NULL);
    INSERT OR IGNORE INTO plugin_revision VALUES (1,0);
    CREATE TABLE IF NOT EXISTS plugins(
        id TEXT PRIMARY KEY NOT NULL, repository TEXT,
        enabled INTEGER NOT NULL CHECK(enabled IN (0,1)),
        version INTEGER NOT NULL, digest TEXT NOT NULL, package BLOB NOT NULL,
        prior_version INTEGER, prior_digest TEXT, prior_package BLOB,
        CHECK(length(package) BETWEEN 1 AND 32768),
        CHECK(length(prior_package) BETWEEN 1 AND 32768));";

fn storage(_: rusqlite::Error) -> String {
    STORAGE.to_owned()
}

fn read(conn: &Connection) -> Result<PluginLibrary, String> {
    let revision: u32 = conn
        .query_row(
            "SELECT revision FROM plugin_revision WHERE singleton=1",
            [],
            |row| row.get(0),
        )
        .map_err(storage)?;
    let mut statement = conn
        .prepare(
            "SELECT id,repository,enabled,version,digest,package,prior_version
         FROM plugins ORDER BY id LIMIT ?1",
        )
        .map_err(storage)?;
    let mut rows = statement.query([MAX_ITEMS as i64 + 1]).map_err(storage)?;
    let mut installed = Vec::new();
    while let Some(row) = rows.next().map_err(storage)? {
        if installed.len() >= MAX_ITEMS {
            return Err(LIMIT.into());
        }
        let bytes = row
            .get_ref(5)
            .map_err(storage)?
            .as_blob()
            .map_err(|_| STORAGE)?;
        let channel: Option<String> = row.get(1).map_err(storage)?;
        let mut item = package::decode(bytes, channel.as_deref()).map_err(|_| STORAGE)?;
        if item.info.id != row.get::<_, String>(0).map_err(storage)?
            || item.info.version != row.get::<_, u32>(3).map_err(storage)?
            || item.info.sha256 != row.get::<_, String>(4).map_err(storage)?
        {
            return Err(STORAGE.into());
        }
        item.enabled = row.get(2).map_err(storage)?;
        item.rollback_version = row.get(6).map_err(storage)?;
        installed.push(item);
    }
    Ok(PluginLibrary {
        revision,
        installed,
    })
}

fn store_path(dir: &str) -> Result<std::path::PathBuf, String> {
    let root = Path::new(dir);
    match root.symlink_metadata() {
        Ok(meta) if meta.is_dir() && !ownership::link(&meta) => (),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => (),
        _ => return Err(STORAGE.into()),
    }
    Ok(root.join(STORE))
}

pub fn list(dir: &str) -> Result<PluginLibrary, String> {
    let path = store_path(dir)?;
    if ownership::database_files(&path)
        .map_err(|_| STORAGE)?
        .is_none()
    {
        return Ok(PluginLibrary {
            revision: 0,
            installed: Vec::new(),
        });
    }
    let mut conn =
        Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY).map_err(storage)?;
    let tx = conn.transaction().map_err(storage)?;
    read(&tx)
}

fn update(
    dir: &str,
    revision: u32,
    edit: impl FnOnce(&Connection, &PluginLibrary) -> Result<(), String>,
) -> Result<PluginLibrary, String> {
    let root = Path::new(dir);
    std::fs::create_dir_all(root).map_err(|_| STORAGE)?;
    let path = store_path(dir)?;
    ownership::database_files(&path).map_err(|_| STORAGE)?;
    let mut conn = Connection::open(path).map_err(storage)?;
    let tx = conn
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(storage)?;
    tx.execute_batch(SCHEMA).map_err(storage)?;
    let snapshot = read(&tx)?;
    if revision != snapshot.revision {
        return Err(STALE.into());
    }
    edit(&tx, &snapshot)?;
    tx.execute(
        "UPDATE plugin_revision SET revision=revision+1 WHERE singleton=1",
        [],
    )
    .map_err(storage)?;
    // Validate the actual active bytes (including a rollback) before commit.
    let next = read(&tx)?;
    tx.commit().map_err(storage)?;
    Ok(next)
}

pub(super) fn save(
    dir: &str,
    item: PluginItem,
    bytes: &[u8],
    revision: u32,
) -> Result<PluginLibrary, String> {
    update(dir, revision, |conn, before| {
        write(conn, before, &item, bytes)
    })
}

pub(super) fn upgrade(
    dir: &str,
    changes: &[(PluginItem, Vec<u8>)],
    revision: u32,
) -> Result<PluginLibrary, String> {
    update(dir, revision, |conn, before| {
        for (item, bytes) in changes {
            if !before
                .installed
                .iter()
                .any(|old| old.info.id == item.info.id)
            {
                return Err(STALE.into());
            }
            write(conn, before, item, bytes)?;
        }
        Ok(())
    })
}

fn write(
    conn: &Connection,
    before: &PluginLibrary,
    item: &PluginItem,
    bytes: &[u8],
) -> Result<(), String> {
    let info = &item.info;
    if let Some(old) = before.installed.iter().find(|p| p.info.id == info.id) {
        if old.repository_url != item.repository_url
            || old.info.kind != info.kind
            || old.info.version >= info.version
        {
            return Err(CONFLICT.into());
        }
    } else if before.installed.len() >= MAX_ITEMS {
        return Err(LIMIT.into());
    }
    conn.execute(
        "INSERT INTO plugins(id,repository,enabled,version,digest,package) VALUES(?1,?2,1,?3,?4,?5)
             ON CONFLICT(id) DO UPDATE SET
             prior_version=version, prior_digest=digest, prior_package=package,
             version=excluded.version, digest=excluded.digest, package=excluded.package",
        params![
            info.id,
            item.repository_url,
            info.version,
            info.sha256,
            bytes
        ],
    )
    .map_err(storage)?;
    Ok(())
}

pub fn change(dir: &str, id: &str, action: &str, revision: u32) -> Result<PluginLibrary, String> {
    let sql = match action {
        "enable" => "UPDATE plugins SET enabled=1 WHERE id=?1 AND enabled=0",
        "disable" => "UPDATE plugins SET enabled=0 WHERE id=?1 AND enabled=1",
        "remove" => "DELETE FROM plugins WHERE id=?1",
        "rollback" => {
            "UPDATE plugins SET
            version=prior_version, digest=prior_digest, package=prior_package,
            prior_version=NULL, prior_digest=NULL, prior_package=NULL
            WHERE id=?1 AND prior_version IS NOT NULL AND prior_version < version"
        }
        _ => return Err(INVALID.into()),
    };
    if !is_valid_source_id(id) {
        return Err(INVALID.into());
    }
    update(dir, revision, |conn, _| {
        if conn.execute(sql, [id]).map_err(storage)? != 1 {
            return Err(CONFLICT.into());
        }
        Ok(())
    })
}
