//! Optional reader extensions are versioned data interpreted by specific hosts.
//! No package can supply code, permission grants, credentials or arbitrary actions.
use super::speech_service::SpeechServer;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PluginOffer {
    pub id: String,
    pub name: String,
    pub author: String,
    pub description: String,
    pub abi: u32,
    pub version: u32,
    pub kind: String,
    #[serde(alias = "package_url")]
    pub package_url: String,
    pub sha256: String,
    pub size: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PluginColors {
    pub primary: u32,
    pub on_primary: u32,
    pub primary_container: u32,
    pub on_primary_container: u32,
    pub secondary: u32,
    pub on_secondary: u32,
    pub secondary_container: u32,
    pub on_secondary_container: u32,
    pub tertiary: u32,
    pub on_tertiary: u32,
    pub tertiary_container: u32,
    pub on_tertiary_container: u32,
    pub error: u32,
    pub on_error: u32,
    pub error_container: u32,
    pub on_error_container: u32,
    pub background: u32,
    pub on_background: u32,
    pub surface: u32,
    pub on_surface: u32,
    pub surface_variant: u32,
    pub on_surface_variant: u32,
    pub outline: u32,
    pub outline_variant: u32,
    pub scrim: u32,
    pub inverse_surface: u32,
    pub inverse_on_surface: u32,
    pub inverse_primary: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PluginTranslation {
    pub provider: String,
    pub endpoint: String,
    pub model: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginInterval {
    pub focus_minutes: u32,
    pub rest_minutes: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginItem {
    pub info: PluginOffer,
    pub repository_url: Option<String>,
    /// Stable across upgrades from the same installation channel.
    pub selection_key: String,
    pub enabled: bool,
    pub rollback_version: Option<u32>,
    pub light: Option<PluginColors>,
    pub dark: Option<PluginColors>,
    pub timer: Vec<PluginInterval>,
    pub speech: Option<SpeechServer>,
    pub translation: Option<PluginTranslation>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginLibrary {
    pub revision: u32,
    pub installed: Vec<PluginItem>,
}

/// An inclusive version range within the same repository. A digest pin
/// further restricts compatible versions and never supplies a download URL.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PluginDependency {
    pub id: String,
    pub min_version: u32,
    pub max_version: Option<u32>,
    pub sha256: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginInstallEntry {
    pub offer: PluginOffer,
    pub dependencies: Vec<PluginDependency>,
    /// install, upgrade, or reuse. A reused package is never reinstalled.
    pub action: String,
    pub prior_version: Option<u32>,
    /// A destination to display. Installation never grants access to it.
    pub origin: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PluginInstallReview {
    pub token: String,
    pub revision: u32,
    pub root_id: String,
    pub packages: Vec<PluginInstallEntry>,
}
