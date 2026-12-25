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
}
