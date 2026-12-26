//! Public speech configuration and validated sample information.
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SpeechProvider {
    Coqui,
    Gradio,
    Piper,
    Openai,
}

/// Anonymous, user-selected destination. The Gradio template is an opaque
/// string at the bridge boundary. Only the provider adapter interprets it.
#[derive(Clone, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SpeechServer {
    pub kind: SpeechProvider,
    pub address: String,
    pub speaker: String,
    pub language: String,
    pub model: String,
    pub speed: f64,
    pub api_name: String,
    pub parameters: String,
    pub output_index: i32,
    pub legacy: bool,
}

impl std::fmt::Debug for SpeechServer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("SpeechServer")
            .field("kind", &self.kind)
            .finish_non_exhaustive()
    }
}

#[derive(Clone, Debug, Deserialize, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SpeechMetadata {
    pub sample_rate: u32,
    pub channels: u32,
    pub bits_per_sample: u32,
    pub duration_seconds: f64,
    pub bytes: u32,
}

/// Clip counts follow playback positions. Repeated phrases share one file,
/// so their storage is counted only once.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SpeechCacheCoverage {
    pub clips: u32,
    pub available: u32,
    pub bytes: u32,
    pub revision: String,
}

/// One local file per cached phrase, independent of how often it is used.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SpeechCacheInventory {
    pub bytes: u32,
    pub clips: u32,
    pub revision: String,
}

/// One local snapshot. Missing ranges are UTF-16 start/end pairs, one per
/// distinct phrase. Only the download approval tolerates newly cached clips.
#[derive(Clone, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SpeechDownloadReview {
    pub coverage: SpeechCacheCoverage,
    pub approval: String,
    pub missing: Vec<u32>,
}

pub const MAX_PASSAGE_UTF16: usize = 320;
pub(crate) const REJECTED: &str = "speech.rejected";
pub(crate) const TOO_LARGE: &str = "speech.tooLarge";

/// Use exactly the provider's submission limits for local previews.
pub fn validate_passage(passage: &str) -> Result<(), String> {
    if passage.len() > 3 * MAX_PASSAGE_UTF16 || passage.encode_utf16().count() > MAX_PASSAGE_UTF16 {
        return Err(TOO_LARGE.into());
    }
    if passage
        .trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
        .is_empty()
        || passage.contains('\0')
    {
        return Err(REJECTED.into());
    }
    Ok(())
}

// Search the exact spoken edition. It can contain unsaved text, so never
// resolve through a stored chapter or send this to a voice provider.
pub(crate) fn find_text(
    text: &str,
    query: &str,
    from_utf16: u32,
    limit: u32,
) -> Result<super::annotations::SearchPage, String> {
    use super::annotations::{PassageSearch, SearchPage};
    if text.len() > 2 * 1024 * 1024 || query.len() > 256 {
        return Err(TOO_LARGE.into());
    }
    if text.contains('\0') {
        return Err(REJECTED.into());
    }
    let search = PassageSearch::new(query, limit).map_err(|_| REJECTED)?;
    let mut page = SearchPage::default();
    search
        .scan(&mut page, 0, "", text, from_utf16)
        .map_err(|_| REJECTED)?;
    Ok(page)
}

/// Exclusive offsets into Dart's UTF-16 string. Prefer a word boundary in
/// the second half of a passage. Even a forced split preserves graphemes.
pub(crate) fn passage_ends(text: &str) -> Result<Vec<u32>, String> {
    use unicode_segmentation::UnicodeSegmentation;
    if text.len() > 2 * 1024 * 1024 {
        return Err("speech.tooLarge".into());
    }
    let mut result = Vec::new();
    let (mut start, mut end, mut word_end) = (0, 0, 0);
    for cluster in text.graphemes(true) {
        let width = cluster.encode_utf16().count();
        if width > MAX_PASSAGE_UTF16 {
            return Err("speech.tooLarge".into());
        }
        if end + width - start > MAX_PASSAGE_UTF16 {
            start = if word_end >= start + MAX_PASSAGE_UTF16 / 2
                && end + width - word_end <= MAX_PASSAGE_UTF16
            {
                word_end
            } else {
                end
            };
            result.push(start as u32);
        }
        end += width;
        if cluster.starts_with(char::is_whitespace) {
            word_end = end;
        }
    }
    if end > start {
        result.push(end as u32);
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn bounded_speech_passages_preserve_words_and_unicode_clusters() {
        assert!(passage_ends("").expect("empty").is_empty());
        assert_eq!(passage_ends(&"a".repeat(320)), Ok(vec![320]));
        let word = format!("{} {}", "a".repeat(279), "b".repeat(45));
        assert_eq!(passage_ends(&word), Ok(vec![280, 325]));
        let family = "👩‍👩‍👦";
        let sentence = format!("{}{family}{}e\u{301} ", "x".repeat(319), "y".repeat(311));
        assert_eq!(passage_ends(&sentence), Ok(vec![319, 638, 641]));
        let monster = format!("e{}", "\u{301}".repeat(320));
        assert_eq!(passage_ends(&monster), Err("speech.tooLarge".into()));
        let no_spaces = "😀".repeat(500);
        assert_eq!(passage_ends(&no_spaces), Ok(vec![320, 640, 960, 1000]));
    }
}
