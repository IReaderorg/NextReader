//! Offline chapter quality findings. Text bodies stay in the engine.
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;

#[derive(Clone, Debug, Deserialize, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterHealthFinding {
    pub index: u32,
    pub title: String,
    pub kind: String,
    pub detail: String,
    pub can_repair: bool,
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

/// The reader counts UTF-16 code units for both thresholds and displayed
/// lengths. Compute all counts together without splitting or copying the text.
fn inspect(text: &str) -> Option<(&'static str, String)> {
    let text = text.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}');
    if text.is_empty() {
        return Some(("empty", "Chapter has no readable text".into()));
    }
    let (mut length, mut replacements, mut compact, mut words) = (0usize, 0usize, 0usize, 0usize);
    let mut in_word = false;
    for ch in text.chars() {
        let units = ch.len_utf16();
        length += units;
        replacements += usize::from(ch == char::REPLACEMENT_CHARACTER);
        if (ch.is_whitespace() && ch != '\u{85}') || ch == '\u{feff}' {
            in_word = false;
        } else {
            compact += units;
            words += usize::from(!in_word);
            in_word = true;
        }
    }
    if length < 2400 {
        let lower = text.to_lowercase();
        if ERROR_MARKERS.iter().any(|marker| lower.contains(marker)) {
            return Some((
                "errorPage",
                "Looks like an HTTP or verification error page".into(),
            ));
        }
    }
    if replacements >= 5 && replacements * 50 >= length {
        return Some((
            "garbled",
            format!("Contains {replacements} corrupted replacement characters"),
        ));
    }
    if HTML.is_match(text) {
        return Some(("garbled", "Contains unparsed HTML markup".into()));
    }
    if compact < 60 && words < 20 {
        return Some(("tooShort", format!("{words} words ({compact} characters)")));
    }
    None
}

pub(crate) fn finding(
    index: u32,
    title: &str,
    text: Option<&str>,
    can_repair: bool,
) -> Option<ChapterHealthFinding> {
    let (kind, detail) = match text {
        Some(text) => inspect(text)?,
        None => ("empty", "Could not read offline chapter data".into()),
    };
    Some(ChapterHealthFinding {
        index,
        title: title.to_owned(),
        kind: kind.into(),
        detail,
        can_repair,
    })
}
