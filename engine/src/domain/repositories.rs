//! Preferences come exclusively from the user. A release offer is display
//! metadata plus a short-lived review handle, never an install request URL.
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct RepositoryPolicy {
    pub revision: String,
    pub channel: String,
    pub mirror_url: Option<String>,
    pub public_key: Option<String>,
    pub packages: Vec<PackagePreference>,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PackagePreference {
    pub id: String,
    pub channel: Option<String>,
    pub updates: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RepositoryReview {
    pub name: String,
    pub channel: String,
    pub signed: bool,
    pub unchanged: bool,
    #[serde(default = "single_index")]
    pub index_count: u32,
    #[serde(default)]
    pub partial: bool,
    pub sequence: Option<i64>,
    pub releases: Vec<RepositoryRelease>,
}

fn single_index() -> u32 {
    1
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RepositoryRelease {
    pub release: String,
    /// Old metadata retained for display after a child refresh failed.
    /// It never carries an installation or artwork receipt.
    #[serde(default)]
    pub cached_only: bool,
    /// Contributing index for matching a separately pinned copy. Installation
    /// authority remains with the parent that issued this release handle.
    pub child_index_url: Option<String>,
    pub id: String,
    pub name: String,
    pub lang: String,
    pub supported_types: Option<Vec<String>>,
    #[serde(default)]
    pub extractor_only: Option<bool>,
    pub version: u32,
    pub abi: u32,
    pub nsfw: bool,
    pub origins: Vec<String>,
    pub cover_origins: Vec<String>,
    pub sha256: String,
    pub icon_url: Option<String>,
    pub description: String,
    pub channel: String,
    pub size: Option<u32>,
    pub dependencies: Vec<String>,
    #[serde(default)]
    pub dependency_plan: Vec<RepositoryMember>,
    pub maintenance: String,
    pub replacements: Vec<String>,
    pub changelog: String,
    pub screenshots: Vec<String>,
    pub previous: bool,
    pub held: bool,
    pub compatible: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RepositoryMember {
    pub token: String,
    pub id: String,
    pub name: String,
    pub lang: String,
    pub channel: String,
    pub sha256: String,
    pub action: String,
    pub version: u32,
    pub abi: u32,
    pub min_version: u32,
    pub max_version: Option<u32>,
    pub installed_version: Option<u32>,
    pub size: Option<u32>,
    pub nsfw: bool,
    pub origins: Vec<String>,
    pub cover_origins: Vec<String>,
    pub required_by: Vec<String>,
}
