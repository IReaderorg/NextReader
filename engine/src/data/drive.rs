//! User-initiated Drive backups. A browser handoff and an approved restore
//! are separate, short-lived capabilities, each bound to one library.
mod account;
mod authorization;
mod files;
mod manifest;
mod transfer;

#[cfg(all(test, target_os = "windows"))]
mod tests;

use super::restore::RestoreReport;
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use serde::{Deserialize, Serialize};

pub(crate) use account::credential_flags;
pub use account::{
    begin, cancel_authorization, configure, disconnect, exchange, refresh, save_token,
};
pub use files::{
    backup_choices, delete, delete_choice, list, preview, preview_choice, upload, upload_checked,
};
pub(in crate::data) use manifest::ManifestClient;
pub use transfer::{apply, cancel, discard, progress};

const INVALID: &str = "drive.invalid";
const STORAGE: &str = "drive.storage";
const LIMIT: &str = "drive.limit";
const RESPONSE: &str = "drive.response";
const AUTHORIZATION: &str = "drive.authorization";
const STALE: &str = "cloud.stale";
const EXPIRED: &str = "drive.expired";
const DENIED: &str = "drive.denied";
const BUSY: &str = "drive.busy";

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DrivePreview {
    pub token: String,
    pub report: RestoreReport,
}

impl std::fmt::Debug for DrivePreview {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DrivePreview").finish_non_exhaustive()
    }
}

fn random_id() -> Result<String, String> {
    let mut bytes = [0; 32];
    getrandom::fill(&mut bytes).map_err(|_| STORAGE)?;
    Ok(URL_SAFE_NO_PAD.encode(bytes))
}

fn digest(value: &str) -> String {
    nextreader_source_host::runtime::sha256_hex(value.as_bytes())
}

fn identifier(value: &str, limit: usize) -> bool {
    !value.is_empty()
        && value.len() <= limit
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

fn visible_ascii(value: &str, limit: usize) -> bool {
    !value.is_empty() && value.len() <= limit && value.bytes().all(|b| b.is_ascii_graphic())
}

fn service_error(error: String) -> String {
    match error.as_str() {
        "service.network" | "service.timeout" | "service.invalid" | "service.limit" => error,
        _ => "service.network".into(),
    }
}
