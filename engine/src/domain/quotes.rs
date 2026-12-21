//! Personal quotes remain independent of the source book.
use serde::{Deserialize, Serialize};

pub const MAX_QUOTES: usize = 500;
pub const MAX_TEXT_UNITS: usize = 1000;
pub const MAX_META_UNITS: usize = 200;
pub const MAX_ID_UNITS: usize = 128;
pub const MAX_TIMESTAMP: i64 = 9_007_199_254_740_991;

#[derive(Clone, Copy, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum QuoteStyle {
    Paper,
    Midnight,
    Sepia,
    Ocean,
    Forest,
    GradientSunset,
    GradientOcean,
    GradientForest,
    GradientLavender,
    GradientMidnight,
    MinimalLight,
    MinimalDark,
    PaperTexture,
    BookCover,
    AuroraBorealis,
    Cyberpunk,
    RoseGold,
    CosmicPurple,
}

impl QuoteStyle {
    pub fn key(self) -> &'static str {
        match self {
            Self::Paper => "paper",
            Self::Midnight => "midnight",
            Self::Sepia => "sepia",
            Self::Ocean => "ocean",
            Self::Forest => "forest",
            Self::GradientSunset => "gradientSunset",
            Self::GradientOcean => "gradientOcean",
            Self::GradientForest => "gradientForest",
            Self::GradientLavender => "gradientLavender",
            Self::GradientMidnight => "gradientMidnight",
            Self::MinimalLight => "minimalLight",
            Self::MinimalDark => "minimalDark",
            Self::PaperTexture => "paperTexture",
            Self::BookCover => "bookCover",
            Self::AuroraBorealis => "auroraBorealis",
            Self::Cyberpunk => "cyberpunk",
            Self::RoseGold => "roseGold",
            Self::CosmicPurple => "cosmicPurple",
        }
    }
    pub fn from_key(value: &str) -> Option<Self> {
        [
            Self::Paper,
            Self::Midnight,
            Self::Sepia,
            Self::Ocean,
            Self::Forest,
            Self::GradientSunset,
            Self::GradientOcean,
            Self::GradientForest,
            Self::GradientLavender,
            Self::GradientMidnight,
            Self::MinimalLight,
            Self::MinimalDark,
            Self::PaperTexture,
            Self::BookCover,
            Self::AuroraBorealis,
            Self::Cyberpunk,
            Self::RoseGold,
            Self::CosmicPurple,
        ]
        .into_iter()
        .find(|s| s.key() == value)
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct QuoteRecord {
    pub id: String,
    pub text: String,
    pub book_title: String,
    pub author: String,
    pub chapter_title: String,
    pub style: QuoteStyle,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct QuoteExports {
    pub plain: String,
    pub markdown: String,
    pub svg: String,
}

fn valid_text(value: &str, limit: usize, multiline: bool) -> bool {
    // Match Dart String.length in UTF-16 code units. One unit occupies at
    // most three UTF-8 bytes, including non-BMP characters split over two.
    if value.len() > limit * 3 || value.encode_utf16().count() > limit {
        return false;
    }
    !value.chars().any(|c| {
        matches!(c, '\u{fffe}' | '\u{ffff}')
            || (c.is_control() && !(multiline && matches!(c, '\t' | '\n' | '\r')))
    })
}

pub(crate) fn trimmed(value: &str) -> &str {
    // Flutter String.trim also removes a byte-order mark at either edge.
    value.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
}

pub(crate) fn validate_id(id: &str) -> Result<(), String> {
    if !valid_text(id, MAX_ID_UNITS, false) || trimmed(id).is_empty() {
        return Err("Invalid saved quote ID.".into());
    }
    Ok(())
}

impl QuoteRecord {
    /// Match the editor at save time. Imported and restored text stays intact.
    pub(crate) fn trim_editor_fields(&mut self) {
        for field in [
            &mut self.text,
            &mut self.book_title,
            &mut self.author,
            &mut self.chapter_title,
        ] {
            let clean = trimmed(field);
            if clean.len() != field.len() {
                *field = clean.to_owned();
            }
        }
    }

    pub fn validate(&self) -> Result<(), String> {
        validate_id(&self.id)?;
        if !valid_text(&self.text, MAX_TEXT_UNITS, true)
            || trimmed(&self.text).is_empty()
            || [&self.book_title, &self.author, &self.chapter_title]
                .into_iter()
                .any(|s| !valid_text(s, MAX_META_UNITS, false))
            || trimmed(&self.book_title).is_empty()
        {
            return Err("Quote text or attribution is invalid or too long.".into());
        }
        if self.created_at_ms < 0
            || !(self.created_at_ms..=MAX_TIMESTAMP).contains(&self.updated_at_ms)
        {
            return Err("Invalid quote timestamp.".into());
        }
        Ok(())
    }
}
