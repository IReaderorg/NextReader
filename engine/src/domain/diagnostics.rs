//! Public diagnostics contain technical facts, never provider messages,
//! local file paths, book details, cookies, settings or arbitrary metadata.
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum LibraryHealth {
    Counted,
    Healthy,
    Missing,
    Busy,
    TimedOut,
    Unavailable,
    NeedsUpgrade,
    NewerSchema,
    Damaged,
    Inconsistent,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryDiagnosticCounts {
    pub books: i64,
    pub linked_books: i64,
    pub chapters: i64,
    pub downloaded_chapters: i64,
    pub unread_chapters: i64,
    pub categories: i64,
    pub queued_downloads: i64,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LibraryDiagnostics {
    pub status: LibraryHealth,
    /// Zero if the version could not be read.
    pub schema_version: u32,
    /// Counts are present only after the requested read completed.
    pub counts: Option<LibraryDiagnosticCounts>,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceDiagnostics {
    pub id: String,
    pub version: u32,
    pub language: String,
    pub enabled: bool,
    pub sha256: String,
    pub base_origin: Option<String>,
    pub repository_origin: Option<String>,
    pub local_install: bool,
    pub approved_origins: Vec<String>,
    pub cover_origins: Vec<String>,
}
