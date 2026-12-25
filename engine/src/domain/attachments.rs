//! Public export choices. Provider keys, request details and signed locations
//! stay in the source host. A selection does not authorize a download.
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AttachmentCatalog {
    pub items: Vec<AttachmentItem>,
    pub truncated: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AttachmentItem {
    pub id: String,
    pub kind: String,
    pub title: String,
    pub extension: String,
    pub language: Option<String>,
    /// Declared source bytes before conversion, zero if unspecified.
    pub size: u32,
    pub extractor: Option<String>,
    pub origins: Vec<String>,
}
