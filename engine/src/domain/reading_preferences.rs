use super::reading_rules::TextRule;
use serde::{Deserialize, Serialize};

/// Non-secret, device-local settings. Credentials stay in the platform vault.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ReadingServer {
    pub endpoint: String,
    pub source: String,
    pub target: String,
    pub provider: String,
    pub model: String,
    pub prompt: String,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ReadingPreferences {
    pub rules: Vec<TextRule>,
    pub server: Option<ReadingServer>,
    pub revision: i64,
}
