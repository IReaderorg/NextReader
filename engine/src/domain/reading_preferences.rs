use super::reading_rules::TextRule;
use serde::{Deserialize, Serialize};

/// Optional so an existing queue keeps its original batching and approval hash.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TranslationTuning {
    pub context_tokens: u32,
    pub paragraphs: u32,
    pub delay_ms: u32,
    pub style: String,
    pub tone: String,
    pub preserve_novel_style: bool,
    pub hide_batch_warning: bool,
}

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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tuning: Option<TranslationTuning>,
}

impl ReadingServer {
    pub(crate) fn on_device(&self) -> bool {
        matches!(self.provider.as_str(), "mlKit" | "geminiNano")
    }

    pub(crate) fn uses_model(&self) -> bool {
        matches!(
            self.provider.as_str(),
            "openAiCompatible"
                | "ollama"
                | "openAi"
                | "openRouter"
                | "deepSeek"
                | "nvidia"
                | "claude"
                | "gemini"
        )
    }

    pub(crate) fn requires_key(&self) -> bool {
        matches!(
            self.provider.as_str(),
            "openAi" | "openRouter" | "deepSeek" | "nvidia" | "claude" | "gemini"
        )
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SavedTranslationModel {
    pub provider: String,
    pub endpoint: String,
    pub model: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub context_tokens: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub paragraphs: Option<u32>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ReadingPreferences {
    #[serde(default)]
    pub saved_models: Vec<SavedTranslationModel>,
    pub rules: Vec<TextRule>,
    pub server: Option<ReadingServer>,
    pub revision: i64,
}
