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
    Source,
    DateFetched,
    LastUpdated,
}

/// Catalog metadata never decides whether a book can be read offline.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ShelfInfo {
    pub is_local: bool,
    /// Only supplied for visible books whose immediate successor can open.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next_chapter: Option<u32>,
    pub source_id: Option<String>,
    pub source_language: Option<String>,
    /// Last chapter addition, in seconds since the epoch. Zero means unknown.
    pub fetched_at: f64,
    /// IReader publication status, independent of the reader's progress.
    #[serde(default)]
    pub publication_status: u32,
    /// Last successful catalog check in epoch seconds. Zero means unknown.
    #[serde(default)]
    pub last_updated: f64,
}

/// IReader's LocalSource identifier. Plain file imports sort with it.
pub(crate) const LOCAL_SOURCE: i64 = -200;

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ShelfFilter {
    Unread,
    Finished,
    Downloaded,
    InProgress,
    Favorites,
    Started,
    Completed,
    Archived,
    Pinned,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct BookOrganization {
    pub book_id: u32,
    pub archived: bool,
    pub pinned: bool,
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
            Self::Archived => book.archived,
            Self::Pinned => book.pinned,
            Self::Unread => book.unread > 0,
            Self::Finished => book.chapter_count > 0 && book.unread == 0,
            Self::Downloaded => book.downloaded > 0,
            Self::InProgress => book.unread > 0 && book.unread < book.chapter_count,
            Self::Favorites => book.favorite,
            Self::Started => book.last_read > 0.0,
            Self::Completed => book
                .shelf
                .as_ref()
                .is_some_and(|s| s.publication_status == 2),
        }
    }
}

impl ShelfQuery {
    pub(crate) fn validate(&self) -> Result<(), String> {
        if !(1..=MAX_PAGE).contains(&(self.limit as usize))
            || !(-6..=i64::from(u32::MAX)).contains(&self.category)
            || self.filters.len() > 9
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

// All candidates for one shelf share an order. Only Source can mix
// signed numeric IDs and named labels. Text keeps the client's UTF-16 order.
enum SortKey {
    Number(f64),
    SourceId(i64),
    Text(std::ops::Range<usize>),
}

impl SortKey {
    fn text(labels: &mut Vec<u16>, value: &str) -> Self {
        let start = labels.len();
        labels.extend(value.encode_utf16());
        Self::Text(start..labels.len())
    }

    fn label(labels: &mut Vec<u16>, value: &str, searched: Option<&str>) -> Self {
        if let Some(folded) = searched {
            return Self::text(labels, folded);
        }
        if !value.is_ascii() {
            return Self::text(labels, &value.to_lowercase());
        }
        let start = labels.len();
        labels.extend(
            value
                .bytes()
                .map(|byte| u16::from(byte.to_ascii_lowercase())),
        );
        Self::Text(start..labels.len())
    }

    fn source(labels: &mut Vec<u16>, info: Option<&ShelfInfo>) -> Self {
        let Some(id) = info.and_then(|s| s.source_id.as_deref()) else {
            return Self::SourceId(LOCAL_SOURCE);
        };
        match id.parse() {
            Ok(value) => Self::SourceId(value),
            Err(_) => Self::text(labels, id),
        }
    }

    fn compare(&self, other: &Self, labels: &[u16]) -> std::cmp::Ordering {
        use std::cmp::Ordering;
        match (self, other) {
            (Self::Number(a), Self::Number(b)) => a.total_cmp(b),
            (Self::SourceId(a), Self::SourceId(b)) => a.cmp(b),
            (Self::Text(a), Self::Text(b)) => labels[a.clone()].cmp(&labels[b.clone()]),
            (Self::Number(_), _) | (_, Self::Text(_)) => Ordering::Less,
            _ => Ordering::Greater,
        }
    }
}

struct Candidate {
    id: u32,
    pin_order: u64,
    key: SortKey,
    resume_time: f64,
}

pub(crate) struct ShelfScope {
    query: ShelfQuery,
    archived: bool,
    tabs: Vec<ShelfTab>,
    builtins: usize,
    indices: HashMap<u32, usize>,
    library_count: u32,
    // Retain one contiguous label buffer for the scan instead of a separate
    // allocation per title. Non-text sorts keep this empty.
    labels: Vec<u16>,
    candidates: Vec<Candidate>,
}

impl ShelfScope {
    pub fn new(mut query: ShelfQuery, categories: Vec<Category>) -> Self {
        let mut tabs = Vec::new();
        let mut indices = HashMap::new();
        let archived = query
            .filters
            .iter()
            .any(|item| item.filter == ShelfFilter::Archived && item.include);
        if archived {
            // Recovery must include categorized books even when the ordinary
            // shelf hides its All tab or restricts it to uncategorized books.
            query.show_all = true;
            query.hide_categorized = false;
        }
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
            archived,
            builtins: tabs.len() - indices.len(),
            tabs,
            indices,
            library_count: 0,
            labels: Vec::new(),
            candidates: Vec::new(),
        }
    }

    #[cfg(test)]
    pub fn observe(&mut self, book: BookSummary, memberships: &[u32]) {
        self.observe_organized(&book, memberships, 0, (&book.title, &book.author));
    }

    /// A book can count towards several tabs, but appears once in the active scope.
    /// Labels stay borrowed until a matching row needs a search or sort key.
    pub fn observe_organized(
        &mut self,
        book: &BookSummary,
        memberships: &[u32],
        pinned_order: u64,
        (title, author): (&str, &str),
    ) {
        self.library_count += 1;
        if book.archived != self.archived {
            return;
        }
        let matches = |filter: ShelfFilter| filter.matches(book);
        let query = &self.query;
        if !query
            .filters
            .iter()
            .all(|item| matches(item.filter) == item.include)
        {
            return;
        }
        let mut active = query.search.is_some();
        for tab in &mut self.tabs[..self.builtins] {
            let matches = match tab.id {
                ALL => !query.hide_categorized || memberships.is_empty(),
                -1 => matches(ShelfFilter::InProgress),
                -2 => matches(ShelfFilter::Unread),
                -3 => matches(ShelfFilter::Downloaded),
                -4 => matches(ShelfFilter::Finished),
                -5 => matches(ShelfFilter::Favorites),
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
        // Category counts need membership and flags only. Skip text work
        // for titles outside the active tab. Search has no category tabs.
        let search = query.search.as_deref().unwrap_or_default();
        let title_key = (!search.is_empty()).then(|| title.to_lowercase());
        let author_key = title_key
            .as_ref()
            .is_some_and(|key| !key.contains(search))
            .then(|| author.to_lowercase());
        if author_key.as_ref().is_some_and(|key| !key.contains(search)) {
            return;
        }
        let progress = if book.chapter_count == 0 {
            0.0
        } else {
            (f64::from(book.chapter) + book.progress) / f64::from(book.chapter_count)
        };
        let key = match query.order {
            ShelfOrder::Title => SortKey::label(&mut self.labels, title, title_key.as_deref()),
            ShelfOrder::Author => SortKey::label(&mut self.labels, author, author_key.as_deref()),
            ShelfOrder::Unread => SortKey::Number(f64::from(book.unread)),
            ShelfOrder::Total => SortKey::Number(f64::from(book.chapter_count)),
            ShelfOrder::LastRead => SortKey::Number(book.last_read),
            ShelfOrder::Progress => SortKey::Number(progress),
            ShelfOrder::DateAdded => SortKey::Number(f64::from(book.id)),
            ShelfOrder::Source => SortKey::source(&mut self.labels, book.shelf.as_ref()),
            ShelfOrder::DateFetched => {
                SortKey::Number(book.shelf.as_ref().map_or(0.0, |info| info.fetched_at))
            }
            ShelfOrder::LastUpdated => {
                SortKey::Number(book.shelf.as_ref().map_or(0.0, |info| info.last_updated))
            }
        };
        // Resume uses the saved position even when individual read flags differ.
        let resume_time = if query.search.is_none() && progress < 1.0 {
            book.last_read
        } else {
            0.0
        };
        self.candidates.push(Candidate {
            id: book.id,
            pin_order: if pinned_order == 0 {
                u64::MAX
            } else {
                pinned_order
            },
            key,
            resume_time,
        });
    }

    pub fn finish(mut self) -> (ShelfSnapshot, Option<u32>) {
        let labels = self.labels;
        self.candidates.sort_unstable_by(|a, b| {
            a.pin_order
                .cmp(&b.pin_order)
                .then_with(|| {
                    let primary = a.key.compare(&b.key, &labels);
                    if self.query.ascending {
                        primary
                    } else {
                        primary.reverse()
                    }
                })
                .then_with(|| a.id.cmp(&b.id))
        });
        drop(labels);
        // Keep the first visible book on ties while emitting the ordered IDs.
        let mut latest = 0.0;
        let mut recent = None;
        let ids = self
            .candidates
            .into_iter()
            .map(|candidate| {
                if candidate.resume_time > latest {
                    latest = candidate.resume_time;
                    recent = Some(candidate.id);
                }
                candidate.id
            })
            .collect();
        let snapshot = ShelfSnapshot {
            category: self.query.category,
            library_count: self.library_count,
            tabs: self.tabs,
            ids,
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
                    pinned: false,
                    archived: false,
                    last_read: 0.0,
                    shelf: None,
                },
                &[],
            );
        }
        assert_eq!(scope.finish().0.ids, [1, 2, 3]);
    }
}
