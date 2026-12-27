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

fn privacy(value: &str) -> Option<Privacy<'_>> {
    if value.len() > 2048 {
        return None;
    }
    let profile = serde_json::from_str::<Privacy>(value).ok()?;
    (profile.version == 1
        && matches!(
            profile.timeout,
            "immediate" | "minute" | "five" | "fifteen" | "hour" | "never"
        ))
    .then_some(profile)
}

fn disabled(value: &str) -> bool {
    privacy(value).is_some_and(|profile| {
        profile.kind == "off"
            && profile.verifier.is_none()
            && !profile.device
            && !profile.adult_lock
    })
}

#[cfg(windows)]
fn credential(value: &str) -> Option<(&str, &str)> {
    let profile = privacy(value)?;
    let verifier = profile.verifier?;
    if !matches!(profile.kind, "pin" | "password") {
        return None;
    }
    crate::data::lock::checked_verifier(verifier)
        .ok()
        .map(|_| (profile.kind, verifier))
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

fn server_lock(root: &Path) -> Result<Option<Zeroizing<String>>, String> {
    let Some(bytes) = open_server_vault(&root.join("vault.json"))? else {
        return Ok(None);
    };
    let vault = serde_json::from_slice::<Vault>(&bytes).map_err(|_| LOCKED)?;
    Ok(vault.nextreader_lock.value.map(Zeroizing::new))
}

fn require_unlocked_server(root: &Path) -> Result<(), String> {
    if server_lock(root)?.is_some_and(|value| !disabled(&value)) {
        return Err(LOCKED.into());
    }
    Ok(())
}

fn require_unlocked_native(root: &Path) -> Result<(), String> {
    #[cfg(windows)]
    windows::require_access(root)?;
    #[cfg(not(windows))]
    if file(&root.join("vault.dpapi"))?.is_some() {
        return Err(LOCKED.into());
    }
    Ok(())
}

/// A terminal cannot show either client's unlock prompt. Check both every time.
pub fn require_terminal_access(root: &Path) -> Result<(), String> {
    require_unlocked_server(root)?;
    require_unlocked_native(root)
}

/// Retain a desktop launcher lease while its own unlock screen is in use.
/// A shared Windows profile may have multiple native windows, or one server.
/// Other server roots retain their existing reader and terminal sharing.
pub fn server_lease(root: &Path) -> Result<std::sync::Arc<std::fs::File>, String> {
    #[cfg(windows)]
    let desktop = windows::is_desktop(root)?;
    #[cfg(not(windows))]
    let desktop = false;
    let owner = if desktop {
        ownership::claim(root)?
    } else {
        ownership::shared(root)?
    };
    require_unlocked_native(root)?;
    Ok(owner)
}

#[cfg(windows)]
mod windows;

#[cfg(windows)]
fn native_lease(
    root: &Path,
    native_folder: impl FnOnce() -> Result<std::path::PathBuf, String>,
    secret: Option<Zeroizing<String>>,
) -> Result<Option<std::sync::Arc<std::fs::File>>, String> {
    let owner = ownership::shared(root)?;
    let server = server_lock(root)?;
    if secret.is_none() && server.as_ref().is_none_or(|value| disabled(value)) {
        return Ok(Some(owner));
    }
    // A single protected profile keeps its original unlock surface. Only the
    // two-lock case needs browser authentication before the normal native gate.
    let server = server.ok_or(LOCKED)?;
    let (kind, verifier) = credential(&server).ok_or(LOCKED)?;
    let local = native_folder()?;
    let native = windows::protected_profile(root, &local)?;
    let mut secret = secret.ok_or("profile.dualPin")?;
    let valid = match kind {
        "pin" => (4..=6).contains(&secret.len()) && secret.bytes().all(|b| b.is_ascii_digit()),
        "password" => {
            secret.len() <= 1024 && secret.chars().count() >= 4 && !secret.trim().is_empty()
        }
        _ => false,
    };
    if !valid
        || !crate::data::lock::verify(std::mem::take(&mut *secret), verifier).map_err(|_| LOCKED)?
    {
        return Ok(None);
    }
    // Other native windows can hold shared leases. Require both records to
    // survive verification unchanged, then retain this very lease at startup.
    if server_lock(root)?.as_deref().map(String::as_str) != Some(server.as_str())
        || windows::protected_profile(root, &local)?.as_str() != native.as_str()
    {
        return Err(LOCKED.into());
    }
    Ok(Some(owner))
}

#[cfg(windows)]
fn admit_desktop(db: &str, secret: Option<Zeroizing<String>>) -> Result<bool, String> {
    static READER: std::sync::OnceLock<std::sync::Arc<std::fs::File>> = std::sync::OnceLock::new();
    let path = Path::new(db);
    let root = path.parent().ok_or(LOCKED)?;
    if !ownership::is_profile(path) || !windows::is_desktop(root)? {
        return Err(LOCKED.into());
    }
    // A retry after a refused launch must perform the full check again.
    let Some(owner) = native_lease(root, windows::local_directory, secret)? else {
        return Ok(false);
    };
    if !std::sync::Arc::ptr_eq(READER.get_or_init(|| owner.clone()), &owner) {
        return Err(LOCKED.into());
    }
    Ok(true)
}

#[cfg(windows)]
pub fn claim_desktop(db: &str) -> Result<(), String> {
    admit_desktop(db, None)?
        .then_some(())
        .ok_or_else(|| LOCKED.into())
}

/// Authenticate the browser credential only. Flutter still requires the
/// native unlock and must never treat this result as an unlocked library.
#[cfg(windows)]
pub fn claim_desktop_with_pin(db: &str, pin: String) -> Result<bool, String> {
    admit_desktop(db, Some(Zeroizing::new(pin)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[cfg(windows)]
    fn web_fixture(file: &Path, value: &str) {
        let raw = json!({"nextreader_lock":{"nextreader.privacy.v1":value}}).to_string();
        std::fs::write(
            file,
            dpapi::protect_vault_bytes(raw.as_bytes()).expect("seal"),
        )
        .expect("web lock");
    }

    #[cfg(windows)]
    fn native_fixture(file: &Path, value: &str) {
        let mut plain = 1u32.to_le_bytes().to_vec();
        for entry in [b"nextreader.privacy.v1".as_slice(), value.as_bytes()] {
            plain.extend((entry.len() as u32).to_le_bytes());
            plain.extend(entry);
        }
        std::fs::write(file, dpapi::native_fixture(&plain)).expect("native lock");
    }

    #[cfg(windows)]
    #[test]
    fn native_and_web_profiles_keep_their_own_unlock_surface() {
        let dir = tempfile::tempdir().expect("private Windows profile");
        let root = dir.path();
        let server_file = root.join("vault.json");
        let native_file = root.join("vault.dpapi");
        let profile = |kind: &str| {
            json!({"version":1,"kind":kind,"device":false,
          "verifier":(kind=="pin").then_some("synthetic"),"timeout":"five",
          "covers":true,"secure":true})
            .to_string()
        };
        let write_web = |kind| web_fixture(&server_file, &profile(kind));
        let write_native = |kind| native_fixture(&native_file, &profile(kind));
        let launch_native =
            || native_lease(root, || Ok(root.to_owned()), None)?.ok_or_else(|| LOCKED.to_owned());
        write_web("off");
        write_native("pin");
        let original = std::fs::read(&native_file).expect("native bytes");
        assert!(launch_native().is_ok());
        assert_eq!(
            server_lease(root).expect_err("native prompt required"),
            LOCKED
        );
        assert!(require_terminal_access(root).is_err());
        assert_eq!(std::fs::read(&native_file).expect("unchanged"), original);
        write_native("off");
        write_web("pin");
        let original = std::fs::read(&server_file).expect("web bytes");
        assert_eq!(
            launch_native().expect_err("browser prompt required"),
            LOCKED
        );
        assert!(server_lease(root).is_ok());
        assert!(require_terminal_access(root).is_err());
        assert_eq!(std::fs::read(&server_file).expect("unchanged"), original);
        // Neither launcher can silently discard the other credential.
        write_native("pin");
        assert_eq!(launch_native().expect_err("both locked"), LOCKED);
        assert_eq!(server_lease(root).expect_err("both locked"), LOCKED);
        assert!(require_terminal_access(root).is_err());
        assert_eq!(std::fs::read(&server_file).expect("still intact"), original);
        write_web("off");
        write_native("off");
        let window = launch_native().expect("first native window");
        let other = launch_native().expect("second native window");
        assert!(ownership::claim(root).is_err());
        drop(window);
        assert!(ownership::claim(root).is_err());
        drop(other);
        drop(ownership::claim(root).expect("native windows closed"));
        assert!(require_terminal_access(root).is_ok());
    }

    #[cfg(windows)]
    #[test]
    fn dual_credentials_require_the_browser_secret_and_preserve_both_windows_vaults() {
        let roaming = tempfile::tempdir().expect("synthetic roaming folder");
        let local = tempfile::tempdir().expect("synthetic local folder");
        let root = roaming.path();
        let server_file = root.join("vault.json");
        let native_file = local.path().join("vault.dpapi");
        let profile = |kind: &str, secret: &str| {
            let verifier = crate::data::lock::create(secret.into()).expect("test verifier");
            json!({"version":1,"kind":kind,"device":false,"verifier":verifier,
                "timeout":"five","covers":true,"secure":true})
            .to_string()
        };
        let attempt = |secret: Option<&str>| {
            native_lease(
                root,
                || Ok(local.path().to_owned()),
                secret.map(|s| Zeroizing::new(s.to_owned())),
            )
        };
        web_fixture(&server_file, &profile("pin", "1234"));
        assert_eq!(attempt(Some("1234")).expect_err("browser only"), LOCKED);
        native_fixture(&native_file, "invalid");
        assert_eq!(attempt(None).expect_err("damaged native profile"), LOCKED);
        assert_eq!(attempt(Some("1234")).expect_err("invalid record"), LOCKED);
        native_fixture(&native_file, &profile("pin", "5678"));
        for secret in ["1234", " browser password "] {
            if secret != "1234" {
                web_fixture(&server_file, &profile("password", secret));
            }
            let web = std::fs::read(&server_file).expect("web fixture");
            let native = std::fs::read(&native_file).expect("native fixture");
            assert_eq!(attempt(None).expect_err("needs both"), "profile.dualPin");
            assert!(attempt(Some("5678")).expect("native PIN alone").is_none());
            drop(ownership::claim(root).expect("failed authentication released the lease"));
            let owner = attempt(Some(secret))
                .expect("valid web secret")
                .expect("native gate still required");
            assert!(ownership::claim(root).is_err());
            assert!(require_terminal_access(root).is_err());
            assert_eq!(
                attempt(None).expect_err("independent window"),
                "profile.dualPin"
            );
            assert_eq!(std::fs::read(&server_file).expect("web unchanged"), web);
            assert_eq!(
                std::fs::read(&native_file).expect("native unchanged"),
                native
            );
            drop(owner);
        }
        std::fs::copy(&native_file, root.join("vault.dpapi")).expect("conflicting copy");
        assert_eq!(
            attempt(Some(" browser password ")).expect_err("ambiguous native storage"),
            LOCKED
        );
    }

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
