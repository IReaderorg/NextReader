//! Typed cloud state shared by native and server clients. Credentials, pending
//! OAuth state and remote account identifiers stay behind the storage adapter.
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CloudStrategy {
    KeepLocal,
    KeepRemote,
    MergeLatest,
}

impl CloudStrategy {
    pub(crate) fn local_wins(self, local: i64, remote: i64) -> bool {
        match self {
            Self::KeepLocal => true,
            Self::KeepRemote => false,
            Self::MergeLatest => local >= remote,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CloudChoice {
    Local,
    Remote,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CloudEntity {
    LibrarySnapshot,
    Book,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CloudFailure {
    Network,
    Rejected,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum CloudOperation {
    Queue,
    Library,
    KeptLocal,
    KeptRemote,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudMutation {
    pub id: String,
    pub kind: CloudEntity,
    pub entity_id: String,
    pub summary: String,
    pub updated_at_ms: i64,
    pub attempts: u32,
    pub failure: Option<CloudFailure>,
    pub book_count: Option<u32>,
    pub title: String,
    pub chapter: Option<u32>,
    pub progress: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudConflict {
    pub id: String,
    pub kind: CloudEntity,
    pub entity_id: String,
    pub local_summary: String,
    pub remote_summary: String,
    pub local_updated_at_ms: i64,
    pub remote_updated_at_ms: i64,
    pub title: String,
    pub local_chapter: Option<u32>,
    pub remote_chapter: Option<u32>,
    pub local_progress: Option<f64>,
    pub remote_progress: Option<f64>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudDevice {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub fingerprint: String,
    pub added_at_ms: i64,
    pub last_active_at_ms: i64,
    pub is_current: bool,
    pub revoked: bool,
}

#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudDrive {
    pub client_id: String,
    pub account_label: String,
    pub connected: bool,
    pub has_access_token: bool,
    pub has_refresh_token: bool,
    pub pending: bool,
}

impl std::fmt::Debug for CloudDrive {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CloudDrive")
            .field("connected", &self.connected)
            .finish_non_exhaustive()
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudReport {
    pub operation: CloudOperation,
    pub pushed: u32,
    pub pulled: u32,
    pub failed: u32,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CloudSyncState {
    pub revision: i64,
    pub queue: Vec<CloudMutation>,
    pub conflicts: Vec<CloudConflict>,
    pub devices: Vec<CloudDevice>,
    pub strategy: CloudStrategy,
    pub last_synced_at_ms: i64,
    pub report: Option<CloudReport>,
    pub drive: CloudDrive,
}

impl std::fmt::Debug for CloudSyncState {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CloudSyncState")
            .field("revision", &self.revision)
            .field("pending", &self.queue.len())
            .field("conflicts", &self.conflicts.len())
            .field("devices", &self.devices.len())
            .finish_non_exhaustive()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn policy_prefers_local_on_a_timestamp_tie_and_respects_manual_configuration() {
        assert!(CloudStrategy::MergeLatest.local_wins(42, 42));
        assert!(!CloudStrategy::MergeLatest.local_wins(41, 42));
        assert!(CloudStrategy::KeepLocal.local_wins(41, 42));
        assert!(!CloudStrategy::KeepRemote.local_wins(43, 42));
    }
}
