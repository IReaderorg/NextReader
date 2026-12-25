//! Public presentation model. Secret controls contain only an origin.
use serde::{Deserialize, Serialize};

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourcePreferences {
    pub version: u32,
    pub revision: String,
    pub items: Vec<SourcePreference>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourcePreference {
    pub key: String,
    pub kind: String,
    pub label: String,
    pub hint: Option<String>,
    pub values: Vec<String>,
    pub choices: Vec<SourcePreferenceChoice>,
    pub min: Option<i32>,
    pub max: Option<i32>,
    pub step: Option<i32>,
    pub limit: Option<u32>,
    pub required_value: bool,
    pub visible: bool,
    pub origin: Option<String>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourcePreferenceChoice {
    pub key: String,
    pub label: String,
}
