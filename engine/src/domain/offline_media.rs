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
    /// One explicitly saved source track. It is always local track zero.
    #[serde(default)]
    pub subtitle: Option<String>,
    /// Local markers and/or a timed transcript, independent of the subtitle.
    #[serde(default)]
    pub has_timeline: bool,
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

/// Read-only shelf information. Stored offline records remain unchanged and
/// neither the stable episode identity nor a writable revision leaves Rust.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OfflineMediaStatus {
    pub media: OfflineMedia,
    pub resume_ms: u32,
    pub duration_ms: u32,
}
