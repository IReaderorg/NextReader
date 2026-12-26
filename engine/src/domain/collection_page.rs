//! Bounded library views shared by native, server and command-line clients.
//! Stable ordinals belong to the book, never to the filtered result.
use super::{
    BookSummary,
    quotes::{QuoteRecord, QuoteStyle},
    shelf_query::MAX_PAGE,
};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub const MAX_TEXT_BYTES: u32 = 64 * 1024;
/// A shelf row can use its full metadata budget for either field.
pub const MAX_BOOK_METADATA_BYTES: usize = 16 * 1024;
pub const MAX_HEADING_BYTES: usize = 8 * 1024;
pub(crate) const INVALID: &str = "collection.invalid";
pub(crate) const LIMIT: &str = "collection.limit";

pub(crate) fn validate_page(offset: u32, limit: u32) -> Result<(), String> {
    if limit == 0 || offset.checked_add(limit).is_none() {
        return Err(INVALID.into());
    }
    if limit as usize > MAX_PAGE {
        return Err(LIMIT.into());
    }
    Ok(())
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ShelfWindow {
    pub total: u32,
    pub items: Vec<BookSummary>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ChapterOrder {
    Source,
    Title,
    Bookmarked,
    Read,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ChapterFilter {
    Unread,
    Downloaded,
    Bookmarked,
    Read,
    Duplicate,
    Locked,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterConstraint {
    pub filter: ChapterFilter,
    pub include: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterQuery {
    /// Omit only for a global bookmark list in source order.
    pub book_id: Option<u32>,
    pub order: ChapterOrder,
    pub descending: bool,
    pub search: Option<String>,
    pub filters: Vec<ChapterConstraint>,
    pub offset: u32,
    pub limit: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterEntry {
    pub book_id: u32,
    pub index: u32,
    pub title: String,
    pub bookmarked: bool,
    pub was_read: bool,
    pub available: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterPage {
    pub total: u32,
    pub items: Vec<ChapterEntry>,
}

pub(crate) fn normalized(value: &str) -> String {
    value
        .trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
        .to_lowercase()
}

impl ChapterQuery {
    pub(crate) fn validate(&self) -> Result<(), String> {
        validate_page(self.offset, self.limit)?;
        if self.search.as_ref().is_some_and(|s| s.len() > 16 * 1024) {
            return Err(LIMIT.into());
        }
        if self.book_id == Some(0)
            || self.filters.len() > 6
            || self
                .filters
                .iter()
                .enumerate()
                .any(|(i, f)| self.filters[..i].iter().any(|seen| seen.filter == f.filter))
            || self.book_id.is_none()
                && !(self.order == ChapterOrder::Source
                    && self.search.is_none()
                    && self.bookmarks_only())
        {
            return Err(INVALID.into());
        }
        Ok(())
    }

    pub(crate) fn bookmarks_only(&self) -> bool {
        matches!(
            &self.filters[..],
            [ChapterConstraint {
                filter: ChapterFilter::Bookmarked,
                include: true
            }]
        )
    }

    fn search_term(&self) -> String {
        normalized(self.search.as_deref().unwrap_or_default())
    }

    /// Source-ordered scans need no retained sort or duplicate keys.
    pub(crate) fn title_filter(&self) -> impl Fn(&str) -> bool {
        let term = self.search_term();
        move |title| term.is_empty() || normalized(title).contains(&term)
    }

    fn needs_duplicates(&self) -> bool {
        self.filters
            .iter()
            .any(|f| f.filter == ChapterFilter::Duplicate)
    }

    fn needs_title(&self, term: &str) -> bool {
        !term.is_empty()
            || self.order == ChapterOrder::Title
            || self
                .filters
                .iter()
                .any(|f| matches!(f.filter, ChapterFilter::Locked | ChapterFilter::Duplicate))
    }

    fn matches(
        &self,
        row: &ChapterEntry,
        key: &str,
        term: &str,
        duplicates: Option<&HashSet<String>>,
    ) -> bool {
        (term.is_empty() || key.contains(term))
            && self.filters.iter().all(|constraint| {
                let matches = match constraint.filter {
                    ChapterFilter::Unread => !row.was_read,
                    ChapterFilter::Read => row.was_read,
                    ChapterFilter::Bookmarked => row.bookmarked,
                    ChapterFilter::Downloaded => row.available,
                    ChapterFilter::Duplicate => duplicates.is_some_and(|set| set.contains(key)),
                    ChapterFilter::Locked => {
                        key.contains('🔒')
                            || key
                                .split_once("locked")
                                .is_some_and(|(lead, _)| !lead.ends_with("un"))
                    }
                };
                matches == constraint.include
            })
    }

    /// Only a whole-book pass can tell whether a later row repeats a title.
    /// Otherwise the caller may borrow each heading until the row is selected.
    pub(crate) fn source_filter(&self) -> Option<impl Fn(&ChapterEntry, &str) -> bool + '_> {
        if self.order != ChapterOrder::Source || self.needs_duplicates() {
            return None;
        }
        let term = self.search_term();
        let needs_title = self.needs_title(&term);
        Some(move |row: &ChapterEntry, title: &str| {
            let key = needs_title.then(|| normalized(title));
            self.matches(row, key.as_deref().unwrap_or_default(), &term, None)
        })
    }

    /// The caller has already bounded the number and combined size of headings.
    /// Identify duplicates across the book before searching or excluding rows.
    pub(crate) fn select(&self, rows: Vec<ChapterEntry>) -> ChapterPage {
        let term = self.search_term();
        let needs_title = self.needs_title(&term);
        let mut keyed: Vec<_> = rows
            .into_iter()
            .map(|row| {
                let key = if needs_title {
                    normalized(&row.title)
                } else {
                    String::new()
                };
                (key, row)
            })
            .collect();
        let mut duplicates = HashSet::new();
        if self.needs_duplicates() {
            let mut seen = HashSet::new();
            for (title, _) in &keyed {
                if !seen.insert(title) {
                    duplicates.insert(title.clone());
                }
            }
        }
        keyed.retain(|(title, row)| self.matches(row, title, &term, Some(&duplicates)));
        keyed.sort_unstable_by(|(at, a), (bt, b)| {
            let primary = match self.order {
                ChapterOrder::Source => a.index.cmp(&b.index),
                ChapterOrder::Title => at.encode_utf16().cmp(bt.encode_utf16()),
                ChapterOrder::Bookmarked => b.bookmarked.cmp(&a.bookmarked),
                ChapterOrder::Read => b.was_read.cmp(&a.was_read),
            };
            let ordered = if self.descending {
                primary.reverse()
            } else {
                primary
            };
            ordered.then_with(|| a.index.cmp(&b.index))
        });
        ChapterPage {
            total: keyed.len() as u32,
            items: keyed
                .into_iter()
                .skip(self.offset as usize)
                .take(self.limit as usize)
                .map(|(_, row)| row)
                .collect(),
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterText {
    pub book_id: u32,
    pub index: u32,
    /// UTF-8 bytes from the start of the stored text.
    pub offset: u32,
    pub next_offset: Option<u32>,
    pub total_bytes: u32,
    pub text: String,
}

/// A metadata list does not relocate highlights or load chapter bodies.
/// The reader's full annotation operation owns anchor resolution.
#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AnnotationEntry {
    pub id: u32,
    pub book_id: u32,
    pub index: u32,
    pub revision: u32,
    pub color: u32,
    pub updated_at: f64,
    pub has_note: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub quote: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QuoteSummary {
    pub id: String,
    pub style: QuoteStyle,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub author: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub book_title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chapter_title: Option<String>,
}

impl QuoteSummary {
    pub(crate) fn project(row: QuoteRecord, include_text: bool) -> Self {
        Self {
            id: row.id,
            style: row.style,
            created_at_ms: row.created_at_ms,
            updated_at_ms: row.updated_at_ms,
            text: include_text.then_some(row.text),
            author: include_text.then_some(row.author),
            book_title: include_text.then_some(row.book_title),
            chapter_title: include_text.then_some(row.chapter_title),
        }
    }
}
