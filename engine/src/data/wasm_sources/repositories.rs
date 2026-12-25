//! Profile-owned repository preferences, authenticated index reads and
//! explicit release reviews. Repository claims never mint network grants.
use super::{
    HttpTransport, NetworkPolicy, SourceContext, SourceInstaller, WasmInstalledSource,
    WasmRepoIndex, WasmSourceHost, WasmVerification, host, icons, is_valid_source_id,
    sha256_hex, source_guard, source_write_guard, validate_public_https_url,
};
use crate::domain::repositories::{RepositoryPolicy, RepositoryRelease, RepositoryReview};
use nextreader_source_host::repository::{
    InstalledWasmSource, releases::{self, Release, channel_level},
};
use serde::{Deserialize, Serialize};

mod fetch;
mod preferences;
mod review;

pub use fetch::{current_index, index_bytes};
pub use preferences::{allow_legacy, allow_local, configure, policy, removed};
pub use review::{catalog, install, review, screenshot};

const INVALID: &str = "repository.invalid";
const DENIED: &str = "repository.permission";
const STORAGE: &str = "repository.storage";
const SIGNATURE: &str = "repository.signature";
const STALE: &str = "repository.stale";
const NETWORK: &str = "repository.network";
const LIMIT: &str = "repository.limit";
const INCOMPATIBLE: &str = "repository.incompatible";

fn address(raw: &str) -> Result<String, String> {
    if raw.len() > 4096 || raw.contains('\\') || raw.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err(INVALID.into());
    }
    let url = validate_public_https_url(raw).map_err(|_| INVALID)?;
    if url.fragment().is_some() {
        return Err(INVALID.into());
    }
    Ok(url.to_string())
}

fn primary(raw: &str) -> Result<String, String> {
    let url = address(raw)?;
    if url.len() > 2048 || url.contains('?') {
        return Err(INVALID.into());
    }
    Ok(url)
}

fn random() -> Result<String, String> {
    let mut nonce = [0; 32];
    getrandom::fill(&mut nonce).map_err(|_| STORAGE)?;
    Ok(sha256_hex(&nonce))
}

fn hex<const N: usize>(value: &str) -> Option<[u8; N]> {
    if value.len() != N * 2 || !value.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return None;
    }
    let mut bytes = [0; N];
    for (out, pair) in bytes.iter_mut().zip(value.as_bytes().chunks_exact(2)) {
        *out = u8::from_str_radix(std::str::from_utf8(pair).ok()?, 16).ok()?;
    }
    Some(bytes)
}
