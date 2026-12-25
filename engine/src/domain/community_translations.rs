//! IReader community proxy protocol. Only the local approval identity uses SHA-256.
use super::translations::{MAX_TEXT_BYTES, TranslationRecord};
use serde::{Deserialize, Serialize};

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommunityChapter {
    pub mature: bool,
    pub unclassified: bool,
    pub revision: i64,
    pub endpoint: String,
    pub identity: String,
    /// Stable through a translation save only. Includes the original chapter,
    /// source classification, approved proxy and settings generation.
    #[serde(default)]
    pub source_identity: String,
    #[serde(default)]
    pub saved_engine: String,
    /// Only a new foreground translation is eligible for publish-on-save.
    #[serde(default)]
    pub saved_job: String,
    pub title: String,
    pub author: String,
    pub chapter: String,
    pub saved: Option<TranslationRecord>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommunityTranslationRequest {
    #[serde(default)]
    pub allow_mature: bool,
    pub book_id: u32,
    pub chapter_index: u32,
    pub revision: i64,
    pub endpoint: String,
    pub identity: String,
    pub target_language: String,
    pub action: String,
    pub id: String,
    pub approved: bool,
    pub minimum_rating: f64,
    pub contributor_name: String,
    pub preview_hash: String,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CommunityTranslation {
    pub id: String,
    pub engine_id: String,
    pub source_language: String,
    pub target_language: String,
    pub text: String,
    pub rating: f64,
    pub contributor_name: String,
    pub download_count: u32,
    pub preview_hash: String,
}

// Worker v1 has no moderation column. Use only explicit labels from the local source.
pub(crate) fn mature_genres(genres: &[String]) -> bool {
    genres.iter().any(|label| {
        matches!(
            label.trim().to_ascii_lowercase().as_str(),
            "adult" | "mature" | "nsfw" | "18+" | "r18" | "r-18" | "smut" | "erotica" | "hentai"
        )
    })
}

// Kotlin Long.toString(16) has a leading minus sign for negative values.
fn kotlin_hash(value: &str, include_length: bool) -> String {
    let mut hash = 0i64;
    let mut length = 0i64;
    for unit in value.encode_utf16() {
        hash = hash.wrapping_mul(31).wrapping_add(i64::from(unit));
        length += 1;
    }
    if include_length {
        hash ^= length << 32;
    }
    let sign = if hash < 0 { "-" } else { "" };
    let digits = format!("{sign}{:x}", hash.unsigned_abs());
    format!("{digits:0>16}")
}

fn normalized(value: &str) -> String {
    value
        .trim_matches(|c: char| {
            matches!(c, '\t'..='\r' | '\u{1c}'..=' ' | '\u{a0}' | '\u{1680}' |
            '\u{2000}'..='\u{200a}' | '\u{2028}' | '\u{2029}' | '\u{202f}' |
            '\u{205f}' | '\u{3000}')
        })
        .to_lowercase()
}

pub(crate) fn content_hash(body: &str) -> String {
    kotlin_hash(&normalized(body), true)
}

pub(crate) fn book_hash(title: &str, author: &str) -> String {
    kotlin_hash(
        &format!("{}|{}", normalized(title), normalized(author)),
        false,
    )
}

// Wire order (including the second "have") is significant.
const WORDS: &[&str] = &[
    "the", "and", "that", "have", "for", "not", "with", "you", "this", "but", "his", "from",
    "they", "were", "been", "have", "said", "each", "which", "their", "will", "would", "there",
    "could", "other", "into", "more", "some", "time", "very", "when", "come", "made", "find",
    "here", "many", "make", "like", "back", "only", "over", "such", "year", "take", "also", "just",
    "know", "people", "than", "first", "<p>", "</p>", "<br>", "<br/>", "<div>", "</div>", "<span>",
    "</span>", "\n\n", "  ", "\t", ". ", ", ", "! ", "? ", ": ", "; ",
];

const INVALID: &str = "community_translation:invalid";

fn code(index: usize) -> String {
    format!("\x01{}", char::from(index as u8))
}

pub(crate) fn decompress(bytes: &[u8], size: usize) -> Result<String, String> {
    if size == 0 || size > MAX_TEXT_BYTES || bytes.len() > MAX_TEXT_BYTES {
        return Err(INVALID.into());
    }
    let mut chars = std::str::from_utf8(bytes).map_err(|_| INVALID)?.chars();
    let mut result = String::new();
    while let Some(mut c) = chars.next() {
        let mut count = 1;
        if c == '\x02' {
            let mut probe = chars.clone();
            if let (Some(n), Some(value)) = (probe.next(), probe.next()) {
                if !(4..=255).contains(&(n as u32)) || value.len_utf16() != 1 {
                    return Err(INVALID.into());
                }
                count = n as usize;
                c = value;
                chars = probe;
            }
        }
        if result.len() + count * c.len_utf8() > MAX_TEXT_BYTES {
            return Err(INVALID.into());
        }
        result.extend(std::iter::repeat_n(c, count));
    }
    for (index, word) in WORDS.iter().enumerate() {
        if !result.contains('\x01') {
            break;
        }
        let marker = code(index);
        let extra = word.len().saturating_sub(2);
        if extra != 0 && result.len() + result.matches(&marker).count() * extra > MAX_TEXT_BYTES {
            return Err(INVALID.into());
        }
        result = result.replace(&marker, word);
    }
    if result.len() != size || result.trim().is_empty() || result.contains(['\0', '\x01', '\x02']) {
        return Err(INVALID.into());
    }
    Ok(result)
}

pub(crate) fn compress(text: &str) -> Result<Vec<u8>, String> {
    if text.is_empty() || text.len() > MAX_TEXT_BYTES || text.contains(['\0', '\x01', '\x02']) {
        return Err(INVALID.into());
    }
    if text.len() < 500 {
        return Ok(text.as_bytes().to_vec());
    }
    let mut encoded = text.to_owned();
    for (index, word) in WORDS.iter().enumerate() {
        encoded = encoded.replace(word, &code(index));
    }
    let mut output = String::new();
    let mut chars = encoded.chars().peekable();
    while let Some(c) = chars.next() {
        let mut count = 1u8;
        while c.len_utf16() == 1 && count < 255 && chars.next_if_eq(&c).is_some() {
            count += 1;
        }
        if count >= 4 {
            output.extend(['\x02', char::from(count), c]);
        } else {
            output.extend(std::iter::repeat_n(c, usize::from(count)));
        }
    }
    // Kotlin's dictionary index 2 aliases its RLE marker. Use the supported
    // uncompressed wire representation whenever Kotlin would corrupt the text.
    if output.len() < text.len() && decompress(output.as_bytes(), text.len()).as_deref() == Ok(text)
    {
        Ok(output.into_bytes())
    } else {
        Ok(text.as_bytes().to_vec())
    }
}
