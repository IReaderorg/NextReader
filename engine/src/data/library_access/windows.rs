//! Read the same lock namespace as windows/runner/vault_store.cpp. Never
//! surface keys, decrypted credential values or file paths to terminal users.
use super::{LOCKED, Zeroizing, credential, disabled, dpapi, file};
use std::{
    collections::HashSet,
    ffi::OsString,
    os::windows::ffi::OsStringExt,
    path::{Path, PathBuf},
    ptr,
};
use windows_sys::{
    Win32::{
        System::Com::CoTaskMemFree,
        UI::Shell::{FOLDERID_LocalAppData, FOLDERID_RoamingAppData, SHGetKnownFolderPath},
    },
    core::GUID,
};

fn directory(id: &GUID) -> Result<PathBuf, String> {
    let mut buffer = ptr::null_mut();
    // SAFETY: valid folder identifier, current user and a writable output
    // pointer. Windows returns a NUL-terminated allocated path on success.
    let status = unsafe { SHGetKnownFolderPath(id, 0, ptr::null_mut(), &mut buffer) };
    let path = if status >= 0 && !buffer.is_null() {
        // SAFETY: keep the allocation alive until the path has been copied.
        unsafe {
            let mut size = 0;
            while *buffer.add(size) != 0 {
                size += 1;
            }
            OsString::from_wide(std::slice::from_raw_parts(buffer, size))
        }
    } else {
        OsString::new()
    };
    // SAFETY: the shell API requires this for either outcome, including NULL.
    unsafe { CoTaskMemFree(buffer.cast()) };
    if path.is_empty() {
        return Err(LOCKED.into());
    }
    Ok(PathBuf::from(path)
        .join("dev.nextreader")
        .join("NextReader"))
}

const PROFILE: &[u8] = b"nextreader.privacy.v1";
const SCOPED_PROFILE: &[u8] = b"nextreader_lock:nextreader.privacy.v1";

fn size(data: &mut &[u8]) -> Option<usize> {
    let (length, rest) = data.split_at_checked(4)?;
    *data = rest;
    Some(u32::from_le_bytes(length.try_into().ok()?) as usize)
}

fn field<'a>(data: &mut &'a [u8], limit: usize) -> Option<&'a [u8]> {
    let n = size(data)?;
    let (value, rest) = data.split_at_checked(n)?;
    if n > limit || value.contains(&0) {
        return None;
    }
    *data = rest;
    Some(value)
}

fn read_profile(folder: &Path) -> Result<Option<Zeroizing<String>>, String> {
    let Some(raw) = file(&folder.join("vault.dpapi"))? else {
        return Ok(None);
    };
    let entries = dpapi::native_vault(&raw).map_err(|_| LOCKED)?;
    let mut data = entries.as_slice();
    let count = size(&mut data).ok_or(LOCKED)?;
    if count > 4096 {
        return Err(LOCKED.into());
    }
    let mut keys = HashSet::with_capacity(count);
    let mut profile = None;
    for _ in 0..count {
        let key = field(&mut data, 512).ok_or(LOCKED)?;
        let value = field(&mut data, 128 * 1024).ok_or(LOCKED)?;
        // The Windows plugin normally writes an unscoped key. A second
        // spelling is a duplicate even when both records claim to be off.
        let key = if key == SCOPED_PROFILE { PROFILE } else { key };
        if key.is_empty() || !keys.insert(key) {
            return Err(LOCKED.into());
        }
        if key == PROFILE {
            let value = std::str::from_utf8(value).map_err(|_| LOCKED)?;
            profile = Some(Zeroizing::new(value.to_owned()));
        } else if key.starts_with(b"nextreader_lock:") || key.starts_with(b"nextreader.privacy.") {
            return Err(LOCKED.into());
        }
    }
    if !data.is_empty() {
        return Err(LOCKED.into());
    }
    Ok(profile)
}

fn check(folder: &Path) -> Result<(), String> {
    if read_profile(folder)?.is_some_and(|value| !disabled(&value)) {
        return Err(LOCKED.into());
    }
    Ok(())
}

pub(super) fn local_directory() -> Result<PathBuf, String> {
    directory(&FOLDERID_LocalAppData)
}

pub(super) fn protected_profile(root: &Path, local: &Path) -> Result<Zeroizing<String>, String> {
    // The Windows runner reads LocalAppData only. Never let a roaming copy
    // stand in for it or choose between two competing native stores.
    if root != local && file(&root.join("vault.dpapi"))?.is_some() {
        return Err(LOCKED.into());
    }
    let value = read_profile(local)?.ok_or(LOCKED)?;
    credential(&value).ok_or(LOCKED)?;
    Ok(value)
}

pub(super) fn is_desktop(root: &Path) -> Result<bool, String> {
    let app = directory(&FOLDERID_RoamingAppData)?;
    let resolved = |path: &Path| match path.canonicalize() {
        Ok(p) => Ok(Some(p)),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(_) => Err(LOCKED.to_owned()),
    };
    let Some(selected) = resolved(root)? else {
        return Ok(false);
    };
    Ok(resolved(&app)?.as_ref() == Some(&selected))
}

pub(super) fn require_access(root: &Path) -> Result<(), String> {
    check(root)?;
    // Only the roaming app profile shares the native LocalAppData vault.
    if is_desktop(root)? {
        check(&local_directory()?)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn encrypted_windows_store_rejects_enabled_corrupt_and_duplicate_settings() {
        let dir = tempfile::tempdir().expect("private native example");
        let target = dir.path().join("vault.dpapi");
        let off = serde_json::json!({"version":1,"kind":"off","device":false,
            "covers":false,"secure":false,"timeout":"five"})
        .to_string();
        let pin = serde_json::json!({"version":1,"kind":"pin","device":false,
            "covers":false,"secure":false,"timeout":"five","verifier":"synthetic"})
        .to_string();
        let row = |key: &[u8], settings: &str| {
            let mut data = vec![];
            for bytes in [key, settings.as_bytes()] {
                data.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
                data.extend_from_slice(bytes);
            }
            data
        };
        let single =
            |key: &[u8], value: &str| [1_u32.to_le_bytes().to_vec(), row(key, value)].concat();
        let duplicate = |key: &[u8]| {
            [
                2_u32.to_le_bytes().to_vec(),
                row(SCOPED_PROFILE, &off),
                row(key, &off),
            ]
            .concat()
        };
        for (plaintext, ok) in [
            (single(PROFILE, &pin), false),
            (single(PROFILE, &off), true),
            (single(PROFILE, "invalid"), false),
            (single(SCOPED_PROFILE, &pin), false),
            (single(SCOPED_PROFILE, &off), true),
            (single(SCOPED_PROFILE, "invalid"), false),
            (single(b"nextreader_lock:pin", &off), false),
            (single(b"nextreader.privacy.v2", &off), false),
            (single(b"nextreader_tracking:anilist", "unrelated"), true),
            (duplicate(SCOPED_PROFILE), false),
            (duplicate(PROFILE), false),
            (vec![1, 0, 0, 0], false),
        ] {
            std::fs::write(&target, dpapi::native_fixture(&plaintext)).expect("fixture");
            assert_eq!(check(dir.path()).is_ok(), ok);
        }
        let mut bytes = std::fs::read(&target).expect("sealed");
        bytes.truncate(12);
        std::fs::write(&target, bytes).expect("truncate");
        assert_eq!(check(dir.path()).expect_err("denied"), LOCKED);
    }
}
