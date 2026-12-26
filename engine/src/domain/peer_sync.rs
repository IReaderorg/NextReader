//! Native-only, explicitly paired transfers. No invitation or opaque book
//! identity is included in a position preview.
#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PeerReceiveProgress {
    pub received: u32,
    /// Zero until the transport accepts a bounded incoming frame.
    pub total: u32,
}

#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PeerOffer {
    pub id: String,
    pub code: String,
    pub address: Option<String>,
    pub count: u32,
}

#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PeerPreview {
    pub id: String,
    pub skipped: u32,
    pub positions: Vec<PeerPosition>,
}

#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PeerPosition {
    pub id: String,
    pub title: String,
    pub local_chapter: u32,
    pub local_progress: f64,
    pub local_time_ms: i64,
    pub peer_chapter: u32,
    pub peer_progress: f64,
    pub peer_time_ms: i64,
}
