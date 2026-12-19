//! Opt-in local diagnostics. A trace can observe an operation, never decide its outcome.
//! Store only canonical capabilities and public failure categories, even on import.
mod names;
mod store;

#[cfg(test)]
mod tests;

pub use store::{configure, configure_checked, events, level, snapshot};

use serde::{Deserialize, Serialize};
use std::{
    path::{Path, PathBuf},
    sync::Arc,
    time::{Instant, SystemTime, UNIX_EPOCH},
};

pub const FILE_NAME: &str = ".nextreader.trace";
const MAX_BYTES: usize = 1024 * 1024;
const VERSION: u8 = 1;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Level {
    #[default]
    Off,
    Timings,
    Detailed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Layer {
    Cli,
    Http,
    Bridge,
    Engine,
    Database,
    Worker,
    Source,
    Cache,
    Presentation,
}

#[derive(Clone, Copy, Default, Debug)]
pub struct Metrics {
    pub request_bytes: Option<u64>,
    pub response_bytes: Option<u64>,
    pub retry_count: Option<u32>,
    pub queue_us: Option<u64>,
    pub cache_hit: Option<bool>,
    /// An already measured callback can report its own elapsed time.
    pub elapsed_us: Option<u64>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Event {
    pub version: u8,
    pub id: String,
    pub at_ms: u64,
    pub layer: Layer,
    pub operation: String,
    pub elapsed_us: u64,
    pub success: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub request_bytes: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub response_bytes: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub retry_count: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub queue_us: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub cache_hit: Option<bool>,
}

impl Event {
    /// Apply the same restrictions to a decoded line and a new observation.
    pub fn valid(&self, level: Level) -> bool {
        level != Level::Off
            && self.version == VERSION
            && valid_id(&self.id)
            && self.operation == names::operation(&self.operation)
            && self.success == self.error.is_none()
            && self
                .error
                .as_deref()
                .is_none_or(|code| code == names::error(code))
            && (level == Level::Detailed
                || (self.request_bytes.is_none()
                    && self.response_bytes.is_none()
                    && self.retry_count.is_none()
                    && self.queue_us.is_none()
                    && self.cache_hit.is_none()))
    }
}

pub fn fresh_id() -> Result<String, String> {
    let mut bytes = [0; 16];
    getrandom::fill(&mut bytes).map_err(|_| "trace.random")?;
    Ok(format!("{:032x}", u128::from_be_bytes(bytes)))
}

pub fn valid_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

struct Recording {
    root: PathBuf,
    id: String,
    generation: String,
    level: Level,
}

/// Dropping an unfinished scope produces no event. Explicit finish owns the outcome.
pub struct Trace {
    recording: Arc<Recording>,
    layer: Layer,
    operation: &'static str,
    started: Instant,
}

impl Trace {
    pub fn start(root: &Path, id: Option<&str>, layer: Layer, operation: &str) -> Option<Self> {
        let (level, generation) = store::active(root)?;
        let id = match id {
            Some(id) if valid_id(id) => id.to_owned(),
            Some(_) => return None,
            None => fresh_id().ok()?,
        };
        let recording = Arc::new(Recording {
            root: std::path::absolute(root).ok()?,
            id,
            generation,
            level,
        });
        Some(Self {
            recording,
            layer,
            operation: names::operation(operation),
            started: Instant::now(),
        })
    }

    pub(super) fn in_profile(&self, root: &Path) -> bool {
        self.recording.root == root
            || (!root.is_absolute()
                && std::path::absolute(root).is_ok_and(|path| path == self.recording.root))
    }

    pub fn child(&self, layer: Layer, operation: &str) -> Self {
        Self {
            recording: Arc::clone(&self.recording),
            layer,
            operation: names::operation(operation),
            started: Instant::now(),
        }
    }

    pub fn id(&self) -> &str {
        &self.recording.id
    }

    pub fn finish(self, error: Option<&str>, metrics: Metrics) {
        let elapsed_us = metrics.elapsed_us.unwrap_or_else(|| {
            u64::try_from(self.started.elapsed().as_micros()).unwrap_or(u64::MAX)
        });
        let at_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .ok()
            .and_then(|d| d.as_millis().try_into().ok())
            .unwrap_or_default();
        let metrics = if self.recording.level == Level::Detailed {
            metrics
        } else {
            Metrics::default()
        };
        let event = Event {
            version: VERSION,
            id: self.id().to_owned(),
            at_ms,
            layer: self.layer,
            operation: self.operation.to_owned(),
            elapsed_us,
            success: error.is_none(),
            error: error.map(|code| names::error(code).to_owned()),
            request_bytes: metrics.request_bytes,
            response_bytes: metrics.response_bytes,
            retry_count: metrics.retry_count,
            queue_us: metrics.queue_us,
            cache_hit: metrics.cache_hit,
        };
        let _ = store::append(&self.recording, &event);
    }
}
