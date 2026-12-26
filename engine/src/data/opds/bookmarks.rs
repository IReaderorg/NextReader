//! Profile-local shortcuts. Saving a location never authorizes a request.
use super::{INVALID, LIMIT, address, sha256_hex};
use crate::{
    data::{kv::LOCAL_OPDS, sqlite::SqliteLibrary},
    domain::OpdsSaved,
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};

const STORAGE: &str = "opds.storage";
const STALE: &str = "opds.stale";
const MAX_SAVED: usize = 24;
const MAX_ADDRESS: usize = 1024;

// Keep only simple catalog paths. Do this before URL normalization can hide
// empty userinfo, dot segments, escaped separators or path parameters.
fn catalog(raw: &str) -> Result<String, String> {
    if raw.len() > MAX_ADDRESS {
        return Err(LIMIT.into());
    }
    let (_, rest) = raw.split_once("://").ok_or(INVALID)?;
    let (authority, path) = rest.split_once('/').unwrap_or((rest, ""));
    if authority.is_empty()
        || raw.contains(['@', '?', '#', '%', '\\'])
        || raw.contains(char::is_whitespace)
        || path.split('/').any(|part| {
            matches!(part, "." | "..")
                || !part
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-' | b'.' | b'~'))
                || part
                    .to_ascii_lowercase()
                    .split(['_', '-', '.'])
                    .any(|word| {
                        matches!(
                            word,
                            "auth"
                                | "authorization"
                                | "bearer"
                                | "key"
                                | "apikey"
                                | "token"
                                | "accesstoken"
                                | "password"
                                | "secret"
                                | "signature"
                                | "session"
                                | "sessionid"
                                | "jsessionid"
                                | "sid"
                                | "credential"
                        )
                    })
        })
    {
        return Err(INVALID.into());
    }
    let url = address(raw)?;
    if url.as_str().len() > MAX_ADDRESS {
        return Err(LIMIT.into());
    }
    Ok(url.into())
}

fn valid_revision(value: &str) -> bool {
    value.len() == 32
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
}

// The stored nonce changes even after removing the last address. Bind the
// caller's review to the exact ordered snapshot and the active local profile.
fn review(db: &str, raw: &str) -> String {
    sha256_hex(format!("{LOCAL_OPDS}\0{db}\0{raw}").as_bytes())[..32].to_owned()
}

fn encode(state: &OpdsSaved) -> Result<String, String> {
    let json = serde_json::to_string(state).map_err(|_| STORAGE)?;
    serde_json::to_string(&json).map_err(|_| STORAGE.into())
}

fn read(conn: &Connection, db: &str) -> Result<OpdsSaved, String> {
    let raw = conn
        .query_row(
            "SELECT CASE WHEN value_type='String' AND updated_at=0 AND octet_length(value_json)<=25600
                    THEN value_json END FROM app_kv WHERE key=?1",
            [LOCAL_OPDS],
            |row| row.get::<_, String>(0),
        )
        .optional()
        .map_err(|_| STORAGE)?;
    let Some(raw) = raw else {
        return Ok(OpdsSaved {
            revision: review(db, ""),
            urls: vec![],
        });
    };
    let json: String = serde_json::from_str(&raw).map_err(|_| STORAGE)?;
    let mut state: OpdsSaved = serde_json::from_str(&json).map_err(|_| STORAGE)?;
    if !valid_revision(&state.revision) || state.urls.len() > MAX_SAVED || encode(&state)? != raw {
        return Err(STORAGE.into());
    }
    for (i, url) in state.urls.iter().enumerate() {
        if state.urls[..i].contains(url) || catalog(url).as_ref() != Ok(url) {
            return Err(STORAGE.into());
        }
    }
    state.revision = review(db, &raw);
    Ok(state)
}

pub fn saved(db: &str) -> Result<OpdsSaved, String> {
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    read(library.connection(), db)
}

pub fn change_saved(
    db: &str,
    url: String,
    remove: bool,
    revision: String,
) -> Result<OpdsSaved, String> {
    if !valid_revision(&revision) {
        return Err(INVALID.into());
    }
    let target = catalog(&url)?;
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| STORAGE)?;
    let mut state = read(&tx, db)?;
    if state.revision != revision {
        return Err(STALE.into());
    }
    match (remove, state.urls.iter().position(|saved| *saved == target)) {
        (true, Some(index)) => {
            state.urls.remove(index);
        }
        (true, None) => return Err(STALE.into()),
        (false, Some(_)) => return Ok(state),
        (false, None) if state.urls.len() == MAX_SAVED => return Err(LIMIT.into()),
        (false, None) => state.urls.push(target),
    }
    state.revision = tx
        .query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))
        .map_err(|_| STORAGE)?;
    let raw = encode(&state)?;
    state.revision = review(db, &raw);
    tx.execute(
        "INSERT INTO app_kv(key,value_type,value_json,updated_at) VALUES(?1,'String',?2,0)
         ON CONFLICT(key) DO UPDATE SET value_json=excluded.value_json",
        params![LOCAL_OPDS, raw],
    )
    .map_err(|_| STORAGE)?;
    tx.commit().map_err(|_| STORAGE)?;
    Ok(state)
}
