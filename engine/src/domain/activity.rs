use super::BookSummary;

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Activity {
    pub book_id: u32,
    pub index: u32,
    pub title: String,
    pub time: f64,
    pub available: bool,
    pub was_read: bool,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ActivityScope {
    #[default]
    All,
    Uncategorized,
    Category,
}
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivityQuery {
    pub history: bool,
    pub offset: u32,
    pub limit: u32,
    #[serde(default)]
    pub scope: ActivityScope,
    #[serde(default)]
    pub category_id: Option<u32>,
    #[serde(default)]
    pub search: Option<String>,
    #[serde(default)]
    pub group_by_novel: Option<bool>,
    #[serde(default)]
    pub since: Option<f64>,
    #[serde(default)]
    pub until: Option<f64>,
}
/// Chapters and their display metadata from the same read transaction.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivityWindow {
    pub events: Vec<Activity>,
    pub books: Vec<BookSummary>,
    pub has_next_page: bool,
    pub updates: Vec<ReviewedUpdate>,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewedUpdate {
    pub book_id: u32,
    pub index: u32,
    pub revision: String,
    pub bookmarked: bool,
}

/// All affected visits or updates, regardless of the visible filters.
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivityClearPreview {
    pub history: bool,
    pub count: u32,
    pub revision: String,
}

/// A history row as observed before the user approved its removal.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HistorySelection {
    pub book_id: u32,
    pub index: u32,
    pub time: f64,
}

pub trait ActivityRepository {
    fn page(&mut self, history: bool, offset: u32, limit: u32) -> Result<Vec<Activity>, String>;
    fn query(&mut self, query: &ActivityQuery) -> Result<Vec<Activity>, String>;
    fn clear_history(&mut self, id: Option<u32>) -> Result<(), String>;
    fn remove_history_entry(&mut self, id: u32, index: u32) -> Result<(), String>;
    fn clear_updates(&mut self) -> Result<(), String>;
    fn mark_as_read(&mut self, id: u32, index: u32, value: bool) -> Result<(), String>;
}
pub fn recent_chapters(
    repo: &mut impl ActivityRepository,
    history: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<Activity>, String> {
    if !(1..=250).contains(&limit) {
        return Err("Select between 1 and 250 chapters at a time.".into());
    }
    repo.page(history, offset, limit)
}
pub fn query_activity(
    repo: &mut impl ActivityRepository,
    query: &ActivityQuery,
) -> Result<Vec<Activity>, String> {
    validate_activity_query(query)?;
    repo.query(query)
}

pub(crate) fn validate_activity_query(query: &ActivityQuery) -> Result<(), String> {
    if !(1..=250).contains(&query.limit) || query.offset.checked_add(query.limit).is_none() {
        return Err("collection.invalid".into());
    }
    match (query.scope, query.category_id) {
        (ActivityScope::All | ActivityScope::Uncategorized, Some(_))
        | (ActivityScope::Category, None | Some(0)) => return Err("collection.invalid".into()),
        _ => {}
    }
    if let Some(ref search) = query.search
        && (search.len() > 256 || search.contains('\0'))
    {
        return Err("collection.invalid".into());
    }
    if !query.history && query.group_by_novel == Some(true) {
        return Err("collection.invalid".into());
    }
    if let Some(since) = query.since
        && (!since.is_finite() || since < 0.0)
    {
        return Err("collection.invalid".into());
    }
    if let Some(until) = query.until
        && (!until.is_finite() || until < 0.0)
    {
        return Err("collection.invalid".into());
    }
    if let (Some(since), Some(until)) = (query.since, query.until)
        && until <= since
    {
        return Err("collection.invalid".into());
    }
    Ok(())
}
pub fn remove_history_chapter(
    repo: &mut impl ActivityRepository,
    id: u32,
    index: u32,
) -> Result<(), String> {
    if id == 0 {
        return Err("collection.invalid".into());
    }
    repo.remove_history_entry(id, index)
}
