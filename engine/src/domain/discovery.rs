//! Public discovery data. Source and chapter keys identify content. The only
//! navigable addresses are the separate host-reviewed public URLs.
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveryOption {
    pub key: String,
    pub kind: String,
    pub label: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoverySchema {
    pub sections: Vec<DiscoveryOption>,
    pub facets: Vec<DiscoveryOption>,
    pub sorts: Vec<DiscoveryOption>,
    pub variants: Vec<DiscoveryOption>,
    pub editions: Vec<DiscoveryOption>,
}

#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct DiscoveryRequest {
    pub section: String,
    pub query: Option<String>,
    pub book_url: Option<String>,
    pub target: Option<String>,
    pub include: Vec<String>,
    pub exclude: Vec<String>,
    pub sort: Option<String>,
    pub variant: Option<String>,
    pub preferred_edition: Option<String>,
    pub cursor: Option<String>,
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveryItem {
    pub key: String,
    pub kind: String,
    pub title: String,
    pub author: Option<String>,
    pub book_url: String,
    pub cover_url: Option<String>,
    pub chapter_url: Option<String>,
    pub episode_key: Option<String>,
    pub relation: Option<String>,
    pub edition: Option<String>,
    pub summary: Option<String>,
    pub release_at_ms: Option<i64>,
    pub position: Option<u32>,
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveryAction {
    pub section: String,
    pub label: String,
    pub target: Option<String>,
    pub book_url: Option<String>,
}

#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DiscoveryPage {
    pub items: Vec<DiscoveryItem>,
    pub suggestions: Vec<String>,
    pub actions: Vec<DiscoveryAction>,
    pub next_cursor: Option<String>,
}
