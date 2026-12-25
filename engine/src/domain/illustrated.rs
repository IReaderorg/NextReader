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
    pub width: u32,
    pub height: u32,
    pub alt: Option<String>,
}
