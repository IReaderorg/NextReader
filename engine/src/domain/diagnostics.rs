//! Public diagnostics contain technical facts, never provider messages,
//! local file paths, book details, cookies, settings or arbitrary metadata.
use serde::{Deserialize, Serialize};

/// Device-local totals and an opaque token for consent and counter changes.
#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct LocalIssueCounts {
    pub enabled: bool,
    pub revision: String,
    pub framework: u32,
    pub asynchronous: u32,
    pub memory: u32,
}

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

/// One read-only snapshot of persisted queue states. A stored running task
/// need not have an active worker in the current process.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RuntimeDiagnostics {
    pub database_bytes: i64,
    pub wal_bytes: i64,
    pub queued_downloads: i64,
    pub paused_downloads: i64,
    pub failed_downloads: i64,
    pub queued_chapters: i64,
    pub paused_chapters: i64,
    pub failed_chapters: i64,
    pub queued_translations: i64,
    pub running_translations: i64,
    pub completed_translations: i64,
    pub failed_translations: i64,
    pub cancelled_translations: i64,
    pub translations_paused: bool,
    pub source_cache_files: i64,
    pub source_cache_bytes: i64,
    /// True if the directory budget was reached or any cache metadata was unsafe or unreadable.
    pub source_cache_truncated: bool,
}
