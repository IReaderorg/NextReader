//! Local observations only. Never store a path, request, response, account,
//! error message or arbitrary caller-supplied label. No IO or polling.
use super::{WasmSourceSelection, is_valid_source_id};
use crate::domain::source_health::SourceHealth;
use nextreader_source_host::webview::WEBVIEW_REQUIRED_MARKER;
use sha2::{Digest, Sha256};
use std::{
    collections::VecDeque,
    sync::Mutex,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const MAX_WINDOWS: usize = 192;
const MAX_ATTEMPTS: usize = 32;
const MAX_AGE: Duration = Duration::from_secs(24 * 60 * 60);
const OPERATIONS: &[&str] = &[
    "source_listings",
    "source_book_list",
    "source_search",
    "source_book_details",
    "source_chapters",
    "source_chapter_content",
    "source_catalog",
    "source_filtered_books",
    "source_filters",
    "source_playback",
    "source_image",
    "source_discovery",
    "source_resolve",
    "source_stream",
];

struct Window {
    source: [u8; 32],
    digest: String,
    operation: &'static str,
    state: &'static str,
    last_ms: u32,
    updated_at: i64,
    attempts: VecDeque<(Instant, bool)>,
}

// The lock never acquires an installation guard. Installation owners can
// record/clear while holding that guard, including during replacement.
static RECENT: Mutex<VecDeque<Window>> = Mutex::new(VecDeque::new());

fn scope(dir: &str, source: &str) -> Option<[u8; 32]> {
    if dir.is_empty() || !is_valid_source_id(source) {
        return None;
    }
    Some(
        Sha256::new()
            .chain_update(dir.as_bytes())
            .chain_update([0])
            .chain_update(source.as_bytes())
            .finalize()
            .into(),
    )
}

fn valid_digest(value: &str) -> bool {
    value.len() == 64 && value.bytes().all(|c| c.is_ascii_hexdigit())
}

fn classify(error: Option<&str>) -> Option<&'static str> {
    let Some(error) = error else {
        return Some("healthy");
    };
    Some(match error {
        "source.cancelled"
        | "source.canceled"
        | "downloads.cancelled"
        | "downloads.stale"
        | "video.cancelled"
        | "media.cancelled" => return None,
        "source.authentication" => "authentication",
        "source.verification" => "verification",
        marker if marker.starts_with(WEBVIEW_REQUIRED_MARKER) => "verification",
        "source.rate_limited" => "rateLimited",
        "source.stale" | "source.outdated" | "source.conflict" => "outdated",
        "source.unavailable"
        | "source.removed"
        | "source.subscription"
        | "source.region"
        | "source.permission"
        | "media.permission"
        | "video.permission" => "unavailable",
        "source.deprecated" => "deprecated",
        "source.incompatible"
        | "source.capabilities"
        | "source.unsupported"
        | "media.unsupported"
        | "video.unsupported"
        | "page.unsupported" => "incompatible",
        // An expired asset, timeout or malformed response does not imply
        // that the installation itself has changed or been discontinued.
        _ => "degraded",
    })
}

fn expire(windows: &mut VecDeque<Window>, now: Instant) {
    windows.retain_mut(|window| {
        while window
            .attempts
            .front()
            .is_some_and(|(at, _)| now.duration_since(*at) >= MAX_AGE)
        {
            window.attempts.pop_front();
        }
        !window.attempts.is_empty()
    });
}

pub fn record(
    dir: &str,
    source_id: &str,
    sha256: &str,
    operation: &str,
    error: Option<&str>,
    elapsed: Duration,
) {
    let Some(operation) = OPERATIONS.iter().copied().find(|&name| name == operation) else {
        return;
    };
    let Some(state) = classify(error) else { return };
    let Some(source) = scope(dir, source_id) else {
        return;
    };
    if !valid_digest(sha256) {
        return;
    }
    let Ok(mut windows) = RECENT.lock() else {
        return;
    };
    let Ok(stamp) = SystemTime::now().duration_since(UNIX_EPOCH) else {
        return;
    };
    let Ok(updated_at) = i64::try_from(stamp.as_millis()) else {
        return;
    };
    let now = Instant::now();
    expire(&mut windows, now);
    let previous = windows.iter().position(|window| {
        window.operation == operation
            && window.source == source
            && window.digest.eq_ignore_ascii_case(sha256)
    });
    let mut window = previous
        .and_then(|index| windows.remove(index))
        .unwrap_or_else(|| Window {
            source,
            digest: sha256.to_owned(),
            operation,
            state,
            last_ms: 0,
            updated_at,
            attempts: VecDeque::new(),
        });
    if window.attempts.len() == MAX_ATTEMPTS {
        window.attempts.pop_front();
    }
    window.attempts.push_back((now, state != "healthy"));
    window.state = state;
    window.last_ms = u32::try_from(elapsed.as_millis()).unwrap_or(u32::MAX);
    window.updated_at = updated_at;
    if windows.len() == MAX_WINDOWS {
        windows.pop_front();
    }
    windows.push_back(window);
}

/// Take one bounded snapshot for the installed list. A later operation
/// replaces the earlier state for this profile and module digest only.
pub(super) fn latest(dir: &str) -> impl Fn(&str, &str) -> Option<String> + '_ {
    let mut states = std::collections::HashMap::new();
    if let Ok(mut windows) = RECENT.lock() {
        expire(&mut windows, Instant::now());
        for window in windows.iter() {
            states.insert(
                (window.source, window.digest.to_ascii_lowercase()),
                window.state,
            );
        }
    }
    move |id: &str, digest: &str| {
        let key = (scope(dir, id)?, digest.to_ascii_lowercase());
        states.get(&key).map(|state| (*state).to_owned())
    }
}

/// Most recently observed first. Missing operations have no observations.
pub fn history(dir: &str, selection: &WasmSourceSelection) -> Result<Vec<SourceHealth>, String> {
    let source = scope(dir, &selection.source_id).ok_or("source.invalid")?;
    if !valid_digest(&selection.expected_sha256) {
        return Err("source.invalid".into());
    }
    let _guard = super::source_guard();
    super::SourceInstaller::new(dir)
        .installed_source_bounded(&selection.source_id, 8 * 1024 * 1024)?
        .filter(|s| {
            s.sha256 == selection.expected_sha256
                && s.approved_origins == selection.expected_origins
                && s.cover_origins == selection.expected_cover_origins
        })
        .ok_or("source.stale")?;
    let mut windows = RECENT.lock().map_err(|_| "source.unavailable")?;
    expire(&mut windows, Instant::now());
    Ok(windows
        .iter()
        .rev()
        .filter(|window| {
            window.source == source
                && window
                    .digest
                    .eq_ignore_ascii_case(&selection.expected_sha256)
        })
        .map(|window| SourceHealth {
            operation: window.operation.to_owned(),
            state: window.state.to_owned(),
            attempts: window.attempts.len() as u32,
            failures: window.attempts.iter().filter(|(_, failed)| *failed).count() as u32,
            last_ms: window.last_ms,
            updated_at: window.updated_at,
        })
        .collect())
}

/// Clear all versions of this installation, including a previous rollback target.
pub fn clear(dir: &str, source_id: &str) {
    let Some(source) = scope(dir, source_id) else {
        return;
    };
    if let Ok(mut windows) = RECENT.lock() {
        windows.retain(|window| window.source != source);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn installed_snapshot_uses_latest_non_cancelled_result_for_this_profile_and_build() {
        let dir = "health-list-profile";
        let source = "org.example.snapshot";
        let digest = "a".repeat(64);
        let event = |operation, error| {
            record(
                dir,
                source,
                &digest,
                operation,
                error,
                Duration::from_millis(42),
            );
        };
        event("source_search", Some("source.verification"));
        let before = latest(dir);
        event("source_book_details", None);
        event("source_search", Some("source.cancelled"));
        event("unknown", Some("source.rate_limited"));
        assert_eq!(before(source, &digest).as_deref(), Some("verification"));
        assert_eq!(latest(dir)(source, &digest).as_deref(), Some("healthy"));
        assert_eq!(latest(dir)(source, &"b".repeat(64)), None);
        assert_eq!(latest("other-profile")(source, &digest), None);
        clear(dir, source);
        assert_eq!(latest(dir)(source, &digest), None);
    }
}
