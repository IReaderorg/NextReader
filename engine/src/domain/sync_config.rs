//! Public settings views never carry keys. The temporary service adapter can
//! read resolved public project credentials until those callers move to Rust.
use serde::{Deserialize, Serialize};
use std::fmt;

#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SyncProject {
    Single,
    Auth,
    Reading,
    Library,
    BookReviews,
    ChapterReviews,
    Badges,
    Analytics,
}

impl SyncProject {
    pub(crate) const ALL: [Self; 8] = [
        Self::Single,
        Self::Auth,
        Self::Reading,
        Self::Library,
        Self::BookReviews,
        Self::ChapterReviews,
        Self::Badges,
        Self::Analytics,
    ];

    pub(crate) fn key(self) -> &'static str {
        match self {
            Self::Single => "single",
            Self::Auth => "auth",
            Self::Reading => "reading",
            Self::Library => "library",
            Self::BookReviews => "bookReviews",
            Self::ChapterReviews => "chapterReviews",
            Self::Badges => "badges",
            Self::Analytics => "analytics",
        }
    }
}

#[derive(Clone, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SyncProjectInput {
    pub project: SyncProject,
    pub url: String,
    pub anon_key: String,
}

impl fmt::Debug for SyncProjectInput {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SyncProjectInput")
            .field("project", &self.project)
            .finish_non_exhaustive()
    }
}

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SyncDefaults {
    pub projects: Vec<SyncProjectInput>,
    pub community_proxy_url: Option<String>,
    pub plugin_repo_url: Option<String>,
}

#[derive(Clone, Default, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default, deny_unknown_fields)]
pub struct SyncSettingsPatch {
    pub auto_backup_enabled: Option<bool>,
    pub backup_interval_hours: Option<u32>,
    pub max_local_backups: Option<u32>,
    pub include_covers: Option<bool>,
    pub wifi_sync_enabled: Option<bool>,
    pub wifi_sync_port: Option<u32>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncConfigView {
    pub revision: i64,
    pub single_url: String,
    pub has_single_key: bool,
    pub configured: bool,
    pub has_overrides: bool,
    pub requires_review: bool,
    pub auth_url: Option<String>,
    pub reading_url: Option<String>,
    pub library_url: Option<String>,
    pub auto_backup_enabled: bool,
    pub backup_interval_hours: u32,
    pub max_local_backups: u32,
    pub include_covers: bool,
    pub wifi_sync_enabled: bool,
    pub wifi_sync_port: u32,
}

impl fmt::Debug for SyncConfigView {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SyncConfigView")
            .field("revision", &self.revision)
            .finish_non_exhaustive()
    }
}

/// Transitional data-only response. Public anon keys are not account sessions.
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncConnections {
    pub revision: i64,
    pub projects: Vec<SyncProjectInput>,
    pub session_projects: Vec<SyncProject>,
    pub plugin_repo_url: String,
    pub community_proxy_url: String,
}

impl fmt::Debug for SyncConnections {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SyncConnections")
            .field("revision", &self.revision)
            .finish_non_exhaustive()
    }
}
