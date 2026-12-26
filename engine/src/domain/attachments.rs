//! Public export choices. Provider keys, request details and signed locations
//! stay in the source host. A selection does not authorize a download.
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AttachmentCatalog {
    pub items: Vec<AttachmentItem>,
    pub truncated: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AttachmentItem {
    pub id: String,
    pub kind: String,
    pub title: String,
    /// Empty for a publication which can only be opened by the reader.
    pub extension: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub library_format: Option<String>,
    pub language: Option<String>,
    /// Declared source bytes before conversion, zero if unspecified.
    pub size: u32,
    pub extractor: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub additional_extractors: Option<Vec<String>>,
    pub origins: Vec<String>,
}
