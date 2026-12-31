//! Profile-owned repository preferences, authenticated index reads and
//! explicit release reviews. Repository claims never mint network grants.
use super::{
    HttpTransport, NetworkPolicy, SourceContext, SourceInstaller, WasmInstalledSource,
    WasmRepoIndex, WasmSourceHost, WasmVerification, host, icons, is_valid_source_id, sha256_hex,
    source_guard, source_write_guard, validate_public_https_url,
};
use crate::domain::repositories::{RepositoryPolicy, RepositoryRelease, RepositoryReview};
use omnira_source_host::repository::{
    InstalledWasmSource,
    releases::{self, Release, channel_level},
};
use serde::{Deserialize, Serialize};

mod fetch;
mod preferences;
mod review;
mod sets;

pub(in crate::data) use fetch::fetch as pending_index;
pub use fetch::{clear_reviews, current_index, index_bytes};
pub use preferences::{allow_legacy, allow_local, configure, policy, removed};
pub use review::{
    catalog, catalog_cached, install, install_set, review, review_cached, screenshot,
};

const INVALID: &str = "repository.invalid";
const DENIED: &str = "repository.permission";
const STORAGE: &str = "repository.storage";
const SIGNATURE: &str = "repository.signature";
const STALE: &str = "repository.stale";
const NETWORK: &str = "repository.network";
const LIMIT: &str = "repository.limit";
const INCOMPATIBLE: &str = "repository.incompatible";

fn address(raw: &str) -> Result<String, String> {
    if raw.len() > 4096
        || raw.contains('\\')
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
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

/// GitHub serves branches through a shared cache. A branch update can replace
/// the index and a module at different times. Give each explicit read of a
/// mutable raw file a fresh transport cache key. Never persist this URL, send
/// review tokens, alter a caller's query or change the target of a signed read.
pub(super) fn branch_request(raw: &str) -> Option<String> {
    let mut url = validate_public_https_url(raw).ok()?;
    if url.host_str() != Some("raw.githubusercontent.com")
        || url.port().is_some()
        || url.query().is_some()
        || !(url.path().ends_with(".json") || url.path().ends_with(".wasm"))
    {
        return None;
    }
    let mut path = url.path_segments()?;
    let reference = path.nth(2)?;
    if reference.is_empty()
        || (reference.len() == 40 && reference.bytes().all(|b| b.is_ascii_hexdigit()))
        || (reference == "refs" && (path.next()? != "heads" || path.next()?.is_empty()))
        || path.next()?.is_empty()
    {
        return None;
    }
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()?
        .as_millis();
    url.set_query(Some(&format!("omnira_refresh={stamp}")));
    (url.as_str().len() <= 4096).then(|| url.to_string())
}

fn random() -> Result<String, String> {
    let mut nonce = [0; 32];
    getrandom::fill(&mut nonce).map_err(|_| STORAGE)?;
    Ok(sha256_hex(&nonce))
}

use omnira_source_host::repository::releases::hex;

#[test]
fn branch_reads_keep_the_reviewed_path_and_leave_pins_and_queries_alone() {
    let raw = "https://raw.githubusercontent.com/fixture/packages";
    for path in [
        "repo/index.min.json",
        "refs/heads/repo/index.json",
        "repo/wasm/fixture.wasm",
    ] {
        let address = format!("{raw}/{path}");
        let request = branch_request(&address).expect("branch request");
        let (base, query) = request.split_once('?').expect("cache key");
        assert_eq!(base, address);
        assert!(query.starts_with("omnira_refresh="));
    }
    for address in [
        format!("{raw}/{}/index.json", "a".repeat(40)),
        format!("{raw}/refs/tags/v1/index.json"),
        format!("{raw}/repo/index.json?channel=stable"),
        format!("{raw}/repo/index.json.sig"),
        format!("{raw}/repo/index.json#fragment"),
        "https://raw.githubusercontent.com.example.test/org/repo/main/index.json".into(),
        "https://raw.githubusercontent.com:8443/org/repo/main/index.json".into(),
        "https://packages.example.test/fixture/packages/repo/wasm/fixture.wasm".into(),
    ] {
        assert!(branch_request(&address).is_none());
    }
}
