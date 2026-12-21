//! SQLite is the single writer for cloud metadata, explicit snapshots and
//! reviewable conflicts. Only validated progress goes into the library.
mod account;
mod changes;
mod drive;
mod legacy;
mod manifest;
pub mod personal;
pub mod peer;
mod peer_transport;
mod remote;
#[cfg(test)]
mod tests;

use super::{
    feature_preferences,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::cloud_sync::{
    CloudChoice, CloudDevice, CloudOperation, CloudReport, CloudStrategy, CloudSyncState,
};
use crate::domain::hex_digest;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::time::{SystemTime, UNIX_EPOCH};

pub(crate) use drive::{drive_in, pending_drive_in, set_pending_drive_in, update_drive_in};
pub(super) use legacy::{import_legacy, recovery_json};

pub(super) const FEATURE_KEY: &str = "storage.cloudSync.v1";
const STORAGE: &str = "cloud.storage";
const INVALID: &str = "cloud.invalid";
const STALE: &str = "cloud.stale";
const ACCOUNT: &str = "cloud.account";
const LIMIT: &str = "cloud.limit";
const REMOTE: &str = "cloud.remote";
const DEVICE: &str = "cloud.device";

const MAX_DEVICES: usize = 128;
const MAX_CHANGES: usize = 10_000;
const MAX_TIME: i64 = 253_402_300_799_999;
const MAX_DATA: usize = 8 * 1024 * 1024;

fn public(error: String) -> String {
    if error.starts_with("cloud.") || error.starts_with("personal.") {
        error
    } else {
        STORAGE.into()
    }
}

fn now() -> Result<i64, String> {
    let elapsed = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| STORAGE)?;
    i64::try_from(elapsed.as_millis()).map_err(|_| STORAGE.into())
}

fn valid_text(value: &str, max: usize) -> bool {
    value.len() <= max && !value.chars().any(char::is_control)
}

fn valid_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 160
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b':'))
}

pub(super) fn strategy_key(strategy: CloudStrategy) -> &'static str {
    match strategy {
        CloudStrategy::KeepLocal => "keepLocal",
        CloudStrategy::KeepRemote => "keepRemote",
        CloudStrategy::MergeLatest => "mergeLatest",
    }
}

pub(super) fn strategy_from_key(key: &str) -> Option<CloudStrategy> {
    match key {
        "keepLocal" => Some(CloudStrategy::KeepLocal),
        "keepRemote" => Some(CloudStrategy::KeepRemote),
        "mergeLatest" => Some(CloudStrategy::MergeLatest),
        _ => None,
    }
}

pub(crate) fn revision_in(conn: &Connection) -> Result<i64, String> {
    conn.query_row(
        "SELECT revision FROM cloud_state WHERE singleton=1",
        [],
        |r| r.get(0),
    )
    .map_err(|_| STORAGE.into())
}

pub(crate) fn expect_revision(conn: &Connection, expected: i64) -> Result<(), String> {
    if revision_in(conn)? != expected {
        return Err(STALE.into());
    }
    Ok(())
}

pub fn revision(db: &str) -> Result<i64, String> {
    revision_in(SqliteLibrary::open(db).map_err(public)?.connection())
}

fn bump(conn: &Connection) -> Result<(), String> {
    conn.execute("UPDATE cloud_state SET revision=revision+1", [])
        .map_err(db_error)?;
    feature_preferences::mark_active(conn, FEATURE_KEY)
}

fn devices_in(conn: &Connection) -> Result<Vec<CloudDevice>, String> {
    let mut select = conn
        .prepare_cached(
            "SELECT id,name,platform,fingerprint,added_at,last_active_at,is_current,revoked
         FROM cloud_devices ORDER BY is_current DESC,position LIMIT ?1",
        )
        .map_err(db_error)?;
    let mut rows = select.query([(MAX_DEVICES + 1) as u32]).map_err(db_error)?;
    let mut devices = Vec::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        let device = CloudDevice {
            id: row.get(0).map_err(db_error)?,
            name: row.get(1).map_err(db_error)?,
            platform: row.get(2).map_err(db_error)?,
            fingerprint: row.get(3).map_err(db_error)?,
            added_at_ms: row.get(4).map_err(db_error)?,
            last_active_at_ms: row.get(5).map_err(db_error)?,
            is_current: row.get(6).map_err(db_error)?,
            revoked: row.get(7).map_err(db_error)?,
        };
        if devices.len() == MAX_DEVICES || !valid_device(&device) {
            return Err(STORAGE.into());
        }
        devices.push(device);
    }
    Ok(devices)
}

fn valid_device(device: &CloudDevice) -> bool {
    valid_id(&device.id)
        && valid_text(&device.name, 256)
        && valid_text(&device.platform, 128)
        && valid_id(&device.fingerprint)
        && (0..=MAX_TIME).contains(&device.added_at_ms)
        && (0..=MAX_TIME).contains(&device.last_active_at_ms)
}

/// Status inspection must never register a provisional device.
pub fn status(db: &str) -> Result<CloudSyncState, String> {
    super::collection_page::read(db, state_in)
}

pub(crate) fn state_in(conn: &Connection) -> Result<CloudSyncState, String> {
    let (revision,strategy,synced_at,op,pushed,pulled,failed)=conn.query_row(
        "SELECT revision,strategy,synced_at,operation,pushed,pulled,failed FROM cloud_state WHERE singleton=1",[],
        |r|Ok((r.get(0)?,r.get::<_,Option<String>>(1)?,r.get(2)?,r.get::<_,Option<String>>(3)?,r.get(4)?,r.get(5)?,r.get(6)?))
    ).map_err(db_error)?;
    let strategy = match strategy {
        None => CloudStrategy::MergeLatest,
        Some(key) => strategy_from_key(&key).ok_or(STORAGE)?,
    };
    let operation = match op.as_deref() {
        Some("queue") => Some(CloudOperation::Queue),
        Some("library") => Some(CloudOperation::Library),
        Some("keptLocal") => Some(CloudOperation::KeptLocal),
        Some("keptRemote") => Some(CloudOperation::KeptRemote),
        Some(_) => return Err(STORAGE.into()),
        None => None,
    };
    let (queue, conflicts) = changes::presentation(conn)?;
    Ok(CloudSyncState {
        revision,
        queue,
        conflicts,
        devices: devices_in(conn)?,
        strategy,
        last_synced_at_ms: synced_at,
        report: operation.map(|operation| CloudReport {
            operation,
            pushed,
            pulled,
            failed,
        }),
        drive: drive_in(conn)?,
    })
}

/// Keep provider transfers away from the reviewed library during a clear.
pub(super) fn with_library_clear<T>(
    db: &str,
    run: impl FnOnce() -> Result<T, String>,
) -> Result<T, String> {
    let _lease = remote::Lease::enter(db).map_err(|_| "libraryClear.busy")?;
    run()
}

pub(crate) fn transaction<T>(
    db: &str,
    mode: TransactionBehavior,
    action: impl FnOnce(&Connection) -> Result<T, String>,
) -> Result<T, String> {
    let mut lib = SqliteLibrary::open(db).map_err(public)?;
    let tx = lib
        .connection()
        .transaction_with_behavior(mode)
        .map_err(|_| STORAGE)?;
    let result = action(&tx).map_err(public)?;
    tx.commit().map_err(|_| STORAGE)?;
    Ok(result)
}

fn edit(
    db: &str,
    revision: i64,
    action: impl FnOnce(&Connection) -> Result<(), String>,
) -> Result<CloudSyncState, String> {
    edit_with(db, revision, TransactionBehavior::Immediate, action)
}

fn edit_with(
    db: &str,
    revision: i64,
    mode: TransactionBehavior,
    action: impl FnOnce(&Connection) -> Result<(), String>,
) -> Result<CloudSyncState, String> {
    transaction(db, mode, |conn| {
        expect_revision(conn, revision)?;
        action(conn)?;
        bump(conn)?;
        state_in(conn)
    })
}

fn insert_device(
    conn: &Connection,
    name: &str,
    platform: &str,
    current: bool,
) -> Result<(), String> {
    if !valid_text(name, 256) || !valid_text(platform, 128) {
        return Err(INVALID.into());
    }
    let stamp = now()?;
    conn.execute("INSERT INTO cloud_devices(id,name,platform,fingerprint,added_at,last_active_at,is_current,revoked)
        VALUES(lower(hex(randomblob(16))),?1,?2,lower(hex(randomblob(6))),?3,?3,?4,0)",
        params![name,platform,stamp,current]).map_err(db_error)?;
    Ok(())
}

pub fn load(db: &str, platform: String) -> Result<CloudSyncState, String> {
    transaction(db, TransactionBehavior::Immediate, |conn| {
        if !conn
            .query_row(
                "SELECT EXISTS(SELECT 1 FROM cloud_devices WHERE is_current=1)",
                [],
                |r| r.get::<_, bool>(0),
            )
            .map_err(db_error)?
        {
            // A provisional device must not block a late OS preference import.
            insert_device(conn, "", platform.trim(), true)?;
            conn.execute("UPDATE cloud_state SET revision=revision+1", [])
                .map_err(db_error)?;
        }
        state_in(conn)
    })
}

pub fn register_device(
    db: &str,
    name: String,
    platform: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    edit(db, revision, |conn| {
        let name = name.trim();
        if name.chars().count() < 2 {
            return Err(INVALID.into());
        }
        if devices_in(conn)?.len() >= MAX_DEVICES {
            return Err(LIMIT.into());
        }
        insert_device(conn, name, platform.trim(), false)
    })
}

pub fn rename_device(
    db: &str,
    id: String,
    name: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    edit(db, revision, |conn| {
        let name = name.trim();
        if !valid_id(&id) || !valid_text(name, 256) || name.chars().count() < 2 {
            return Err(INVALID.into());
        }
        if conn
            .execute(
                "UPDATE cloud_devices SET name=?1 WHERE id=?2",
                params![name, id],
            )
            .map_err(db_error)?
            == 0
        {
            return Err(DEVICE.into());
        }
        Ok(())
    })
}

pub fn revoke_device(db: &str, id: String, revision: i64) -> Result<CloudSyncState, String> {
    edit(db, revision, |conn| {
        if !valid_id(&id) {
            return Err(INVALID.into());
        }
        let current = conn
            .query_row(
                "SELECT is_current FROM cloud_devices WHERE id=?1",
                [&id],
                |r| r.get::<_, bool>(0),
            )
            .optional()
            .map_err(db_error)?
            .ok_or(DEVICE)?;
        if current {
            return Err("cloud.currentDevice".into());
        }
        conn.execute("UPDATE cloud_devices SET revoked=1 WHERE id=?1", [id])
            .map_err(db_error)?;
        Ok(())
    })
}

pub fn set_strategy(
    db: &str,
    strategy: CloudStrategy,
    revision: i64,
) -> Result<CloudSyncState, String> {
    edit(db, revision, |conn| {
        conn.execute(
            "UPDATE cloud_state SET strategy=?1",
            [strategy_key(strategy)],
        )
        .map_err(db_error)?;
        Ok(())
    })
}

pub fn enqueue_snapshot(db: &str, revision: i64) -> Result<CloudSyncState, String> {
    edit(db, revision, |conn| {
        let binding = account::queued_scope(conn)?;
        changes::enqueue(conn, &binding)
    })
}

pub fn resolve(
    db: &str,
    id: String,
    choice: CloudChoice,
    revision: i64,
) -> Result<CloudSyncState, String> {
    edit(db, revision, |conn| changes::resolve(conn, &id, choice))
}

/// Explicit recovery clears pending sync data only. Never revive a revoked
/// device or change sign-in state while repairing a malformed queue.
pub fn reset(db: &str, revision: i64) -> Result<CloudSyncState, String> {
    edit(db, revision, |conn| {
        conn.execute_batch("DELETE FROM cloud_changes;
            UPDATE cloud_state SET strategy=NULL,operation=NULL,synced_at=0,pushed=0,pulled=0,failed=0;").map_err(db_error)
    })
}

/// Serialize settings selection and then recheck the selected origin and
/// public key before each HTTP operation. Never use a caller-provided key.
pub fn sync_configured(
    db: &str,
    revision: i64,
    config_revision: i64,
    approved_url: &str,
    include_manifest: Option<bool>,
) -> Result<CloudSyncState, String> {
    use crate::domain::sync_config::SyncProject;
    let settings =
        super::sync_config::connections(db, Some(config_revision)).map_err(|error| match error
            .as_str()
        {
            "syncConfig.stale" => STALE,
            "syncConfig.storage" => STORAGE,
            _ => "cloud.config",
        })?;
    let role = if include_manifest.is_some() {
        SyncProject::Library
    } else {
        SyncProject::Reading
    };
    let project = settings
        .projects
        .into_iter()
        .find(|row| row.project == role && row.url == approved_url)
        .ok_or("cloud.config")?;
    remote::run(
        db,
        project.url,
        project.anon_key,
        revision,
        include_manifest,
    )
    .map_err(public)
}

pub fn sync_queue(
    db: &str,
    url: String,
    anon_key: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    remote::run(db, url, anon_key, revision, None).map_err(public)
}

pub fn sync_library(
    db: &str,
    url: String,
    anon_key: String,
    include_manifest: bool,
    revision: i64,
) -> Result<CloudSyncState, String> {
    remote::run(db, url, anon_key, revision, Some(include_manifest)).map_err(public)
}
