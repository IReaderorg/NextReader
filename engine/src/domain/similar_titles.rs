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
    for word in value
        .split(|ch: char| !ch.is_alphanumeric())
        .filter(|s| !s.is_empty())
        .take(64)
    {
        let lower = word.to_lowercase();
        if !matches!(lower.as_str(), "a" | "an" | "of" | "the" | "and") {
            result.insert(lower);
        }
    }
    result
}

fn genre_keys(values: &[String]) -> BTreeSet<String> {
    values
        .iter()
        .map(|s| s.trim().to_lowercase())
        .filter(|s| !s.is_empty())
        .collect()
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
        let overlap = (2000 * shared)
            .checked_div(words.len() + self.words.len())
            .unwrap_or_default();
        if title.starts_with(&self.name) || self.name.starts_with(&title) {
            overlap.max(700)
        } else {
            overlap
        }
    }

    pub fn genre(&self, values: &[String]) -> usize {
        let keys = genre_keys(values);
        let shared = keys.intersection(&self.genres).count();
        (2000 * shared)
            .checked_div(keys.len() + self.genres.len())
            .unwrap_or_default()
    }
}

/// The caller still has to resolve these IDs against its current visible
/// registry and obtain permission for the chosen term. This is a local plan.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SimilarPlan {
    pub terms: Vec<String>,
    pub source_ids: Vec<String>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SimilarCandidate {
    pub source_id: String,
    pub url: String,
    pub title: String,
}

const MAX_SEARCH_SOURCES: usize = 8;
const MAX_CANDIDATES: usize = 512;

fn keyword(word: &str) -> bool {
    word.chars().count() > 2
        && !matches!(
            word,
            "the"
                | "and"
                | "but"
                | "for"
                | "with"
                | "from"
                | "was"
                | "are"
                | "were"
                | "been"
                | "have"
                | "has"
                | "had"
                | "does"
                | "did"
                | "will"
                | "would"
                | "could"
                | "should"
                | "may"
                | "might"
                | "shall"
                | "can"
                | "need"
                | "dare"
                | "ought"
                | "used"
                | "los"
                | "las"
                | "una"
                | "unos"
                | "unas"
                | "con"
                | "por"
                | "para"
                | "del"
                | "que"
                | "les"
                | "nos"
                | "vos"
                | "ellos"
                | "ellas"
                | "von"
                | "der"
                | "die"
                | "das"
                | "und"
                | "oder"
                | "ist"
                | "sind"
                | "war"
                | "waren"
                | "ein"
                | "eine"
                | "einer"
                | "eines"
                | "dem"
                | "den"
                | "des"
                | "auf"
                | "part"
                | "vol"
                | "chapter"
                | "chapters"
                | "novel"
                | "manga"
                | "manhwa"
                | "manhua"
        )
}

pub fn plan(query: &SimilarQuery) -> Result<SimilarPlan, String> {
    query.validate()?;
    if query.mode != "name" || query.title.chars().any(char::is_control) {
        return Err("similar.invalid".into());
    }
    let mut source_ids = Vec::new();
    for id in &query.visible_sources {
        let same = Some(id) == query.source_id.as_ref();
        if id.is_empty()
            || source_ids.contains(id)
            || (query.scope == "same" && !same)
            || (query.scope == "other" && same)
        {
            continue;
        }
        source_ids.push(id.clone());
        if source_ids.len() == MAX_SEARCH_SOURCES {
            break;
        }
    }
    // Like IReader, offer the complete title before up to five distinct words.
    // The approved query is never silently shortened for a source.
    let title = query
        .title
        .trim()
        .trim_end_matches(['.', ','])
        .to_lowercase();
    let mut terms = Vec::new();
    if !title.is_empty() && title.chars().count() <= 256 {
        terms.push(title.clone());
    }
    let limit = terms.len() + 5;
    for raw in title.split_whitespace() {
        let word = raw.trim_end_matches(['.', ',']);
        if keyword(word) && word.chars().count() <= 256 && !terms.iter().any(|term| term == word) {
            terms.push(word.to_owned());
            if terms.len() == limit {
                break;
            }
        }
    }
    Ok(SimilarPlan { terms, source_ids })
}

/// Sort first-page matches locally. URLs are opaque keys, never fetched here.
/// Return positions so cover and installed-source objects stay with the caller.
pub fn rank(
    query: &SimilarQuery,
    original_url: Option<String>,
    matches: Vec<SimilarCandidate>,
) -> Result<Vec<u32>, String> {
    if matches.len() > MAX_CANDIDATES || original_url.as_ref().is_some_and(|url| url.len() > 8192) {
        return Err("similar.invalid".into());
    }
    let allowed = plan(query)?.source_ids;
    let score = Similarity::new(query);
    let mut seen = BTreeSet::new();
    let mut top = BTreeSet::new();
    for (index, item) in matches.into_iter().enumerate() {
        if item.source_id.len() > 512
            || item.url.is_empty()
            || item.url.len() > 8192
            || item.title.len() > 4096
            || !allowed.contains(&item.source_id)
        {
            continue;
        }
        if query.source_id.as_ref() == Some(&item.source_id)
            && original_url.as_ref().map_or_else(
                || item.title.trim().to_lowercase() == score.name,
                |url| url == &item.url,
            )
        {
            continue;
        }
        if !seen.insert((item.source_id, item.url)) {
            continue;
        }
        let points = score.name(&item.title);
        if points == 0 {
            continue;
        }
        top.insert((std::cmp::Reverse(points), index as u32));
        if top.len() > query.limit as usize {
            top.pop_last();
        }
    }
    Ok(top.into_iter().map(|(_, index)| index).collect())
}

#[cfg(test)]
mod discovery_tests {
    use super::*;

    fn query(scope: &str) -> SimilarQuery {
        SimilarQuery {
            book_id: None,
            title: "The Island, Island Novel.".into(),
            source_id: Some("home".into()),
            genres: vec![],
            visible_sources: vec!["other".into(), "home".into(), "other".into()],
            scope: scope.into(),
            mode: "name".into(),
            limit: 5,
        }
    }

    #[test]
    fn search_offers_distinct_words_and_never_relaxes_source_scope() {
        let home = plan(&query("same")).expect("plan title search");
        assert_eq!(home.terms, ["the island, island novel", "island"]);
        assert_eq!(home.source_ids, ["home"]);
        assert_eq!(
            plan(&query("other")).expect("plan title search").source_ids,
            ["other"]
        );
        let mut hidden = query("same");
        hidden.visible_sources = vec!["other".into()];
        assert!(
            plan(&hidden)
                .expect("plan title search")
                .source_ids
                .is_empty()
        );
        hidden.mode = "category".into();
        assert!(plan(&hidden).is_err());
    }

    #[test]
    fn matches_keep_other_editions_and_exclude_the_original_and_duplicate_keys() {
        let item = |id: &str, url: &str, title: &str| SimilarCandidate {
            source_id: id.into(),
            url: url.into(),
            title: title.into(),
        };
        let request = query("all");
        let matches = vec![
            item("home", "book", &request.title),
            item("home", "more", "Island of Rain"),
            item("other", "book", &request.title),
            item("other", "book", &request.title),
            item("hidden", "book", &request.title),
            item("other", "unrelated", "Frost"),
        ];
        assert_eq!(
            rank(&request, Some("book".into()), matches).expect("rank candidates"),
            [2, 1]
        );
    }
}
