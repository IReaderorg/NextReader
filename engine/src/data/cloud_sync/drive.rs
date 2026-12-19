//! Device-local Drive configuration. OAuth operations own the credential
//! transaction and use these helpers before returning its revisioned snapshot.
use super::{INVALID, STORAGE, bump, now, valid_text};
use crate::data::{credentials, drive::credential_flags};
use crate::domain::cloud_sync::CloudDrive;
use rusqlite::{Connection, params};
use zeroize::Zeroizing;

const NONCE_LIFETIME_MS: i64 = 5 * 60 * 1000;

fn valid(metadata: &CloudDrive) -> bool {
    valid_text(&metadata.client_id, 1024)
        && valid_text(&metadata.account_label, 512)
        && !metadata.client_id.chars().any(char::is_whitespace)
}

pub(crate) fn pending_drive_in(conn: &Connection) -> Result<Option<(String, i64)>, String> {
    let (digest, stamp) = conn
        .query_row(
            "SELECT pending_digest,issued_at FROM cloud_drive WHERE singleton=1",
            [],
            |r| Ok((r.get::<_, Option<String>>(0)?, r.get::<_, Option<i64>>(1)?)),
        )
        .map_err(|_| STORAGE)?;
    match (digest, stamp) {
        (Some(key), Some(time)) if valid_digest(&key) => Ok(Some((key, time))),
        (None, None) => Ok(None),
        _ => Err(STORAGE.into()),
    }
}

fn valid_digest(value: &str) -> bool {
    value.len() == 64 && value.bytes().all(|c| c.is_ascii_hexdigit())
}

pub(crate) fn set_pending_drive_in(
    conn: &Connection,
    pending: Option<(&str, i64)>,
) -> Result<(), String> {
    if let Some((digest, stamp)) = pending
        && (!valid_digest(digest) || stamp <= 0 || stamp > super::MAX_TIME)
    {
        return Err(INVALID.into());
    }
    conn.execute(
        "UPDATE cloud_drive SET pending_digest=?1,issued_at=?2",
        params![pending.map(|v| v.0), pending.map(|v| v.1)],
    )
    .map_err(|_| STORAGE)?;
    Ok(())
}

pub(crate) fn drive_in(conn: &Connection) -> Result<CloudDrive, String> {
    let current = now()?;
    let pending = pending_drive_in(conn)?
        .is_some_and(|(_, at)| (0..NONCE_LIFETIME_MS).contains(&(current - at)));
    // A legacy vault may arrive after preferences. Never trust cached connection
    // flags, and keep offline operations available while a vault is inaccessible.
    let raw = credentials::read_in(conn, credentials::KEYS[0])
        .ok()
        .flatten()
        .map(Zeroizing::new);
    let (access, refresh) = credential_flags(raw.as_ref().map(|value| value.as_str()));
    let metadata = conn
        .query_row(
            "SELECT client_id,account_label FROM cloud_drive WHERE singleton=1",
            [],
            |r| {
                Ok(CloudDrive {
                    client_id: r.get(0)?,
                    account_label: r.get(1)?,
                    connected: access,
                    has_access_token: access,
                    has_refresh_token: refresh,
                    pending,
                })
            },
        )
        .map_err(|_| STORAGE)?;
    if !valid(&metadata) {
        return Err(STORAGE.into());
    }
    Ok(metadata)
}

pub(super) fn write_metadata(conn: &Connection, metadata: &CloudDrive) -> Result<(), String> {
    if !valid(metadata) {
        return Err(INVALID.into());
    }
    conn.execute(
        "UPDATE cloud_drive SET client_id=?1,account_label=?2,pending_digest=NULL,issued_at=NULL",
        params![metadata.client_id, metadata.account_label],
    )
    .map_err(|_| STORAGE)?;
    Ok(())
}

pub(crate) fn update_drive_in(conn: &Connection, metadata: &CloudDrive) -> Result<(), String> {
    write_metadata(conn, metadata)?;
    bump(conn).map_err(super::public)
}
