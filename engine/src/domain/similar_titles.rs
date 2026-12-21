//! A local catalog query. Source IDs only narrow results; they grant no access.
use std::collections::BTreeSet;

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SimilarQuery {
    pub book_id: Option<u32>,
    pub title: String,
    pub source_id: Option<String>,
    pub genres: Vec<String>,
    pub visible_sources: Vec<String>,
    pub scope: String,
    pub mode: String,
    pub limit: u32,
}

pub(crate) fn valid_genres(genres: &[String]) -> bool {
    genres.len() <= 256 && genres.iter().all(|s| s.len() <= 512 && !s.contains('\0'))
}

impl SimilarQuery {
    pub(crate) fn validate(&self) -> Result<(), String> {
        if self.title.len() > 4096
            || self.source_id.as_ref().is_some_and(|id| id.len() > 512)
            || self.visible_sources.len() > 1024
            || self.visible_sources.iter().any(|id| id.len() > 512)
            || !valid_genres(&self.genres)
            || !matches!(self.scope.as_str(), "same" | "other" | "all")
            || !matches!(self.mode.as_str(), "name" | "genre" | "category")
            || !matches!(self.limit, 5 | 10 | 15)
        {
            return Err("similar.invalid".into());
        }
        Ok(())
    }
}

fn name_words(value: &str) -> BTreeSet<String> {
    let mut result = BTreeSet::new();
    for word in value.split(|ch: char| !ch.is_alphanumeric()).filter(|s| !s.is_empty()).take(64) {
        let lower = word.to_lowercase();
        if !matches!(lower.as_str(), "a" | "an" | "of" | "the" | "and") {
            result.insert(lower);
        }
    }
    result
}

fn genre_keys(values: &[String]) -> BTreeSet<String> {
    values.iter().map(|s| s.trim().to_lowercase()).filter(|s| !s.is_empty()).collect()
}

pub(crate) struct Similarity {
    name: String,
    words: BTreeSet<String>,
    genres: BTreeSet<String>,
}

impl Similarity {
    pub fn new(query: &SimilarQuery) -> Self {
        Self {
            name: query.title.trim().to_lowercase(),
            words: name_words(&query.title),
            genres: genre_keys(&query.genres),
        }
    }

    pub fn name(&self, candidate: &str) -> usize {
        let title = candidate.trim().to_lowercase();
        if title.is_empty() || self.name.is_empty() {
            return 0;
        }
        if title == self.name {
            return 2000;
        }
        let words = name_words(&title);
        let shared = words.intersection(&self.words).count();
        let overlap = (2000 * shared).checked_div(words.len() + self.words.len()).unwrap_or_default();
        if title.starts_with(&self.name) || self.name.starts_with(&title) {
            overlap.max(700)
        } else {
            overlap
        }
    }

    pub fn genre(&self, values: &[String]) -> usize {
        let keys = genre_keys(values);
        let shared = keys.intersection(&self.genres).count();
        (2000 * shared).checked_div(keys.len() + self.genres.len()).unwrap_or_default()
    }
}
