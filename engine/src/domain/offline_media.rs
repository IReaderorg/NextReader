//! Public offline library rows. Provider addresses, validators, temporary
//! playback tickets, file paths and account information stay in Rust.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineMedia {
    pub id: String,
    pub title: String,
    pub quality: String,
    pub format: String,
    pub audio_only: bool,
    pub state: String,
    pub received: i64,
    pub total: i64,
    pub issue: Option<String>,
    /// The primary explicitly saved provider track, always local track zero.
    #[serde(default)]
    pub subtitle: Option<String>,
    /// Local markers and/or a timed transcript, independent of the subtitle.
    #[serde(default)]
    pub has_timeline: bool,
}

/// Ordered local track labels for one download. The revision is opaque and
/// must accompany a reviewed edit. Provider indices are never local indices.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineCaptionList {
    pub languages: Vec<String>,
    pub revision: String,
}

/// A specific playback track and the local caption revision reviewed for this save.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct OfflineCaptionSave {
    pub ticket: String,
    pub index: u32,
    pub language: String,
    pub revision: String,
    pub replace: Option<u32>,
}

/// Plain text and timing explicitly saved beside a local media download.
/// The original file, provider credentials and transient links are excluded.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PersonalCaptions {
    pub cues: Vec<crate::domain::video::VideoCue>,
    pub delay_ms: i32,
    pub translated: Vec<String>,
    pub target: Option<String>,
}

/// Optional display context. No source key or fetch address is required.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineEpisode {
    #[serde(default)]
    pub work_title: String,
    pub season: Option<u32>,
    pub episode: Option<u32>,
}

/// The engine supplies the edition fields from the selected playback ticket.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineEdition {
    pub episode: OfflineEpisode,
    pub language: Option<String>,
    pub edition: Option<String>,
    pub codec: Option<String>,
    pub resolution: Option<u32>,
}

/// Read-only shelf information. Neither the stable episode identity nor a
/// writable revision leaves Rust.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineMediaStatus {
    pub media: OfflineMedia,
    pub resume_ms: u32,
    pub duration_ms: u32,
    #[serde(default)]
    pub details: Option<OfflineEdition>,
}
