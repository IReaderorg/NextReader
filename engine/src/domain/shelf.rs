//! Whole-book actions preserve chapter text, bookmarks, history and positions.
use super::category_rules::CategoryEntry;
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

/// A category editor reviews the available labels before choosing a delta.
/// Removing from the shelf additionally clears the selected favorites.
#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum FilingPurpose {
    Change,
    Unfile,
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct FilingReview {
    pub categories: Vec<CategoryEntry>,
    /// Opaque state comparison for this selection and purpose.
    pub revision: String,
}

pub enum Filing<'a> {
    Change {
        added: &'a [u32],
        removed: &'a [u32],
    },
    Unfile,
}

pub trait ShelfRepository {
    fn file(&mut self, books: &[u32], edit: Filing<'_>) -> Result<(), String>;
    fn mark(&mut self, books: &[u32], read: bool) -> Result<Option<String>, String>;
    fn undo(&mut self, token: &str) -> Result<bool, String>;
}

pub(crate) fn validate(ids: &[u32]) -> Result<(), String> {
    if ids.is_empty() || ids.contains(&0) || ids.iter().collect::<HashSet<_>>().len() != ids.len() {
        return Err("Choose distinct books or categories.".into());
    }
    Ok(())
}

pub fn mark_read(
    store: &mut impl ShelfRepository,
    books: &[u32],
    read: bool,
) -> Result<Option<String>, String> {
    validate(books)?;
    store.mark(books, read)
}

pub fn restore_read(store: &mut impl ShelfRepository, token: &str) -> Result<bool, String> {
    if token.len() != 32 || !token.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Ok(false);
    }
    store.undo(token)
}

pub fn file(
    store: &mut impl ShelfRepository,
    books: &[u32],
    edit: Filing<'_>,
) -> Result<(), String> {
    validate(books)?;
    if has_changes(&edit)? {
        store.file(books, edit)?;
    }
    Ok(())
}

pub(crate) fn has_changes(edit: &Filing<'_>) -> Result<bool, String> {
    if let Filing::Change { added, removed } = edit {
        let ids: Vec<_> = added.iter().chain(removed.iter()).copied().collect();
        if ids.is_empty() {
            return Ok(false);
        }
        validate(&ids)?;
    }
    Ok(true)
}
