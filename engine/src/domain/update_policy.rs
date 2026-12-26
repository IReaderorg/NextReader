//! Device-local per-book restrictions. They can narrow an existing update
//! permission but never authorize a source or override a global restriction.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct BookUpdatePolicy {
    pub book_id: u32,
    /// Compare-and-set revision. A book with no policy yet has revision zero.
    pub revision: u32,
    /// inherit, manual, paused, or interval. Explicit single-book refreshes
    /// remain available in all modes.
    pub mode: String,
    /// Minimum time between scheduled updates. Zero outside interval mode.
    pub interval_hours: u32,
}

impl BookUpdatePolicy {
    pub(crate) fn valid(&self) -> bool {
        self.book_id > 0
            && match self.mode.as_str() {
                "inherit" | "manual" | "paused" => self.interval_hours == 0,
                "interval" => (1..=8760).contains(&self.interval_hours),
                _ => false,
            }
    }
}
