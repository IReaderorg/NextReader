//! Stable identities for reviewed source books. This layer never fetches URLs.
use super::BookSummary;
use std::collections::HashSet;
use url::Url;

#[cfg(test)]
pub(crate) const MAX_CHAPTERS: usize = 10_000;
#[cfg(not(test))]
pub(crate) const MAX_CHAPTERS: usize = 200_000;
pub(crate) const MAX_DOWNLOAD_BYTES: usize = 8 * 1024 * 1024;
const BAD_URL: &str =
    "Use a public HTTPS link on the same source without credentials or fragments.";

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LinkedChapter {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub uploaded_at_ms: Option<i64>,
    pub title: String,
    pub url: String,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LinkedDetails {
    /// Unknown for old clients. Missing metadata must not erase saved genre labels.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub genres: Option<Vec<String>>,
    pub source_id: String,
    pub book_url: String,
    pub title: String,
    pub author: String,
    pub synopsis: String,
    /// IReader publication status. Omitted or unknown values leave saved data intact.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub publication_status: Option<u32>,
    pub chapters: Vec<LinkedChapter>,
}

pub trait LinkedRepository {
    fn add_if_absent(&mut self, details: &LinkedDetails) -> Result<Option<BookSummary>, String>;
    fn upsert(&mut self, details: &LinkedDetails) -> Result<BookSummary, String>;
    fn linked_details(&mut self, id: u32) -> Result<Option<LinkedDetails>, String>;
    fn linked_ids(&mut self) -> Result<Vec<u32>, String>;
    fn set_download(&mut self, id: u32, url: &str, text: Option<&str>) -> Result<(), String>;
}

fn public_domain(host: &str) -> bool {
    let Some((_, suffix)) = host.rsplit_once('.') else {
        return false;
    };
    host.len() <= 253
        && (2..=63).contains(&suffix.len())
        && suffix.bytes().all(|b| b.is_ascii_lowercase())
        && !matches!(suffix, "internal" | "local" | "localhost" | "home" | "lan")
        && host.split('.').all(|part| {
            !part.is_empty()
                && part.len() <= 63
                && !part.starts_with('-')
                && !part.ends_with('-')
                && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
}

pub(crate) fn parse_url(raw: &str) -> Result<Url, String> {
    if raw.len() > 4096
        || raw.contains('\\')
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
        || !raw
            .get(..8)
            .is_some_and(|prefix| prefix.eq_ignore_ascii_case("https://"))
        || raw[8..]
            .split(['/', '?', '#'])
            .next()
            .is_none_or(|authority| authority.is_empty() || authority.contains('@'))
    {
        return Err(BAD_URL.into());
    }
    let url = Url::parse(raw).map_err(|_| BAD_URL)?;
    if url.scheme() != "https"
        || url.port_or_known_default() != Some(443)
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
        || !url.domain().is_some_and(public_domain)
        || url.as_str().len() > 4096
    {
        return Err(BAD_URL.into());
    }
    Ok(url)
}

pub(crate) fn valid_title(value: &str) -> bool {
    !value.trim().is_empty() && value.len() <= 4096 && !value.contains('\0')
}

pub(crate) fn valid_author(value: &str) -> bool {
    value.len() <= 4096 && !value.contains('\0')
}

pub(crate) fn valid_heading(value: &str) -> bool {
    value.len() <= 2048 && valid_title(value)
}

pub(crate) fn validate_source_id(source_id: &str) -> Result<(), String> {
    if source_id.is_empty()
        || source_id.len() > 512
        || source_id
            .chars()
            .any(|c| c.is_control() || c.is_whitespace())
    {
        return Err("Invalid source identifier.".into());
    }
    Ok(())
}

pub(crate) fn validate_book(
    source_id: &str,
    book_url: &str,
    title: &str,
    author: &str,
    synopsis: &str,
    count: usize,
) -> Result<Url, String> {
    validate_source_id(source_id)?;
    if !valid_title(title)
        || !valid_author(author)
        || synopsis.len() > 64 * 1024
        || synopsis.contains('\0')
    {
        return Err("Invalid source book metadata.".into());
    }
    check_count(count)?;
    parse_url(book_url)
}

pub(crate) fn check_count(count: usize) -> Result<(), String> {
    if !(1..=MAX_CHAPTERS).contains(&count) {
        return Err("A source book needs between 1 and 10,000 chapters.".into());
    }
    Ok(())
}

pub(crate) fn chapter_key(book: &Url, title: &str, raw: &str) -> Result<String, String> {
    if !valid_heading(title) {
        return Err("Invalid chapter title.".into());
    }
    let url = parse_url(raw)?;
    if url.origin() != book.origin() {
        return Err(BAD_URL.into());
    }
    Ok(url.into())
}

pub(crate) fn normalize_details(details: &mut LinkedDetails) -> Result<(), String> {
    match details.publication_status {
        Some(0) => details.publication_status = None,
        Some(7..) => return Err("Invalid publication status.".into()),
        _ => {}
    }
    let book = validate_book(
        &details.source_id,
        &details.book_url,
        &details.title,
        &details.author,
        &details.synopsis,
        details.chapters.len(),
    )?;
    for chapter in &mut details.chapters {
        chapter.url = chapter_key(&book, &chapter.title, &chapter.url)?;
        chapter.uploaded_at_ms = chapter
            .uploaded_at_ms
            .filter(|date| (1..=253_402_300_799_999).contains(date));
    }
    details.book_url = book.into();

    Ok(())
}

/// Add the reviewed catalog entry only if no active link already owns its key.
/// A concurrent save must never turn an add action into a refresh.
pub fn add_book(
    repo: &mut impl LinkedRepository,
    details: LinkedDetails,
) -> Result<Option<BookSummary>, String> {
    repo.add_if_absent(&canonical_book(details)?)
}

/// Keep the first title for duplicate links in a source's table of contents.
pub fn link_book(
    repo: &mut impl LinkedRepository,
    details: LinkedDetails,
) -> Result<BookSummary, String> {
    repo.upsert(&canonical_book(details)?)
}

pub(crate) fn canonical_book(mut details: LinkedDetails) -> Result<LinkedDetails, String> {
    normalize_details(&mut details)?;
    // Drop borrowed keys before moving the rows. A flag per chapter avoids
    // cloning a whole source catalog of long URLs during every refresh.
    let keep: Vec<bool> = {
        let mut unique = HashSet::with_capacity(details.chapters.len());
        details
            .chapters
            .iter()
            .map(|chapter| unique.insert(chapter.url.as_str()))
            .collect()
    };
    if keep.contains(&false) {
        let mut flags = keep.into_iter();
        details
            .chapters
            .retain(|_| flags.next().unwrap_or_default());
    }
    Ok(details)
}
pub(crate) fn validate_text(text: &str) -> Result<(), String> {
    if text.len() > MAX_DOWNLOAD_BYTES || text.trim().is_empty() || text.contains('\0') {
        return Err("A downloaded chapter must contain readable text up to 8 MiB.".into());
    }
    Ok(())
}

pub fn save_download(
    repo: &mut impl LinkedRepository,
    id: u32,
    url: &str,
    text: &str,
) -> Result<(), String> {
    validate_text(text)?;
    repo.set_download(id, parse_url(url)?.as_str(), Some(text))
}

pub fn evict_download(repo: &mut impl LinkedRepository, id: u32, url: &str) -> Result<(), String> {
    repo.set_download(id, parse_url(url)?.as_str(), None)
}
