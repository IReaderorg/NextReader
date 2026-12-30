use crate::domain::app_updates::{ReleaseCheck, version};
use std::time::Duration;

pub(crate) mod package;
#[cfg(any(windows, test))]
mod portable;

const LATEST: &str = "https://api.github.com/repos/IReaderorg/Omnira/releases/latest";

#[derive(serde::Deserialize)]
struct Release {
    tag_name: String,
    draft: bool,
    prerelease: bool,
    body: Option<String>,
}

/// One anonymous, bounded read. No repository URLs, assets or links from
/// the reply are passed to the OS or followed by the HTTP client.
pub fn check(current_version: &str, approved: bool) -> Result<ReleaseCheck, String> {
    if !approved {
        return Err("update.consent".into());
    }
    let current = version(current_version).ok_or("update.version")?;
    let (status, bytes) = super::service_http::send_bytes_timeout(
        "GET",
        LATEST,
        &[
            ("Accept", "application/vnd.github+json"),
            ("User-Agent", "Omnira"),
        ],
        None,
        1024 * 1024,
        Duration::from_secs(12),
    )
    .map_err(|error| match error.as_str() {
        "service.limit" => "update.response",
        _ => "update.network",
    })?;
    match status {
        200 => (),
        404 => return Err("update.missing".into()),
        403 | 429 => return Err("update.limited".into()),
        500..=599 => return Err("update.network".into()),
        _ => return Err("update.response".into()),
    }
    let release: Release = serde_json::from_slice(&bytes).map_err(|_| "update.response")?;
    if release.draft || release.prerelease {
        return Err("update.missing".into());
    }
    ReleaseCheck::stable(
        &current,
        &release.tag_name,
        release.body.as_deref().unwrap_or(""),
    )
    .ok_or_else(|| "update.response".into())
}
