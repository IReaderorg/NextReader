//! App lock verifier. Only this short PHC record lives in platform secure
//! storage. Untrusted records cannot select a KDF or its resource budget.
use argon2::{
    Algorithm, Argon2, Params, Version,
    password_hash::{Error, PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
};
use std::sync::Mutex;
use zeroize::Zeroizing;

const INVALID: &str = "Invalid local lock record.";
const ERROR: &str = "The local lock is unavailable.";
const PREFIX: &str = "$argon2id$v=19$m=19456,t=2,p=1$";
static HASH: Mutex<()> = Mutex::new(());

fn kdf() -> Result<Argon2<'static>, String> {
    let params = Params::new(19_456, 2, 1, Some(32)).map_err(|_| ERROR)?;
    Ok(Argon2::new(Algorithm::Argon2id, Version::V0x13, params))
}

fn bounded(secret: String) -> Result<Zeroizing<String>, String> {
    let bytes = Zeroizing::new(secret);
    if bytes.is_empty() || bytes.len() > 1024 {
        return Err("Invalid secret length.".into());
    }
    Ok(bytes)
}

pub(crate) fn create(secret: String) -> Result<String, String> {
    let secret = bounded(secret)?;
    let mut random = [0u8; 16];
    getrandom::fill(&mut random).map_err(|_| ERROR)?;
    let salt = SaltString::encode_b64(&random).map_err(|_| ERROR)?;
    let _guard = HASH.lock().map_err(|_| ERROR)?;
    let result = kdf()?
        .hash_password(secret.as_bytes(), &salt)
        .map_err(|_| ERROR)?;
    Ok(result.to_string())
}

pub(super) fn checked_verifier(verifier: &str) -> Result<PasswordHash<'_>, String> {
    let Some(rest) = verifier.strip_prefix(PREFIX) else {
        return Err(INVALID.into());
    };
    if rest.len() != 66 || rest.as_bytes()[22] != b'$' {
        return Err(INVALID.into());
    }
    let checked = PasswordHash::new(verifier).map_err(|_| INVALID)?;
    if checked.salt.is_none_or(|salt| salt.as_str().len() != 22)
        || checked.hash.is_none_or(|hash| hash.len() != 32)
    {
        return Err(INVALID.into());
    }
    Ok(checked)
}

pub(crate) fn verify(secret: String, verifier: &str) -> Result<bool, String> {
    let secret = bounded(secret)?;
    let checked = checked_verifier(verifier)?;
    let _guard = HASH.lock().map_err(|_| ERROR)?;
    match kdf()?.verify_password(secret.as_bytes(), &checked) {
        Ok(()) => Ok(true),
        Err(Error::Password) => Ok(false),
        Err(_) => Err(INVALID.into()),
    }
}
