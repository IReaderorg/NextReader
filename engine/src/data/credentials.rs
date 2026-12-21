//! Device-bound credentials shared between account adapters. Windows and its
//! web server use DPAPI. Other native clients unlock a per-library key.

use super::sqlite::{SqliteLibrary, db_error};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use zeroize::Zeroizing;

pub(crate) mod device;
pub mod dpapi;

pub const KEYS: [&str; 2] = [
    "storage.googleDriveTokens.v1",
    "community.supabaseSession.v1",
];
const MAX_CREDENTIAL_BYTES: usize = 64 * 1024;
const INVALID: &str = "Could not verify the encrypted cloud credential.";

fn validate_key(key: &str) -> Result<(), String> {
    if !KEYS.contains(&key) {
        return Err("Invalid cloud credential key.".into());
    }
    Ok(())
}

// A tracker snapshot also holds up to one million UTF-16 code units
// of private account and link metadata. Other credentials keep the 64 KiB cap.
const TRACKER_CONTEXT: &str = "tracking.v1/";
const MAX_TRACKER_BYTES: usize = 3 * 1024 * 1024;

fn validate_value(kind: &str, value: &str) -> Result<(), String> {
    let limit = if kind.starts_with(TRACKER_CONTEXT) {
        MAX_TRACKER_BYTES
    } else {
        MAX_CREDENTIAL_BYTES
    };
    if value.is_empty() || value.len() > limit || value.contains('\0') {
        return Err("Invalid cloud credential value.".into());
    }
    Ok(())
}

#[cfg(not(target_os = "windows"))]
use device::{open, seal};

#[cfg(target_os = "windows")]
fn seal(_conn: &Connection, key: &str, value: &str) -> Result<Vec<u8>, String> {
    validate_value(key, value)?;
    // Include the account type in the encrypted payload to prevent accidental
    // reuse of a valid Drive secret as a Supabase session, or vice versa.
    let contents = Zeroizing::new(format!("{key}\0{value}"));
    dpapi::protect_vault_bytes(contents.as_bytes())
}

#[cfg(target_os = "windows")]
fn open(_conn: &Connection, key: &str, sealed: &[u8]) -> Result<String, String> {
    // The file vault accepts its historical JSON format. New SQL rows never do.
    if !sealed.starts_with(dpapi::DPAPI_MAGIC) {
        return Err(INVALID.into());
    }
    let contents = Zeroizing::new(dpapi::unprotect_vault_bytes(sealed).map_err(|_| INVALID)?);
    let (bound, value) = std::str::from_utf8(&contents)
        .ok()
        .and_then(|text| text.split_once('\0'))
        .ok_or(INVALID)?;
    if bound != key {
        return Err(INVALID.into());
    }
    validate_value(key, value)?;
    Ok(value.to_owned())
}

// Separate namespace from both the app account and tracker credentials.
// No public credential key permits reading this session.
pub(super) fn seal_personal(conn: &Connection, value: &str) -> Result<Vec<u8>, String> {
    seal(conn, "private.supabaseSession.v1", value)
}

pub(super) fn open_personal(conn: &Connection, sealed: &[u8]) -> Result<Zeroizing<String>, String> {
    open(conn, "private.supabaseSession.v1", sealed).map(Zeroizing::new)
}

/// Bind a private tracking snapshot to its provider and opaque row revision.
/// There is no client-facing generic key or decryption operation.
pub(super) fn seal_tracker(
    conn: &Connection,
    provider: &str,
    revision: &str,
    value: &str,
) -> Result<Vec<u8>, String> {
    seal(
        conn,
        &format!("{TRACKER_CONTEXT}{provider}/{revision}"),
        value,
    )
}

pub(super) fn open_tracker(
    conn: &Connection,
    provider: &str,
    revision: &str,
    sealed: &[u8],
) -> Result<Zeroizing<String>, String> {
    if sealed.len() > MAX_TRACKER_BYTES + MAX_CREDENTIAL_BYTES {
        return Err(INVALID.into());
    }
    open(
        conn,
        &format!("{TRACKER_CONTEXT}{provider}/{revision}"),
        sealed,
    )
    .map(Zeroizing::new)
}

/// Check the host's process-local key without opening or returning any secret.
#[cfg(not(windows))]
pub fn check_device_vault(db: &str) -> Result<(), String> {
    let mut library = SqliteLibrary::open(db)?;
    require_unlocked(library.connection())
}

pub(super) fn require_unlocked(_conn: &Connection) -> Result<(), String> {
    #[cfg(not(target_os = "windows"))]
    device::require_unlocked(_conn)?;
    Ok(())
}

// Absence permits a one-time import. A present row containing NULL is a
// tombstone and only an explicit sign-in may replace it.
fn envelope(conn: &Connection, key: &str) -> Result<Option<Option<Vec<u8>>>, String> {
    conn.query_row(
        "SELECT CASE WHEN length(sealed)>131072 THEN x'' ELSE sealed END
         FROM cloud_credentials WHERE key=?",
        [key],
        |row| row.get(0),
    )
    .optional()
    .map_err(db_error)
}

/// Identifies an account transition without opening a credential. Safe to
/// compare inside the transaction that commits a remote response.
pub(crate) fn stamp_in(conn: &Connection, key: &str) -> Result<Option<[u8; 32]>, String> {
    use sha2::{Digest, Sha256};
    validate_key(key)?;
    Ok(envelope(conn, key)?
        .flatten()
        .map(|bytes| Sha256::digest(bytes).into()))
}

fn stored(conn: &Connection, key: &str) -> Result<Option<Option<String>>, String> {
    envelope(conn, key)?
        .map(|sealed| {
            sealed
                .as_deref()
                .map(|raw| open(conn, key, raw))
                .transpose()
        })
        .transpose()
}

pub fn read(db: &str, key: &str) -> Result<Option<String>, String> {
    validate_key(key)?;
    let mut library = SqliteLibrary::open(db)?;
    read_in(library.connection(), key)
}

pub(crate) fn read_in(conn: &Connection, key: &str) -> Result<Option<String>, String> {
    validate_key(key)?;
    require_unlocked(conn)?;
    Ok(stored(conn, key)?.flatten())
}

enum Change {
    Set,
    Import,
    Compare(Option<String>),
}

fn write(db: &str, key: &str, value: Option<String>, change: Change) -> Result<bool, String> {
    write_with(db, key, value, change, |_| Ok(()))
}

fn write_with(
    db: &str,
    key: &str,
    value: Option<String>,
    change: Change,
    apply: impl FnOnce(&Connection) -> Result<(), String>,
) -> Result<bool, String> {
    validate_key(key)?;
    let value = value.map(Zeroizing::new);
    let mut library = SqliteLibrary::open(db)?;
    // SQLite serializes refresh, import and sign-out even across processes.
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(db_error)?;
    require_unlocked(&tx)?;
    match change {
        Change::Import if stored(&tx, key)?.is_some() => return Ok(false),
        Change::Compare(expected) if stored(&tx, key)?.flatten() != expected => return Ok(false),
        _ => {}
    }
    let sealed = value
        .as_ref()
        .map(|secret| seal(&tx, key, secret))
        .transpose()?;
    tx.execute(
        "INSERT INTO cloud_credentials(key, sealed) VALUES (?1, ?2)
         ON CONFLICT(key) DO UPDATE SET sealed=excluded.sealed",
        params![key, sealed],
    )
    .map_err(db_error)?;
    let verified = stored(&tx, key)?.ok_or(INVALID)?.map(Zeroizing::new);
    if verified != value {
        return Err(INVALID.into());
    }
    apply(&tx)?;
    tx.commit().map_err(db_error)?;
    Ok(true)
}

pub fn replace(db: &str, key: &str, value: Option<String>) -> Result<(), String> {
    write(db, key, value, Change::Set).map(|_| ())
}

pub fn import(db: &str, key: &str, value: String) -> Result<(), String> {
    write(db, key, Some(value), Change::Import).map(|_| ())
}

pub fn replace_if_unchanged(
    db: &str,
    key: &str,
    expected: Option<String>,
    value: Option<String>,
) -> Result<bool, String> {
    replace_with(db, key, expected, value, |_| Ok(()))
}

/// Changes account metadata and credentials together. The callback may only
/// issue local statements on the supplied transaction.
pub(crate) fn replace_with(
    db: &str,
    key: &str,
    expected: Option<String>,
    value: Option<String>,
    apply: impl FnOnce(&Connection) -> Result<(), String>,
) -> Result<bool, String> {
    write_with(db, key, value, Change::Compare(expected), apply)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "windows")]
    #[test]
    fn account_changes_and_credential_commits_share_one_transaction() {
        let dir = tempfile::tempdir().expect("temporary library");
        let db = dir.path().join("library.sqlite3").display().to_string();
        let key = KEYS[0];
        replace(&db, key, Some("before".into())).expect("initial");
        let failed = replace_with(
            &db,
            key,
            Some("before".into()),
            Some("discard".into()),
            |conn| {
                conn.execute("CREATE TABLE test_account(id)", [])
                    .map_err(db_error)?;
                Err("stale".into())
            },
        );
        assert_eq!(failed, Err("stale".into()));
        assert_eq!(
            read(&db, key).expect("rolled back").as_deref(),
            Some("before")
        );
        assert!(!replace_with(&db, key, None, None, |_| panic!("must not run")).expect("stale"));
        assert!(
            replace_with(&db, key, Some("before".into()), None, |conn| {
                conn.execute("CREATE TABLE test_account(id)", [])
                    .map_err(db_error)?;
                Ok(())
            })
            .expect("logout")
        );
        assert_eq!(read(&db, key).expect("disconnected"), None);
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn concurrent_token_refresh_cannot_overwrite_a_newer_session_or_sign_out() {
        let dir = tempfile::tempdir().expect("temporary library");
        let db = dir.path().join("library.sqlite3").display().to_string();
        let key = KEYS[0];
        assert!(
            replace_if_unchanged(&db, key, None, Some("current".into())).expect("first session")
        );
        let updated = std::thread::scope(|scope| {
            let tasks = ["first", "second"].map(|value| {
                let db = &db;
                scope.spawn(move || {
                    replace_if_unchanged(db, key, Some("current".into()), Some(value.into()))
                        .expect("refresh")
                })
            });
            tasks
                .into_iter()
                .map(|task| task.join().expect("worker"))
                .filter(|result| *result)
                .count()
        });
        assert_eq!(updated, 1);
        let current = read(&db, key).expect("winner");
        assert!(replace_if_unchanged(&db, key, current.clone(), None).expect("sign out"));
        assert!(
            !replace_if_unchanged(&db, key, current, Some("late".into())).expect("late refresh")
        );
        assert_eq!(read(&db, key).expect("still signed out"), None);
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn encrypted_credentials_migrate_once_and_revoke_across_clients() {
        use crate::data::{backup, kv, sqlite::evict_path};
        use rusqlite::Connection;
        let dir = tempfile::tempdir().expect("temporary library");
        let db = dir.path().join("library.sqlite3").display().to_string();
        kv::set(
            &db,
            "flutter.theme".into(),
            "String".into(),
            "\"dark\"".into(),
        )
        .expect("user setting");
        let sql = Connection::open(&db).expect("open library");
        sql.execute_batch("DROP TABLE IF EXISTS cloud_credentials; PRAGMA user_version=9;")
            .expect("version 9");
        let key = KEYS[0];
        let value = "synthetic-device-session";
        import(&db, key, value.into()).expect("migrate from previous store");
        assert_eq!(read(&db, key).expect("get").as_deref(), Some(value));
        let sealed: Vec<u8> = sql
            .query_row(
                "SELECT sealed FROM cloud_credentials WHERE key=?",
                [key],
                |row| row.get(0),
            )
            .expect("ciphertext");
        assert!(sealed.starts_with(b"NRDPAPI1"));
        assert!(
            !sealed
                .windows(value.len())
                .any(|bytes| bytes == value.as_bytes())
        );
        assert_eq!(kv::get_all(&db).expect("ordinary preferences").len(), 1);
        replace(&db, key, Some("newer".into())).expect("rotate");
        import(&db, key, "older".into()).expect("retry prior upgrade");
        assert_eq!(
            read(&db, key).expect("read after retry").as_deref(),
            Some("newer")
        );
        assert_eq!(read(&db, KEYS[1]).expect("independent key"), None);
        let archive = backup::export(&db).expect("create backup");
        let path = dir.path().join("library.nrb");
        std::fs::write(&path, archive).expect("write backup");
        let other = dir.path().join("other.db").display().to_string();
        backup::restore(&other, &path.display().to_string(), true).expect("restore");
        assert_eq!(
            read(&other, key).expect("credentials excluded from backup"),
            None
        );
        replace(&db, key, None).expect("revoke");
        evict_path(&db);
        import(&db, key, "stale".into()).expect("legacy user preferences reappear");
        assert_eq!(read(&db, key).expect("after restart"), None);
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn invalid_keys_or_corrupt_envelopes_never_leak_or_destroy_credentials() {
        use rusqlite::Connection;
        let dir = tempfile::tempdir().expect("temporary library");
        let db = dir.path().join("library.sqlite3").display().to_string();
        let key = KEYS[0];
        replace(&db, key, Some("original".into())).expect("store");
        assert!(replace(&db, "wrong", Some("rejected".into())).is_err());
        assert!(replace(&db, key, Some("x".repeat(65537))).is_err());
        assert!(replace(&db, key, Some("x\0".into())).is_err());
        assert_eq!(
            read(&db, key).expect("original kept").as_deref(),
            Some("original")
        );
        let sql = Connection::open(&db).expect("open library");
        sql.execute("INSERT INTO cloud_credentials (key,sealed) SELECT ?,sealed FROM cloud_credentials WHERE key=?", [KEYS[1], key]).expect("simulate swapped row");
        assert!(read(&db, KEYS[1]).is_err());
        for damaged in [b"unsealed".as_slice(), b"NRDPAPI1corrupt".as_slice()] {
            sql.execute(
                "UPDATE cloud_credentials SET sealed=?1 WHERE key=?2",
                rusqlite::params![damaged, key],
            )
            .expect("simulate damaged row");
            assert!(read(&db, key).is_err());
            assert!(import(&db, key, "legacy".into()).is_err());
            assert!(read(&db, key).is_err());
        }
    }

    #[cfg(not(target_os = "windows"))]
    #[test]
    fn never_falls_back_to_plaintext_on_unsupported_hosts() {
        assert!(replace(":memory:", KEYS[0], Some("test".into())).is_err());
        assert!(read(":memory:", KEYS[0]).is_err());
        assert!(import(":memory:", KEYS[0], "test".into()).is_err());
    }
}
