//! Public sign-in metadata. Access tokens and device grants never cross the bridge.
use serde::{Deserialize, Serialize};

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceAccountInfo {
    pub review: String,
    pub client_id: String,
    pub scopes: Vec<String>,
    pub connected: bool,
    pub can_renew: bool,
}

/// The short user-facing code is only displayed on the active sign-in sheet.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceAccountPrompt {
    pub attempt: String,
    pub code: String,
    pub website: String,
    pub wait_seconds: u32,
    pub expires_seconds: u32,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceAccountResult {
    pub connected: bool,
    pub wait_seconds: u32,
}
