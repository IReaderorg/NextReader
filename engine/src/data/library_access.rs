//! The terminal cannot perform an interactive unlock. Accept an absent
//! profile or a well-formed disabled lock only, including legacy v1 settings.
use crate::data::{credentials::dpapi, ownership};
use serde::Deserialize;
use std::{
    fs::OpenOptions,
    io::{self, Read},
    path::Path,
};
use zeroize::Zeroizing;

const LOCKED: &str = "profile.locked";
pub const MAX_VAULT: u64 = 4 * 1024 * 1024;

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Privacy<'a> {
    version: u8,
    kind: &'a str,
    verifier: Option<&'a str>,
    device: bool,
    #[serde(default)]
    adult_lock: bool,
    timeout: &'a str,
    #[serde(rename = "covers")]
    _covers: bool,
    #[serde(rename = "secure")]
    _secure: bool,
}

fn disabled(value: &str) -> bool {
    if value.len() > 2048 {
        return false;
    }
    let Ok(profile) = serde_json::from_str::<Privacy>(value) else {
        return false;
    };
    profile.version == 1
        && profile.kind == "off"
        && profile.verifier.is_none()
        && !profile.device
        && !profile.adult_lock
        && matches!(
            profile.timeout,
            "immediate" | "minute" | "five" | "fifteen" | "hour" | "never"
        )
}

fn file(path: &Path) -> Result<Option<Zeroizing<Vec<u8>>>, String> {
    let opened = match ownership::open_single(path, OpenOptions::new().read(true)) {
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(LOCKED.into()),
        Ok(file) => file,
    };
    let mut bytes = Zeroizing::new(Vec::new());
    opened
        .take(MAX_VAULT + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| LOCKED)?;
    if bytes.is_empty() || bytes.len() as u64 > MAX_VAULT {
        return Err(LOCKED.into());
    }
    Ok(Some(bytes))
}

// Deserialize just the privacy namespace. A present null, an unknown key,
// a duplicate field or a damaged vault must never appear to be a fresh install.
#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields)]
struct LockNamespace {
    #[serde(
        rename = "nextreader.privacy.v1",
        default,
        deserialize_with = "required_string"
    )]
    value: Option<String>,
}

fn required_string<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    String::deserialize(d).map(Some)
}

#[derive(Deserialize)]
struct Vault {
    #[serde(default)]
    nextreader_lock: LockNamespace,
}

/// The server and CLI must distinguish a new profile from a damaged lock.
/// Read a single bounded regular file, then open the legacy or DPAPI envelope.
pub fn open_server_vault(path: &Path) -> Result<Option<Zeroizing<Vec<u8>>>, String> {
    let Some(raw) = file(path)? else {
        return Ok(None);
    };
    let bytes = Zeroizing::new(dpapi::unprotect_vault_bytes(&raw).map_err(|_| LOCKED)?);
    if bytes.iter().find(|c| !c.is_ascii_whitespace()) != Some(&b'{') {
        return Err(LOCKED.into());
    }
    Ok(Some(bytes))
}

/// Check each operation, so a lock enabled by the app applies to the next call.
pub fn require_terminal_access(root: &Path) -> Result<(), String> {
    if let Some(bytes) = open_server_vault(&root.join("vault.json"))? {
        let vault = serde_json::from_slice::<Vault>(&bytes).map_err(|_| LOCKED)?;
        if let Some(value) = vault.nextreader_lock.value
            && !disabled(&Zeroizing::new(value))
        {
            return Err(LOCKED.into());
        }
    }
    #[cfg(windows)]
    windows::require_access(root)?;
    #[cfg(not(windows))]
    if file(&root.join("vault.dpapi"))?.is_some() {
        return Err(LOCKED.into());
    }
    Ok(())
}

#[cfg(windows)]
mod windows;

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn disabled_legacy_and_enabled_or_malformed_profiles() {
        let mut valid = json!({"version":1,"kind":"off","device":false,"timeout":"five",
            "covers":true,"secure":true,"verifier":null});
        assert!(disabled(&valid.to_string()));
        for (key, value) in [
            ("kind", json!("pin")),
            ("verifier", json!("redacted")),
            ("version", json!(2)),
            ("device", json!(true)),
            ("timeout", json!("unknown")),
            ("adultLock", json!(true)),
            ("covers", json!("false")),
            ("unsupported", json!(true)),
        ] {
            let mut profile = valid.clone();
            profile[key] = value;
            assert!(!disabled(&profile.to_string()));
        }
        valid["adultLock"] = json!(false);
        assert!(disabled(&valid.to_string()));
    }
    #[test]
    fn ambiguous_records_and_malformed_envelopes_fail_closed() {
        let dir = tempfile::tempdir().expect("test");
        assert!(require_terminal_access(dir.path()).is_ok());
        let target = dir.path().join("vault.json");
        for input in [
            "",
            " ",
            "[]",
            "null",
            r#"{"nextreader_lock":null}"#,
            r#"{"nextreader_lock":{"nextreader.privacy.v1":null}}"#,
            r#"{"nextreader_lock":{"nextreader.privacy.v1":"invalid"}}"#,
        ] {
            std::fs::write(&target, input).expect("record");
            assert_eq!(
                require_terminal_access(dir.path()).expect_err("locked"),
                LOCKED
            );
        }
    }
}
