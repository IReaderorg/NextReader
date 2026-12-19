//! Typed shelf filters, sort order, and page boundaries shared by both clients.
use super::{BookSummary, Category};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;

pub const MAX_PAGE: usize = 128;

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ShelfOrder {
    Title,
    LastRead,
    DateAdded,
    Unread,
    Total,
    Author,
    Progress,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ShelfFilter {
    Unread,
    Finished,
    Downloaded,
    InProgress,
    Favorites,
    Started,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ShelfConstraint {
    pub filter: ShelfFilter,
    pub include: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ShelfQuery {
    pub order: ShelfOrder,
    pub ascending: bool,
    pub filters: Vec<ShelfConstraint>,
    pub category: i64,
    /// Some("") still means a global search, including categorized books.
    pub search: Option<String>,
    pub show_all: bool,
    pub show_smart: bool,
    pub hide_categorized: bool,
    pub limit: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ShelfTab {
    pub id: i64,
    /// Built-in tabs are named by the localization layer.
    pub name: String,
    pub count: u32,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ShelfSnapshot {
    pub category: i64,
    pub library_count: u32,
    pub tabs: Vec<ShelfTab>,
    /// The complete ordered ID scope supports range selection across pages.
    pub ids: Vec<u32>,
    pub items: Vec<BookSummary>,
    pub resume: Option<BookSummary>,
}

const ALL: i64 = 0;
const SMART: [i64; 6] = [-1, -2, -3, -4, -5, -6];

impl ShelfFilter {
    fn matches(self, book: &BookSummary) -> bool {
        match self {
            Self::Unread => book.unread > 0,
            Self::Finished => book.chapter_count > 0 && book.unread == 0,
            Self::Downloaded => book.downloaded > 0,
            Self::InProgress => book.unread > 0 && book.unread < book.chapter_count,
            Self::Favorites => book.favorite,
            Self::Started => book.last_read > 0.0,
        }
    }
}

impl ShelfQuery {
    pub(crate) fn validate(&self) -> Result<(), String> {
        if !(1..=MAX_PAGE).contains(&(self.limit as usize))
            || !(-6..=i64::from(u32::MAX)).contains(&self.category)
            || self.filters.len() > 6
            || self.search.as_ref().is_some_and(|q| q.len() > 16 * 1024)
        {
            return Err("Invalid shelf query.".into());
        }
        for (index, item) in self.filters.iter().enumerate() {
            if self.filters[..index]
                .iter()
                .any(|seen| seen.filter == item.filter)
            {
                return Err("Duplicate shelf filter.".into());
            }
        }
        Ok(())
    }
}

/// Only retain one primary sort key per matching book. Compare UTF-16 code
/// units to preserve Dart's ordering across supplementary and BMP characters.
struct Candidate {
    id: u32,
    text: Vec<u16>,
    number: f64,
    resume_time: f64,
}

pub(crate) struct ShelfScope {
    query: ShelfQuery,
    tabs: Vec<ShelfTab>,
    builtins: usize,
    indices: HashMap<u32, usize>,
    library_count: u32,
    candidates: Vec<Candidate>,
}

impl ShelfScope {
    pub fn new(mut query: ShelfQuery, categories: Vec<Category>) -> Self {
        let mut tabs = Vec::new();
        let mut indices = HashMap::new();
        if let Some(search) = &mut query.search {
            *search = search
                .trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
                .to_lowercase();
            query.category = ALL;
        } else {
            if query.show_all || (categories.is_empty() && !query.show_smart) {
                tabs.push(ShelfTab {
                    id: ALL,
                    name: String::new(),
                    count: 0,
                });
            }
            if query.show_smart {
                tabs.extend(SMART.map(|id| ShelfTab {
                    id,
                    name: String::new(),
                    count: 0,
                }));
            }
            for category in categories {
                indices.insert(category.id, tabs.len());
                tabs.push(ShelfTab {
                    id: i64::from(category.id),
                    name: category.name,
                    count: 0,
                });
            }
            if !tabs.iter().any(|tab| tab.id == query.category) {
                query.category = tabs[0].id;
            }
        }
        Self {
            query,
            builtins: tabs.len() - indices.len(),
            tabs,
            indices,
            library_count: 0,
            candidates: Vec::new(),
        }
    }

    /// A book can count towards several tabs, but appears once in the active scope.
    pub fn observe(&mut self, book: BookSummary, memberships: &[u32]) {
        self.library_count += 1;
        let query = &self.query;
        if !query
            .filters
            .iter()
            .all(|item| item.filter.matches(&book) == item.include)
        {
            return;
        }
        let search = query.search.as_deref().unwrap_or_default();
        let title = if query.order == ShelfOrder::Title || !search.is_empty() {
            book.title.to_lowercase()
        } else {
            String::new()
        };
        let author = if query.order == ShelfOrder::Author || !search.is_empty() {
            book.author.to_lowercase()
        } else {
            String::new()
        };
        if !search.is_empty() && !title.contains(search) && !author.contains(search) {
            return;
        }
        let mut active = query.search.is_some();
        for tab in &mut self.tabs[..self.builtins] {
            let matches = match tab.id {
                ALL => !query.hide_categorized || memberships.is_empty(),
                -1 => ShelfFilter::InProgress.matches(&book),
                -2 => ShelfFilter::Unread.matches(&book),
                -3 => ShelfFilter::Downloaded.matches(&book),
                -4 => ShelfFilter::Finished.matches(&book),
                -5 => ShelfFilter::Favorites.matches(&book),
                -6 => memberships.is_empty(),
                _ => false,
            };
            if matches {
                tab.count += 1;
                active |= tab.id == query.category;
            }
        }
        for group in memberships {
            if let Some(&index) = self.indices.get(group) {
                let tab = &mut self.tabs[index];
                tab.count += 1;
                active |= tab.id == query.category;
            }
        }
        if !active {
            return;
        }
        let progress = if book.chapter_count == 0 {
            0.0
        } else {
            (f64::from(book.chapter) + book.progress) / f64::from(book.chapter_count)
        };
        let (text, number) = match query.order {
            ShelfOrder::Title => (title.encode_utf16().collect(), 0.0),
            ShelfOrder::Author => (author.encode_utf16().collect(), 0.0),
            ShelfOrder::Unread => (Vec::new(), f64::from(book.unread)),
            ShelfOrder::Total => (Vec::new(), f64::from(book.chapter_count)),
            ShelfOrder::LastRead => (Vec::new(), book.last_read),
            ShelfOrder::Progress => (Vec::new(), progress),
            ShelfOrder::DateAdded => (Vec::new(), f64::from(book.id)),
        };
        // Resume uses the saved position even when individual read flags differ.
        let resume_time = if query.search.is_none() && progress < 1.0 {
            book.last_read
        } else {
            0.0
        };
        self.candidates.push(Candidate {
            id: book.id,
            text,
            number,
            resume_time,
        });
    }

    pub fn finish(mut self) -> (ShelfSnapshot, Option<u32>) {
        self.candidates.sort_unstable_by(|a, b| {
            let primary = a
                .text
                .cmp(&b.text)
                .then_with(|| a.number.total_cmp(&b.number));
            let ordered = if self.query.ascending {
                primary
            } else {
                primary.reverse()
            };
            ordered.then_with(|| a.id.cmp(&b.id))
        });
        // max_by returns the last equal element. Reverse to prefer the first
        // visible book when two saved positions have identical timestamps.
        let recent = self
            .candidates
            .iter()
            .rev()
            .filter(|c| c.resume_time > 0.0)
            .max_by(|a, b| a.resume_time.total_cmp(&b.resume_time))
            .map(|c| c.id);
        let snapshot = ShelfSnapshot {
            category: self.query.category,
            library_count: self.library_count,
            tabs: self.tabs,
            ids: self.candidates.into_iter().map(|c| c.id).collect(),
            items: Vec::new(),
            resume: None,
        };
        (snapshot, recent)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_zero_chapter_summary_ties_an_unstarted_book_when_sorting_by_progress() {
        // SQLite keeps chapterless metadata off the shelf. Exercise the domain
        // boundary directly so this fallback does not require an invalid DB.
        let mut scope = ShelfScope::new(
            ShelfQuery {
                order: ShelfOrder::Progress,
                ascending: false,
                filters: Vec::new(),
                category: ALL,
                search: None,
                show_all: true,
                show_smart: false,
                hide_categorized: false,
                limit: 2,
            },
            Vec::new(),
        );
        for (id, chapter_count) in [(1, 0), (2, 1), (3, 0)] {
            scope.observe(
                BookSummary {
                    id,
                    title: String::new(),
                    author: String::new(),
                    chapter_count,
                    unread: chapter_count,
                    downloaded: 0,
                    chapter: 0,
                    progress: 0.0,
                    has_cover: false,
                    favorite: false,
                    last_read: 0.0,
                },
                &[],
            );
        }
        assert_eq!(scope.finish().0.ids, [1, 2, 3]);
    }
}
