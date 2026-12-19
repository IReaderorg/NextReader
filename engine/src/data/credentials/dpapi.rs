//! Windows DPAPI (`CryptProtectData` / `CryptUnprotectData`) envelope for the
//! Windows cloud credentials and legacy vault file. Uses standard Win32 `crypt32.dll`
//! directly with zero extra crate dependencies.

pub(super) const DPAPI_MAGIC: &[u8; 8] = b"NRDPAPI1";

#[cfg(target_os = "windows")]
mod imp {
    use super::DPAPI_MAGIC;
    use std::ffi::c_void;
    use std::ptr;

    const CRYPTPROTECT_UI_FORBIDDEN: u32 = 0x01;
    const ENTROPY: &[u8] = b"NextReader.ServerVault.v1";

    #[repr(C)]
    struct DataBlob {
        cb_data: u32,
        pb_data: *mut u8,
    }

    #[link(name = "crypt32")]
    unsafe extern "system" {
        fn CryptProtectData(
            p_data_in: *const DataBlob,
            sz_data_descr: *const u16,
            p_optional_entropy: *const DataBlob,
            pv_reserved: *mut c_void,
            p_prompt_struct: *mut c_void,
            dw_flags: u32,
            p_data_out: *mut DataBlob,
        ) -> i32;

        fn CryptUnprotectData(
            p_data_in: *const DataBlob,
            ppsz_data_descr: *mut *mut u16,
            p_optional_entropy: *const DataBlob,
            pv_reserved: *mut c_void,
            p_prompt_struct: *mut c_void,
            dw_flags: u32,
            p_data_out: *mut DataBlob,
        ) -> i32;
    }

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn LocalFree(h_mem: *mut c_void) -> *mut c_void;
    }

    pub fn protect(plaintext: &[u8]) -> Result<Vec<u8>, String> {
        seal(plaintext, DPAPI_MAGIC, ENTROPY)
    }

    pub(super) fn seal(plaintext: &[u8], header: &[u8], purpose: &[u8]) -> Result<Vec<u8>, String> {
        let len = u32::try_from(plaintext.len()).map_err(|_| "vault payload too large")?;
        let input = DataBlob {
            cb_data: len,
            pb_data: plaintext.as_ptr() as *mut u8,
        };
        let entropy = DataBlob {
            cb_data: purpose.len() as u32,
            pb_data: purpose.as_ptr() as *mut u8,
        };
        let mut output = DataBlob {
            cb_data: 0,
            pb_data: ptr::null_mut(),
        };
        let ok = unsafe {
            CryptProtectData(
                &input,
                ptr::null(),
                &entropy,
                ptr::null_mut(),
                ptr::null_mut(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        if ok == 0 || output.pb_data.is_null() {
            return Err("Windows DPAPI CryptProtectData failed".into());
        }
        let cipher_slice =
            unsafe { std::slice::from_raw_parts(output.pb_data, output.cb_data as usize) };
        let mut out = Vec::with_capacity(header.len() + cipher_slice.len());
        out.extend_from_slice(header);
        out.extend_from_slice(cipher_slice);
        unsafe {
            ptr::write_bytes(output.pb_data, 0, output.cb_data as usize);
            LocalFree(output.pb_data.cast());
        }
        Ok(out)
    }

    pub fn unprotect(raw: &[u8]) -> Result<Vec<u8>, String> {
        if let Some(cipher) = raw.strip_prefix(DPAPI_MAGIC) {
            return open(cipher, ENTROPY);
        }
        // Transparent migration for legacy unencrypted JSON vault files.
        Ok(raw.to_vec())
    }

    pub(super) fn open(cipher: &[u8], purpose: &[u8]) -> Result<Vec<u8>, String> {
        let len = u32::try_from(cipher.len()).map_err(|_| "vault payload too large")?;
        let input = DataBlob {
            cb_data: len,
            pb_data: cipher.as_ptr() as *mut u8,
        };
        let entropy = DataBlob {
            cb_data: purpose.len() as u32,
            pb_data: purpose.as_ptr() as *mut u8,
        };
        let mut output = DataBlob {
            cb_data: 0,
            pb_data: ptr::null_mut(),
        };
        let ok = unsafe {
            CryptUnprotectData(
                &input,
                ptr::null_mut(),
                &entropy,
                ptr::null_mut(),
                ptr::null_mut(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        if ok == 0 || output.pb_data.is_null() {
            return Err("Windows DPAPI CryptUnprotectData failed".into());
        }
        let plain_slice =
            unsafe { std::slice::from_raw_parts(output.pb_data, output.cb_data as usize) };
        let out = plain_slice.to_vec();
        unsafe {
            ptr::write_bytes(output.pb_data, 0, output.cb_data as usize);
            LocalFree(output.pb_data.cast());
        }
        Ok(out)
    }
}

#[cfg(windows)]
const NATIVE_PURPOSE: &[u8] = b"NextReader.Vault.v1";
#[cfg(windows)]
const NATIVE_HEADER: &[u8] = b"NRVAULT1";

#[cfg(windows)]
pub(crate) fn native_vault(raw: &[u8]) -> Result<zeroize::Zeroizing<Vec<u8>>, String> {
    let cipher = raw.strip_prefix(NATIVE_HEADER).ok_or("profile.locked")?;
    imp::open(cipher, NATIVE_PURPOSE).map(zeroize::Zeroizing::new)
}

#[cfg(all(test, windows))]
pub(crate) fn native_fixture(raw: &[u8]) -> Vec<u8> {
    imp::seal(raw, NATIVE_HEADER, NATIVE_PURPOSE).expect("temporary native vault")
}

#[cfg(not(target_os = "windows"))]
mod imp {
    use super::DPAPI_MAGIC;

    pub fn protect(plaintext: &[u8]) -> Result<Vec<u8>, String> {
        Ok(plaintext.to_vec())
    }

    pub fn unprotect(raw: &[u8]) -> Result<Vec<u8>, String> {
        if raw.starts_with(DPAPI_MAGIC) {
            return Err("Windows DPAPI-encrypted vault cannot be decrypted on this OS".into());
        }
        Ok(raw.to_vec())
    }
}

pub fn protect_vault_bytes(plaintext: &[u8]) -> Result<Vec<u8>, String> {
    imp::protect(plaintext)
}

pub fn unprotect_vault_bytes(raw: &[u8]) -> Result<Vec<u8>, String> {
    imp::unprotect(raw)
}

#[cfg(all(test, target_os = "windows"))]
mod tests {
    use super::*;

    #[test]
    fn dpapi_round_trip_hides_plaintext_and_rejects_tampering() {
        let secret = br#"{"nextreader_lock":{"pin":"argon2-secret-value"}}"#;
        let sealed = protect_vault_bytes(secret).expect("protect");
        assert!(sealed.starts_with(DPAPI_MAGIC));
        assert!(
            !sealed
                .windows(b"argon2-secret-value".len())
                .any(|w| w == b"argon2-secret-value"),
            "ciphertext must not contain plaintext secret"
        );

        let opened = unprotect_vault_bytes(&sealed).expect("unprotect");
        assert_eq!(opened, secret);

        let mut tampered = sealed.clone();
        let last = tampered.len() - 1;
        tampered[last] ^= 0xff;
        assert!(unprotect_vault_bytes(&tampered).is_err());

        // Legacy plaintext JSON still decodes cleanly for seamless upgrade.
        let legacy = unprotect_vault_bytes(secret).expect("legacy json");
        assert_eq!(legacy, secret);
    }
}
