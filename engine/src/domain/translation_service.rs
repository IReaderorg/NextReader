//! Translation contracts and deterministic text operations. No provider or
//! persistence details cross this boundary.
use serde::{Deserialize, Serialize};
use std::sync::OnceLock;

/// An option returned by a provider. The ID is what the translation endpoint accepts.
#[derive(Clone, Debug, Deserialize, Serialize, Eq, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationModel {
    pub id: String,
    pub name: String,
}

/// Result of a minimal connection probe against a translation provider.
/// Never carries secrets, credentials, or raw HTML/unstructured bodies.
#[derive(Clone, Debug, Deserialize, Serialize, Eq, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationConnectionStatus {
    pub ok: bool,
    pub status_code: Option<u16>,
    pub latency_ms: u32,
    pub issue: Option<TranslationIssue>,
    #[serde(default)]
    pub detail: Option<String>,
}

mod columns;
mod plan;
pub use columns::bilingual_columns;
pub(crate) use plan::{MAX_INPUT_BYTES, Plan, validate_input};

#[derive(Clone, Copy, Debug, Deserialize, Serialize, Eq, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum TranslationAction {
    Pause,
    Resume,
    Cancel,
    Retry,
    Clear,
    Dismiss,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, Eq, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum TranslationTaskStatus {
    Queued,
    Running,
    Completed,
    Failed,
    Cancelled,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, Eq, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum TranslationIssue {
    Cancelled,
    Timeout,
    Rejected,
    Credentials,
    Busy,
    Unavailable,
    TooLarge,
    BadResponse,
    Empty,
    Stale,
    Interrupted,
    Storage,
}

impl TranslationIssue {
    pub(crate) fn key(self) -> &'static str {
        match self {
            Self::Cancelled => "cancelled",
            Self::Timeout => "timeout",
            Self::Rejected => "rejected",
            Self::Credentials => "credentials",
            Self::Busy => "busy",
            Self::Unavailable => "unavailable",
            Self::TooLarge => "tooLarge",
            Self::BadResponse => "badResponse",
            Self::Empty => "empty",
            Self::Stale => "stale",
            Self::Interrupted => "interrupted",
            Self::Storage => "storage",
        }
    }

    pub fn public(self) -> String {
        format!("translation.{}", self.key())
    }
}

/// Local preview for one explicitly approved follow-up. Never return the body.
#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NextTranslation {
    pub chapter_index: u32,
    pub title: String,
    pub identity: String,
}

/// A missing text selects a background group of local chapters. A supplied
/// text is checked against the selected chapter, or used only for speech when
/// there is no chapter index. The secret never belongs to persisted state.
#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TranslationRequest {
    pub book_id: u32,
    pub chapter_indices: Vec<u32>,
    pub text: Option<String>,
    pub use_glossary: bool,
    pub revision: i64,
    pub approved: bool,
    pub api_key: String,
}

impl std::fmt::Debug for TranslationRequest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TranslationRequest")
            .field("chapter_count", &self.chapter_indices.len())
            .field("foreground", &self.text.is_some())
            .finish_non_exhaustive()
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationTaskRecord {
    pub id: String,
    pub book_id: u32,
    pub chapter_index: Option<u32>,
    pub title: String,
    pub status: TranslationTaskStatus,
    pub done: u32,
    pub total: u32,
    pub issue: Option<TranslationIssue>,
    pub foreground: bool,
    pub saved: bool,
    pub use_glossary: bool,
    pub revision: i64,
    #[serde(default)]
    pub http_status: Option<u16>,
    #[serde(default)]
    pub detail: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationState {
    pub paused: bool,
    pub tasks: Vec<TranslationTaskRecord>,
    pub submitted: Vec<String>,
}

fn bilingual_limits(original: &str, translated: &str) -> Result<(), String> {
    const MAX_ORIGINAL: usize = 32 * 1024 * 1024;
    if original.len() > MAX_ORIGINAL || translated.len() > plan::MAX_OUTPUT_BYTES {
        return Err(TranslationIssue::TooLarge.public());
    }
    Ok(())
}

/// Preserve line breaks inside a paragraph. A blank side passes the other
/// string through verbatim. Iterate both sides without collecting paragraphs.
pub fn bilingual(original: String, translated: String) -> Result<String, String> {
    bilingual_limits(&original, &translated)?;
    static BREAK: OnceLock<regex::Regex> = OnceLock::new();
    let split = BREAK.get_or_init(|| {
        regex::Regex::new(r"\r?\n[\s\u{feff}]*\r?\n").expect("paragraph delimiter")
    });
    let mut left = split
        .split(&original)
        .map(trim)
        .filter(|s| !s.is_empty())
        .peekable();
    let mut right = split
        .split(&translated)
        .map(trim)
        .filter(|s| !s.is_empty())
        .peekable();
    if left.peek().is_none() {
        return Ok(translated);
    }
    if right.peek().is_none() {
        return Ok(original);
    }
    let mut output = String::with_capacity(original.len() + translated.len());
    loop {
        let pair = [left.next(), right.next()];
        if pair == [None, None] {
            return Ok(output);
        }
        for paragraph in pair.into_iter().flatten() {
            if !output.is_empty() {
                output.push_str("\n\n");
            }
            output.push_str(paragraph);
        }
    }
}

fn whitespace(c: char) -> bool {
    c.is_whitespace() || c == '\u{feff}'
}

fn trim(s: &str) -> &str {
    s.trim_matches(whitespace)
}
