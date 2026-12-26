//! Explicitly reviewed changes to a book's active source. Source keys from
//! a backup are inert hints and never confer permission to fetch a URL.
pub(crate) mod provider_links;
pub(crate) mod recovery;

use super::{
    BookSummary,
    linked::{self, LinkedDetails},
    shelf,
    shelf_query::MAX_PAGE,
};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use url::Url;

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationOrigin {
    pub legacy_source_id: Option<String>,
    pub legacy_book_key: Option<String>,
    pub source_id: Option<String>,
    pub book_url: Option<String>,
    pub can_undo: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LinkedState {
    pub details: LinkedDetails,
    /// Local chapter ordinal for each of the returned remote chapters.
    pub ordinals: Vec<u32>,
    pub revision: u32,
}

/// Book Details needs availability and publication details, never a copy
/// of every chapter title and private fetch URL.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveBookLink {
    pub source_id: String,
    pub book_url: String,
    pub title: String,
    pub author: String,
    pub synopsis: String,
    pub genres: Option<Vec<String>>,
    pub publication_status: Option<u32>,
    pub revision: u32,
    pub ordinals: Vec<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BookLinks {
    pub origin: Option<MigrationOrigin>,
    pub active: Option<ActiveBookLink>,
}

/// Only the requested local ordinals which have active links. Never a
/// replacement catalog. Chapters and ordinals have the same ordering.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LinkedChapterWindow {
    pub source_id: String,
    pub revision: u32,
    pub ordinals: Vec<u32>,
    pub chapters: Vec<linked::LinkedChapter>,
}

/// Current library state for one source identity. A missing ordinal means
/// that the requested chapter has no active local mapping.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CatalogLink {
    pub book: BookSummary,
    pub revision: u32,
    pub read: u32,
    pub ordinal: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationChoice {
    pub index: u32,
    /// None leaves a chapter in the library without a remote URL.
    pub target_index: Option<u32>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationDraft {
    pub book_id: u32,
    pub target: LinkedDetails,
    pub choices: Vec<MigrationChoice>,
}

#[derive(Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationRow {
    pub index: u32,
    pub title: String,
    pub available: bool,
    pub bookmarked: bool,
    pub was_read: bool,
    pub notes: u32,
    pub target_index: Option<u32>,
    pub reason: String,
}

#[derive(Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationPlan {
    pub token: String,
    pub rows: Vec<MigrationRow>,
    pub append: Vec<u32>,
    pub matched: u32,
    pub unmatched: u32,
}

/// Callers must check the active source installation before requesting a refresh.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RefreshTarget {
    pub book_id: u32,
    pub revision: u32,
    pub source_id: String,
    pub book_url: String,
    pub title: String,
    pub author: String,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RefreshResult {
    pub book: BookSummary,
    /// Number of chapter rows appended in this transaction.
    pub added: u32,
}

pub trait MigrationRepository {
    fn save_cover(
        &mut self,
        id: u32,
        expected: u32,
        url: &str,
        bytes: &[u8],
    ) -> Result<BookSummary, String>;
    fn catalog_link(
        &mut self,
        source_id: &str,
        book_url: &str,
        chapter_url: Option<&str>,
    ) -> Result<Option<CatalogLink>, String>;
    fn refresh_targets(&mut self, book_ids: &[u32]) -> Result<Vec<RefreshTarget>, String>;
    fn refresh_counted(
        &mut self,
        id: u32,
        expected: u32,
        target: &LinkedDetails,
    ) -> Result<RefreshResult, String>;
    fn refresh(
        &mut self,
        id: u32,
        expected: u32,
        target: &LinkedDetails,
    ) -> Result<BookSummary, String>;
    fn evict(&mut self, id: u32, expected: u32, urls: &[String]) -> Result<(), String>;
    fn store(
        &mut self,
        book_id: u32,
        revision: u32,
        index: u32,
        url: &str,
        text: &str,
    ) -> Result<(), String>;
    fn origin(&mut self, book_id: u32) -> Result<Option<MigrationOrigin>, String>;
    fn state(&mut self, book_id: u32) -> Result<Option<LinkedState>, String>;
    fn book_links(&mut self, book_id: u32) -> Result<BookLinks, String>;
    fn chapter_window(
        &mut self,
        book_id: u32,
        ordinals: &[u32],
    ) -> Result<Option<LinkedChapterWindow>, String>;
    fn preview(&mut self, draft: &MigrationDraft) -> Result<MigrationPlan, String>;
    fn apply(&mut self, draft: &MigrationDraft, token: &str) -> Result<BookSummary, String>;
    fn undo(&mut self, book_id: u32, revision: u32) -> Result<BookSummary, String>;
}

pub fn save_linked_cover(
    repo: &mut impl MigrationRepository,
    book_id: u32,
    revision: u32,
    url: &str,
    bytes: &[u8],
) -> Result<BookSummary, String> {
    check_id(book_id)?;
    repo.save_cover(book_id, revision, linked::parse_url(url)?.as_str(), bytes)
}

/// External catalogs can use opaque keys for live previews. Only the exact
/// canonical HTTPS identities accepted by link_book can match saved chapters.
pub fn linked_catalog(
    repo: &mut impl MigrationRepository,
    source_id: &str,
    book_url: &str,
    chapter_url: Option<&str>,
) -> Result<Option<CatalogLink>, String> {
    linked::validate_source_id(source_id).map_err(|_| "catalog.invalid")?;
    let Ok(book) = linked::parse_url(book_url) else {
        return Ok(None);
    };
    let chapter = chapter_url
        .and_then(|raw| linked::parse_url(raw).ok())
        .filter(|url| url.origin() == book.origin());
    repo.catalog_link(source_id, book.as_str(), chapter.as_ref().map(Url::as_str))
}

pub fn refresh_targets(
    repo: &mut impl MigrationRepository,
    book_ids: &[u32],
) -> Result<Vec<RefreshTarget>, String> {
    if book_ids.len() > MAX_PAGE || shelf::validate(book_ids).is_err() {
        return Err("refresh.invalid".into());
    }
    repo.refresh_targets(book_ids)
}

pub fn refresh_linked_book_counted(
    repo: &mut impl MigrationRepository,
    book_id: u32,
    revision: u32,
    details: LinkedDetails,
) -> Result<RefreshResult, String> {
    check_id(book_id).map_err(|_| "refresh.invalid")?;
    let target = linked::canonical_book(details).map_err(|_| "refresh.invalid")?;
    repo.refresh_counted(book_id, revision, &target)
}

pub fn refresh_linked_book(
    repo: &mut impl MigrationRepository,
    book_id: u32,
    revision: u32,
    details: LinkedDetails,
) -> Result<BookSummary, String> {
    check_id(book_id)?;
    repo.refresh(book_id, revision, &linked::canonical_book(details)?)
}

pub fn evict_linked_chapters(
    repo: &mut impl MigrationRepository,
    book_id: u32,
    revision: u32,
    urls: &[String],
) -> Result<u32, String> {
    check_id(book_id)?;
    let distinct = super::annotations::eviction_targets(urls)?;
    repo.evict(book_id, revision, &distinct)?;
    Ok(distinct.len() as u32)
}

pub fn store_linked_download(
    repo: &mut impl MigrationRepository,
    book_id: u32,
    revision: u32,
    index: u32,
    url: &str,
    text: &str,
) -> Result<(), String> {
    check_id(book_id)?;
    linked::validate_text(text)?;
    repo.store(
        book_id,
        revision,
        index,
        linked::parse_url(url)?.as_str(),
        text,
    )
}

fn check_id(id: u32) -> Result<(), String> {
    if id == 0 {
        return Err("Choose a book in the library.".into());
    }
    Ok(())
}

pub fn migration_origin(
    repo: &mut impl MigrationRepository,
    book_id: u32,
) -> Result<Option<MigrationOrigin>, String> {
    check_id(book_id)?;
    repo.origin(book_id)
}

pub fn linked_state(
    repo: &mut impl MigrationRepository,
    book_id: u32,
) -> Result<Option<LinkedState>, String> {
    check_id(book_id)?;
    repo.state(book_id)
}

pub fn book_links(repo: &mut impl MigrationRepository, book_id: u32) -> Result<BookLinks, String> {
    check_id(book_id)?;
    repo.book_links(book_id)
}

pub fn linked_chapter_window(
    repo: &mut impl MigrationRepository,
    book_id: u32,
    ordinals: &[u32],
) -> Result<Option<LinkedChapterWindow>, String> {
    check_id(book_id)?;
    if !(1..=256).contains(&ordinals.len())
        || ordinals.iter().copied().collect::<HashSet<_>>().len() != ordinals.len()
    {
        return Err("linked.invalidSelection".into());
    }
    repo.chapter_window(book_id, ordinals)
}

fn normalized(mut draft: MigrationDraft) -> Result<MigrationDraft, String> {
    check_id(draft.book_id)?;
    let target = &mut draft.target;
    linked::normalize_details(target)?;
    // A choice addresses a specific reviewed row, so merging duplicate URLs
    // as in a regular import would silently change the meaning of the choice.
    let mut urls = HashSet::new();
    for chapter in &target.chapters {
        if !urls.insert(&chapter.url) {
            return Err("The selected source returned duplicate chapter URLs.".into());
        }
    }
    if draft.choices.len() > linked::MAX_CHAPTERS {
        return Err("Too many chapter choices.".into());
    }
    Ok(draft)
}

pub fn preview_migration(
    repo: &mut impl MigrationRepository,
    draft: MigrationDraft,
) -> Result<MigrationPlan, String> {
    repo.preview(&normalized(draft)?)
}

pub fn apply_migration(
    repo: &mut impl MigrationRepository,
    draft: MigrationDraft,
    token: &str,
) -> Result<BookSummary, String> {
    if token.len() != 64 {
        return Err("Review this migration before applying it.".into());
    }
    repo.apply(&normalized(draft)?, token)
}

pub fn undo_migration(
    repo: &mut impl MigrationRepository,
    book_id: u32,
    revision: u32,
) -> Result<BookSummary, String> {
    check_id(book_id)?;
    if revision == 0 {
        return Err("There is no migration to undo.".into());
    }
    repo.undo(book_id, revision)
}

pub(crate) struct ChapterIdentity {
    pub row: MigrationRow,
    pub key: Option<String>,
}

fn old_url(key: &str, origin: &Url) -> Option<String> {
    if key.len() > 4096 {
        return None;
    }
    let raw = if key.starts_with('/') && !key.starts_with("//") {
        format!("{}{key}", origin.origin().ascii_serialization())
    } else {
        key.to_owned()
    };
    linked::parse_url(&raw)
        .ok()
        .filter(|u| u.origin() == origin.origin())
        .map(String::from)
}

fn titles(title: &str) -> String {
    title.trim().to_lowercase()
}

/// None represents an ambiguous key. Do not pick a first or closest match.
fn unique(keys: impl Iterator<Item = (String, u32)>) -> HashMap<String, Option<u32>> {
    let mut result = HashMap::new();
    for (key, index) in keys {
        result
            .entry(key)
            .and_modify(|value| *value = None)
            .or_insert(Some(index));
    }
    result
}

fn offer(row: &mut MigrationRow, index: Option<u32>, assigned: &mut HashSet<u32>, reason: &str) {
    if let Some(candidate) = index
        && assigned.insert(candidate)
    {
        row.target_index = Some(candidate);
        row.reason = reason.into();
    } else {
        row.reason = "ambiguous".into();
    }
}

pub(crate) fn plan(
    draft: &MigrationDraft,
    origin: &MigrationOrigin,
    revision: u32,
    publication: (i64, f64),
    mut chapters: Vec<ChapterIdentity>,
) -> Result<MigrationPlan, String> {
    let target = &draft.target;
    let mut assigned = HashSet::new();
    for choice in &draft.choices {
        let row = &mut chapters
            .get_mut(choice.index as usize)
            .ok_or("A selected chapter was removed.")?
            .row;
        if !row.reason.is_empty()
            || choice
                .target_index
                .is_some_and(|i| i as usize >= target.chapters.len() || !assigned.insert(i))
        {
            return Err("Map each chapter at most once.".into());
        }
        row.target_index = choice.target_index;
        row.reason = if row.target_index.is_some() {
            "manual"
        } else {
            "skipped"
        }
        .into();
    }

    // A root-relative key has meaning only after the user selects the same
    // source and the original book URL agrees with the chosen edition.
    let book_url = linked::parse_url(&target.book_url)?;
    let same_source = origin
        .source_id
        .as_ref()
        .or(origin.legacy_source_id.as_ref())
        == Some(&target.source_id);
    let original = origin
        .book_url
        .as_deref()
        .or(origin.legacy_book_key.as_deref());
    let mut disputed = HashSet::new();
    if same_source
        && original.and_then(|s| old_url(s, &book_url)).as_ref() == Some(&target.book_url)
    {
        let destinations: HashMap<_, _> = target
            .chapters
            .iter()
            .enumerate()
            .map(|(i, chapter)| (chapter.url.as_str(), i as u32))
            .collect();
        let candidates: Vec<_> = chapters
            .iter()
            .map(|item| {
                let url = old_url(item.key.as_deref()?, &book_url)?;
                destinations.get(url.as_str()).copied()
            })
            .collect();
        let mut unique = HashSet::new();
        for &index in candidates.iter().flatten() {
            if !unique.insert(index) {
                disputed.insert(index);
            }
        }
        for (item, candidate) in chapters.iter_mut().zip(candidates) {
            if let Some(index) = candidate
                && item.row.reason.is_empty()
            {
                let available = (!disputed.contains(&index)).then_some(index);
                offer(&mut item.row, available, &mut assigned, "url");
            }
        }
    }

    let before = unique(chapters.iter().map(|c| (titles(&c.row.title), c.row.index)));
    let after = unique(
        target
            .chapters
            .iter()
            .enumerate()
            .map(|(i, c)| (titles(&c.title), i as u32)),
    );
    for item in &mut chapters {
        let row = &mut item.row;
        if !row.reason.is_empty() {
            continue;
        }
        let key = titles(&row.title);
        if let Some(dest) = after.get(&key) {
            let candidate = before
                .get(&key)
                .copied()
                .flatten()
                .and(*dest)
                .filter(|i| !disputed.contains(i));
            offer(row, candidate, &mut assigned, "title");
        } else {
            row.reason = "unmatched".into();
        }
    }
    let append: Vec<_> = (0..target.chapters.len() as u32)
        .filter(|i| !assigned.contains(i))
        .collect();
    linked::check_count(chapters.len() + append.len())?;
    let token = fingerprint(draft, origin, revision, publication, &chapters);
    let matched = assigned.len() as u32;
    let unmatched = chapters.len() as u32 - matched;
    Ok(MigrationPlan {
        token,
        matched,
        unmatched,
        append,
        rows: chapters.into_iter().map(|c| c.row).collect(),
    })
}

// Fingerprint the reviewed state, including changes to user choices and to
// the incoming source. Length prefixes prevent concatenation ambiguity.
fn fingerprint(
    draft: &MigrationDraft,
    origin: &MigrationOrigin,
    revision: u32,
    publication: (i64, f64),
    chapters: &[ChapterIdentity],
) -> String {
    let mut hash = Sha256::new();
    hash.update(b"nextreader/migration/v2\0");
    hash.update(draft.book_id.to_be_bytes());
    hash.update(revision.to_be_bytes());
    hash.update(publication.0.to_be_bytes());
    hash.update(publication.1.to_be_bytes());
    fn field(hash: &mut Sha256, s: &str) {
        hash.update((s.len() as u64).to_be_bytes());
        hash.update(s.as_bytes());
    }
    for value in [
        &origin.source_id,
        &origin.book_url,
        &origin.legacy_source_id,
        &origin.legacy_book_key,
    ] {
        field(&mut hash, value.as_deref().unwrap_or_default());
    }
    let target = &draft.target;
    hash.update(target.publication_status.unwrap_or_default().to_be_bytes());
    for value in [
        &target.source_id,
        &target.book_url,
        &target.title,
        &target.author,
        &target.synopsis,
    ] {
        field(&mut hash, value);
    }
    hash.update((target.chapters.len() as u32).to_be_bytes());
    for remote in &target.chapters {
        field(&mut hash, &remote.title);
        field(&mut hash, &remote.url);
    }
    for chapter in chapters {
        let row = &chapter.row;
        field(&mut hash, chapter.key.as_deref().unwrap_or_default());
        field(&mut hash, &row.title);
        field(&mut hash, &row.reason);
        hash.update(row.target_index.unwrap_or(u32::MAX).to_be_bytes());
        hash.update(row.notes.to_be_bytes());
        hash.update([
            row.available as u8,
            row.was_read as u8,
            row.bookmarked as u8,
        ]);
    }
    super::hex_digest(&hash.finalize())
}

/// Counts and IDs only. The client joins counts to its visible source registry,
/// then requests the normal shelf page just for visible candidates.
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationCandidates {
    pub groups: Vec<MigrationGroup>,
    pub ids: Vec<u32>,
    pub more: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MigrationGroup {
    pub source_id: String,
    pub count: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProviderExternalId {
    pub scheme: String,
    pub value: String,
}

/// Inert suggestions from an installed module's offline work descriptor.
/// No entry becomes a catalog link or receives access until reviewed.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderIdentity {
    pub kind: String,
    pub titles: Vec<String>,
    pub language: Option<String>,
    pub alias: Option<String>,
    pub external_ids: Vec<ProviderExternalId>,
}

/// One optional edition. It points at a local library row or an inert source
/// identity. Neither this model nor the preferred flag activates a source.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProviderEdition {
    /// Leave empty when adding. Keep this key when a provider moves domains.
    pub key: String,
    pub kind: String,
    pub title: String,
    pub language: String,
    pub translation_group: String,
    pub preferred: bool,
    pub source_id: Option<String>,
    pub book_url: Option<String>,
    pub local_book_id: Option<u32>,
    pub aliases: Vec<String>,
    pub external_ids: Vec<ProviderExternalId>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProviderState {
    pub book_id: u32,
    pub work_key: String,
    pub revision: u32,
    pub editions: Vec<ProviderEdition>,
}

/// Ordered, local-only navigation choices. No result grants network access.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderTarget {
    pub key: String,
    pub local_book_id: Option<u32>,
    pub active: bool,
    pub ambiguous: bool,
    pub can_switch: bool,
}

/// Review the entire proposed set, including removals and preference swaps.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProviderDraft {
    pub book_id: u32,
    pub revision: u32,
    pub editions: Vec<ProviderEdition>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderMatch {
    pub book_id: u32,
    /// Empty for a match to a library book without an explicit edition.
    pub key: String,
    pub kind: String,
    pub title: String,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderReview {
    pub token: String,
    pub state: ProviderState,
    pub matches: Vec<ProviderMatch>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProviderRecoveryDraft {
    pub book_id: u32,
    pub edition_key: String,
    /// Inclusive library ordinal. Use the previous plan's nextStart.
    #[serde(default)]
    pub start: u32,
    pub choices: Vec<MigrationChoice>,
}

#[derive(Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderRecoveryPlan {
    pub provider_book_id: u32,
    pub provider_title: String,
    pub token: String,
    /// Only missing local chapters. targetIndex addresses providerBookId.
    pub rows: Vec<MigrationRow>,
    pub matched: u32,
    pub unmatched: u32,
    pub next_start: Option<u32>,
}

/// One page of missing chapters. Only labels cross the review boundary,
/// never provider URLs or temporary source session credentials.
#[derive(Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ProviderOnlinePlan {
    pub provider_title: String,
    pub token: String,
    pub rows: Vec<MigrationRow>,
    /// Corresponding catalog title per row, empty if there is no mapping.
    pub target_titles: Vec<String>,
    /// Full donor catalog size for explicit, zero-based manual assignments.
    pub target_count: u32,
    pub matched: u32,
    pub unmatched: u32,
    pub next_start: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProviderOnlineApproval {
    pub token: String,
    /// One to eight distinct recipient ordinals from the reviewed page.
    pub indices: Vec<u32>,
    pub consent: bool,
}
