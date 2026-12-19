//! Drive results passed to the presentation layer. No token response or
//! uploaded/downloaded archive crosses this boundary.
use super::cloud_sync::CloudSyncState;
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DriveAuthorization {
    pub state: CloudSyncState,
    /// Ephemeral browser handoff. Never retain this in the settings model.
    pub url: String,
}

impl std::fmt::Debug for DriveAuthorization {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DriveAuthorization")
            .field("revision", &self.state.revision)
            .finish_non_exhaustive()
    }
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DriveFile {
    pub id: String,
    pub name: String,
}

impl std::fmt::Debug for DriveFile {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DriveFile").finish_non_exhaustive()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DriveProgress {
    pub bytes: u32,
    pub total: Option<u32>,
}
