//! Read the same lock namespace as windows/runner/vault_store.cpp. Never
//! surface keys, decrypted credential values or file paths to terminal users.
use super::{LOCKED, disabled, dpapi, file};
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

const PROFILE: &[u8] = b"nextreader_lock:nextreader.privacy.v1";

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

fn unlocked(mut data: &[u8]) -> Option<()> {
    let count = size(&mut data)?;
    if count > 4096 {
        return None;
    }
    let mut keys = HashSet::with_capacity(count);
    for _ in 0..count {
        let key = field(&mut data, 512)?;
        let value = field(&mut data, 128 * 1024)?;
        if key.is_empty() || !keys.insert(key) {
            return None;
        }
        if key.starts_with(b"nextreader_lock:")
            && (key != PROFILE || !disabled(std::str::from_utf8(value).ok()?))
        {
            return None;
        }
    }
    data.is_empty().then_some(())
}

fn check(folder: &Path) -> Result<(), String> {
    let Some(raw) = file(&folder.join("vault.dpapi"))? else {
        return Ok(());
    };
    let entries = dpapi::native_vault(&raw).map_err(|_| LOCKED)?;
    unlocked(&entries).ok_or_else(|| LOCKED.into())
}

pub(super) fn require_access(root: &Path) -> Result<(), String> {
    check(root)?;
    // Native stores its lock in LocalAppData but its library in the roaming
    // application support directory. Developer profiles never open that vault.
    let app = directory(&FOLDERID_RoamingAppData)?;
    let resolved = |path: &Path| match path.canonicalize() {
        Ok(p) => Ok(Some(p)),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(_) => Err(LOCKED.to_owned()),
    };
    if let Some(selected) = resolved(root)?
        && resolved(&app)?.as_ref() == Some(&selected)
    {
        check(&directory(&FOLDERID_LocalAppData)?)?;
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
        let row = |kind: &str| {
            let settings = serde_json::json!({"version":1,"kind":kind,"device":false,
                        "covers":false,"secure":false,"timeout":"five"})
            .to_string();
            let mut data = vec![];
            for bytes in [PROFILE, settings.as_bytes()] {
                data.extend_from_slice(&(bytes.len() as u32).to_le_bytes());
                data.extend_from_slice(bytes);
            }
            data
        };
        let single = |kind: &str| [1_u32.to_le_bytes().to_vec(), row(kind)].concat();
        for (plaintext, ok) in [
            (single("pin"), false),
            (single("off"), true),
            (
                [2_u32.to_le_bytes().to_vec(), row("off"), row("off")].concat(),
                false,
            ),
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
