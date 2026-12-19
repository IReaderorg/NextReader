//! Device-backed keys for platforms that use the OS key store via Flutter.
use super::{INVALID, SqliteLibrary, validate_value};
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use ring::aead::{self, Aad, LessSafeKey, Nonce, UnboundKey};
use rusqlite::{Connection, TransactionBehavior};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use zeroize::Zeroizing;

const LOCKED: &str = "cloud.storage";
const PROOF: &str = "nextreader.device.v1";
const MAGIC: &[u8] = b"NRKV1";

fn keys() -> &'static Mutex<HashMap<String, Arc<LessSafeKey>>> {
    static KEYS: OnceLock<Mutex<HashMap<String, Arc<LessSafeKey>>>> = OnceLock::new();
    KEYS.get_or_init(Default::default)
}

fn id(conn: &Connection) -> Result<String, String> {
    let id: String = conn
        .query_row(
            "SELECT slot FROM device_vault WHERE singleton=1",
            [],
            |row| row.get(0),
        )
        .map_err(|_| LOCKED)?;
    if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(LOCKED.into());
    }
    Ok(id)
}

pub(crate) fn slot(db: &str) -> Result<String, String> {
    let mut library = SqliteLibrary::open(db)?;
    let conn = library.connection();
    conn.execute(
        "INSERT OR IGNORE INTO device_vault(singleton,slot) VALUES(1,hex(randomblob(16)))",
        [],
    )
    .map_err(|_| LOCKED)?;
    id(conn)
}

fn fresh(conn: &Connection) -> Result<bool, String> {
    conn.query_row(
        "SELECT proof IS NULL
             AND NOT EXISTS(SELECT 1 FROM cloud_credentials WHERE sealed IS NOT NULL)
             AND NOT EXISTS(SELECT 1 FROM tracker_accounts WHERE sealed IS NOT NULL)
         FROM device_vault WHERE singleton=1",
        [],
        |r| r.get(0),
    )
    .map_err(|_| LOCKED.into())
}

/// Only a brand new, unbound slot may be provisioned. The platform must
/// store and read back the value before calling unlock.
pub(crate) fn create(db: &str) -> Result<String, String> {
    let mut library = SqliteLibrary::open(db)?;
    if !fresh(library.connection())? {
        return Err(LOCKED.into());
    }
    let mut bytes = Zeroizing::new([0u8; 32]);
    getrandom::fill(bytes.as_mut()).map_err(|_| LOCKED)?;
    Ok(URL_SAFE_NO_PAD.encode(bytes.as_ref()))
}

pub(crate) fn unlock(db: &str, encoded: String) -> Result<(), String> {
    let encoded = Zeroizing::new(encoded);
    if encoded.len() != 43 {
        return Err(LOCKED.into());
    }
    let raw = Zeroizing::new(
        URL_SAFE_NO_PAD
            .decode(encoded.as_bytes())
            .map_err(|_| LOCKED)?,
    );
    let key = LessSafeKey::new(UnboundKey::new(&aead::AES_256_GCM, &raw).map_err(|_| LOCKED)?);
    let mut library = SqliteLibrary::open(db)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| LOCKED)?;
    let slot = id(&tx)?;
    if fresh(&tx)? {
        let proof = encrypt(&key, &slot, PROOF, PROOF)?;
        tx.execute("UPDATE device_vault SET proof=? WHERE singleton=1", [proof])
            .map_err(|_| LOCKED)?;
    }
    let proof: Vec<u8> = tx
        .query_row(
            "SELECT proof FROM device_vault WHERE singleton=1 AND length(proof)<128",
            [],
            |r| r.get(0),
        )
        .map_err(|_| LOCKED)?;
    if decrypt(&key, &slot, PROOF, &proof).map_err(|_| LOCKED)? != PROOF {
        return Err(LOCKED.into());
    }
    tx.commit().map_err(|_| LOCKED)?;
    let mut active = keys().lock().map_err(|_| LOCKED)?;
    if !active.contains_key(&slot) && active.len() >= 16 {
        return Err(LOCKED.into());
    }
    active.insert(slot, Arc::new(key));
    Ok(())
}

fn encrypt(key: &LessSafeKey, slot: &str, kind: &str, value: &str) -> Result<Vec<u8>, String> {
    validate_value(kind, value)?;
    let mut bytes = [0u8; aead::NONCE_LEN];
    getrandom::fill(&mut bytes).map_err(|_| LOCKED)?;
    let mut sealed = Zeroizing::new(value.as_bytes().to_vec());
    let context = format!("nextreader.v1/{slot}/{kind}");
    key.seal_in_place_append_tag(
        Nonce::assume_unique_for_key(bytes),
        Aad::from(context.as_bytes()),
        &mut *sealed,
    )
    .map_err(|_| LOCKED)?;
    Ok([MAGIC, &bytes, &sealed].concat())
}

fn decrypt(key: &LessSafeKey, slot: &str, kind: &str, raw: &[u8]) -> Result<String, String> {
    let (nonce, ciphertext) = raw
        .strip_prefix(MAGIC)
        .and_then(|raw| raw.split_first_chunk::<{ aead::NONCE_LEN }>())
        .ok_or(INVALID)?;
    let mut bytes = Zeroizing::new(ciphertext.to_vec());
    let context = format!("nextreader.v1/{slot}/{kind}");
    let data = key
        .open_in_place(
            Nonce::assume_unique_for_key(*nonce),
            Aad::from(context.as_bytes()),
            &mut bytes,
        )
        .map_err(|_| INVALID)?;
    let value = std::str::from_utf8(data).map_err(|_| INVALID)?;
    validate_value(kind, value)?;
    Ok(value.to_owned())
}

#[cfg(any(test, not(target_os = "windows")))]
fn active(conn: &Connection) -> Result<(String, Arc<LessSafeKey>), String> {
    let slot = id(conn)?;
    let key = keys()
        .lock()
        .map_err(|_| LOCKED)?
        .get(&slot)
        .cloned()
        .ok_or(LOCKED)?;
    Ok((slot, key))
}

#[cfg(not(target_os = "windows"))]
pub(super) fn require_unlocked(conn: &Connection) -> Result<(), String> {
    active(conn).map(|_| ())
}

#[cfg(any(test, not(target_os = "windows")))]
pub(super) fn seal(conn: &Connection, kind: &str, value: &str) -> Result<Vec<u8>, String> {
    let (slot, key) = active(conn)?;
    encrypt(&key, &slot, kind, value)
}

#[cfg(any(test, not(target_os = "windows")))]
pub(super) fn open(conn: &Connection, kind: &str, raw: &[u8]) -> Result<String, String> {
    let (slot, key) = active(conn)?;
    decrypt(&key, &slot, kind, raw)
}

#[cfg(all(test, not(target_os = "windows")))]
pub(crate) fn release_slot(id: &str) {
    keys().lock().expect("test key registry").remove(id);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tracking_context_keeps_large_metadata_private_and_prevents_reprovisioning() {
        let root = tempfile::tempdir().expect("temporary library");
        let db = root.path().join("tracking.sqlite").display().to_string();
        let id = slot(&db).expect("slot");
        unlock(&db, create(&db).expect("key")).expect("unlock");
        let mut library = SqliteLibrary::open(&db).expect("library");
        let conn = library.connection();
        let text = "秘密".repeat(36_000);
        let context = "tracking.v1/aniList/account-a";
        assert!(seal(conn, "drive", &text).is_err());
        let sealed = seal(conn, context, &text).expect("tracking snapshot");
        assert_eq!(open(conn, context, &sealed).expect("verify"), text);
        assert!(open(conn, "tracking.v1/aniList/account-b", &sealed).is_err());
        assert!(open(conn, "tracking.v1/kitsu/account-a", &sealed).is_err());
        conn.execute("INSERT INTO tracker_accounts(provider,revision,sealed) VALUES ('aniList',hex(randomblob(16)),?)",[sealed]).expect("store");
        conn.execute("UPDATE device_vault SET proof=NULL", [])
            .expect("damaged proof");
        keys().lock().expect("registry").remove(&id);
        assert!(create(&db).is_err());
    }

    #[test]
    fn key_is_scoped_verified_and_never_rotated_after_an_outage() {
        let root = tempfile::tempdir().expect("temp");
        let db = root.path().join("local.sqlite").display().to_string();
        let other = root.path().join("other.sqlite").display().to_string();
        let id = slot(&db).expect("slot");
        let key = create(&db).expect("provision fresh device");
        assert_ne!(id, slot(&other).expect("other slot"));
        let different = create(&other).expect("other");
        assert_eq!(id, slot(&db).expect("stable id"));
        unlock(&db, key.clone()).expect("unlock");
        assert!(create(&db).is_err());
        assert!(unlock(&db, different).is_err());
        let mut local = SqliteLibrary::open(&db).expect("db");
        let conn = local.connection();
        let first = seal(conn, "drive", "sample").expect("save");
        assert_ne!(first, seal(conn, "drive", "sample").expect("new nonce"));
        assert!(!first.windows(6).any(|s| s == b"sample"));
        assert!(open(conn, "community", &first).is_err());
        let mut damaged = first.clone();
        *damaged.last_mut().expect("tag") ^= 1;
        assert!(open(conn, "drive", &damaged).is_err());
        assert!(open(conn, "drive", b"plain").is_err());
        keys().lock().expect("registry").remove(&id);
        assert!(open(conn, "drive", &first).is_err());
        unlock(&db, key.clone()).expect("reopen");
        assert_eq!(open(conn, "drive", &first).expect("read"), "sample");
        unlock(&other, key).expect("separate slot");
        assert!(
            open(
                SqliteLibrary::open(&other).expect("other").connection(),
                "drive",
                &first
            )
            .is_err()
        );
    }
}
