//! The only portable cloud state is an explicit conflict preference. Jobs,
//! history, account metadata, trusted devices and endpoints are device-local.
use super::{
    Frames, INVALID, Record, RestoreNotice, RestoreNoticeKind, RestoreReport, table_exists,
};
use crate::data::{
    cloud_sync::{strategy_from_key, strategy_key},
    sqlite::db_error,
};
use crate::domain::cloud_sync::CloudStrategy;
use prost::Message;
use rusqlite::Connection;
use std::io::{Read, Write};

#[derive(Message)]
struct BackupStrategy {
    #[prost(string, tag = "1")]
    strategy: String,
}

impl Record for BackupStrategy {
    const MAX_BYTES: usize = 64;
}

fn selected(conn: &Connection) -> Result<Option<CloudStrategy>, String> {
    let key = conn
        .query_row(
            "SELECT strategy FROM cloud_state WHERE singleton=1",
            [],
            |r| r.get::<_, Option<String>>(0),
        )
        .map_err(db_error)?;
    key.map(|value| strategy_from_key(&value).ok_or_else(|| INVALID.into()))
        .transpose()
}

pub(super) fn count(conn: &Connection) -> Result<u32, String> {
    Ok(u32::from(selected(conn)?.is_some()))
}

pub(super) fn write(
    conn: &Connection,
    out: &mut Frames<impl Write>,
    count: u32,
) -> Result<(), String> {
    match (count, selected(conn)?) {
        (0, None) => Ok(()),
        (1, Some(strategy)) => out.put(&BackupStrategy {
            strategy: strategy_key(strategy).into(),
        }),
        _ => Err(INVALID.into()),
    }
}

pub(super) fn read(
    frames: &mut Frames<impl Read>,
    count: u32,
) -> Result<Option<CloudStrategy>, String> {
    match count {
        0 => Ok(None),
        1 => {
            let value: BackupStrategy = frames.get()?;
            Ok(Some(strategy_from_key(&value.strategy).ok_or(INVALID)?))
        }
        _ => Err(INVALID.into()),
    }
}

pub(super) fn merge(
    conn: &Connection,
    incoming: Option<CloudStrategy>,
    apply: bool,
    report: &mut RestoreReport,
) -> Result<(), String> {
    let Some(strategy) = incoming else {
        return Ok(());
    };
    if table_exists(conn, "cloud_state").map_err(db_error)? && selected(conn)?.is_some() {
        return Ok(());
    }
    report
        .warnings
        .push(RestoreNotice::new(RestoreNoticeKind::CloudStrategy, 1));
    if apply {
        // A strategy restore never claims the account, the OS preference
        // migration or any remote work visible on the destination device.
        conn.execute(
            "UPDATE cloud_state SET strategy=?1,revision=revision+1 WHERE strategy IS NULL",
            [strategy_key(strategy)],
        )
        .map_err(db_error)?;
    }
    Ok(())
}
