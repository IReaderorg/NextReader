//! Per-chapter translations and original-text identity.
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub const MAX_TEXT_BYTES: usize = 2 * 1024 * 1024;
const MAX_SAFE_INTEGER: i64 = 9_007_199_254_740_991;

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationRecord {
    pub book_id: u32,
    pub chapter_index: u32,
    pub title: String,
    pub source_lang: String,
    pub target_lang: String,
    #[serde(default)]
    pub source_hash: String,
    pub text: String,
    pub updated_at_ms: i64,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TranslationSummary {
    pub book_id: u32,
    pub chapter_index: u32,
    pub title: String,
    pub source_lang: String,
    pub target_lang: String,
    pub updated_at_ms: i64,
    pub char_count: u32,
}

/// An immutable view used for paging through matches in one saved text.
#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TranslationView {
    pub entry: TranslationRecord,
    pub revision: String,
}

impl TranslationRecord {
    pub fn validate(&self) -> Result<(), String> {
        if self.text.len() > MAX_TEXT_BYTES
            || self.text.trim().is_empty()
            || self.text.contains('\0')
        {
            return Err("Saved translation text is empty, invalid or too large.".into());
        }
        if self.book_id == 0
            || !(0..=MAX_SAFE_INTEGER).contains(&self.updated_at_ms)
            || [
                (&self.title, 2048),
                (&self.source_lang, 32),
                (&self.target_lang, 32),
                (&self.source_hash, 128),
            ]
            .into_iter()
            .any(|(field, limit)| field.len() > limit || field.contains('\0'))
        {
            return Err("Saved translation metadata is invalid.".into());
        }
        Ok(())
    }

    pub fn char_count(&self) -> u32 {
        self.text.encode_utf16().count() as u32
    }

    pub fn matches(&self, source: &str) -> bool {
        if self.source_hash.is_empty() {
            return true;
        }
        if self.source_hash.len() == 64 {
            return self.source_hash.eq_ignore_ascii_case(&source_hash(source));
        }
        let Some((hash, length)) = self.source_hash.split_once(':') else {
            return false;
        };
        if hash.len() != 16 || length.parse::<usize>().ok() != Some(source.encode_utf16().count()) {
            return false;
        }
        hash == legacy_hash(source, false) || hash == legacy_hash(source, true)
    }

    pub(crate) fn known_hash(&self) -> bool {
        let hex = |s: &str| s.bytes().all(|b| b.is_ascii_hexdigit());
        let hash = &self.source_hash;
        hash.len() == 64 && hex(hash)
            || hash.split_once(':').is_some_and(|(digits, units)| {
                digits.len() == 16 && hex(digits) && units.parse::<u32>().is_ok()
            })
    }
}

pub(crate) fn source_hash(source: &str) -> String {
    use std::fmt::Write;
    let mut result = String::with_capacity(64);
    for byte in Sha256::digest(source.as_bytes()) {
        write!(&mut result, "{byte:02x}").expect("writing to a String");
    }
    result
}

/// The original Dart client hashed UTF-16 code units. Its JavaScript build
/// rounded each unsigned multiplication to a double before truncating to u32.
fn legacy_hash(source: &str, web: bool) -> String {
    const PRIME: u32 = 0x01000193;
    let mul = |value: u32| {
        if web {
            (f64::from(value) * f64::from(PRIME)) as u64 as u32
        } else {
            value.wrapping_mul(PRIME)
        }
    };
    let (mut a, mut b) = (0x811c9dc5u32, 0x9e3779b9u32);
    for (index, unit) in source.encode_utf16().enumerate() {
        a = mul(a ^ u32::from(unit));
        b = mul(b ^ u32::from(unit).wrapping_add(index as u32));
    }
    format!("{a:08x}{b:08x}")
}
