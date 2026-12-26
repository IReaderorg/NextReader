pub mod activity;
pub mod annotations;
pub mod category_rules;
pub mod cloud_sync;
pub mod collection_page;
pub mod community;
pub mod diagnostics;
pub mod peer_sync;
pub mod personal_sync;

pub mod downloads;
pub mod drive;
pub mod health;
pub mod linked;
pub mod migration;
pub mod quotes;
pub mod reader_font;
pub mod reading_preferences;
pub mod reading_rules;
pub mod reviews;
pub mod shelf;
pub mod shelf_query;
use shelf_query::ShelfInfo;
pub mod app_updates;
pub mod art_generation;
pub mod attachments;
pub mod community_translations;
pub mod discovery;
pub mod illustrated;
pub mod offline_media;
pub mod plugin_tools;
pub mod plugins;
pub mod repositories;
pub mod similar_titles;
pub mod source_accounts;
pub mod source_comparison;
pub mod source_health;
pub mod source_preferences;
pub mod speech_profiles;
pub mod speech_service;
pub mod statistics;
pub mod storage;
pub mod sync_config;
pub mod tracking;
pub mod translation_service;
pub mod translations;
pub mod update_policy;
pub mod video;
pub mod waveform;

/// Lowercase hexadecimal representation used by persisted and review identifiers.
pub(crate) fn hex_digest(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut result = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        result.push(HEX[(byte >> 4) as usize] as char);
        result.push(HEX[(byte & 15) as usize] as char);
    }
    result
}

#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Chapter {
    pub title: String,
    pub text: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct OpdsEntry {
    pub title: String,
    pub author: String,
    pub format: String,
    pub url: String,
    pub host: String,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct OpdsPage {
    pub title: String,
    pub entries: Vec<OpdsEntry>,
    pub next: Option<String>,
}

/// Explicit, profile-local shortcuts. Opening a feed requires a separate action.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct OpdsSaved {
    pub revision: String,
    pub urls: Vec<String>,
}

/// Options for the shared EPUB writer. Readers still require the EPUB 2
/// navigation index even when no separate contents page is requested.
#[derive(Clone, Copy, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EpubOptions {
    pub include_cover: bool,
    pub include_toc: bool,
    pub numbered_chapters: bool,
    pub relaxed_spacing: bool,
}

/// Optional EPUB styling. Only generic CSS families can reach the writer.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct EpubTypography {
    pub family: String,
    pub font_size: u32,
    pub heading_percent: u32,
    /// Hundredths of an em between paragraphs.
    pub paragraph_spacing: u32,
}

impl Default for EpubTypography {
    fn default() -> Self {
        Self {
            family: "serif".into(),
            font_size: 16,
            heading_percent: 150,
            paragraph_spacing: 100,
        }
    }
}

impl EpubTypography {
    pub fn validate(&self) -> Result<(), String> {
        if !matches!(self.family.as_str(), "serif" | "sans-serif" | "monospace")
            || !(10..=32).contains(&self.font_size)
            || !(100..=250).contains(&self.heading_percent)
            || self.paragraph_spacing > 250
        {
            return Err("export.typography".into());
        }
        Ok(())
    }
}

/// Separate from formatting options. An empty subset must never mean
/// "export the entire book", including when talking to an older client.
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct EpubSelection {
    pub indices: Vec<u32>,
    pub translated: bool,
    pub include_images: bool,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EpubExportReview {
    pub revision: String,
    pub read_revision: String,
    pub chapters: u32,
    pub images: u32,
    pub language: Option<String>,
}

impl Default for EpubOptions {
    fn default() -> Self {
        Self {
            include_cover: true,
            include_toc: false,
            numbered_chapters: false,
            relaxed_spacing: false,
        }
    }
}

/// Optional, inert metadata attached to an imported copy. These fields
/// never form an identity or imply permission to contact a provider.
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ImportedBookDetails {
    pub synopsis: String,
    pub genres: Vec<String>,
    pub publisher: String,
    pub language: String,
    pub series: String,
}

#[derive(Debug)]
pub struct Manuscript {
    pub title: String,
    pub author: String,
    pub chapters: Vec<Chapter>,
    pub cover: Option<Vec<u8>>,
}

#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookSummary {
    pub id: u32,
    pub title: String,
    pub author: String,
    pub chapter_count: u32,
    pub unread: u32,
    pub downloaded: u32,
    pub chapter: u32,
    pub progress: f64,
    pub has_cover: bool,
    pub favorite: bool,
    #[serde(default)]
    pub pinned: bool,
    #[serde(default)]
    pub archived: bool,
    pub last_read: f64,
    /// Only batched shelf reads carry source and chapter discovery metadata.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shelf: Option<ShelfInfo>,
}

/// A point-in-time resume position. The revision is for equality checks only.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReaderPosition {
    pub chapter: u32,
    pub chapter_count: u32,
    pub progress: f64,
    pub last_read: f64,
    pub revision: String,
}

pub fn valid_position_revision(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// When saved is false the caller must review the newer position before retrying.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PositionUpdate {
    pub saved: bool,
    pub current: ReaderPosition,
}

#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterInfo {
    pub title: String,
    pub bookmarked: bool,
    pub available: bool,
    pub was_read: bool,
    #[serde(default)]
    pub added_at: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub uploaded_at_ms: Option<i64>,
}

pub trait LibraryRepository {
    fn contents(&self, id: u32) -> Result<Vec<ChapterInfo>, String>;
    fn set_favorite(&self, id: u32, value: bool) -> Result<(), String>;
    fn bookmark(&self, id: u32, index: u32, value: bool) -> Result<(), String>;
    fn cover(&self, id: u32) -> Result<Option<Vec<u8>>, String>;
    fn remove(&self, id: u32) -> Result<(), String>;
    fn manuscript(&mut self, id: u32) -> Result<Manuscript, String>;
    fn insert(&mut self, digest: &[u8], book: &Manuscript) -> Result<BookSummary, String>;
    fn list(&self) -> Result<Vec<BookSummary>, String>;
    fn chapter(&self, id: u32, index: u32) -> Result<Chapter, String>;
    fn position(&self, id: u32, index: u32, progress: f64) -> Result<(), String>;
}

pub fn import_book(
    repo: &mut impl LibraryRepository,
    book: Manuscript,
) -> Result<BookSummary, String> {
    let digest = book.digest()?;
    repo.insert(&digest, &book)
}

impl Manuscript {
    /// Validate the complete import before creating or mutating a library.
    pub fn digest(&self) -> Result<[u8; 32], String> {
        book_digest(
            &self.title,
            &self.author,
            self.chapters
                .iter()
                .map(|c| (c.title.as_str(), c.text.as_str())),
        )
    }
}

/// Canonical local identity is shared by normal imports and portable backups.
pub(crate) fn book_digest<'a>(
    title: &'a str,
    author: &'a str,
    chapters: impl ExactSizeIterator<Item = (&'a str, &'a str)>,
) -> Result<[u8; 32], String> {
    digest_with_illustrations(title, author, chapters, Illustrations::default())
}

/// Local identity depends on content, not database IDs, resource names,
/// cover art or the particular PNG encoder. Keep only a hash per chapter.
#[derive(Clone, Default)]
pub(crate) struct Illustrations(std::collections::BTreeMap<u32, (u32, sha2::Sha256)>);

impl Illustrations {
    pub(crate) fn record(
        &mut self,
        ordinal: u32,
        sequence: u32,
        offset: u32,
        alt: Option<&str>,
        pixels: [u8; 32],
    ) -> Result<(), String> {
        use sha2::Digest;
        let (next, hash) = self.0.entry(ordinal).or_default();
        if *next != sequence {
            return Err("import.chapterImages".into());
        }
        *next = sequence.checked_add(1).ok_or("import.chapterImages")?;
        let alt = alt.unwrap_or_default();
        hash.update(offset.to_be_bytes());
        hash.update((alt.len() as u64).to_be_bytes());
        hash.update(alt.as_bytes());
        hash.update(pixels);
        Ok(())
    }
}

pub(crate) const MAX_EXPANDED_BOOK_BYTES: usize = 96 * 1024 * 1024;

pub(crate) fn digest_with_illustrations<'a>(
    title: &'a str,
    author: &'a str,
    chapters: impl ExactSizeIterator<Item = (&'a str, &'a str)>,
    images: Illustrations,
) -> Result<[u8; 32], String> {
    use sha2::{Digest, Sha256};
    let count = chapters.len();
    if title.trim().is_empty() || !(1..=10_000).contains(&count) {
        return Err("A book needs a title and between 1 and 10,000 chapters.".into());
    }
    let mut hash = Sha256::new();
    let mut bytes = 0usize;
    let mut add = |value: &str| -> Result<(), String> {
        bytes = bytes.saturating_add(value.len());
        if bytes > MAX_EXPANDED_BOOK_BYTES {
            return Err("The expanded book exceeds 96 MiB.".into());
        }
        hash.update((value.len() as u64).to_be_bytes());
        hash.update(value.as_bytes());
        Ok(())
    };
    add(title)?;
    add(author)?;
    for (ordinal, (heading, text)) in chapters.enumerate() {
        if text.trim().is_empty() && (!text.is_empty() || !images.0.contains_key(&(ordinal as u32)))
        {
            return Err("The book contains an empty chapter.".into());
        }
        add(heading)?;
        add(text)?;
    }
    let text = hash.finalize();
    if images.0.is_empty() {
        return Ok(text.into());
    }
    let mut hash = Sha256::new()
        .chain_update(b"nextreader/local-illustrations/v1\0")
        .chain_update(text);
    for (ordinal, (pages, pixels)) in images.0 {
        if ordinal as usize >= count {
            return Err("import.chapterImages".into());
        }
        hash.update(ordinal.to_be_bytes());
        hash.update(pages.to_be_bytes());
        hash.update(pixels.finalize());
    }
    Ok(hash.finalize().into())
}

pub fn save_position(
    repo: &impl LibraryRepository,
    id: u32,
    index: u32,
    progress: f64,
) -> Result<(), String> {
    if !(0.0..=1.0).contains(&progress) {
        return Err("Invalid reading progress.".into());
    }
    repo.position(id, index, progress)
}
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Category {
    pub id: u32,
    pub name: String,
}
pub trait CollectionRepository {
    fn create(&mut self, name: &str, book_id: Option<u32>) -> Result<u32, String>;
    fn categories_for_book(&mut self, id: u32) -> Result<Vec<u32>, String>;
    fn categories(&mut self) -> Result<Vec<Category>, String>;
    fn category_books(&mut self, category: u32) -> Result<Vec<u32>, String>;
    fn set_membership(&mut self, category: u32, id: u32, value: bool) -> Result<(), String>;
    fn delete(&mut self, category: u32) -> Result<(), String>;
}

pub fn create_collection(
    repo: &mut impl CollectionRepository,
    name: &str,
    book_id: Option<u32>,
) -> Result<u32, String> {
    let clean = name.trim();
    if clean.is_empty() || clean.chars().count() > 80 {
        return Err("Enter a collection name of 1 to 80 characters.".into());
    }
    repo.create(clean, book_id)
}
