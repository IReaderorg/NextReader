//! Presentation metadata only. Temporary media URLs stay in the source host.

pub mod subtitles;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoCue {
    pub start_ms: u32,
    pub end_ms: u32,
    pub text: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoEpisode {
    pub key: String,
    pub title: String,
    pub season: Option<u32>,
    pub episode: Option<u32>,
    pub choices: Vec<VideoQuality>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoQuality {
    /// Opaque selection bound to this installation, work, episode and descriptor.
    pub id: String,
    pub label: String,
    pub host: String,
    pub subtitles: Vec<String>,
    pub expires_at: Option<i64>,
    pub server: Option<String>,
    pub language: Option<String>,
    pub edition: Option<String>,
    pub codec: Option<String>,
    pub format: Option<String>,
    pub resolution: Option<u32>,
    pub audio_only: bool,
    pub deferred: bool,
    pub adaptive: bool,
    pub seekable: bool,
    pub cast_allowed: bool,
    pub download_allowed: bool,
}

#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoQualityPage {
    pub choices: Vec<VideoQuality>,
    pub has_next_page: bool,
}

#[derive(Clone, Debug, Default, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoTimeline {
    pub markers: Vec<VideoMarker>,
    pub transcript: Vec<VideoCue>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoMarker {
    pub kind: String,
    pub start_ms: u32,
    pub end_ms: u32,
}
