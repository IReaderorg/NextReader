//! One operation's recent observations for the selected installation.
//! The state and elapsed milliseconds refer to its latest completed attempt.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceHealth {
    pub operation: String,
    pub state: String,
    pub attempts: u32,
    pub failures: u32,
    pub last_ms: u32,
    /// Unix milliseconds, for display only. Expiry uses the monotonic clock.
    pub updated_at: i64,
}
