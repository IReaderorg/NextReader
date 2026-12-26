//! Rules assign a book to a category only when the reader requests a batch.
use serde::{Deserialize, Serialize};
use std::borrow::Borrow;

pub const MAX_RULES: usize = 10_000;
pub const MAX_ID_UNITS: usize = 128;
pub const MAX_VALUE_UNITS: usize = 1024;
pub const MAX_TIMESTAMP: i64 = 9_007_199_254_740_991;

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CategoryOrder {
    pub ids: Vec<u32>,
    pub show_empty: bool,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum CategoryRuleKind {
    TitleContains,
    AuthorContains,
    FavoritesOnly,
    DownloadedOnly,
    FinishedOnly,
    MinChapters,
}

impl CategoryRuleKind {
    pub fn key(self) -> &'static str {
        match self {
            Self::TitleContains => "titleContains",
            Self::AuthorContains => "authorContains",
            Self::FavoritesOnly => "favoritesOnly",
            Self::DownloadedOnly => "downloadedOnly",
            Self::FinishedOnly => "finishedOnly",
            Self::MinChapters => "minChapters",
        }
    }

    pub fn from_key(value: &str) -> Option<Self> {
        [
            Self::TitleContains,
            Self::AuthorContains,
            Self::FavoritesOnly,
            Self::DownloadedOnly,
            Self::FinishedOnly,
            Self::MinChapters,
        ]
        .into_iter()
        .find(|kind| kind.key() == value)
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CategoryRuleRecord {
    pub id: String,
    pub category_id: u32,
    pub kind: CategoryRuleKind,
    pub value: String,
    pub enabled: bool,
    pub updated_at_ms: i64,
}

pub(crate) fn trim(value: &str) -> &str {
    value.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
}

fn valid_text(value: &str, limit: usize) -> bool {
    value.len() <= limit * 3
        && value.encode_utf16().count() <= limit
        && !value.chars().any(char::is_control)
}

pub(crate) fn validate_id(id: &str) -> Result<(), String> {
    if !valid_text(id, MAX_ID_UNITS) || trim(id).is_empty() {
        return Err("Invalid category rule ID.".into());
    }
    Ok(())
}

impl CategoryRuleRecord {
    /// Preserve decimal and hexadecimal thresholds accepted by the old editor.
    pub(crate) fn minimum_chapters(&self) -> Option<i64> {
        let value = trim(&self.value);
        let decimal;
        let value = if value.is_ascii() {
            value
        } else {
            // The Arabic and Persian keyboards use different decimal ranges.
            decimal = value
                .chars()
                .map(|c| match c {
                    '٠'..='٩' => (b'0' + (c as u32 - '٠' as u32) as u8) as char,
                    '۰'..='۹' => (b'0' + (c as u32 - '۰' as u32) as u8) as char,
                    _ => c,
                })
                .collect::<String>();
            &decimal
        };
        let unsigned = value.strip_prefix('+').unwrap_or(value);
        let parsed = if let Some(hex) = unsigned
            .strip_prefix("0x")
            .or_else(|| unsigned.strip_prefix("0X"))
        {
            i64::from_str_radix(hex, 16)
        } else {
            value.parse()
        };
        parsed.ok().filter(|n| *n > 0)
    }

    pub fn validate(&self) -> Result<(), String> {
        validate_id(&self.id)?;
        if self.category_id == 0 || !(0..=MAX_TIMESTAMP).contains(&self.updated_at_ms) {
            return Err("Invalid category rule.".into());
        }
        if !valid_text(&self.value, MAX_VALUE_UNITS) {
            return Err("categoryRule.value".into());
        }
        match self.kind {
            CategoryRuleKind::TitleContains | CategoryRuleKind::AuthorContains
                if trim(&self.value).is_empty() =>
            {
                Err("categoryRule.keyword".into())
            }
            CategoryRuleKind::MinChapters if self.minimum_chapters().is_none() => {
                Err("categoryRule.threshold".into())
            }
            _ => Ok(()),
        }
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CategoryEntry {
    pub id: u32,
    pub name: String,
    pub member_count: u32,
    pub checked: bool,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SmartCounts {
    pub in_progress: u32,
    pub unread: u32,
    pub downloaded: u32,
    pub finished: u32,
    pub favorites: u32,
    pub uncategorized: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CategoryOverview {
    pub categories: Vec<CategoryEntry>,
    pub rules: Vec<CategoryRuleRecord>,
    pub smart: SmartCounts,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct RuleApplication {
    pub assigned: u32,
    pub rules_evaluated: u32,
}

/// One local snapshot of the active rules and their current destinations.
/// Only the opaque review ID needs to return when the reader approves.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CategoryApplicationReview {
    pub preview_id: String,
    pub assigned: u32,
    pub rules: Vec<CategoryRuleRecord>,
    pub categories: Vec<CategoryEntry>,
}

/// Text matching uses Unicode lowercasing, the same literal search as the
/// reader's previous implementation. SQLite lower() only covers ASCII.
enum Predicate {
    Title(String),
    Author(String),
    Favorite,
    Downloaded,
    Finished,
    Minimum(i64),
}

pub(crate) struct RuleSet {
    predicates: Vec<(u32, Predicate)>,
    pub titles: bool,
    pub authors: bool,
    pub downloads: bool,
}

pub(crate) struct BookFacts {
    pub title: String,
    pub author: String,
    pub chapter_count: i64,
    pub finished: bool,
    pub favorite: bool,
    pub downloaded: bool,
}

impl RuleSet {
    pub fn compile(records: Vec<CategoryRuleRecord>) -> Result<Self, String> {
        Self::compile_records(records)
    }

    pub(crate) fn compile_records<T: Borrow<CategoryRuleRecord>>(
        records: impl IntoIterator<Item = T>,
    ) -> Result<Self, String> {
        let mut predicates = Vec::new();
        let mut titles = false;
        let mut authors = false;
        let mut downloads = false;
        for entry in records {
            let rule = entry.borrow();
            if !rule.enabled {
                continue;
            }
            rule.validate()?;
            let predicate = match rule.kind {
                CategoryRuleKind::TitleContains => {
                    titles = true;
                    Predicate::Title(trim(&rule.value).to_lowercase())
                }
                CategoryRuleKind::AuthorContains => {
                    authors = true;
                    Predicate::Author(trim(&rule.value).to_lowercase())
                }
                CategoryRuleKind::FavoritesOnly => Predicate::Favorite,
                CategoryRuleKind::DownloadedOnly => {
                    downloads = true;
                    Predicate::Downloaded
                }
                CategoryRuleKind::FinishedOnly => Predicate::Finished,
                CategoryRuleKind::MinChapters => {
                    Predicate::Minimum(rule.minimum_chapters().ok_or("categoryRule.threshold")?)
                }
            };
            predicates.push((rule.category_id, predicate));
        }
        predicates.sort_unstable_by_key(|(category, _)| *category);
        Ok(Self {
            predicates,
            titles,
            authors,
            downloads,
        })
    }

    pub fn count(&self) -> u32 {
        self.predicates.len() as u32
    }

    pub fn categories(&self, book: &BookFacts) -> impl Iterator<Item = u32> {
        self.predicates
            .chunk_by(|a, b| a.0 == b.0)
            .filter_map(|group| {
                group
                    .iter()
                    .any(|(_, rule)| match rule {
                        Predicate::Title(needle) => book.title.contains(needle),
                        Predicate::Author(needle) => book.author.contains(needle),
                        Predicate::Favorite => book.favorite,
                        Predicate::Downloaded => book.downloaded,
                        Predicate::Finished => book.finished,
                        Predicate::Minimum(minimum) => book.chapter_count >= *minimum,
                    })
                    .then_some(group[0].0)
            })
    }
}

/// 0 leaves a book unfiled, -1 asks, positive values identify a real category.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct DefaultCategory {
    pub id: i64,
    pub name: String,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CategoryResetReview {
    pub categories: u32,
    pub assignments: u32,
    pub rules: u32,
    pub has_default: bool,
    pub undo: bool,
    pub preview_id: String,
}
