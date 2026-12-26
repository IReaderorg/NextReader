//! Public descriptions for a page reader. Asset locations stay inside the
//! resolver. Width and height are layout hints, zero when undisclosed.
use serde::{Deserialize, Serialize};

/// Device-local illustrated layout. These controls belong to an existing
/// library book and never request an online page.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ImageBookLayout {
    pub mode: String,
    pub fit: String,
    pub paired: bool,
    pub cover: bool,
    pub wide: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ImageBookLayoutState {
    pub revision: String,
    pub layout: Option<ImageBookLayout>,
}

/// The first offline response contains either the static chapters or a
/// review token. Approval replaces that token with a short-lived session.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedIndex {
    pub chapters: Vec<IllustratedChapter>,
    pub origins: Vec<String>,
    pub token: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedChapter {
    pub key: String,
    pub title: String,
    pub direction: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedPlan {
    pub chapter: IllustratedChapter,
    pub pages: Vec<IllustratedPage>,
    pub origins: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub download: Option<crate::domain::attachments::AttachmentItem>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_omitted: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedPage {
    pub id: String,
    #[serde(default)]
    pub key: String,
    pub width: u32,
    pub height: u32,
    pub alt: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub before_text: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub after_text: Option<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedPosition {
    pub chapter_key: String,
    pub page_key: String,
    pub page: u32,
    pub offset: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedProgress {
    pub book_id: u32,
    pub revision: u32,
    pub resume: Option<IllustratedPosition>,
    pub bookmarks: Vec<IllustratedPosition>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedEdit {
    pub book_id: u32,
    pub revision: u32,
    pub chapter_key: String,
    pub page_id: String,
    pub offset: u32,
    pub action: String,
}

/// A single viewport request has its own cancellation handle. Closing the
/// whole approved plan still retires all of its outstanding handles.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct IllustratedRead {
    pub book_url: String,
    pub chapter_key: String,
    pub page_id: String,
    pub approved_origins: Vec<String>,
    pub operation_id: Option<String>,
    pub consent: bool,
}

/// The owner decides which ledger an edit can touch. Media and text IDs
/// need not be distinct across their independent SQLite tables.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IllustratedOwner {
    pub media: bool,
    pub progress: IllustratedProgress,
}
