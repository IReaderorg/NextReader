//! Public cleanup counts never expose chapter contents, source URLs or file paths.
use super::BookSummary;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StorageItem {
    /// Includes all offline and total chapters, even after a sparse migration.
    pub book: BookSummary,
    pub linked: bool,
    pub removable: u32,
    pub read_removable: u32,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoragePage {
    /// Complete library totals on every page, independent of the requested limit.
    pub books: u32,
    pub chapters: u32,
    pub linked: u32,
    pub offline: u32,
    pub reclaimable: u32,
    /// Offline text kept because its origin or source mapping cannot be verified.
    pub protected_chapters: u32,
    pub items: Vec<StorageItem>,
    /// Absent after the final row. Discard all pages and rescan on downloads.stale.
    pub next_cursor: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoragePreview {
    pub book_title: Option<String>,
    pub books: u32,
    pub chapters: u32,
    /// Opaque proof of the selection reviewed by this user. Never log it.
    pub preview_id: String,
}

/// Full backup and the same authorized collection are required again on apply.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryClearReview {
    pub books: u32,
    pub chapters: u32,
    pub archived: u32,
    pub preview_id: String,
}
