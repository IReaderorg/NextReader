//! An installed tool is a data preset. It never grants access by itself.
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginToolInfo {
    pub id: String,
    pub kind: String,
    pub sha256: String,
    pub origin: Option<String>,
    pub source_id: Option<String>,
    pub file_input: bool,
    pub image_input: bool,
    pub suggested_extension: Option<String>,
    pub limit: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginToolResult {
    pub text: String,
    pub filename: Option<String>,
}
