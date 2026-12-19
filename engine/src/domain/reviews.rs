//! User-written reviews for a single book or chapter.
use serde::{Deserialize, Serialize};

pub const MAX_TITLE_BYTES: usize = 8 * 1024;
pub const MAX_BODY_BYTES: usize = 512 * 1024;
pub const MAX_CHAPTER_REVIEWS: usize = 16 * 1024;
pub const MAX_LIST_BYTES: usize = 16 * 1024 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReviewRecord {
    pub book_id: u32,
    /// Absent for a book review. Chapter ordinals are zero-based.
    pub chapter_index: Option<u32>,
    pub rating: u32,
    /// The book review headline or the chapter's title when reviewed.
    pub title: String,
    pub body: String,
    pub spoiler: bool,
    pub updated_at_us: i64,
}

impl ReviewRecord {
    pub fn validate(&self) -> Result<(), String> {
        if self.book_id == 0 || !(1..=5).contains(&self.rating) {
            return Err("A review needs a book and a rating from 1 to 5.".into());
        }
        if self.chapter_index.is_some() && self.spoiler {
            return Err("Only book reviews can have a spoiler flag.".into());
        }
        // Rating-only reviews are valid. Preserve the original text verbatim.
        if self.title.len() > MAX_TITLE_BYTES
            || self.body.len() > MAX_BODY_BYTES
            || self.title.contains('\0')
            || self.body.contains('\0')
        {
            return Err("Review text is invalid or too long.".into());
        }
        if !(0..=9_007_199_254_740_991).contains(&self.updated_at_us) {
            return Err("Invalid review timestamp.".into());
        }
        Ok(())
    }
}
