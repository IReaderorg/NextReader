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
pub struct VideoBroadcast {
    pub kind: String,
    pub channel: String,
    pub starts_at: Option<i64>,
    pub ends_at: Option<i64>,
    pub replay_until: Option<i64>,
    pub live_allowed: bool,
    pub seek_allowed: bool,
    pub state: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoEpisode {
    pub key: String,
    pub title: String,
    pub season: Option<u32>,
    pub episode: Option<u32>,
    #[serde(default)]
    pub broadcast: Option<VideoBroadcast>,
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
    /// Indices into subtitles. Absent rights never authorize saving a track.
    #[serde(default)]
    pub subtitle_downloads: Vec<u32>,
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
    #[serde(default)]
    pub live: bool,
    #[serde(default)]
    pub replay: bool,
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
    #[serde(default)]
    pub preview_interval_ms: Option<u32>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoMarker {
    pub kind: String,
    pub start_ms: u32,
    pub end_ms: u32,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoResolutionReview {
    pub source_id: String,
    pub origins: Vec<String>,
    pub token: String,
}

/// The reviewed edition and page to resolve. No network permission is implicit in this request.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct VideoResolutionRequest {
    pub book_url: String,
    pub choice_id: String,
    pub page: u32,
    pub token: String,
    pub operation_id: String,
}

/// A local projection or a pending decision. Never serializes media URLs.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoCatalog {
    pub episodes: Vec<VideoEpisode>,
    pub review: Option<VideoResolutionReview>,
    pub audio_only: bool,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoPosition {
    pub revision: u32,
    pub position_ms: u32,
    pub duration_ms: u32,
}
