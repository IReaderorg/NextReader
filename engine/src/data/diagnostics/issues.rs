//! A single profile-local snapshot. Never accept event text or keep an event log.
use super::{LIMIT, UNAVAILABLE};
use crate::{
    data::{kv::LOCAL_ISSUES, sqlite::SqliteLibrary},
    domain::diagnostics::LocalIssueCounts,
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

const INITIAL: &str = "00000000000000000000000000000000";
const INVALID: &str = "diagnostics.invalid";
const STALE: &str = "diagnostics.stale";

fn revision(value: &str) -> bool {
    value.len() == INITIAL.len()
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

fn current(conn: &Connection) -> Result<LocalIssueCounts, String> {
    let row = conn
        .query_row(
            "SELECT CASE WHEN value_type='String' AND updated_at=0 AND octet_length(value_json)<=256
                    THEN value_json END FROM app_kv WHERE key=?1",
            [LOCAL_ISSUES],
            |row| row.get::<_, String>(0),
        )
        .optional()
        .map_err(|_| UNAVAILABLE)?;
    let Some(raw) = row else {
        return Ok(LocalIssueCounts {
            enabled: false,
            revision: INITIAL.into(),
            framework: 0,
            asynchronous: 0,
            memory: 0,
        });
    };
    // Keep the String encoding understood by older preference readers.
    let json: String = serde_json::from_str(&raw).map_err(|_| UNAVAILABLE)?;
    let counts: LocalIssueCounts = serde_json::from_str(&json).map_err(|_| UNAVAILABLE)?;
    if !revision(&counts.revision)
        || counts.revision == INITIAL
        || (!counts.enabled && (counts.framework | counts.asynchronous | counts.memory) != 0)
    {
        return Err(UNAVAILABLE.into());
    }
    Ok(counts)
}

pub fn issue_counts(
    db: &str,
    action: &str,
    expected: Option<String>,
    framework: u32,
    asynchronous: u32,
    memory: u32,
) -> Result<LocalIssueCounts, String> {
    let largest = framework.max(asynchronous).max(memory);
    if largest > 255 {
        return Err(LIMIT.into());
    }
    match action {
        "load" if expected.is_none() && largest == 0 => {}
        "enable" | "disable" | "clear" if largest == 0 => {}
        "record" if largest != 0 => {}
        _ => return Err(INVALID.into()),
    }
    if action != "load" && !expected.as_deref().is_some_and(revision) {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| UNAVAILABLE)?;
    if action == "load" {
        return current(library.connection());
    }
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| UNAVAILABLE)?;
    let mut counts = current(&tx)?;
    if expected.as_ref() != Some(&counts.revision) {
        return Err(STALE.into());
    }
    match action {
        "enable" => counts.enabled = true,
        "disable" | "clear" => {
            if action == "disable" {
                counts.enabled = false;
            }
            counts.framework = 0;
            counts.asynchronous = 0;
            counts.memory = 0;
        }
        "record" if counts.enabled => {
            counts.framework = counts.framework.saturating_add(framework);
            counts.asynchronous = counts.asynchronous.saturating_add(asynchronous);
            counts.memory = counts.memory.saturating_add(memory);
        }
        _ => return Err(STALE.into()),
    }
    // Even an empty clear invalidates in-flight batches from a previous snapshot.
    counts.revision = tx
        .query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))
        .map_err(|_| UNAVAILABLE)?;
    if counts.revision == INITIAL || expected.as_ref() == Some(&counts.revision) {
        return Err(UNAVAILABLE.into());
    }
    let json = serde_json::to_string(&counts).map_err(|_| UNAVAILABLE)?;
    let value = serde_json::to_string(&json).map_err(|_| UNAVAILABLE)?;
    tx.execute(
        "INSERT INTO app_kv(key,value_type,value_json,updated_at) VALUES(?1,'String',?2,0)
         ON CONFLICT(key) DO UPDATE SET value_type='String',value_json=excluded.value_json,updated_at=0",
        params![LOCAL_ISSUES, value],
    )
    .map_err(|_| UNAVAILABLE)?;
    tx.commit().map_err(|_| UNAVAILABLE)?;
    Ok(counts)
}
