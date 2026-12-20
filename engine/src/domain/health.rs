//! Offline chapter quality findings. Text bodies stay in the engine.
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ChapterHealthReason {
    Empty,
    Unreadable,
    TooShort,
    ErrorPage,
    Replacements,
    Html,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterHealthFinding {
    pub index: u32,
    pub title: String,
    pub reason: ChapterHealthReason,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub word_count: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub character_count: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub replacement_count: Option<u32>,
    pub can_repair: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repair_token: Option<String>,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterHealthPage {
    pub total_chapters: u32,
    pub missing_offline: u32,
    pub scanned_chapters: u32,
    pub next_index: Option<u32>,
    pub issues: Vec<ChapterHealthFinding>,
}

const ERROR_MARKERS: [&str; 10] = [
    "404 not found",
    "502 bad gateway",
    "503 service unavailable",
    "504 gateway timeout",
    "access denied",
    "just a moment...",
    "checking your browser",
    "enable javascript and cookies",
    "cloudflare ray id",
    "attention required! | cloudflare",
];

// Match the original ECMAScript whitespace and ASCII word-boundary rules.
static HTML: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"<(?:[\s&&[^\u{85}]]|\u{feff})*(?i-u:!doctype|html|head|body|script|style|div|iframe)(?-u:\b)")
        .expect("static HTML leak pattern")
});

#[derive(Default)]
struct Counts {
    replacements: u32,
    compact: u32,
    words: u32,
}

/// The reader counts UTF-16 code units for both thresholds and displayed
/// lengths. Compute all counts together without splitting or copying the text.
fn inspect(text: &str, counts: &mut Counts) -> Option<ChapterHealthReason> {
    let text = text.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}');
    if text.is_empty() {
        return Some(ChapterHealthReason::Empty);
    }
    let mut length = 0u32;
    let mut in_word = false;
    for ch in text.chars() {
        let units = ch.len_utf16() as u32;
        length += units;
        counts.replacements += u32::from(ch == char::REPLACEMENT_CHARACTER);
        if (ch.is_whitespace() && ch != '\u{85}') || ch == '\u{feff}' {
            in_word = false;
        } else {
            counts.compact += units;
            counts.words += u32::from(!in_word);
            in_word = true;
        }
    }
    if length < 2400 {
        let lower = text.to_lowercase();
        if ERROR_MARKERS.iter().any(|marker| lower.contains(marker)) {
            return Some(ChapterHealthReason::ErrorPage);
        }
    }
    if counts.replacements >= 5 && counts.replacements >= length.div_ceil(50) {
        return Some(ChapterHealthReason::Replacements);
    }
    if HTML.is_match(text) {
        return Some(ChapterHealthReason::Html);
    }
    if counts.compact < 60 && counts.words < 20 {
        return Some(ChapterHealthReason::TooShort);
    }
    None
}

pub(crate) fn suspicious(text: &str) -> bool {
    inspect(text, &mut Counts::default()).is_some()
}

pub(crate) fn finding(index: u32, title: &str, text: Option<&str>) -> Option<ChapterHealthFinding> {
    let mut counts = Counts::default();
    let reason = match text {
        Some(text) => inspect(text, &mut counts)?,
        None => ChapterHealthReason::Unreadable,
    };
    let short = reason == ChapterHealthReason::TooShort;
    Some(ChapterHealthFinding {
        index,
        title: title.to_owned(),
        reason,
        word_count: short.then_some(counts.words),
        character_count: short.then_some(counts.compact),
        replacement_count: (reason == ChapterHealthReason::Replacements)
            .then_some(counts.replacements),
        can_repair: false,
        repair_token: None,
    })
}
