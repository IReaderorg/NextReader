//! The cross-source comparison contract. Each source contributes at most one
//! match. Chapter lists and verification responses stay in the engine.
use super::linked::{MAX_CHAPTERS, valid_title};
use regex::Regex;
use std::{collections::HashSet, sync::LazyLock};

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ComparisonSource {
    pub id: String,
    pub sha256: String,
}

#[derive(Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ComparisonChallenge {
    pub id: String,
    pub source_id: String,
    pub marker: String,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ComparisonEntry {
    pub source_id: String,
    pub book_key: String,
    pub title: String,
    pub author: Option<String>,
    pub cover_url: Option<String>,
    pub title_score: f64,
    pub is_current_source: bool,
    /// None means the source returned a match but its chapter list failed.
    pub chapter_count: Option<u32>,
    pub latest_chapter: Option<String>,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SourceComparison {
    pub done: u32,
    pub total: u32,
    pub finished: bool,
    pub entries: Vec<ComparisonEntry>,
    /// IDs only. Provider errors can contain private queries or URLs.
    pub unavailable: Vec<String>,
    pub challenge: Option<ComparisonChallenge>,
}

impl std::fmt::Debug for SourceComparison {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SourceComparison")
            .field("done", &self.done)
            .field("total", &self.total)
            .finish_non_exhaustive()
    }
}

pub(crate) fn rank(entries: &mut [ComparisonEntry]) {
    entries.sort_unstable_by(|a, b| {
        b.chapter_count
            .cmp(&a.chapter_count)
            .then_with(|| b.title_score.total_cmp(&a.title_score))
            .then_with(|| a.source_id.cmp(&b.source_id))
    });
}

fn normalize(title: &str) -> String {
    static SEPARATOR: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"[^\p{L}\p{N}]+").expect("title separator"));
    SEPARATOR
        .replace_all(&title.to_lowercase(), " ")
        .trim()
        .to_owned()
}

pub(crate) struct TitleQuery {
    normalized: String,
    words: HashSet<String>,
}

impl TitleQuery {
    pub(crate) fn new(title: &str) -> Self {
        let normalized = normalize(title);
        let words = normalized.split_whitespace().map(str::to_owned).collect();
        Self { normalized, words }
    }

    pub(crate) fn score(&self, title: &str) -> f64 {
        let other = normalize(title);
        if self.normalized.is_empty() || other.is_empty() {
            return 0.0;
        }
        if self.normalized == other {
            return 1.0;
        }
        if self.normalized.contains(&other) || other.contains(&self.normalized) {
            return 0.85;
        }
        let words = other.split_whitespace().collect::<HashSet<_>>();
        let common = words
            .iter()
            .filter(|word| self.words.contains(**word))
            .count();
        0.8 * (common as f64 / (self.words.len() + words.len() - common) as f64)
    }
}

#[derive(Default)]
pub(crate) struct ChapterSummary {
    seen: HashSet<String>,
    bytes: usize,
    latest: Option<String>,
}

impl ChapterSummary {
    pub(crate) fn record(&mut self, key: String, title: String) -> Result<(), ()> {
        if key.is_empty() || key.len() > 4096 || key.contains('\0') {
            return Err(());
        }
        let size = key.len();
        if self.seen.insert(key) {
            self.bytes += size;
            if self.seen.len() > MAX_CHAPTERS || self.bytes > 8 * 1024 * 1024 {
                return Err(());
            }
            self.latest = valid_title(&title).then_some(title);
        }
        Ok(())
    }

    pub(crate) fn finish(self, entry: &mut ComparisonEntry) {
        entry.chapter_count = Some(self.seen.len() as u32);
        entry.latest_chapter = self.latest;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(id: &str, count: Option<u32>, score: f64) -> ComparisonEntry {
        ComparisonEntry {
            source_id: id.into(),
            book_key: "book".into(),
            title: "Title".into(),
            author: None,
            cover_url: None,
            title_score: score,
            is_current_source: false,
            chapter_count: count,
            latest_chapter: None,
        }
    }

    #[test]
    fn scoring_preserves_normalized_equality_containment_and_unique_token_overlap() {
        let query = TitleQuery::new("  An—ORCHARD!  ");
        assert_eq!(query.score("an orchard"), 1.0);
        assert_eq!(query.score("an orchard 2"), 0.85);
        assert_eq!(query.score("orchard"), 0.85);
        assert_eq!(query.score("one orchard orchard"), 0.8 / 3.0);
        assert_eq!(query.score("…!"), 0.0);
        assert_eq!(TitleQuery::new("夜，書 ۲").score("夜 書—۲"), 1.0);
    }

    #[test]
    fn counts_rank_first_then_score_with_deterministic_ties_and_errors_last() {
        let mut rows = [
            entry("e", None, 1.0),
            entry("d", Some(0), 0.0),
            entry("c", Some(3), 0.85),
            entry("b", Some(3), 1.0),
            entry("a", Some(3), 1.0),
            entry("z", Some(8), 0.0),
        ];
        rank(&mut rows);
        assert_eq!(
            rows.each_ref().map(|row| row.source_id.as_str()),
            ["z", "a", "b", "c", "d", "e"]
        );
    }

    #[test]
    fn chapter_keys_deduplicate_across_pages_and_only_last_distinct_title_survives() {
        let mut summary = ChapterSummary::default();
        summary.record("a".into(), "First".into()).expect("first");
        summary.record("b".into(), "Latest".into()).expect("latest");
        summary
            .record("a".into(), "Repeat".into())
            .expect("duplicate");
        let mut item = entry("id", None, 1.0);
        summary.finish(&mut item);
        assert_eq!(item.chapter_count, Some(2));
        assert_eq!(item.latest_chapter.as_deref(), Some("Latest"));
        let mut bounded = ChapterSummary::default();
        assert!(bounded.record("x".repeat(4097), "".into()).is_err());
        for i in 0..MAX_CHAPTERS {
            bounded
                .record(i.to_string(), "Title".into())
                .expect("within cap");
        }
        assert!(bounded.record("over".into(), "Later".into()).is_err());
    }
}
