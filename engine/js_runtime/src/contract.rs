use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

/// A module and the exact HTTPS origins explicitly approved for its identity.
pub struct Plugin<'a> {
    pub id: &'a str,
    pub script: &'a str,
    pub approved_origins: &'a [&'a str],
}

#[derive(Clone, Copy, Debug)]
pub enum Operation<'a> {
    Search { term: &'a str, page: u32 },
    Popular { page: u32, latest: bool },
    Novel { path: &'a str },
    Chapter { path: &'a str },
}

#[derive(Debug, Clone)]
pub struct Limits {
    pub heap_bytes: usize,
    pub stack_bytes: usize,
    pub timeout: Duration,
    pub script_bytes: usize,
    pub jobs: usize,
    pub requests: usize,
    pub request_bytes: usize,
    pub response_bytes: usize,
    pub transfer_bytes: usize,
    pub output_bytes: usize,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            heap_bytes: 32 << 20,
            stack_bytes: 512 << 10,
            timeout: Duration::from_secs(12),
            script_bytes: 3 << 20,
            jobs: 4096,
            requests: 12,
            request_bytes: 64 << 10,
            response_bytes: 2 << 20,
            transfer_bytes: 8 << 20,
            output_bytes: 2 << 20,
        }
    }
}

#[derive(Clone, Default, Debug)]
pub struct Cancellation(Arc<AtomicBool>);

impl Cancellation {
    pub fn cancel(&self) {
        self.0.store(true, Ordering::Relaxed);
    }

    pub fn is_cancelled(&self) -> bool {
        self.0.load(Ordering::Relaxed)
    }
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub enum RuntimeError {
    InvalidLimits,
    InvalidInput,
    InvalidPlugin,
    InvalidOutput,
    UnsupportedOperation,
    OriginRequired(String),
    InvalidRequest,
    InvalidResponse,
    Cancelled,
    Deadline,
    ScriptTooLarge,
    OutputTooLarge,
    RequestTooLarge,
    ResponseTooLarge,
    JobLimit,
    RequestLimit,
    Stalled,
    Script,
    Broker(BrokerError),
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub enum BrokerError {
    Denied,
    Offline,
    Timeout,
    Cancelled,
    TooLarge,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub struct Book {
    pub name: String,
    pub path: String,
    pub cover: Option<String>,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub struct Chapter {
    pub name: String,
    pub path: String,
    #[serde(rename = "chapterNumber")]
    pub chapter_number: Option<f64>,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub struct Novel {
    pub name: String,
    #[serde(default)]
    pub path: String,
    pub cover: Option<String>,
    pub summary: Option<String>,
    pub author: Option<String>,
    pub chapters: Vec<Chapter>,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
pub enum Output {
    Books(Vec<Book>),
    Novel(Novel),
    /// Untrusted HTML. Sanitize before rendering. Never load in a privileged WebView.
    Chapter(String),
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "UPPERCASE")]
pub enum Method {
    Get,
    Post,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Request {
    pub method: Method,
    pub url: String,
    pub headers: BTreeMap<String, String>,
    pub body: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct Response {
    pub status: u16,
    pub headers: BTreeMap<String, String>,
    pub body: String,
}

/// Host must apply all three values during I/O and count decompressed bytes.
pub struct FetchPolicy<'a> {
    pub deadline: Instant,
    pub cancellation: &'a Cancellation,
    pub max_bytes: usize,
}

/// The only external capability. Do not follow redirects or send credentials.
/// The host must also validate the connected address and isolate each plugin.
pub trait Broker {
    fn fetch(&mut self, request: Request, policy: FetchPolicy<'_>)
    -> Result<Response, BrokerError>;
}
