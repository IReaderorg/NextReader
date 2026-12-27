//! Bounded download queue snapshots. Chapter contents, link URLs and internal
//! attempt tokens never travel through the progress API.
use serde::{Deserialize, Serialize};

pub const MAX_JOBS: usize = 1024;
pub const MAX_PENDING: usize = 100_000;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DownloadState {
    Queued,
    Paused,
    Failed,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DownloadAction {
    Pause,
    Resume,
    Cancel,
    RetryFailed,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DownloadFailure {
    Unavailable,
    Changed,
    Network,
    Content,
    Verification,
    Storage,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadJob {
    pub book_id: u32,
    pub title: String,
    pub total: u32,
    pub completed: u32,
    pub state: DownloadState,
    pub failure: Option<DownloadFailure>,
    /// Effective payload rate for the last committed chapter of this active
    /// job. Never persisted. A paused or legacy snapshot omits it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_chapter_bytes_per_second: Option<u32>,
}

/// Only returned for an outstanding, approved-origin native WebView handoff.
/// This request is neither persisted nor included in backups.
#[derive(Clone, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadChallenge {
    pub book_id: u32,
    pub source_id: String,
    pub request: String,
    pub token: String,
}

impl std::fmt::Debug for DownloadChallenge {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DownloadChallenge").finish_non_exhaustive()
    }
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadQueue {
    pub jobs: Vec<DownloadJob>,
    pub revision: i64,
    pub wake_after_ms: Option<u32>,
    pub challenge: Option<DownloadChallenge>,
}

/// One requested shelf page. Selected includes eligible chapters already
/// pending for accepted books. Failed counts books rejected as a whole.
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DownloadSelection {
    pub queue: DownloadQueue,
    pub selected: u32,
    pub failed: u32,
}
