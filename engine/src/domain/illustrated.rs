//! Public descriptions for a page reader. Asset locations stay inside the
//! resolver. Width and height are layout hints, zero when undisclosed.
use serde::{Deserialize, Serialize};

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
