//! Device-local configuration. A selected voice is a preference, never
//! consent to send a passage to an external server.
use super::speech_service::SpeechServer;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SpeechProfile {
    pub id: String,
    pub name: String,
    pub server: SpeechServer,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SpeechProfiles {
    pub items: Vec<SpeechProfile>,
    pub active_id: Option<String>,
    pub revision: i64,
}
