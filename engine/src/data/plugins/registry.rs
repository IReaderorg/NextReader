//! This device-local registry lives beside the source registry. Library
//! restores, account changes and sign-out cannot install or enable packages.
use super::*;
use crate::data::ownership;
use crate::domain::plugins::PluginDependency;
use rusqlite::{Connection, OpenFlags, TransactionBehavior, params};
use std::collections::BTreeMap;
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
        CHECK(length(prior_package) BETWEEN 1 AND 32768));
    CREATE TABLE IF NOT EXISTS plugin_rollbacks(
        id TEXT PRIMARY KEY NOT NULL,
        set_revision INTEGER NOT NULL,
        members INTEGER NOT NULL CHECK(members BETWEEN 2 AND 32),
        digest TEXT NOT NULL, prior_digest TEXT
    );";

pub(super) struct Snapshot {
    pub library: PluginLibrary,
    pub requirements: BTreeMap<String, Vec<PluginDependency>>,
    pub packages: BTreeMap<String, Vec<u8>>,
    groups: BTreeMap<String, u32>,
}

impl Snapshot {
    pub(super) fn stamp(&self) -> Result<String, String> {
        let rows: Vec<_> = self
            .library
            .installed
            .iter()
            .map(|item| {
                (
                    &item.info.id,
                    &item.info.sha256,
                    &item.repository_url,
                    item.enabled,
                    item.rollback_version,
                )
            })
            .collect();
        let data = serde_json::to_vec(&(self.library.revision, rows, &self.groups))
            .map_err(|_| STORAGE)?;
        Ok(sha256_hex(&data))
    }
}

fn storage(_: rusqlite::Error) -> String {
    STORAGE.to_owned()
}

fn groups(conn: &Connection, revision: u32) -> Result<BTreeMap<String, u32>, String> {
    let mut result = BTreeMap::new();
    // A read-only list must work unchanged with pre-dependency registries.
    let exists: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='plugin_rollbacks')",
        [],
        |r| r.get(0),
    ).map_err(storage)?;
    if !exists {
        return Ok(result);
    }
    let mut statement = conn
        .prepare(
            "SELECT r.id,r.set_revision,r.members,r.digest=p.digest
            AND r.prior_digest IS p.prior_digest
            AND (r.prior_digest IS NULL)=(p.prior_version IS NULL)
            AND (r.prior_digest IS NULL)=(p.prior_package IS NULL)
         FROM plugin_rollbacks r LEFT JOIN plugins p USING(id) LIMIT 129",
        )
        .map_err(storage)?;
    let mut rows = statement.query([]).map_err(storage)?;
    let mut counts = BTreeMap::new();
    while let Some(row) = rows.next().map_err(storage)? {
        let set: u32 = row.get(1).map_err(storage)?;
        let size: u32 = row.get(2).map_err(storage)?;
        let (expected, actual) = counts.entry(set).or_insert((size, 0u32));
        if set == 0
            || set > revision
            || *expected != size
            || result.len() >= MAX_ITEMS
            || !row.get::<_, bool>(3).map_err(storage)?
        {
            return Err(STORAGE.into());
        }
        *actual += 1;
        result.insert(row.get(0).map_err(storage)?, set);
    }
    if counts.values().any(|(expected, count)| expected != count) {
        return Err(STORAGE.into());
    }
    Ok(result)
}

fn read(conn: &Connection, retain: impl Fn(&str) -> bool) -> Result<Snapshot, String> {
    let revision: u32 = conn
        .query_row(
            "SELECT revision FROM plugin_revision WHERE singleton=1",
            [],
            |row| row.get(0),
        )
        .map_err(storage)?;
    let groups = groups(conn, revision)?;
    let mut requirements = BTreeMap::new();
    let mut packages = BTreeMap::new();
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
        let (mut item, required) =
            package::decode_with_dependencies(bytes, channel.as_deref()).map_err(|_| STORAGE)?;
        if item.info.id != row.get::<_, String>(0).map_err(storage)?
            || item.info.version != row.get::<_, u32>(3).map_err(storage)?
            || item.info.sha256 != row.get::<_, String>(4).map_err(storage)?
        {
            return Err(STORAGE.into());
        }
        item.enabled = row.get(2).map_err(storage)?;
        item.rollback_version = row.get(6).map_err(storage)?;
        // Versions start at one. Zero marks a newly added member whose
        // rollback removes it as part of the complete reviewed set.
        if item.rollback_version.is_none() && groups.contains_key(&item.info.id) {
            item.rollback_version = Some(0);
        }
        if retain(&item.info.id) {
            packages.insert(item.info.id.clone(), bytes.to_owned());
        }
        requirements.insert(item.info.id.clone(), required);
        installed.push(item);
    }
    let library = PluginLibrary {
        revision,
        installed,
    };
    dependencies::validate_library(&library, &requirements)?;
    Ok(Snapshot {
        library,
        requirements,
        packages,
        groups,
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
    snapshot(dir, |_| false).map(|state| state.library)
}

pub(super) fn enabled_bytes(dir: &str, id: &str, revision: u32) -> Result<Vec<u8>, String> {
    if !is_valid_source_id(id) {
        return Err(INVALID.into());
    }
    let mut state = snapshot(dir, |candidate| candidate == id)?;
    if state.library.revision != revision {
        return Err(STALE.into());
    }
    if !state
        .library
        .installed
        .iter()
        .any(|item| item.info.id == id && item.enabled)
    {
        return Err(CONFLICT.into());
    }
    state.packages.remove(id).ok_or_else(|| STORAGE.into())
}

pub(super) fn snapshot(dir: &str, retain: impl Fn(&str) -> bool) -> Result<Snapshot, String> {
    let path = store_path(dir)?;
    if ownership::database_files(&path)
        .map_err(|_| STORAGE)?
        .is_none()
    {
        return Ok(Snapshot {
            library: PluginLibrary {
                revision: 0,
                installed: Vec::new(),
            },
            requirements: BTreeMap::new(),
            packages: BTreeMap::new(),
            groups: BTreeMap::new(),
        });
    }
    let mut conn =
        Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY).map_err(storage)?;
    let tx = conn.transaction().map_err(storage)?;
    read(&tx, retain)
}

fn update(
    dir: &str,
    revision: u32,
    edit: impl FnOnce(&Connection, &Snapshot) -> Result<(), String>,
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
    let snapshot = read(&tx, |_| false)?;
    if revision != snapshot.library.revision {
        return Err(STALE.into());
    }
    edit(&tx, &snapshot)?;
    tx.execute(
        "UPDATE plugin_revision SET revision=revision+1 WHERE singleton=1",
        [],
    )
    .map_err(storage)?;
    // Validate the actual active bytes (including a rollback) before commit.
    let next = read(&tx, |_| false)?.library;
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
        standalone(before, &item, bytes)?;
        write(conn, before, &item, bytes)
    })
}

// Neither the original single-file path nor bulk upgrade can infer consent
// to change a dependency set. They remain available for standalone packages.
fn standalone(before: &Snapshot, item: &PluginItem, bytes: &[u8]) -> Result<(), String> {
    let id = &item.info.id;
    if before.groups.contains_key(id)
        || before
            .requirements
            .get(id)
            .is_some_and(|deps| !deps.is_empty())
        || before
            .requirements
            .values()
            .flatten()
            .any(|dep| &dep.id == id)
        || !package::decode_with_dependencies(bytes, item.repository_url.as_deref())?
            .1
            .is_empty()
    {
        return Err(CONFLICT.into());
    }
    Ok(())
}

pub(super) fn upgrade(
    dir: &str,
    changes: &[(PluginItem, Vec<u8>)],
    revision: u32,
) -> Result<PluginLibrary, String> {
    update(dir, revision, |conn, before| {
        for (item, bytes) in changes {
            if !before
                .library
                .installed
                .iter()
                .any(|old| old.info.id == item.info.id)
            {
                return Err(STALE.into());
            }
            standalone(before, item, bytes)?;
            write(conn, before, item, bytes)?;
        }
        Ok(())
    })
}

pub(super) fn install_set(
    dir: &str,
    changes: &[(PluginItem, Vec<u8>)],
    revision: u32,
    stamp: &str,
) -> Result<PluginLibrary, String> {
    update(dir, revision, |conn, before| {
        if before.stamp()? != stamp || changes.is_empty() {
            return Err(STALE.into());
        }
        for (item, bytes) in changes {
            write(conn, before, item, bytes)?;
        }
        if changes.len() > 1 {
            let set = revision.checked_add(1).ok_or(LIMIT)?;
            let mut mark = conn
                .prepare(
                    "INSERT INTO plugin_rollbacks(id,set_revision,members,digest,prior_digest)
                 SELECT id,?1,?2,digest,prior_digest FROM plugins WHERE id=?3",
                )
                .map_err(storage)?;
            for (item, _) in changes {
                if mark
                    .execute(params![set, changes.len() as u32, item.info.id])
                    .map_err(storage)?
                    != 1
                {
                    return Err(CONFLICT.into());
                }
            }
        }
        Ok(())
    })
}

// Each plugin owns one prior version. Once any member is replaced or
// explicitly removed, an earlier set can no longer be replayed coherently.
fn forget(conn: &Connection, set: u32) -> Result<(), String> {
    conn.execute(
        "UPDATE plugins SET prior_version=NULL, prior_digest=NULL, prior_package=NULL
         WHERE id IN (SELECT id FROM plugin_rollbacks WHERE set_revision=?1)",
        [set],
    )
    .map_err(storage)?;
    conn.execute("DELETE FROM plugin_rollbacks WHERE set_revision=?", [set])
        .map_err(storage)?;
    Ok(())
}

fn write(
    conn: &Connection,
    before: &Snapshot,
    item: &PluginItem,
    bytes: &[u8],
) -> Result<(), String> {
    let info = &item.info;
    if let Some(old) = before
        .library
        .installed
        .iter()
        .find(|p| p.info.id == info.id)
    {
        if old.repository_url != item.repository_url
            || old.info.kind != info.kind
            || old.info.version >= info.version
        {
            return Err(CONFLICT.into());
        }
    } else if before.library.installed.len() >= MAX_ITEMS {
        return Err(LIMIT.into());
    }
    if let Some(set) = before.groups.get(&info.id) {
        forget(conn, *set)?;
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
    update(dir, revision, |conn, before| {
        if matches!(action, "remove" | "disable")
            && before.library.installed.iter().any(|item| {
                (action == "remove" || item.enabled)
                    && before.requirements[&item.info.id]
                        .iter()
                        .any(|dep| dep.id == id)
            })
        {
            return Err(CONFLICT.into());
        }
        if let Some(set) = before.groups.get(id) {
            if action == "rollback" {
                for item in &before.library.installed {
                    if before.groups.get(&item.info.id) != Some(set) {
                        continue;
                    }
                    let restore = if item.rollback_version == Some(0) {
                        "DELETE FROM plugins WHERE id=?1 AND prior_version IS NULL"
                    } else {
                        sql
                    };
                    if conn.execute(restore, [&item.info.id]).map_err(storage)? != 1 {
                        return Err(CONFLICT.into());
                    }
                }
                // update() validates the entire resulting graph, including
                // newer consumers of these shared packages, before commit.
                conn.execute("DELETE FROM plugin_rollbacks WHERE set_revision=?", [set])
                    .map_err(storage)?;
                return Ok(());
            }
            if action == "remove" {
                forget(conn, *set)?;
            }
        }
        if conn.execute(sql, [id]).map_err(storage)? != 1 {
            return Err(CONFLICT.into());
        }
        Ok(())
    })
}
