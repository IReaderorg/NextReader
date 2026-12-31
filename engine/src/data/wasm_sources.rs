use super::{telemetry::Layer, trace_scope};
use crate::domain::illustrated::IllustratedEdit;
use omnira_source_host::cookies::StoredCookie;
use omnira_source_host::http::{BrowserTransport, HttpTransport};
use omnira_source_host::media::{PackageTypes, SourceTypes};
use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
use omnira_source_host::repository::{
    CatalogSession, InstalledWasmSource, RepoSourceEntry, RepositoryIndex, SOURCE_ID_MISMATCH,
    SourceInstaller, WasmVerification, is_valid_source_id, parse_repository_with_icons,
};
use omnira_source_host::runtime::{SourceContext, WasmSourceHost, sha256_hex};
use omnira_source_host::webview::{parse_webview_required, webview_read_error, webview_read_scope};
use omnira_source_sdk::protocol::ChapterPageContent;
use std::sync::{Arc, OnceLock, RwLock, RwLockReadGuard, RwLockWriteGuard};
use std::time::Duration;

pub mod access;
pub mod approved;
mod browser;
#[cfg(test)]
mod browser_tests;
pub(super) mod catalog;
mod cover_preview;
pub use cover_preview::cover_cache_size;
pub mod attachments;
pub mod discovery;
mod filters;
pub mod health;
mod icons;
pub mod identity;
pub mod illustrated;
pub(in crate::data) mod jobs;
mod pagination;
pub(crate) mod parts;
mod playback_services;
pub mod preferences;
pub mod repositories;
mod resolution;
pub mod saved;
#[cfg(test)]
mod update_tests;
pub mod video;

pub(crate) use browser::chapter as chapter_capture;
pub use browser::{
    VerifiedSourcePage, source_begin_webview, source_begin_webview_read,
    source_cache_webview_checked, source_cache_webview_if_current,
};
pub(super) use catalog::{check_linked_origin, refresh_target_checked};
pub use catalog::{refresh_target, source_catalog_checked, source_catalog_reviewed};
pub use filters::{
    check_filter_values, source_filter_fields, source_filtered_books, source_filters,
};
pub use icons::{repository_icon, source_icon};
#[cfg(feature = "cli-dev")]
pub use {
    catalog::reader_catalog,
    filters::reader_filters,
    parts::{ChapterImagePlacement, reader_chapter},
};

const MAX_REPO_INDEX_BYTES: usize = 2 * 1024 * 1024;
const MAX_WASM_DOWNLOAD_BYTES: usize = 8 * 1024 * 1024;

static HOST: OnceLock<WasmSourceHost> = OnceLock::new();
static TRANSPORT: OnceLock<BrowserTransport> = OnceLock::new();
// Serialize installation changes against download authorization and final
// checkpoints. Neither side holds this lock during a network request.
static INSTALLATIONS: RwLock<()> = RwLock::new(());

pub(super) fn source_guard() -> RwLockReadGuard<'static, ()> {
    INSTALLATIONS.read().unwrap_or_else(|e| e.into_inner())
}

pub(super) fn source_write_guard() -> RwLockWriteGuard<'static, ()> {
    INSTALLATIONS.write().unwrap_or_else(|e| e.into_inner())
}

#[cfg(test)]
thread_local! {
    // A synchronous fixture must not replace the host used by concurrent tests.
    static TEST_HOST: std::cell::Cell<Option<&'static WasmSourceHost>> = const { std::cell::Cell::new(None) };
}

pub(super) fn host() -> &'static WasmSourceHost {
    #[cfg(test)]
    if let Some(host) = TEST_HOST.get() {
        return host;
    }
    // The default host requests verification on a miss. Only the current
    // installation's response cache can satisfy a previously solved request.
    HOST.get_or_init(|| WasmSourceHost::default().with_library_keys())
}

fn transport() -> &'static BrowserTransport {
    TRANSPORT.get_or_init(BrowserTransport::new)
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmRepoEntry {
    pub id: String,
    pub name: String,
    pub lang: String,
    pub supported_types: Option<Vec<String>>,
    pub version: u32,
    pub abi: u32,
    pub nsfw: bool,
    pub origins: Vec<String>,
    pub cover_origins: Vec<String>,
    pub wasm_url: String,
    pub sha256: String,
    pub icon_url: Option<String>,
    pub description: String,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmRepoIndex {
    pub repo_version: u32,
    pub name: String,
    pub sources: Vec<WasmRepoEntry>,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmInstalledSource {
    pub id: String,
    pub name: String,
    pub lang: String,
    pub version: u32,
    pub abi: u32,
    pub nsfw: bool,
    pub enabled: bool,
    pub sha256: String,
    pub approved_origins: Vec<String>,
    pub cover_origins: Vec<String>,
    pub repository_url: Option<String>,
    pub description: String,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmUserAgentConfig {
    pub default_user_agent: String,
    pub global_user_agent: Option<String>,
    pub source_user_agent: Option<String>,
    pub effective_user_agent: String,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmCachedChapter {
    pub url: String,
    pub title: String,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmCachedBook {
    pub book_url: String,
    pub title: String,
    pub author: String,
    pub summary: String,
    pub cover_url: Option<String>,
    pub genres: Option<Vec<String>>,
    pub publication_status: Option<u32>,
    pub chapters: Vec<WasmCachedChapter>,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmBookCacheStats {
    pub book_count: u32,
    pub total_bytes: u32,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmCoverCacheStats {
    pub file_count: u32,
    pub total_bytes: u32,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WasmSourceRecovery {
    pub current: WasmInstalledSource,
    pub previous: Option<WasmInstalledSource>,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WasmSavedMedia {
    pub id: u32,
    pub source_id: String,
    pub book_url: String,
    pub title: String,
    pub kind: String,
    pub position_revision: u32,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmSavedMediaPage {
    pub items: Vec<WasmSavedMedia>,
    pub has_more: bool,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmLibraryMediaItem {
    pub media: WasmSavedMedia,
    pub artwork: Option<Vec<u8>>,
    pub progress: Option<f64>,
    pub position_title: Option<String>,
    pub next_title: Option<String>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmLibraryMediaPage {
    pub items: Vec<WasmLibraryMediaItem>,
    pub has_more: bool,
    pub resume: Option<WasmLibraryMediaItem>,
}

/// A revision-bound local visit. No grant, media locator or saved book ID
/// is exposed when rendering or searching the history page.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmMediaVisit {
    pub token: String,
    pub source_id: String,
    pub title: String,
    pub kind: String,
    pub position_title: Option<String>,
    pub progress: Option<f64>,
    pub artwork: Option<Vec<u8>>,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmMediaVisits {
    pub items: Vec<WasmMediaVisit>,
    pub has_more: bool,
}

/// Only the checked public catalog address enters the normal source route.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmMediaVisitTarget {
    pub book_url: String,
    pub chapter_url: Option<String>,
    pub episode_index: Option<u32>,
    pub saved_id: Option<u32>,
    pub video: bool,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WasmIllustratedVisit {
    pub book_url: String,
    pub book_title: String,
    pub chapter_url: Option<String>,
    pub recording: bool,
    pub edit: Option<IllustratedEdit>,
}

#[derive(Debug, Clone, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WasmSavedMediaReview {
    pub token: String,
    pub title: String,
    pub kind: String,
    pub saved_id: Option<u32>,
}

/// An absent capability hint is unknown on installs predating role negotiation.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmSourceProfile {
    pub listings: Option<Vec<WasmListing>>,
    pub supported_types: Option<Vec<String>>,
    pub health_state: Option<String>,
    pub source: WasmInstalledSource,
    pub extractor: bool,
    pub extractor_only: bool,
    pub metadata_only: bool,
    pub content: Option<bool>,
    pub playback: Option<bool>,
    pub discovery: Option<bool>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmSourceInspect {
    pub id: String,
    pub name: String,
    pub lang: String,
    pub supported_types: Option<Vec<String>>,
    pub version: u32,
    pub nsfw: bool,
    pub base_urls: Vec<String>,
    pub supports_latest: bool,
    pub description: String,
    pub sha256: String,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmListing {
    pub id: String,
    pub label: String,
}

/// One offline suggestion, bound to the exact selected installation.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmLegacyMatch {
    pub selection: WasmSourceSelection,
    pub book_url: String,
}

/// A filter choice belongs to the reviewed guest and its exact grants.
#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WasmSourceSelection {
    pub source_id: String,
    pub expected_sha256: String,
    pub expected_origins: Vec<String>,
    pub expected_cover_origins: Vec<String>,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmRequestAccess {
    pub origin: String,
    pub can_write: bool,
    pub can_use_cookies: bool,
    pub can_use_token: bool,
    #[serde(default)]
    pub account: Option<crate::domain::source_accounts::SourceAccountInfo>,
    #[serde(default)]
    pub can_read_events: bool,
    #[serde(default)]
    pub can_read_sockets: bool,
    #[serde(default)]
    pub sockets: bool,
    #[serde(default)]
    pub events: bool,
    pub writes: bool,
    pub cookies: bool,
    pub has_token: bool,
}

#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WasmRequestApproval {
    pub origin: String,
    pub writes: bool,
    pub cookies: bool,
    #[serde(default)]
    pub events: bool,
    #[serde(default)]
    pub sockets: bool,
    pub bearer: String,
    pub refresh_bearer: String,
    #[serde(default)]
    pub keep_account: bool,
    pub consent: bool,
}

impl From<&WasmInstalledSource> for WasmSourceSelection {
    fn from(row: &WasmInstalledSource) -> Self {
        Self {
            source_id: row.id.clone(),
            expected_sha256: row.sha256.clone(),
            expected_origins: row.approved_origins.clone(),
            expected_cover_origins: row.cover_origins.clone(),
        }
    }
}

/// Read-only ABI 1 schema. User-entered values stay in the current request.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmFilterField {
    pub id: String,
    pub label: String,
    pub kind: String,
    pub options: Vec<String>,
    pub default_toggle: Option<bool>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmSourceFilter {
    pub id: String,
    pub label: String,
    pub options: Vec<String>,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WasmFilterValue {
    pub id: String,
    pub value: String,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmBookItem {
    pub key: String,
    pub title: String,
    pub author: Option<String>,
    pub cover_url: Option<String>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmBookPage {
    pub books: Vec<WasmBookItem>,
    pub has_next_page: bool,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmBookPageSnapshot {
    pub session_id: String,
    pub page_id: String,
    pub origin: String,
    pub actions: Vec<String>,
    pub display: Vec<u8>,
    pub paragraphs: Vec<String>,
}

#[derive(Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmBookPageReview {
    pub receipt: String,
    pub title: String,
    pub author: String,
    pub chapter_count: u32,
    pub publication_status: Option<u32>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmBookDetails {
    pub key: String,
    pub title: String,
    pub author: Option<String>,
    pub description: Option<String>,
    pub cover_url: Option<String>,
    pub status: Option<String>,
    pub genres: Vec<String>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmSourceCatalog {
    pub info: WasmBookDetails,
    pub publication_status: Option<u32>,
    pub chapters: Vec<crate::domain::linked::LinkedChapter>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmChapterItem {
    pub key: String,
    pub title: String,
    pub number: Option<f32>,
    pub date_upload: Option<i64>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmChapterPage {
    pub chapters: Vec<WasmChapterItem>,
    pub has_next_page: bool,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmChapterPageContent {
    pub kind: String,
    pub text: Option<String>,
    pub html: Option<String>,
    pub url: Option<String>,
    pub alt: Option<String>,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmCookie {
    #[serde(default)]
    pub expires_at_unix: Option<u32>,
    pub name: String,
    pub value: String,
    pub domain: String,
    pub path: String,
    pub secure: bool,
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmSettingEntry {
    pub key: String,
    pub value: String,
}

fn map_installed(s: InstalledWasmSource) -> WasmInstalledSource {
    WasmInstalledSource {
        id: s.id,
        name: s.name,
        lang: s.lang,
        version: s.version,
        abi: s.abi,
        nsfw: s.nsfw,
        enabled: s.enabled,
        sha256: s.sha256,
        approved_origins: s.approved_origins,
        cover_origins: s.cover_origins,
        repository_url: s.repository_url,
        description: s.description,
    }
}

fn map_repo_entry(e: RepoSourceEntry, types: Option<&SourceTypes>) -> WasmRepoEntry {
    WasmRepoEntry {
        id: e.id,
        name: e.name,
        lang: e.lang,
        supported_types: Some(SourceTypes::labels(types, None)),
        version: e.version,
        abi: e.abi,
        nsfw: e.nsfw,
        origins: e.origins,
        cover_origins: e.cover_origins,
        wasm_url: e.wasm_url,
        sha256: e.sha256,
        icon_url: e.icon_url,
        description: e.description,
    }
}

fn map_book_page(page: omnira_source_sdk::protocol::BookPage) -> WasmBookPage {
    WasmBookPage {
        books: page
            .books
            .into_iter()
            .map(|b| WasmBookItem {
                key: b.key,
                title: b.title,
                author: b.author,
                cover_url: b.cover_url,
            })
            .collect(),
        has_next_page: page.has_next_page,
    }
}

fn download_public_https(
    url_str: &str,
    max_bytes: usize,
    client: &dyn HttpTransport,
) -> Result<Vec<u8>, String> {
    let url = validate_public_https_url(url_str)?;
    let origin = NetworkPolicy::canonical_origin(&url)?;
    let policy = NetworkPolicy::strict(vec![origin]);
    let validated = policy.validate_request_url(url.as_str(), false)?;
    let resp = client.send_once(
        &validated,
        "GET",
        &[
            ("Accept".into(), "*/*".into()),
            ("Cache-Control".into(), "no-cache".into()),
        ],
        None,
        Duration::from_secs(20),
        max_bytes,
    )?;
    if resp.status < 200 || resp.status >= 300 {
        return Err(format!("download failed with HTTP {}", resp.status));
    }
    Ok(resp.body)
}

pub(super) fn load_source_runtime(
    dir: &str,
    source_id: &str,
) -> Result<(CatalogSession, Vec<u8>, SourceContext), String> {
    SourceInstaller::new(dir).catalog_session(source_id, None, true)
}

// A guest owns a private snapshot. Concurrent edits, authentication changes
// or a revoked installation invalidate both its data and the late result.
fn with_source<T>(
    dir: &str,
    source_id: &str,
    operation: &str,
    valid: impl Fn() -> bool,
    run: impl FnOnce(&[u8], &mut SourceContext) -> Result<T, String>,
) -> Result<T, String> {
    let (mut session, wasm, mut ctx, pages) = {
        let _guard = source_guard();
        if !valid() {
            return Err("downloads.stale".into());
        }
        let (session, wasm, mut ctx) = load_source_runtime(dir, source_id)?;
        let pages = if matches!(operation, "source_book_list" | "source_search") {
            access::begin_pages(dir, &session, &mut ctx)
        } else {
            None
        };
        (session, wasm, ctx, pages)
    };
    let started = std::time::Instant::now();
    let result = trace_scope::measure(dir, Layer::Source, operation, || run(&wasm, &mut ctx));
    let _guard = source_write_guard();
    if !valid() {
        return Err("downloads.stale".into());
    }
    session.finish(&SourceInstaller::new(dir), &ctx)?;
    if result.is_ok() {
        pagination::finish(pages, &mut ctx);
    }
    health::record(
        dir,
        source_id,
        session.sha256(),
        operation,
        result.as_ref().err().map(String::as_str),
        started.elapsed(),
    );
    result
}

/// Re-encode only the bounded, approved host request. A surrounding source
/// exception may include private URLs, credentials or other diagnostics.
pub(super) fn verified_marker<'a>(
    message: &str,
    origins: impl IntoIterator<Item = &'a str>,
) -> Option<String> {
    use crate::domain::linked::parse_url;
    if message.len() > 16 * 1024 {
        return None;
    }
    let mut request = parse_webview_required(message)?;
    let target = parse_url(&request.url).ok()?;
    if !origins
        .into_iter()
        .any(|raw| parse_url(raw).is_ok_and(|allowed| target.origin() == allowed.origin()))
        || request
            .wait_selector
            .as_deref()
            .is_some_and(|s| s.len() > 512 || s.chars().any(char::is_control))
    {
        return None;
    }
    request.timeout_ms = request.timeout_ms.map(|n| n.clamp(1000, 90_000));
    Some(webview_read_error(
        &request,
        webview_read_scope(message).as_deref(),
    ))
}

pub fn list_repositories(dir: &str) -> Result<Vec<String>, String> {
    SourceInstaller::new(dir).list_repositories()
}

pub fn add_repository(dir: &str, url: &str) -> Result<(), String> {
    let _guard = source_write_guard();
    SourceInstaller::new(dir).add_repository(url)
}

pub fn remove_repository(dir: &str, url: &str) -> Result<(), String> {
    let _guard = source_write_guard();
    SourceInstaller::new(dir).remove_repository(url)?;
    repositories::removed(dir, url)?;
    icons::revoke(dir, url);
    Ok(())
}

/// Shared, anonymous single-hop transport. Never forwards source session data.
pub(super) fn download_package(url: &str, max_bytes: usize) -> Result<Vec<u8>, String> {
    download_public_https(url, max_bytes.min(MAX_REPO_INDEX_BYTES), &*icons::TRANSPORT)
}

pub fn fetch_repository_index(url: &str) -> Result<WasmRepoIndex, String> {
    let fresh = repositories::branch_request(url);
    let bytes = download_package(fresh.as_deref().unwrap_or(url), MAX_REPO_INDEX_BYTES)?;
    let (parsed, _) = parse_repository_with_icons(&bytes, url)?;
    map_index(parsed, &bytes)
}

/// Only this explicit, profile-scoped browse grants short-lived icon previews.
pub fn fetch_repository_index_for_preview(dir: &str, url: &str) -> Result<WasmRepoIndex, String> {
    repositories::catalog(dir, url)
}

/// Prefer the locally persisted repository cache before contacting the remote index.
pub fn fetch_repository_index_cached(dir: &str, url: &str) -> Result<WasmRepoIndex, String> {
    repositories::catalog_cached(dir, url)
}

fn map_index(parsed: RepositoryIndex, raw: &[u8]) -> Result<WasmRepoIndex, String> {
    // Read only the optional display fields from the same bounded, validated
    // index. Keep ABI 1 repository literals and their origin checks intact.
    #[derive(serde::Deserialize)]
    struct Tags {
        #[serde(default, rename = "supportedTypes", alias = "supported_types")]
        types: Option<SourceTypes>,
    }
    #[derive(serde::Deserialize)]
    struct Index {
        sources: Vec<Tags>,
    }
    let tags: Index = serde_json::from_slice(raw).map_err(|_| "repository.invalid")?;
    if tags.sources.len() != parsed.sources.len() {
        return Err("repository.invalid".into());
    }
    Ok(WasmRepoIndex {
        repo_version: parsed.repo_version,
        name: parsed.name,
        sources: parsed
            .sources
            .into_iter()
            .zip(tags.sources)
            .map(|(entry, tags)| map_repo_entry(entry, tags.types.as_ref()))
            .collect(),
    })
}

/// A restored IReader ID is never an authority. Several old extensions shared
/// numeric IDs. Require a canonical public link, one enabled primary origin
/// and a matching digest-bound declaration. Never resolve a relative backup
/// path against a guessed host or send the request during discovery.
pub fn legacy_match(
    dir: &str,
    original: crate::domain::migration::MigrationOrigin,
) -> Result<Option<WasmLegacyMatch>, String> {
    if original.source_id.is_some() || original.book_url.is_some() {
        return Ok(None);
    }
    let Some(id) = original
        .legacy_source_id
        .and_then(|s| s.parse::<i64>().ok())
        .filter(|id| *id > 0)
    else {
        return Ok(None);
    };
    let Some(book_url) = original.legacy_book_key else {
        return Ok(None);
    };
    let Ok(url) = validate_public_https_url(&book_url) else {
        return Ok(None);
    };
    if url.as_str() != book_url
        || url.path() == "/"
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Ok(None);
    }
    let origin = url.origin().ascii_serialization();
    let installed = SourceInstaller::new(dir).list_extensions()?;
    let matched = identity::legacy_selection(id, &origin, installed);
    Ok(matched.map(|selection| WasmLegacyMatch {
        selection,
        book_url,
    }))
}

pub fn list_source_profiles(dir: &str) -> Result<Vec<WasmSourceProfile>, String> {
    let installed = SourceInstaller::new(dir).list_extensions()?;
    let states = health::latest(dir);
    Ok(installed
        .into_iter()
        .map(|(row, hints)| WasmSourceProfile {
            health_state: states(&row.id, &row.sha256),
            supported_types: Some(
                hints
                    .as_ref()
                    .and_then(|p| p.supported_types.clone())
                    .unwrap_or_else(|| {
                        if hints.as_ref().is_some_and(|p| p.extractor_only) {
                            Vec::new()
                        } else {
                            SourceTypes::labels(None, None)
                        }
                    }),
            ),
            source: map_installed(row),
            extractor: hints.as_ref().is_some_and(|p| p.extractor),
            extractor_only: hints.as_ref().is_some_and(|p| p.extractor_only),
            metadata_only: hints.as_ref().is_some_and(|p| p.metadata_only),
            content: hints.as_ref().map(|p| p.content),
            playback: hints.as_ref().map(|p| p.playback),
            discovery: hints.as_ref().map(|p| p.discovery),
            listings: hints.and_then(|p| p.listings).map(|rows| {
                rows.into_iter()
                    .map(|r| WasmListing {
                        id: r.id,
                        label: r.label,
                    })
                    .collect()
            }),
        })
        .collect())
}

pub fn list_sources(dir: &str) -> Result<Vec<WasmInstalledSource>, String> {
    Ok(SourceInstaller::new(dir)
        .list_sources()?
        .into_iter()
        .map(map_installed)
        .collect())
}

/// Use the same validated registry snapshot without building source manager rows.
pub(super) fn installed_languages(
    dir: &str,
) -> Result<impl Iterator<Item = (String, String)>, String> {
    Ok(SourceInstaller::new(dir)
        .list_sources()?
        .into_iter()
        .map(|source| (source.id, source.lang)))
}

/// Read declared capabilities from the same closed sandbox as module review.
pub fn review_module(
    wasm_bytes: &[u8],
) -> Result<omnira_source_host::media::ManifestReview, String> {
    host().inspect_media(
        wasm_bytes,
        &SourceContext::new(NetworkPolicy::strict(Vec::new())),
    )
}

pub fn inspect_bytes(wasm_bytes: &[u8]) -> Result<WasmSourceInspect, String> {
    let (digest, module) = host().compile_cached(wasm_bytes)?;
    let types = PackageTypes::read(&module)?;
    let (review, features) = host().inspect_contract(
        wasm_bytes,
        &SourceContext::new(NetworkPolicy::strict(Vec::new())),
    )?;
    let labels = if features.extractor_only() {
        Vec::new()
    } else {
        types.for_source(&review.manifest.id, review.media.as_ref())
    };
    Ok(inspection(review.manifest, digest, labels))
}

pub fn inspect_variants(wasm_bytes: &[u8]) -> Result<Vec<WasmSourceInspect>, String> {
    let ctx = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    let variants = host().inspect_variants(wasm_bytes, &ctx)?;
    if variants.is_empty() {
        return inspect_bytes(wasm_bytes).map(|preview| vec![preview]);
    }
    let (digest, module) = host().compile_cached(wasm_bytes)?;
    let types = PackageTypes::read(&module)?;
    Ok(variants
        .into_iter()
        .map(|m| {
            let labels = types.for_source(&m.id, None);
            inspection(m, digest.clone(), labels)
        })
        .collect())
}

fn inspection(
    manifest: omnira_source_sdk::protocol::SourceManifest,
    sha256: String,
    supported_types: Vec<String>,
) -> WasmSourceInspect {
    WasmSourceInspect {
        id: manifest.id,
        name: manifest.name,
        lang: manifest.lang,
        supported_types: Some(supported_types),
        version: manifest.version,
        nsfw: manifest.nsfw,
        base_urls: manifest.base_urls,
        supports_latest: manifest.supports_latest,
        description: manifest.description,
        sha256,
    }
}

fn source_changed(dir: &str, id: &str) {
    access::revoke(dir, Some(id));
    health::clear(dir, id);
    super::downloads::source_changed(dir, id);
    cover_preview::invalidate(dir, id);
}

pub fn install_from_url(
    dir: &str,
    wasm_url: &str,
    expected_sha256: &str,
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
    repository_url: Option<String>,
) -> Result<WasmInstalledSource, String> {
    install_repository_module(
        dir,
        (wasm_url, None),
        WasmVerification::Digest(expected_sha256),
        approved_origins,
        cover_origins,
        repository_url,
        |url, limit| download_public_https(url, limit, transport()),
    )
}

pub fn install_from_url_for_source(
    dir: &str,
    entry: WasmRepoEntry,
    repository_url: Option<String>,
) -> Result<WasmInstalledSource, String> {
    if !is_valid_source_id(&entry.id) {
        return Err(SOURCE_ID_MISMATCH.into());
    }
    install_repository_module(
        dir,
        (&entry.wasm_url, entry.icon_url.as_deref()),
        WasmVerification::Repository {
            source_id: &entry.id,
            sha256: &entry.sha256,
            version: entry.version,
            abi: entry.abi,
            nsfw: entry.nsfw,
            lang: &entry.lang,
        },
        entry.origins,
        entry.cover_origins,
        repository_url,
        |url, limit| download_public_https(url, limit, transport()),
    )
}

#[derive(PartialEq, Eq)]
struct TransferReview {
    sources: Vec<InstalledWasmSource>,
    listed: bool,
    revision: Option<(std::time::SystemTime, u64)>,
}

// Read under the installation guard. list_sources validates each binary
// filename before it can be used to check for a same-digest replacement.
fn transfer_review(
    dir: &str,
    installer: &SourceInstaller,
    verification: WasmVerification<'_>,
    repository: Option<&url::Url>,
) -> Result<TransferReview, String> {
    let mut sources = installer.list_sources()?;
    let root = std::path::Path::new(dir);
    let path = match verification {
        WasmVerification::Repository {
            source_id, nsfw, ..
        } => {
            sources.retain(|row| row.id.eq_ignore_ascii_case(source_id));
            if let Some(row) = sources.first()
                && (row.id != source_id || row.nsfw != nsfw)
            {
                return Err("source.conflict".into());
            }
            sources
                .first()
                .map(|row| root.join("wasm").join(&row.wasm_filename))
        }
        // Digest-only clients cannot identify the affected row before transfer.
        WasmVerification::Digest(_) => Some(root.join("registry.json")),
    };
    let revision = match path.map(std::fs::symlink_metadata).transpose() {
        Ok(Some(file)) if file.is_file() => {
            let modified = file.modified().map_err(|_| "registry.unavailable")?;
            Some((modified, file.len()))
        }
        Ok(None) => None,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
        _ => return Err("registry.unavailable".into()),
    };
    let listed = match repository {
        Some(url) => installer
            .list_repositories()?
            .iter()
            .any(|r| r == url.as_str()),
        None => false,
    };
    Ok(TransferReview {
        sources,
        listed,
        revision,
    })
}

fn install_repository_module(
    dir: &str,
    (wasm_url, icon_url): (&str, Option<&str>),
    verification: WasmVerification<'_>,
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
    repository_url: Option<String>,
    download: impl FnOnce(&str, usize) -> Result<Vec<u8>, String>,
) -> Result<WasmInstalledSource, String> {
    let installer = SourceInstaller::new(dir);
    let repository = repository_url
        .as_deref()
        .and_then(|s| url::Url::parse(s).ok());
    let review = || transfer_review(dir, &installer, verification, repository.as_ref());
    let selected = {
        let _guard = source_guard();
        repositories::allow_legacy(dir, repository_url.as_deref(), wasm_url, verification)?;
        review()?
    };
    // Only change the transport URL for unmanaged repository files. The
    // reviewed origin, expected digest and saved repository stay unchanged.
    let fresh = match verification {
        WasmVerification::Repository { .. } => repositories::branch_request(wasm_url),
        WasmVerification::Digest(_) => None,
    };
    let bytes = download(
        fresh.as_deref().unwrap_or(wasm_url),
        MAX_WASM_DOWNLOAD_BYTES,
    )?;
    // Only an explicitly selected, digest-matching package can use the
    // current review. All network and decoding complete outside the guard.
    let artwork = match (verification, repository_url.as_deref(), icon_url) {
        (
            WasmVerification::Repository {
                source_id, sha256, ..
            },
            Some(repo),
            Some(icon),
        ) if sha256_hex(&bytes) == sha256 => {
            icons::prepare(dir, repo, source_id, sha256, icon, &*icons::TRANSPORT)
        }
        _ => None,
    };
    let _guard = source_write_guard();
    if selected != review()? {
        return Err("source.conflict".into());
    }
    repositories::allow_legacy(dir, repository_url.as_deref(), wasm_url, verification)?;
    if matches!(verification, WasmVerification::Digest(_)) {
        repositories::allow_local(dir, host(), &bytes)?;
    }
    let installed = installer.install_wasm_verified(
        host(),
        &bytes,
        Some(verification),
        approved_origins,
        cover_origins,
        repository_url,
    )?;
    icons::replace(dir, &installed, artwork);
    source_changed(dir, &installed.id);
    Ok(map_installed(installed))
}

pub fn install_from_bytes(
    dir: &str,
    wasm_bytes: &[u8],
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
) -> Result<WasmInstalledSource, String> {
    install_local(
        host(),
        dir,
        wasm_bytes,
        None,
        approved_origins,
        cover_origins,
    )
}

pub fn install_variant(
    dir: &str,
    wasm_bytes: &[u8],
    source_id: &str,
    digest: &str,
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
) -> Result<WasmInstalledSource, String> {
    let source = host().for_source(source_id)?;
    install_local(
        &source,
        dir,
        wasm_bytes,
        Some(digest),
        approved_origins,
        cover_origins,
    )
}

fn install_local(
    runtime: &WasmSourceHost,
    dir: &str,
    wasm_bytes: &[u8],
    digest: Option<&str>,
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
) -> Result<WasmInstalledSource, String> {
    let _guard = source_write_guard();
    repositories::allow_local(dir, runtime, wasm_bytes)?;
    let installed = SourceInstaller::new(dir).install_wasm(
        runtime,
        wasm_bytes,
        digest,
        approved_origins,
        cover_origins,
        None,
    )?;
    icons::remove(dir, &installed.id);
    source_changed(dir, &installed.id);
    Ok(map_installed(installed))
}

pub fn set_source_enabled(dir: &str, source_id: &str, enabled: bool) -> Result<(), String> {
    let _guard = source_write_guard();
    SourceInstaller::new(dir).set_enabled(source_id, enabled)?;
    source_changed(dir, source_id);
    Ok(())
}

fn selected_install(
    installer: &SourceInstaller,
    selected: &WasmSourceSelection,
) -> Result<InstalledWasmSource, String> {
    let current = installer
        .installed_source_bounded(&selected.source_id, 8 * 1024 * 1024)?
        .filter(|row| {
            row.abi == 1
                && row.sha256 == selected.expected_sha256
                && row.approved_origins == selected.expected_origins
                && row.cover_origins == selected.expected_cover_origins
        })
        .ok_or("source.conflict")?;
    Ok(current)
}

fn rollback_pair(
    installer: &SourceInstaller,
    selected: &WasmSourceSelection,
) -> Result<(InstalledWasmSource, Option<InstalledWasmSource>), String> {
    let current = selected_install(installer, selected)?;
    let previous = installer.rollback_candidate(&current.id)?;
    if let Some(old) = &previous
        && (old.id != current.id || old.nsfw != current.nsfw || old.sha256 == current.sha256)
    {
        return Err("source.rollback_invalid".into());
    }
    Ok((current, previous))
}

fn recovery_rows(
    plan: &[omnira_source_host::repository::SourceRecovery],
) -> Vec<WasmSourceRecovery> {
    plan.iter()
        .map(|item| WasmSourceRecovery {
            current: map_installed(item.current.clone()),
            previous: item.previous.clone().map(map_installed),
        })
        .collect()
}

pub fn recovery_set(
    dir: &str,
    selected: &WasmSourceSelection,
) -> Result<Vec<WasmSourceRecovery>, String> {
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    let current = selected_install(&installer, selected)?;
    Ok(recovery_rows(&installer.recovery_set(host(), &current.id)?))
}

pub fn rollback_set(
    dir: &str,
    selected: &WasmSourceSelection,
    reviewed: &[WasmSourceRecovery],
    consent: bool,
) -> Result<(), String> {
    if !consent || !(2..=32).contains(&reviewed.len()) {
        return Err("source.permission".into());
    }
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    let current = selected_install(&installer, selected)?;
    installer.rollback_set(host(), &current.id, |actual| {
        recovery_rows(actual) == reviewed
    })?;
    for item in reviewed {
        icons::remove(dir, &item.current.id);
        source_changed(dir, &item.current.id);
    }
    Ok(())
}

/// Read the exact permissions/version to review. Never reactivate on lookup.
pub fn rollback_candidate(
    dir: &str,
    selected: &WasmSourceSelection,
) -> Result<Option<WasmInstalledSource>, String> {
    let _guard = source_guard();
    let (_, previous) = rollback_pair(&SourceInstaller::new(dir), selected)?;
    Ok(previous.map(map_installed))
}

pub fn rollback_source(
    dir: &str,
    selected: &WasmSourceSelection,
    reviewed: WasmInstalledSource,
    consent: bool,
) -> Result<WasmInstalledSource, String> {
    if !consent {
        return Err("source.permission".into());
    }
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    let (current, previous) = rollback_pair(&installer, selected)?;
    let previous = previous.ok_or("source.rollback_unavailable")?;
    if map_installed(previous.clone()) != reviewed {
        return Err("source.conflict".into());
    }
    let installed = installer.rollback(&host().for_source(&current.id)?, &current, &previous)?;
    icons::remove(dir, &installed.id);
    source_changed(dir, &installed.id);
    Ok(map_installed(installed))
}

pub fn uninstall_source(dir: &str, source_id: &str) -> Result<(), String> {
    let _guard = source_write_guard();
    SourceInstaller::new(dir).uninstall(source_id)?;
    icons::remove(dir, source_id);
    source_changed(dir, source_id);
    Ok(())
}

pub fn source_listings(dir: &str, source_id: &str) -> Result<Vec<WasmListing>, String> {
    let listings = with_source(
        dir,
        source_id,
        "source_listings",
        || true,
        |wasm, ctx| {
            access::foreground(dir)
                .for_source(source_id)?
                .listings(wasm, ctx)
        },
    )?;
    Ok(listings
        .into_iter()
        .map(|l| WasmListing {
            id: l.id,
            label: l.label,
        })
        .collect())
}

pub fn source_book_list(
    dir: &str,
    source_id: &str,
    listing_id: &str,
    page: u32,
) -> Result<WasmBookPage, String> {
    with_source(
        dir,
        source_id,
        "source_book_list",
        || true,
        |wasm, ctx| {
            access::foreground(dir).for_source(source_id)?.book_list(
                wasm,
                listing_id,
                page,
                Vec::new(),
                ctx,
            )
        },
    )
    .map(map_book_page)
}

pub fn source_search(
    dir: &str,
    source_id: &str,
    query: &str,
    page: u32,
) -> Result<WasmBookPage, String> {
    with_source(
        dir,
        source_id,
        "source_search",
        || true,
        |wasm, ctx| {
            access::foreground(dir).for_source(source_id)?.search(
                wasm,
                query,
                page,
                Vec::new(),
                ctx,
            )
        },
    )
    .map(map_book_page)
}

pub fn source_book_details(
    dir: &str,
    source_id: &str,
    book_key: &str,
) -> Result<WasmBookDetails, String> {
    with_source(
        dir,
        source_id,
        "source_book_details",
        || true,
        |wasm, ctx| {
            access::foreground(dir)
                .for_source(source_id)?
                .book_details(wasm, book_key, ctx)
        },
    )
    .map(Into::into)
}

pub fn source_chapters(
    dir: &str,
    source_id: &str,
    book_key: &str,
    page: Option<u32>,
) -> Result<WasmChapterPage, String> {
    let result = with_source(
        dir,
        source_id,
        "source_chapters",
        || true,
        |wasm, ctx| {
            access::foreground(dir)
                .for_source(source_id)?
                .chapters(wasm, book_key, page, ctx)
        },
    )?;
    Ok(WasmChapterPage {
        chapters: result
            .chapters
            .into_iter()
            .map(|c| WasmChapterItem {
                key: c.key,
                title: c.title,
                number: c.number,
                date_upload: c.date_upload,
            })
            .collect(),
        has_next_page: result.has_next_page,
    })
}

pub fn source_chapter_content(
    dir: &str,
    source_id: &str,
    chapter_key: &str,
) -> Result<Vec<WasmChapterPageContent>, String> {
    source_chapter_content_checked(
        &access::foreground(dir),
        dir,
        source_id,
        chapter_key,
        None,
        || true,
    )
}

pub(super) fn source_chapter_content_checked(
    runtime: &WasmSourceHost,
    dir: &str,
    source_id: &str,
    chapter_key: &str,
    cancellation: Option<Arc<std::sync::atomic::AtomicBool>>,
    valid: impl Fn() -> bool,
) -> Result<Vec<WasmChapterPageContent>, String> {
    with_source(
        dir,
        source_id,
        "source_chapter_content",
        valid,
        |wasm, ctx| {
            if let Some(token) = cancellation {
                ctx.cancelled = token;
            }
            runtime
                .for_source(source_id)?
                .chapter_content(wasm, chapter_key, ctx)
        },
    )
    .map(chapter_pages)
}

pub(super) fn chapter_pages(pages: Vec<ChapterPageContent>) -> Vec<WasmChapterPageContent> {
    pages
        .into_iter()
        .map(|p| match p {
            ChapterPageContent::Text { text } => WasmChapterPageContent {
                kind: "text".into(),
                text: Some(text),
                html: None,
                url: None,
                alt: None,
            },
            ChapterPageContent::Html { html } => WasmChapterPageContent {
                kind: "html".into(),
                text: None,
                html: Some(html),
                url: None,
                alt: None,
            },
            ChapterPageContent::ImageUrl { url, alt } => WasmChapterPageContent {
                kind: "image_url".into(),
                text: None,
                html: None,
                url: Some(url),
                alt,
            },
        })
        .collect()
}

pub fn source_fetch_cover(dir: &str, source_id: &str, url: &str) -> Result<Vec<u8>, String> {
    cover_preview::fetch(dir, source_id, url)
}

pub fn source_cover_preview(
    db: &str,
    dir: &str,
    source_id: &str,
    expected_sha256: &str,
    url: &str,
) -> Result<Option<Vec<u8>>, String> {
    cover_preview::preview(db, dir, source_id, expected_sha256, url)
}

pub fn source_get_settings(dir: &str, source_id: &str) -> Result<Vec<WasmSettingEntry>, String> {
    let _guard = source_guard();
    let map = preferences::legacy(&SourceInstaller::new(dir), source_id)?;
    Ok(map
        .into_iter()
        .filter(|(key, _)| !omnira_source_host::preferences::reserved(key))
        .map(|(key, value)| WasmSettingEntry { key, value })
        .collect())
}

pub fn source_set_setting(
    dir: &str,
    source_id: &str,
    key: String,
    value: String,
) -> Result<(), String> {
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    if key.is_empty()
        || key.len() > 128
        || value.len() > 4096
        || omnira_source_host::preferences::reserved(&key)
    {
        return Err("source.preference.invalid".into());
    }
    let mut map = preferences::legacy(&installer, source_id)?;
    if map.len() >= 128 && !map.contains_key(&key) {
        return Err("source.limit".into());
    }
    map.insert(key, value);
    installer.save_settings(source_id, &map)?;
    access::revoke(dir, Some(source_id));
    cover_preview::invalidate(dir, source_id);
    Ok(())
}

pub fn source_user_agent_config(
    dir: &str,
    source_id: Option<&str>,
) -> Result<WasmUserAgentConfig, String> {
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    let store = installer.load_user_agents();
    let source_ua = source_id.and_then(|id| store.sources.get(id).cloned());
    let effective = source_ua
        .clone()
        .or_else(|| store.global.clone())
        .unwrap_or_else(|| omnira_source_host::http::DEFAULT_USER_AGENT.to_owned());
    Ok(WasmUserAgentConfig {
        default_user_agent: omnira_source_host::http::DEFAULT_USER_AGENT.to_owned(),
        global_user_agent: store.global,
        source_user_agent: source_ua,
        effective_user_agent: effective,
    })
}

pub fn source_set_user_agent(
    dir: &str,
    source_id: Option<&str>,
    user_agent: Option<&str>,
) -> Result<WasmUserAgentConfig, String> {
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    let store = installer.set_user_agent(source_id, user_agent)?;
    access::revoke(dir, source_id);
    if let Some(id) = source_id {
        cover_preview::invalidate(dir, id);
    }
    let source_ua = source_id.and_then(|id| store.sources.get(id).cloned());
    let effective = source_ua
        .clone()
        .or_else(|| store.global.clone())
        .unwrap_or_else(|| omnira_source_host::http::DEFAULT_USER_AGENT.to_owned());
    Ok(WasmUserAgentConfig {
        default_user_agent: omnira_source_host::http::DEFAULT_USER_AGENT.to_owned(),
        global_user_agent: store.global,
        source_user_agent: source_ua,
        effective_user_agent: effective,
    })
}

pub fn source_cached_book(
    dir: &str,
    source_id: &str,
    expected_sha256: &str,
    book_url: &str,
) -> Result<Option<WasmCachedBook>, String> {
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    Ok(installer
        .load_cached_book(source_id, expected_sha256, book_url)
        .map(|entry| WasmCachedBook {
            book_url: entry.book_url,
            title: entry.title,
            author: entry.author,
            summary: entry.summary,
            cover_url: entry.cover_url,
            genres: entry.genres,
            publication_status: entry.publication_status,
            chapters: entry
                .chapters
                .into_iter()
                .map(|c| WasmCachedChapter {
                    url: c.url,
                    title: c.title,
                })
                .collect(),
        }))
}

pub fn source_store_cached_book(
    dir: &str,
    source_id: &str,
    expected_sha256: &str,
    book: WasmCachedBook,
) -> Result<(), String> {
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    installer.store_cached_book(
        source_id,
        expected_sha256,
        omnira_source_host::repository::CachedBookEntry {
            book_url: book.book_url,
            title: book.title,
            author: book.author,
            summary: book.summary,
            cover_url: book.cover_url,
            genres: book.genres,
            publication_status: book.publication_status,
            chapters: book
                .chapters
                .into_iter()
                .map(|c| omnira_source_host::repository::CachedChapterEntry {
                    url: c.url,
                    title: c.title,
                })
                .collect(),
            stored_at_unix: 0,
        },
    )
}

pub fn source_invalidate_cached_book(
    dir: &str,
    source_id: &str,
    book_url: &str,
) -> Result<(), String> {
    let _guard = source_write_guard();
    SourceInstaller::new(dir).invalidate_cached_book(source_id, book_url)
}

pub fn source_book_cache_stats(dir: &str, clear: bool) -> Result<WasmBookCacheStats, String> {
    let (book_count, total_bytes) = if clear {
        let _guard = source_write_guard();
        SourceInstaller::new(dir).book_cache_stats(true)
    } else {
        let _guard = source_guard();
        SourceInstaller::new(dir).book_cache_stats(false)
    };
    Ok(WasmBookCacheStats {
        book_count,
        total_bytes: total_bytes.min(u32::MAX as u64) as u32,
    })
}

pub fn source_cover_cache_stats(dir: &str, clear: bool) -> Result<WasmCoverCacheStats, String> {
    let (file_count, total_bytes) = cover_preview::cover_cache_stats(dir, clear)?;
    Ok(WasmCoverCacheStats {
        file_count,
        total_bytes,
    })
}

pub fn clear_session(dir: &str, source_id: &str, expected_sha256: &str) -> Result<(), String> {
    let _guard = source_write_guard();
    let result = SourceInstaller::new(dir).clear_session(source_id, expected_sha256);
    if result.is_ok() || result.as_ref().err().map(String::as_str) == Some("catalog.storage") {
        source_changed(dir, source_id);
    }
    result
}

pub fn source_merge_cookies(
    dir: &str,
    source_id: &str,
    cookies: Vec<WasmCookie>,
) -> Result<(), String> {
    let _guard = source_write_guard();
    let installer = SourceInstaller::new(dir);
    browser::require_legacy_merge(&installer, source_id)?;
    let mut jar = installer.load_cookies(source_id);
    for c in cookies {
        jar.insert(StoredCookie::from(c));
    }
    installer.save_cookies(source_id, &jar)?;
    cover_preview::invalidate(dir, source_id);
    Ok(())
}

#[test]
fn a_setting_changed_during_guest_execution_survives_the_late_result() {
    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().to_str().expect("fixture path");
    let module = std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    ))
    .expect("compiled fixture");
    let installed = install_from_bytes(
        dir,
        &module,
        vec!["https://fixture.example.test".into()],
        vec![],
    )
    .expect("install fixture");
    let id = &installed.id;
    let result = with_source(
        dir,
        id,
        "source_listings",
        || true,
        |wasm, ctx| {
            let listings = host().listings(wasm, ctx)?;
            ctx.settings.insert("language".into(), "stale".into());
            source_set_setting(dir, id, "language".into(), "current".into())?;
            Ok(listings.len())
        },
    );
    assert_eq!(result.expect_err("settings changed"), "catalog.stale");
    assert_eq!(
        SourceInstaller::new(dir).load_settings(id)["language"],
        "current"
    );
}

#[test]
fn compiled_offline_listings_share_only_the_callers_trace_id() {
    use crate::data::telemetry::{self, Level, Trace};

    let root = tempfile::tempdir().expect("profile");
    let dir = root.path().join("wasm_sources");
    let dir = dir.to_str().expect("fixture path");
    let module = std::fs::read(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(
        "source_examples/fixture_novel/target/wasm32-unknown-unknown/release/fixture_novel.wasm",
    ))
    .expect("compiled fixture");
    let installed = install_from_bytes(dir, &module, vec!["https://8.8.8.8:8443".into()], vec![])
        .expect("install fixture");
    telemetry::configure(root.path(), Level::Timings).expect("timings");
    let parent = Trace::start(root.path(), None, Layer::Bridge, "source_listings").expect("trace");
    for context in [Some(&parent), None] {
        let listings = trace_scope::during(context, || source_listings(dir, &installed.id))
            .expect("offline listings");
        assert_eq!(listings.len(), 2);
    }
    let rows = telemetry::events(root.path(), None).expect("events");
    let sources = rows
        .iter()
        .filter(|row| row.layer == Layer::Source)
        .collect::<Vec<_>>();
    assert_eq!(sources.len(), 1);
    assert_eq!(sources[0].id, parent.id());
    assert_eq!(sources[0].operation, "source");
    assert!(sources[0].success);
    assert!(
        !serde_json::to_string(&rows)
            .expect("safe rows")
            .contains(&installed.id)
    );
}
