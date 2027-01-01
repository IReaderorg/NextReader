use crate::data::{local, sqlite::SqliteLibrary};
use crate::domain::app_updates::{AppUpdateCacheStats, AppUpdateProgress, ReleaseCheck};
use crate::domain::{
    BookSummary, Chapter, ImportedBookDetails, LibraryRepository, PositionUpdate, ReaderPosition,
    import_book, save_position,
};

pub fn create_lock_verifier(secret: String) -> Result<String, String> {
    crate::data::lock::create(secret)
}

pub fn verify_lock_secret(secret: String, verifier: String) -> Result<bool, String> {
    crate::data::lock::verify(secret, &verifier)
}

pub fn import_file(db: String, path: String) -> Result<BookSummary, String> {
    let book = local::load_import(std::path::Path::new(&path))?;
    local::save_import(&db, book)
}

/// Android's system picker supplies a bounded private copy. Its display name
/// is used for the title and format only, never for opening a file.
pub fn import_named_file(db: String, path: String, name: String) -> Result<BookSummary, String> {
    if name.is_empty()
        || name.len() > 2048
        || name.contains(['/', '\\'])
        || name.chars().any(char::is_control)
    {
        return Err("import.invalid".into());
    }
    let book = local::load_named_import(std::path::Path::new(&path), std::path::Path::new(&name))?;
    local::save_import(&db, book)
}

/// Read local publication metadata separately from shelf and chapter lists.
pub fn imported_book_details(
    db: String,
    book_id: u32,
) -> Result<Option<ImportedBookDetails>, String> {
    local::imported_book_details(&db, book_id)
}

pub fn check_app_update(current_version: String, approved: bool) -> Result<ReleaseCheck, String> {
    crate::data::app_updates::check(&current_version, approved)
}

/// Native-only, reviewed release. The engine selects the exact package and
/// checks its signed digest before making it available to the install step.
pub fn app_update_download(
    operation_id: String,
    cache_dir: String,
    current_version: String,
    version: String,
    approved: bool,
) -> Result<(), String> {
    crate::data::app_updates::package::download(
        &operation_id,
        &cache_dir,
        &current_version,
        &version,
        approved,
    )
}

/// A separate user action. Android receives a private cache basename for its
/// system installer. Windows creates a new portable folder and returns it.
pub fn app_update_install(
    operation_id: String,
    version: String,
    destination: String,
    approved: bool,
) -> Result<String, String> {
    crate::data::app_updates::package::install(&operation_id, &version, &destination, approved)
}

pub fn app_update_progress(operation_id: String) -> Option<AppUpdateProgress> {
    crate::data::app_updates::package::progress(&operation_id)
}

pub fn app_update_cache_stats(
    cache_dir: String,
    clear: bool,
) -> Result<AppUpdateCacheStats, String> {
    crate::data::app_updates::package::cache_stats(&cache_dir, clear)
}

pub fn app_update_prune_cache(cache_dir: String, current_version: String) -> Result<u32, String> {
    crate::data::app_updates::package::prune_cache(&cache_dir, &current_version)
}

pub fn app_update_discard(operation_id: String) -> Result<(), String> {
    crate::data::app_updates::package::discard(&operation_id)
}

use crate::data::cloud_sync::peer;
use crate::domain::peer_sync::{PeerOffer, PeerPreview, PeerReceiveProgress};

pub fn peer_addresses(
    db: String,
    address: Option<String>,
    save: bool,
) -> Result<Vec<String>, String> {
    peer::addresses(&db, address, save)
}

pub fn peer_discover(db: String, approved: bool) -> Result<Vec<String>, String> {
    peer::discover(&db, approved)
}

pub fn peer_start(db: String, approved: bool) -> Result<PeerOffer, String> {
    peer::start(&db, approved)
}

pub fn peer_status(db: String, id: String, stop: bool) -> Result<bool, String> {
    peer::status(&db, &id, stop)
}

pub fn peer_receive(
    db: String,
    address: String,
    code: String,
    approved: bool,
) -> Result<PeerPreview, String> {
    peer::receive(&db, &address, code, approved)
}

/// Native-only. A stopped receive never authorizes applying positions.
pub fn peer_receive_request(
    db: String,
    address: String,
    code: String,
    approved: bool,
    operation_id: String,
) -> Result<Option<PeerPreview>, String> {
    peer::receive_request(&db, &address, code, approved, &operation_id)
}

pub fn peer_receive_progress(
    db: String,
    operation_id: String,
    cancel: bool,
) -> Result<Option<PeerReceiveProgress>, String> {
    peer::receive_progress(&db, &operation_id, cancel)
}

pub fn peer_finish(db: String, id: String, selected: Vec<String>) -> Result<(), String> {
    peer::finish(&db, &id, selected)
}

pub fn webdav_target(folder: String) -> Result<String, String> {
    crate::data::webdav::target(&folder)
}

pub fn webdav_source(url: String) -> Result<String, String> {
    crate::data::webdav::source(&url)
}

pub fn webdav_upload(
    db: String,
    url: String,
    username: String,
    password: String,
    approved: bool,
) -> Result<(), String> {
    crate::data::webdav::upload(&db, &url, &username, password, approved)
}

pub fn webdav_preview(
    db: String,
    url: String,
    username: String,
    password: String,
    approved: bool,
) -> Result<crate::data::restore::RestorePreview, String> {
    crate::data::webdav::preview(&db, &url, &username, password, approved)
}

pub fn webdav_finish(db: String, preview_id: String, apply: bool) -> Result<(), String> {
    crate::data::webdav::finish(&db, &preview_id, apply)
}

pub fn opds_saved(db: String) -> Result<crate::domain::OpdsSaved, String> {
    crate::data::opds::saved(&db)
}

pub fn opds_change_saved(
    db: String,
    url: String,
    remove: bool,
    revision: String,
) -> Result<crate::domain::OpdsSaved, String> {
    crate::data::opds::change_saved(&db, url, remove, revision)
}

pub fn browse_opds(url: String) -> Result<crate::domain::OpdsPage, String> {
    crate::data::opds::browse(&url)
}

/// Browsing and acquisition are separate, explicitly initiated requests.
/// Neither operation becomes a background subscription to the catalog.
pub fn browse_opds_request(
    db: String,
    url: String,
    operation_id: String,
) -> Result<Option<crate::domain::OpdsPage>, String> {
    crate::data::opds::browse_request(&db, &url, &operation_id)
}

pub fn import_opds_request(
    db: String,
    url: String,
    format: String,
    title: String,
    operation_id: String,
) -> Result<Option<BookSummary>, String> {
    let Some(book) =
        crate::data::opds::download_request(&db, &url, &format, &title, &operation_id)?
    else {
        return Ok(None);
    };
    // The local insert is the commit boundary. A late cancellation must still
    // return this book to the caller rather than suggesting another import.
    local::save_import(&db, book).map(Some)
}

pub fn cancel_opds(db: String, operation_id: String) -> Result<(), String> {
    crate::data::opds::cancel(&db, &operation_id)
}

pub fn import_opds(
    db: String,
    url: String,
    format: String,
    title: String,
) -> Result<BookSummary, String> {
    let book = crate::data::opds::download(&url, &format, &title)?;
    local::save_import(&db, book)
}

pub fn list_books(db: String) -> Result<Vec<BookSummary>, String> {
    measured_query(&db, "list_books", || SqliteLibrary::open(&db)?.list())
}

fn measured_query<T>(
    db: &str,
    operation: &str,
    query: impl FnOnce() -> Result<T, String>,
) -> Result<T, String> {
    crate::data::trace_scope::measure(
        db,
        crate::data::telemetry::Layer::Database,
        operation,
        query,
    )
}

/// Release cached handles after all work using a library has finished.
/// Active operations keep their connections and the library can be reopened.
pub fn release_idle_library(db: String) {
    crate::data::cloud_sync::peer::close(&db);
    crate::data::cloud_sync::personal::cancel(&db);
    crate::data::downloads::release(&db);
    crate::data::sqlite::evict_path(&db);
}

pub fn read_chapter(db: String, id: u32, index: u32) -> Result<Chapter, String> {
    measured_query(&db, "read_chapter", || {
        SqliteLibrary::open(&db)?.chapter(id, index)
    })
}

pub fn reader_position(db: String, id: u32) -> Result<ReaderPosition, String> {
    crate::data::reading::position::load(&db, id)
}

pub fn set_position_checked(
    db: String,
    id: u32,
    index: u32,
    progress: f64,
    expected_revision: String,
) -> Result<PositionUpdate, String> {
    measured_query(&db, "set_position_checked", || {
        crate::data::reading::position::save(&db, id, index, progress, &expected_revision)
    })
}

pub fn set_position(db: String, id: u32, index: u32, progress: f64) -> Result<(), String> {
    measured_query(&db, "set_position", || {
        save_position(&SqliteLibrary::open(&db)?, id, index, progress)
    })
}

use crate::domain::health::ChapterHealthPage;
use crate::domain::{
    ChapterInfo, EpubExportReview, EpubOptions, EpubSelection, EpubTypography, Manuscript,
};

pub fn save_book(
    db: String,
    title: String,
    author: String,
    chapters: Vec<Chapter>,
) -> Result<BookSummary, String> {
    import_book(
        &mut SqliteLibrary::open(&db)?,
        Manuscript {
            title,
            author,
            chapters,
            cover: None,
        },
    )
}

pub fn contents(db: String, id: u32) -> Result<Vec<ChapterInfo>, String> {
    measured_query(&db, "contents", || SqliteLibrary::open(&db)?.contents(id))
}

/// One exact catalog row, including availability and both publication dates.
/// Reader actions should not have to re-open the whole book to check it.
pub fn chapter_heading_at(db: String, id: u32, index: u32) -> Result<Option<ChapterInfo>, String> {
    measured_query(&db, "contents", || {
        SqliteLibrary::open(&db)?.heading_at(id, index)
    })
}

/// Inspect one bounded page of available chapters without copying their text
/// to either the native caller or the HTTP response.
pub fn chapter_health(db: String, id: u32, start: u32) -> Result<ChapterHealthPage, String> {
    crate::data::health::scan(&db, id, start)
}

pub fn set_favorite(db: String, id: u32, value: bool) -> Result<(), String> {
    SqliteLibrary::open(&db)?.set_favorite(id, value)
}

pub fn bookmark(db: String, id: u32, index: u32, value: bool) -> Result<(), String> {
    SqliteLibrary::open(&db)?.bookmark(id, index, value)
}

pub fn cover_thumbnail(bytes: Vec<u8>) -> Result<Vec<u8>, String> {
    crate::data::cover::thumbnail(&bytes)
}

pub fn cover(db: String, id: u32) -> Result<Option<Vec<u8>>, String> {
    SqliteLibrary::open(&db)?.cover(id)
}

/// Shelf-only artwork. Full-size consumers continue to use cover.
pub fn shelf_cover(db: String, id: u32, max_width: u32) -> Result<Option<Vec<u8>>, String> {
    let original = cover(db, id)?;
    Ok(original.map(|bytes| crate::data::cover::shelf_preview(bytes, max_width)))
}

/// Snapshot the selected book and dependent reader data before confirmation.
pub fn review_book_removal(db: String, id: u32) -> Result<String, String> {
    SqliteLibrary::open(&db)?.review_removal(id)
}

pub fn remove_reviewed_book(db: String, id: u32, review: String) -> Result<(), String> {
    SqliteLibrary::open(&db)?.remove_reviewed(id, &review)
}

pub fn remove_book(db: String, id: u32) -> Result<(), String> {
    SqliteLibrary::open(&db)?.remove(id)
}

pub fn export_book(db: String, id: u32) -> Result<Vec<u8>, String> {
    export_book_with_options(db, id, EpubOptions::default())
}

pub fn export_book_with_options(
    db: String,
    id: u32,
    options: EpubOptions,
) -> Result<Vec<u8>, String> {
    let book = measured_query(&db, "export_book", || local::epub_for_export(&db, id))?;
    book.write_to(options, std::io::Cursor::new(Vec::new()))
        .map(std::io::Cursor::into_inner)
}

pub fn preview_selected_epub(
    db: String,
    id: u32,
    selection: EpubSelection,
) -> Result<EpubExportReview, String> {
    measured_query(&db, "export_book", || {
        local::preview_selected_epub(&db, id, &selection)
    })
}

pub fn export_selected_epub(
    db: String,
    id: u32,
    selection: EpubSelection,
    revision: String,
    options: EpubOptions,
) -> Result<Vec<u8>, String> {
    let (book, review) = measured_query(&db, "export_book", || {
        local::selected_epub(&db, id, &selection, &revision)
    })?;
    book.write_with_language(
        options,
        review.language.as_deref(),
        std::io::Cursor::new(Vec::new()),
    )
    .map(std::io::Cursor::into_inner)
}

/// A separate operation makes older hosts refuse optional formatting instead
/// of silently dropping it. Whole-book export is always an explicit request.
pub fn export_styled_epub(
    db: String,
    id: u32,
    options: EpubOptions,
    typography: EpubTypography,
    whole_book: bool,
    selection: Option<EpubSelection>,
    revision: Option<String>,
) -> Result<Vec<u8>, String> {
    typography.validate()?;
    if options.relaxed_spacing {
        return Err("export.typography".into());
    }
    let (book, language) = measured_query(&db, "export_book", || {
        match (whole_book, selection.as_ref(), revision.as_deref()) {
            (true, None, None) => local::epub_for_export(&db, id).map(|book| (book, None)),
            (false, Some(rows), Some(stamp)) => {
                let (book, review) = local::selected_epub(&db, id, rows, stamp)?;
                Ok((book, review.language))
            }
            _ => Err("export.selection".into()),
        }
    })?;
    book.write_styled(
        options,
        language.as_deref(),
        Some(&typography),
        std::io::Cursor::new(Vec::new()),
    )
    .map(std::io::Cursor::into_inner)
}

use crate::domain::{Category, CollectionRepository, create_collection};

pub fn create_category(db: String, name: String, book_id: Option<u32>) -> Result<u32, String> {
    create_collection(&mut SqliteLibrary::open(&db)?, &name, book_id)
}
pub fn categories_for_book(db: String, id: u32) -> Result<Vec<u32>, String> {
    SqliteLibrary::open(&db)?.categories_for_book(id)
}

pub fn categories(db: String) -> Result<Vec<Category>, String> {
    SqliteLibrary::open(&db)?.categories()
}

pub fn category_books(db: String, category: u32) -> Result<Vec<u32>, String> {
    SqliteLibrary::open(&db)?.category_books(category)
}

pub fn set_membership(db: String, category: u32, id: u32, value: bool) -> Result<(), String> {
    SqliteLibrary::open(&db)?.set_membership(category, id, value)
}

pub fn delete_category(db: String, category: u32) -> Result<(), String> {
    SqliteLibrary::open(&db)?.delete(category)
}

use crate::data::restore::{
    self, LegacyRecoveryOptions, LegacyRecoveryReview, PreparedRestore, RestorePreview,
    RestoreReport,
};
pub fn restore_backup(db: String, path: String, apply: bool) -> Result<RestoreReport, String> {
    if restore::legacy_path(std::path::Path::new(&path)) {
        restore::restore(&db, &path, apply)
    } else {
        crate::data::backup::restore(&db, &path, apply)
    }
}

/// Return the counts and the opaque change detector from a single read snapshot.
pub fn restore_backup_preview(db: String, path: String) -> Result<RestorePreview, String> {
    PreparedRestore::path(std::path::Path::new(&path))
        .and_then(|input| input.preview(&db))
        .map_err(restore::checked_error)
}

/// Caller approval is separate from preview freshness.
pub fn restore_backup_checked(
    db: String,
    path: String,
    preview_id: String,
) -> Result<RestoreReport, String> {
    restore::validate_preview_id(&preview_id)?;
    PreparedRestore::path(std::path::Path::new(&path))
        .and_then(|input| input.confirm(&db, &preview_id))
        .and_then(|approved| approved.apply())
        .map_err(restore::checked_error)
}

/// Native picker only. Browsers stream a document instead of supplying a path.
pub fn restore_backup_job(
    db: String,
    path: String,
    operation_id: String,
    preview_id: Option<String>,
) -> Result<RestorePreview, String> {
    let path = std::path::Path::new(&path);
    if !restore::legacy_path(path) {
        return Err("restore.invalid".into());
    }
    restore::job::run(&db, &operation_id, || {
        if let Some(id) = preview_id {
            restore::validate_preview_id(&id)?;
            let report = PreparedRestore::path(path)?.confirm(&db, &id)?.apply()?;
            Ok(RestorePreview {
                report,
                preview_id: id,
            })
        } else {
            PreparedRestore::path(path)?.preview(&db)
        }
    })
    .map_err(restore::checked_error)
}

/// Poll or cancel only the active legacy file restore for this profile.
pub fn restore_backup_status(
    db: String,
    operation_id: String,
    cancel: bool,
) -> Result<u32, String> {
    restore::job::status(&db, &operation_id, cancel)
}

/// Review only missing text in the original, unmigrated IReader records.
pub fn recover_legacy_preview(db: String, path: String) -> Result<LegacyRecoveryReview, String> {
    let path = std::path::Path::new(&path);
    if !restore::legacy_path(path) {
        return Err("restore.invalid".into());
    }
    PreparedRestore::path(path)
        .and_then(|input| input.preview_missing(&db))
        .map_err(restore::checked_error)
}

/// Choices belong to the exact selected archive and current eligible records.
pub fn recover_legacy_options(db: String, path: String) -> Result<LegacyRecoveryOptions, String> {
    let path = std::path::Path::new(&path);
    if !restore::legacy_path(path) {
        return Err("restore.invalid".into());
    }
    PreparedRestore::path(path)
        .and_then(|input| input.missing_options(&db))
        .map_err(restore::checked_error)
}

/// Only selected book slots can be recovered with a choices preview.
pub fn recover_legacy_selected(
    db: String,
    path: String,
    preview_id: String,
    slots: Vec<u32>,
) -> Result<LegacyRecoveryReview, String> {
    restore::validate_preview_id(&preview_id)?;
    let path = std::path::Path::new(&path);
    if !restore::legacy_path(path) || slots.is_empty() || slots.len() > 10_000 {
        return Err("restore.invalid".into());
    }
    PreparedRestore::path(path)
        .and_then(|input| input.confirm_missing_selected(&db, &preview_id, slots))
        .and_then(|approved| approved.apply())
        .map_err(restore::checked_error)
}

/// An ordinary restore decision cannot approve recovery of existing chapters.
pub fn recover_legacy_checked(
    db: String,
    path: String,
    preview_id: String,
) -> Result<LegacyRecoveryReview, String> {
    restore::validate_preview_id(&preview_id)?;
    let path = std::path::Path::new(&path);
    if !restore::legacy_path(path) {
        return Err("restore.invalid".into());
    }
    PreparedRestore::path(path)
        .and_then(|input| input.confirm_missing(&db, &preview_id))
        .and_then(|approved| approved.apply())
        .map_err(restore::checked_error)
}

fn portable_recovery(path: &str) -> Result<PreparedRestore, String> {
    let path = std::path::Path::new(path);
    if restore::legacy_path(path) {
        return Err("restore.invalid".into());
    }
    PreparedRestore::path(path)
}

fn selected_portable_recovery(
    path: &str,
    preview_id: &str,
    slots: &[u32],
) -> Result<PreparedRestore, String> {
    restore::validate_preview_id(preview_id)?;
    if slots.is_empty() || slots.len() > 10_000 {
        return Err("restore.invalid".into());
    }
    portable_recovery(path)
}

/// A portable recovery must always start with explicit book choices. Normal
/// restore and the legacy all-books operation use separate approval domains.
pub fn recover_portable_options(db: String, path: String) -> Result<LegacyRecoveryOptions, String> {
    portable_recovery(&path)
        .and_then(|input| input.portable_missing_options(&db))
        .map_err(restore::checked_error)
}

pub fn recover_portable_selected(
    db: String,
    path: String,
    preview_id: String,
    slots: Vec<u32>,
) -> Result<LegacyRecoveryReview, String> {
    selected_portable_recovery(&path, &preview_id, &slots)
        .and_then(|input| input.confirm_portable_missing_selected(&db, &preview_id, slots))
        .and_then(|approved| approved.apply())
        .map_err(restore::checked_error)
}

/// Complete illustrated chapters only. A text recovery cannot authorize this.
pub fn recover_portable_illustrated_options(
    db: String,
    path: String,
) -> Result<LegacyRecoveryOptions, String> {
    portable_recovery(&path)
        .and_then(|input| input.portable_illustrated_options(&db))
        .map_err(restore::checked_error)
}

pub fn recover_portable_illustrated_selected(
    db: String,
    path: String,
    preview_id: String,
    slots: Vec<u32>,
) -> Result<LegacyRecoveryReview, String> {
    selected_portable_recovery(&path, &preview_id, &slots)
        .and_then(|input| input.confirm_portable_illustrated_selected(&db, &preview_id, slots))
        .and_then(|approved| approved.apply())
        .map_err(restore::checked_error)
}

pub fn backup_library(db: String) -> Result<Vec<u8>, String> {
    crate::data::backup::export(&db)
}

#[allow(clippy::too_many_arguments)]
pub fn backup_library_custom(
    db: String,
    covers: bool,
    annotations: bool,
    translations: bool,
    reviews: bool,
    quotes: bool,
    reading_rules: bool,
    statistics: bool,
    categories: bool,
    downloads: bool,
    cloud: bool,
) -> Result<Vec<u8>, String> {
    crate::data::backup::export_custom(
        &db,
        crate::data::backup::BackupSelection {
            covers,
            annotations,
            translations,
            reviews,
            quotes,
            reading_rules,
            statistics,
            categories,
            downloads,
            cloud,
        },
    )
}

/// Save directly into a selected desktop directory or prepare one private
/// cache file for Android's document provider. Only a staging basename can
/// cross the native bridge. The HTTP adapter owns its entire destination.
pub fn backup_library_to_folder(
    db: String,
    directory: String,
    name: String,
    stage_for_android: bool,
) -> Result<Option<String>, String> {
    crate::data::backup::export_to_folder(&db, &directory, &name, stage_for_android)
}

use crate::domain::activity::{
    Activity, ActivityClearPreview, ActivityQuery, ActivityRepository, ActivityWindow,
    HistorySelection, ReviewedUpdate, query_activity, recent_chapters, remove_history_chapter,
};
pub fn library_activity(
    db: String,
    history: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<Activity>, String> {
    recent_chapters(&mut SqliteLibrary::open(&db)?, history, offset, limit)
}
pub fn library_activity_query(db: String, query: ActivityQuery) -> Result<Vec<Activity>, String> {
    query_activity(&mut SqliteLibrary::open(&db)?, &query)
}
pub fn library_activity_window(db: String, query: ActivityQuery) -> Result<ActivityWindow, String> {
    measured_query(&db, "library_activity_window", || {
        SqliteLibrary::activity_window(&db, query)
    })
}
pub fn preview_activity_clear(db: String, history: bool) -> Result<ActivityClearPreview, String> {
    SqliteLibrary::open(&db)?.preview_activity_clear(history)
}

pub fn clear_activity_reviewed(db: String, preview: ActivityClearPreview) -> Result<(), String> {
    SqliteLibrary::open(&db)?.clear_activity_reviewed(&preview)
}

pub fn change_reviewed_updates(
    db: String,
    entries: Vec<ReviewedUpdate>,
    read: Option<bool>,
    bookmarked: Option<bool>,
) -> Result<(), String> {
    SqliteLibrary::open(&db)?.change_reviewed_updates(&entries, read, bookmarked)
}

/// Hide only the selected additions from the local Updates feed.
pub fn dismiss_reviewed_updates(db: String, entries: Vec<ReviewedUpdate>) -> Result<(), String> {
    SqliteLibrary::open(&db)?.dismiss_reviewed_updates(&entries)
}

pub fn remove_history_selected(
    db: String,
    entries: Vec<HistorySelection>,
    by_book: bool,
) -> Result<(), String> {
    SqliteLibrary::open(&db)?.remove_history_selected(&entries, by_book)
}

pub fn clear_history(db: String, id: Option<u32>) -> Result<(), String> {
    SqliteLibrary::open(&db)?.clear_history(id)
}
pub fn remove_history_entry(db: String, id: u32, index: u32) -> Result<(), String> {
    remove_history_chapter(&mut SqliteLibrary::open(&db)?, id, index)
}
pub fn clear_updates(db: String) -> Result<(), String> {
    SqliteLibrary::open(&db)?.clear_updates()
}
pub fn mark_as_read(db: String, id: u32, index: u32, value: bool) -> Result<(), String> {
    SqliteLibrary::open(&db)?.mark_as_read(id, index, value)
}

use crate::domain::linked::{self, LinkedDetails, LinkedRepository};

pub fn add_source_book(db: String, details: LinkedDetails) -> Result<Option<BookSummary>, String> {
    linked::add_book(&mut crate::data::linked::open(&db)?, details)
}

pub fn link_source_book(db: String, details: LinkedDetails) -> Result<BookSummary, String> {
    linked::link_book(&mut crate::data::linked::open(&db)?, details)
}

pub fn linked_book(db: String, id: u32) -> Result<Option<LinkedDetails>, String> {
    crate::data::linked::open(&db)?.linked_details(id)
}

pub fn linked_ids(db: String) -> Result<Vec<u32>, String> {
    crate::data::linked::open(&db)?.linked_ids()
}

pub fn store_download(db: String, id: u32, url: String, text: String) -> Result<(), String> {
    linked::save_download(&mut crate::data::linked::open(&db)?, id, &url, &text)
}

pub fn evict_download(db: String, id: u32, url: String) -> Result<(), String> {
    linked::evict_download(&mut crate::data::linked::open(&db)?, id, &url)
}

use crate::domain::annotations::{
    self, AnnotationDraft, ChapterCatalog, ChapterCatalogWindow, ChapterFlagChange, ChapterMatch,
    ChapterMatchQuery, ReaderAnnotation, ReaderBookmark, ReaderHighlight, SearchPage,
};

pub fn create_annotation(db: String, draft: AnnotationDraft) -> Result<ReaderAnnotation, String> {
    annotations::create_annotation(&mut crate::data::annotations::open(&db)?, draft)
}
pub fn edit_annotation(
    db: String,
    id: u32,
    revision: u32,
    note: String,
    color: u32,
) -> Result<ReaderAnnotation, String> {
    annotations::edit_annotation(
        &mut crate::data::annotations::open(&db)?,
        id,
        revision,
        &note,
        color,
    )
}
pub fn delete_annotation(db: String, id: u32, revision: u32) -> Result<(), String> {
    annotations::delete_annotation(&mut crate::data::annotations::open(&db)?, id, revision)
}

/// Private export for local storage. Never enters a sync, sharing or provider path.
#[allow(clippy::too_many_arguments)]
pub fn export_notebook(
    db: String,
    book_id: u32,
    query: String,
    index: Option<u32>,
    color: Option<u32>,
    notes_only: bool,
    bookmarks: bool,
    markdown: bool,
) -> Result<Vec<u8>, String> {
    crate::data::annotations::export_notebook(
        &db, book_id, &query, index, color, notes_only, bookmarks, markdown,
    )
}

/// Display-only marks. Only the notebook editor needs private note bodies.
pub fn chapter_highlights(
    db: String,
    book_id: u32,
    index: u32,
    offset: u32,
    limit: u32,
) -> Result<Vec<ReaderHighlight>, String> {
    crate::data::annotations::chapter_highlights(&db, book_id, index, offset, limit)
}

pub fn list_annotations(
    db: String,
    book_id: u32,
    index: Option<u32>,
    offset: u32,
    limit: u32,
) -> Result<Vec<ReaderAnnotation>, String> {
    annotations::list_annotations(
        &mut crate::data::annotations::open(&db)?,
        book_id,
        index,
        offset,
        limit,
    )
}
#[allow(clippy::too_many_arguments)]
pub fn find_annotations(
    db: String,
    book_id: u32,
    index: Option<u32>,
    query: String,
    color: Option<u32>,
    notes_only: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<ReaderAnnotation>, String> {
    annotations::find_annotations(
        &mut crate::data::annotations::open(&db)?,
        book_id,
        index,
        query,
        color,
        notes_only,
        offset,
        limit,
    )
}

pub fn search_book(
    db: String,
    book_id: u32,
    index: Option<u32>,
    query: String,
    from_index: u32,
    from_utf16: u32,
    limit: u32,
) -> Result<SearchPage, String> {
    annotations::search_book(
        &mut crate::data::annotations::open(&db)?,
        book_id,
        index,
        &query,
        from_index,
        from_utf16,
        limit,
    )
}
pub fn review_reader_bookmark(
    db: String,
    book_id: u32,
    index: u32,
) -> Result<ReaderBookmark, String> {
    measured_query(&db, "contents", || {
        crate::data::annotations::review_reader_bookmark(&db, book_id, index)
    })
}

pub fn change_reader_bookmark(
    db: String,
    book_id: u32,
    index: u32,
    value: bool,
    revision: String,
) -> Result<ReaderBookmark, String> {
    crate::data::annotations::change_reader_bookmark(&db, book_id, index, value, &revision)
}

/// Read headings and independent read/bookmark revisions together.
pub fn chapter_catalog(db: String, book_id: u32) -> Result<ChapterCatalog, String> {
    measured_query(&db, "contents", || {
        crate::data::annotations::chapter_catalog(&db, book_id)
    })
}

/// Fetch the first page of headings and bind later pages to this read.
pub fn open_chapter_catalog(db: String, book_id: u32) -> Result<ChapterCatalogWindow, String> {
    measured_query(&db, "contents", || {
        crate::data::annotations::open_chapter_catalog(&db, book_id)
    })
}

/// Sparse drawer results include only the selected headings. None asks the
/// client to use its original complete, revision-bound catalog path.
pub fn chapter_catalog_matches(
    db: String,
    query: ChapterMatchQuery,
) -> Result<Option<Vec<ChapterMatch>>, String> {
    measured_query(&db, "contents", || {
        crate::data::annotations::chapter_catalog_matches(&db, &query)
    })
}

/// The stamp identifies one range in an edition, never an authorization.
pub fn chapter_catalog_page(
    db: String,
    book_id: u32,
    start: u32,
    stamp: String,
) -> Result<Vec<ChapterInfo>, String> {
    measured_query(&db, "contents", || {
        crate::data::annotations::chapter_catalog_page(&db, book_id, start, &stamp)
    })
}

/// Fetch consecutive, individually stamped ranges from the same opening.
/// A response can stop on an earlier page boundary to bound title bytes.
pub fn chapter_catalog_batch(
    db: String,
    book_id: u32,
    start: u32,
    stamps: Vec<String>,
) -> Result<Vec<ChapterInfo>, String> {
    measured_query(&db, "contents", || {
        crate::data::annotations::chapter_catalog_batch(&db, book_id, start, &stamps)
    })
}

/// The returned changed ordinals plus the new revision support one-shot undo.
pub fn change_chapter_flags(
    db: String,
    book_id: u32,
    indices: Vec<u32>,
    bookmark: bool,
    value: bool,
    revision: String,
) -> Result<ChapterFlagChange, String> {
    crate::data::annotations::change_chapter_flags(
        &db, book_id, indices, bookmark, value, &revision,
    )
}

pub fn batch_chapters(
    db: String,
    book_id: u32,
    indices: Vec<u32>,
    read: Option<bool>,
    bookmarked: Option<bool>,
) -> Result<u32, String> {
    annotations::batch_chapters(
        &mut crate::data::annotations::open(&db)?,
        book_id,
        &indices,
        read,
        bookmarked,
    )
}
pub fn evict_chapters(db: String, book_id: u32, urls: Vec<String>) -> Result<u32, String> {
    annotations::evict_chapters(&mut crate::data::annotations::open(&db)?, book_id, &urls)
}

use crate::domain::migration::{
    self, BookLinks, CatalogLink, LinkedChapterWindow, LinkedState, MigrationCandidates,
    MigrationDraft, MigrationOrigin, MigrationPlan, ProviderDraft, ProviderIdentity, ProviderMatch,
    ProviderReview, ProviderState, ProviderTarget, RefreshResult, RefreshTarget,
};

pub fn migration_candidates(
    db: String,
    source_id: Option<String>,
    after: u32,
    query: String,
) -> Result<MigrationCandidates, String> {
    crate::data::migration::candidates(&db, source_id.as_deref(), after, &query)
}

pub fn migration_origin(db: String, book_id: u32) -> Result<Option<MigrationOrigin>, String> {
    migration::migration_origin(&mut crate::data::migration::open(&db)?, book_id)
}
pub fn linked_state(db: String, book_id: u32) -> Result<Option<LinkedState>, String> {
    migration::linked_state(&mut crate::data::migration::open(&db)?, book_id)
}

pub fn book_links(db: String, book_id: u32) -> Result<BookLinks, String> {
    migration::book_links(&mut crate::data::migration::open(&db)?, book_id)
}

pub fn linked_chapter_window(
    db: String,
    book_id: u32,
    ordinals: Vec<u32>,
) -> Result<Option<LinkedChapterWindow>, String> {
    migration::linked_chapter_window(&mut crate::data::migration::open(&db)?, book_id, &ordinals)
}

pub fn linked_catalog(
    db: String,
    source_id: String,
    book_url: String,
    chapter_url: Option<String>,
) -> Result<Option<CatalogLink>, String> {
    let mut repo = crate::data::migration::open(&db).map_err(|_| "catalog.library")?;
    migration::linked_catalog(&mut repo, &source_id, &book_url, chapter_url.as_deref())
}

pub fn refresh_targets(db: String, book_ids: Vec<u32>) -> Result<Vec<RefreshTarget>, String> {
    measured_query(&db, "refresh_targets", || {
        let mut repo = crate::data::migration::open(&db).map_err(|_| "refresh.storage")?;
        migration::refresh_targets(&mut repo, &book_ids)
    })
}

pub fn refresh_and_download(
    db: String,
    book_id: u32,
    revision: u32,
    details: LinkedDetails,
) -> Result<RefreshResult, String> {
    crate::data::downloads::refresh_and_download(&db, book_id, revision, details)
}

pub fn refresh_linked_book_counted(
    db: String,
    book_id: u32,
    revision: u32,
    details: LinkedDetails,
) -> Result<RefreshResult, String> {
    let mut repo = crate::data::migration::open(&db).map_err(|_| "refresh.storage")?;
    migration::refresh_linked_book_counted(&mut repo, book_id, revision, details)
}
use crate::domain::migration::{
    ProviderOnlineApproval, ProviderOnlinePlan, ProviderRecoveryDraft, ProviderRecoveryPlan,
};

pub fn preview_provider_recovery(
    db: String,
    draft: ProviderRecoveryDraft,
) -> Result<ProviderRecoveryPlan, String> {
    crate::data::migration::preview_recovery(&db, draft)
}

pub fn apply_provider_recovery(
    db: String,
    draft: ProviderRecoveryDraft,
    token: String,
) -> Result<BookSummary, String> {
    crate::data::migration::apply_recovery(&db, draft, &token)
}

pub fn provider_links(db: String, book_id: u32) -> Result<ProviderState, String> {
    crate::data::migration::provider_links(&db, book_id)
}

pub fn provider_targets(
    db: String,
    book_id: u32,
    work_key: String,
    revision: u32,
) -> Result<Vec<ProviderTarget>, String> {
    crate::data::migration::provider_targets(&db, book_id, &work_key, revision)
}

pub fn preview_provider_links(db: String, draft: ProviderDraft) -> Result<ProviderReview, String> {
    crate::data::migration::preview_provider_links(&db, draft)
}

pub fn apply_provider_links(
    db: String,
    draft: ProviderDraft,
    token: String,
) -> Result<ProviderState, String> {
    crate::data::migration::apply_provider_links(&db, draft, &token)
}

pub fn resolve_external_id(
    db: String,
    scheme: String,
    value: String,
) -> Result<Vec<ProviderMatch>, String> {
    crate::data::migration::resolve_external_id(&db, &scheme, &value)
}

pub fn preview_migration(db: String, draft: MigrationDraft) -> Result<MigrationPlan, String> {
    migration::preview_migration(&mut crate::data::migration::open(&db)?, draft)
}
pub fn apply_migration(
    db: String,
    draft: MigrationDraft,
    token: String,
) -> Result<BookSummary, String> {
    migration::apply_migration(&mut crate::data::migration::open(&db)?, draft, &token)
}
pub fn undo_migration(db: String, book_id: u32, revision: u32) -> Result<BookSummary, String> {
    migration::undo_migration(&mut crate::data::migration::open(&db)?, book_id, revision)
}
pub fn store_linked_download(
    db: String,
    book_id: u32,
    revision: u32,
    index: u32,
    url: String,
    text: String,
) -> Result<(), String> {
    migration::store_linked_download(
        &mut crate::data::migration::open(&db)?,
        book_id,
        revision,
        index,
        &url,
        &text,
    )
}
pub fn refresh_linked_book(
    db: String,
    book_id: u32,
    revision: u32,
    details: LinkedDetails,
) -> Result<BookSummary, String> {
    migration::refresh_linked_book(
        &mut crate::data::migration::open(&db)?,
        book_id,
        revision,
        details,
    )
}
pub fn evict_linked_chapters(
    db: String,
    book_id: u32,
    revision: u32,
    urls: Vec<String>,
) -> Result<u32, String> {
    migration::evict_linked_chapters(
        &mut crate::data::migration::open(&db)?,
        book_id,
        revision,
        &urls,
    )
}
pub fn save_linked_cover(
    db: String,
    book_id: u32,
    revision: u32,
    url: String,
    bytes: Vec<u8>,
) -> Result<BookSummary, String> {
    migration::save_linked_cover(
        &mut crate::data::migration::open(&db)?,
        book_id,
        revision,
        &url,
        &bytes,
    )
}

use crate::domain::statistics::{
    self, ReadingGoals, ReadingHour, ReadingResetPlan, ReadingSession, ReadingStatistics,
};

pub fn record_reading(db: String, session: ReadingSession) -> Result<bool, String> {
    statistics::record_reading(&mut crate::data::statistics::open(&db)?, session)
}

pub fn reading_statistics(db: String, today: u32) -> Result<ReadingStatistics, String> {
    statistics::reading_statistics(&mut crate::data::statistics::open(&db)?, today)
}

pub fn reading_hours(db: String, day: u32) -> Result<Vec<ReadingHour>, String> {
    crate::data::statistics::reading_hours(&db, day)
}

pub fn review_reading_reset(db: String) -> Result<ReadingResetPlan, String> {
    crate::data::statistics::review_reset(&db)
}

pub fn apply_reading_reset(db: String, revision: String) -> Result<bool, String> {
    crate::data::statistics::apply_reset(&db, &revision)
}

pub fn set_reading_goals(db: String, goals: ReadingGoals) -> Result<(), String> {
    statistics::save_reading_goals(&mut crate::data::statistics::open(&db)?, goals)
}

pub fn replace_reading_goals(
    db: String,
    expected: ReadingGoals,
    goals: ReadingGoals,
) -> Result<bool, String> {
    statistics::replace_reading_goals(&mut crate::data::statistics::open(&db)?, expected, goals)
}

pub fn clear_reading_statistics(db: String) -> Result<(), String> {
    statistics::reset_reading_statistics(&mut crate::data::statistics::open(&db)?)
}

pub fn mark_shelf_read(
    db: String,
    book_ids: Vec<u32>,
    read: bool,
) -> Result<Option<String>, String> {
    crate::domain::shelf::mark_read(&mut crate::data::shelf::open(&db)?, &book_ids, read)
}
pub fn restore_shelf_read(db: String, token: String) -> Result<bool, String> {
    crate::domain::shelf::restore_read(&mut crate::data::shelf::open(&db)?, &token)
}

use crate::domain::shelf::{Filing, FilingPurpose, FilingReview};

/// One snapshot for an editor or removal confirmation, including the selected
/// membership pairs even when the visible counts have not changed.
pub fn review_shelf_filing(
    db: String,
    book_ids: Vec<u32>,
    purpose: FilingPurpose,
) -> Result<FilingReview, String> {
    crate::data::shelf::review_filing(&db, &book_ids, purpose)
}

pub fn change_shelf_categories_checked(
    db: String,
    book_ids: Vec<u32>,
    added: Vec<u32>,
    removed: Vec<u32>,
    revision: String,
) -> Result<(), String> {
    crate::data::shelf::file_checked(
        &db,
        &book_ids,
        Filing::Change {
            added: &added,
            removed: &removed,
        },
        &revision,
    )
}

pub fn unfile_shelf_checked(
    db: String,
    book_ids: Vec<u32>,
    revision: String,
) -> Result<(), String> {
    crate::data::shelf::file_checked(&db, &book_ids, Filing::Unfile, &revision)
}

pub fn change_shelf_categories(
    db: String,
    book_ids: Vec<u32>,
    added: Vec<u32>,
    removed: Vec<u32>,
) -> Result<(), String> {
    crate::domain::shelf::file(
        &mut crate::data::shelf::open(&db)?,
        &book_ids,
        Filing::Change {
            added: &added,
            removed: &removed,
        },
    )
}
pub fn unfile_shelf(db: String, book_ids: Vec<u32>) -> Result<(), String> {
    crate::domain::shelf::file(
        &mut crate::data::shelf::open(&db)?,
        &book_ids,
        Filing::Unfile,
    )
}

use crate::data::kv::{self, KvEntry};
use crate::data::wasm_sources::{
    self, WasmBookCacheStats, WasmBookDetails, WasmBookPage, WasmBookPageReview,
    WasmBookPageSnapshot, WasmCachedBook, WasmChapterPage, WasmChapterPageContent, WasmCookie,
    WasmCoverCacheStats, WasmFilterField, WasmFilterValue, WasmIllustratedVisit,
    WasmInstalledSource, WasmLegacyMatch, WasmLibraryMediaPage, WasmListing, WasmMediaVisitTarget,
    WasmMediaVisits, WasmRepoEntry, WasmRepoIndex, WasmRequestAccess, WasmRequestApproval,
    WasmSavedMedia, WasmSavedMediaPage, WasmSavedMediaReview, WasmSettingEntry, WasmSourceCatalog,
    WasmSourceFilter, WasmSourceInspect, WasmSourceProfile, WasmSourceRecovery,
    WasmSourceSelection, WasmUserAgentConfig, approved,
};

use crate::data::plugins;
use crate::domain::attachments::{AttachmentCatalog, AttachmentImportRequest};
use crate::domain::discovery::{DiscoveryPage, DiscoveryRequest, DiscoverySchema};
use crate::domain::illustrated::{
    IllustratedChapter, IllustratedEdit, IllustratedIndex, IllustratedOwner, IllustratedPlan,
    IllustratedProgress, IllustratedRead, ImageBookLayout, ImageBookLayoutState,
};
use crate::domain::offline_media::{
    OfflineCaptionList, OfflineCaptionSave, OfflineEpisode, OfflineMedia, OfflineMediaStatus,
    PersonalCaptions,
};
use crate::domain::plugins::{PluginItem, PluginLibrary, PluginOffer};
use crate::domain::repositories::{RepositoryPolicy, RepositoryReview};
use crate::domain::source_accounts::{SourceAccountPrompt, SourceAccountResult};
use crate::domain::source_health::SourceHealth;
use crate::domain::source_preferences::SourcePreferences;
use crate::domain::update_policy::BookUpdatePolicy;
use crate::domain::video::{
    VideoCatalog, VideoCue, VideoEpisode, VideoPosition, VideoQuality, VideoQualityPage,
    VideoResolutionRequest, VideoResolutionReview, VideoTimeline,
};

pub fn plugin_list(dir: String) -> Result<PluginLibrary, String> {
    plugins::list(&dir)
}

fn plugin_consent(consent: bool) -> Result<(), String> {
    if consent {
        Ok(())
    } else {
        Err("plugin.consent".into())
    }
}

pub fn plugin_catalog(url: String, consent: bool) -> Result<Vec<PluginOffer>, String> {
    plugin_consent(consent)?;
    plugins::catalog(&url)
}

pub fn plugin_inspect(bytes: Vec<u8>) -> Result<PluginItem, String> {
    plugins::inspect(&bytes)
}

pub fn plugin_import(
    dir: String,
    bytes: Vec<u8>,
    sha256: String,
    revision: u32,
    consent: bool,
) -> Result<PluginLibrary, String> {
    plugin_consent(consent)?;
    plugins::import(&dir, &bytes, &sha256, revision)
}

use crate::domain::{
    plugin_tools::{PluginToolInfo, PluginToolResult},
    plugins::PluginInstallReview,
};

pub fn plugin_preview_install(
    dir: String,
    url: String,
    id: String,
    sha256: String,
    revision: u32,
    consent: bool,
) -> Result<PluginInstallReview, String> {
    plugin_consent(consent)?;
    plugins::preview_install(&dir, &url, &id, &sha256, revision)
}

pub fn plugin_install_reviewed(
    dir: String,
    url: String,
    id: String,
    sha256: String,
    revision: u32,
    token: String,
    consent: bool,
) -> Result<PluginLibrary, String> {
    plugin_consent(consent)?;
    plugins::dependencies::install_reviewed(&dir, &url, &id, &sha256, revision, &token)
}

pub fn plugin_tool_info(dir: String, id: String, revision: u32) -> Result<PluginToolInfo, String> {
    plugins::tools::info(&dir, &id, revision)
}

#[allow(clippy::too_many_arguments)]
pub fn plugin_run_tool(
    dir: String,
    id: String,
    revision: u32,
    sha256: String,
    text: String,
    bytes: Vec<u8>,
    approved_origin: Option<String>,
    consent: bool,
) -> Result<PluginToolResult, String> {
    plugin_consent(consent)?;
    plugins::tools::run(
        &dir,
        &id,
        revision,
        &sha256,
        text,
        &bytes,
        approved_origin.as_deref(),
    )
}

pub fn plugin_install(
    dir: String,
    url: String,
    id: String,
    sha256: String,
    revision: u32,
    consent: bool,
) -> Result<PluginLibrary, String> {
    plugin_consent(consent)?;
    plugins::install(&dir, &url, &id, &sha256, revision)
}

pub fn plugin_upgrade(
    dir: String,
    url: String,
    digests: Vec<String>,
    revision: u32,
    consent: bool,
) -> Result<PluginLibrary, String> {
    plugin_consent(consent)?;
    plugins::upgrade(&dir, &url, &digests, revision)
}

pub fn plugin_change(
    dir: String,
    id: String,
    action: String,
    revision: u32,
    consent: bool,
) -> Result<PluginLibrary, String> {
    plugin_consent(consent)?;
    plugins::change(&dir, &id, &action, revision)
}

pub fn wasm_list_repositories(dir: String) -> Result<Vec<String>, String> {
    wasm_sources::list_repositories(&dir)
}

pub fn wasm_add_repository(dir: String, url: String) -> Result<(), String> {
    wasm_sources::add_repository(&dir, &url)
}

pub fn wasm_remove_repository(dir: String, url: String) -> Result<(), String> {
    wasm_sources::remove_repository(&dir, &url)
}

pub fn wasm_fetch_repository_index(url: String) -> Result<WasmRepoIndex, String> {
    wasm_sources::fetch_repository_index(&url)
}

/// A deliberate repository review authorizes just the listed, scoped icons.
pub fn wasm_fetch_repository_index_for_preview(
    dir: String,
    url: String,
) -> Result<WasmRepoIndex, String> {
    wasm_sources::fetch_repository_index_for_preview(&dir, &url)
}

/// Return a fresh local cached repository index when available before hitting GitHub.
pub fn wasm_fetch_repository_index_cached(
    dir: String,
    url: String,
) -> Result<WasmRepoIndex, String> {
    wasm_sources::fetch_repository_index_cached(&dir, &url)
}

pub fn wasm_repository_icon(
    dir: String,
    repository_url: String,
    source_id: String,
    module_sha256: String,
    icon_url: String,
) -> Result<Option<Vec<u8>>, String> {
    wasm_sources::repository_icon(&dir, &repository_url, &source_id, &module_sha256, &icon_url)
}

pub fn wasm_source_icon(
    dir: String,
    source_id: String,
    module_sha256: String,
) -> Result<Option<Vec<u8>>, String> {
    wasm_sources::source_icon(&dir, &source_id, &module_sha256)
}

pub fn wasm_book_page_open(
    db: String,
    dir: String,
    book_id: u32,
    revision: u32,
    source_id: String,
    book_url: String,
    plain: bool,
) -> Result<WasmBookPageSnapshot, String> {
    approved::open(
        &db,
        &dir,
        approved::Selection::new(book_id, revision, &source_id, &book_url),
        plain,
    )
}

/// Validate an in-app visit. Only the linked chapter at this exact index can
/// be opened from a reader. A catalog page is a visit, never a capture grant.
pub fn wasm_source_public_site(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    page_url: String,
    book_id: Option<u32>,
    revision: Option<u32>,
    chapter_index: Option<u32>,
) -> Result<(), String> {
    match (book_id, revision, chapter_index) {
        (Some(book_id), Some(revision), Some(index)) => {
            wasm_sources::chapter_capture::check_link(
                &db, &selection, book_id, revision, index, &page_url,
            )?;
        }
        (Some(book_id), Some(revision), None) => {
            selection.source_book_site_visit(&db, &dir, book_id, revision, &page_url)?;
            return Ok(());
        }
        (None, None, None) => {}
        _ => return Err("source.permission".into()),
    }
    selection.source_public_page_visit(&dir, &page_url)?;
    Ok(())
}

/// Native-only. A chapter gesture is scoped separately from a browser visit,
/// book review, HTTP cache or authentication return.
pub fn wasm_chapter_page_begin_capture(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_id: u32,
    revision: u32,
    chapter_index: u32,
    chapter_url: String,
) -> Result<Option<String>, String> {
    wasm_sources::chapter_capture::begin(
        &db,
        &dir,
        selection,
        book_id,
        revision,
        chapter_index,
        chapter_url,
    )
}

/// None discards the outstanding receipt on dismissal. The desktop server
/// calls this internally; there is no RPC accepting client-provided HTML.
pub fn wasm_chapter_page_finish_capture(
    db: String,
    dir: String,
    receipt: String,
    final_url: String,
    html: Option<String>,
) -> Result<Option<String>, String> {
    wasm_sources::chapter_capture::finish(&db, &dir, &receipt, &final_url, html)
}

/// Native-only. A server client never submits browser HTML. The local WebView2
/// owner calls these operations internally after the trusted toolbar gesture.
pub fn wasm_book_page_begin_capture(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_id: u32,
    revision: u32,
    book_url: String,
) -> Result<Option<WasmBookPageSnapshot>, String> {
    approved::begin_capture(&db, &dir, &selection, book_id, revision, &book_url)
}

pub fn wasm_book_page_finish_capture(
    db: String,
    dir: String,
    session_id: String,
    page_id: String,
    final_url: String,
    html: String,
) -> Result<WasmBookPageSnapshot, String> {
    approved::finish_capture(&db, &dir, &session_id, &page_id, &final_url, html)
}

pub fn wasm_book_page_prepare(
    db: String,
    dir: String,
    session_id: String,
    page_id: String,
    action: String,
) -> Result<WasmBookPageReview, String> {
    approved::prepare(&db, &dir, &session_id, &page_id, &action)
}

pub fn wasm_book_page_apply(
    db: String,
    dir: String,
    session_id: String,
    page_id: String,
    action: String,
    receipt: String,
) -> Result<(), String> {
    approved::apply(&db, &dir, &session_id, &page_id, &action, &receipt)
}

pub fn wasm_book_page_discard(
    db: String,
    dir: String,
    session_id: String,
    receipt: String,
) -> Result<(), String> {
    approved::discard(&db, &dir, &session_id, &receipt)
}

pub fn wasm_book_page_close(db: String, dir: String, session_id: String) -> Result<(), String> {
    approved::close(&db, &dir, &session_id)
}

/// Read-only, from local metadata. Fetching still needs a reviewed action.
pub fn wasm_legacy_match(
    db: String,
    dir: String,
    book_id: u32,
) -> Result<Option<WasmLegacyMatch>, String> {
    let Some(origin) = migration_origin(db, book_id)? else {
        return Ok(None);
    };
    wasm_sources::legacy_match(&dir, origin)
}

pub fn wasm_list_source_profiles(dir: String) -> Result<Vec<WasmSourceProfile>, String> {
    wasm_sources::list_source_profiles(&dir)
}

pub fn wasm_list_sources(dir: String) -> Result<Vec<WasmInstalledSource>, String> {
    wasm_sources::list_sources(&dir)
}

pub fn wasm_inspect_variants(wasm_bytes: Vec<u8>) -> Result<Vec<WasmSourceInspect>, String> {
    wasm_sources::inspect_variants(&wasm_bytes)
}

pub fn wasm_install_variant(
    dir: String,
    wasm_bytes: Vec<u8>,
    source_id: String,
    sha256: String,
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
    consent: bool,
) -> Result<WasmInstalledSource, String> {
    let _ = consent;
    wasm_sources::install_variant(
        &dir,
        &wasm_bytes,
        &source_id,
        &sha256,
        approved_origins,
        cover_origins,
    )
}

pub fn wasm_source_video_options(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    choice_id: String,
    page: u32,
) -> Result<VideoQualityPage, String> {
    wasm_sources::video::options(&dir, &selection, &book_url, &choice_id, page)
}

pub fn wasm_saved_media_review(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
) -> Result<Option<WasmSavedMediaReview>, String> {
    wasm_sources::saved::review(&db, &dir, &selection, &book_url)
}

pub fn wasm_saved_media_add(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    reviewed: WasmSavedMediaReview,
    consent: bool,
) -> Result<WasmSavedMedia, String> {
    wasm_sources::saved::save(&db, &dir, &selection, &book_url, &reviewed, consent)
}

pub fn wasm_saved_media_page(
    db: String,
    query: String,
    before: Option<u32>,
) -> Result<WasmSavedMediaPage, String> {
    wasm_sources::saved::list(&db, &query, before)
}

/// Offline shelf projection. Does not open a source session or resolve media.
pub fn wasm_library_media(
    db: String,
    mode: String,
    search: String,
    before: Option<u32>,
    limit: u32,
) -> Result<WasmLibraryMediaPage, String> {
    wasm_sources::saved::shelf::page(&db, &mode, &search, before, limit)
}

pub fn wasm_media_visits(
    db: String,
    search: String,
    before: Option<String>,
    limit: u32,
    latest: bool,
) -> Result<WasmMediaVisits, String> {
    wasm_sources::saved::visits::history::page(&db, &search, before.as_deref(), limit, latest)
}

pub fn wasm_media_visit_target(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    token: String,
    episode_keys: Vec<String>,
) -> Result<WasmMediaVisitTarget, String> {
    wasm_sources::saved::visits::history::target(&db, &dir, &selection, &token, &episode_keys)
}

pub fn wasm_media_visit_remove(db: String, token: String, consent: bool) -> Result<(), String> {
    wasm_sources::saved::visits::history::remove(&db, &token, consent)
}

pub fn wasm_illustrated_visit(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    request: WasmIllustratedVisit,
) -> Result<Option<IllustratedProgress>, String> {
    wasm_sources::illustrated::progress::visit(&db, &dir, &selection, &request)
}

/// Keep a thumbnail already seen in the current source session on an
/// explicitly saved title. A miss never triggers a network request.
pub fn wasm_saved_media_cache_artwork(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    saved_id: u32,
    image_url: String,
) -> Result<(), String> {
    wasm_sources::saved::shelf::cache_artwork(
        &db, &dir, &selection, &book_url, saved_id, &image_url,
    )
}

pub fn wasm_saved_media_remove(
    db: String,
    item: WasmSavedMedia,
    consent: bool,
) -> Result<(), String> {
    wasm_sources::saved::remove(&db, &item, consent)
}

pub fn wasm_source_identity(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
) -> Result<Option<ProviderIdentity>, String> {
    wasm_sources::identity::suggestions(&dir, &selection, &book_url)
}

pub fn wasm_illustrated_open_chapter(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    request: crate::domain::illustrated::IllustratedChapterRequest,
) -> Result<crate::domain::illustrated::IllustratedChapterOpen, String> {
    wasm_sources::illustrated::selected::open(&db, &dir, &selection, &request)
}

pub fn wasm_illustrated_index(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
) -> Result<IllustratedIndex, String> {
    wasm_sources::illustrated::index::review(&dir, &selection, &book_url)
}

pub fn wasm_illustrated_resolve_index(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    token: String,
    approved_origins: Vec<String>,
    operation_id: String,
    consent: bool,
) -> Result<IllustratedIndex, String> {
    let approved = wasm_sources::illustrated::index::Approval {
        dir: &dir,
        selection: &selection,
        book: &book_url,
        token: &token,
        origins: &approved_origins,
        operation: &operation_id,
        consent,
    };
    approved.chapters()
}

#[allow(clippy::too_many_arguments)]
pub fn wasm_illustrated_resolve_plan(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    token: String,
    chapter_key: String,
    approved_origins: Vec<String>,
    operation_id: String,
    consent: bool,
) -> Result<IllustratedPlan, String> {
    let approved = wasm_sources::illustrated::index::Approval {
        dir: &dir,
        selection: &selection,
        book: &book_url,
        token: &token,
        origins: &approved_origins,
        operation: &operation_id,
        consent,
    };
    approved.plan(&chapter_key)
}

pub fn wasm_illustrated_cancel_lookup(
    dir: String,
    selection: WasmSourceSelection,
    operation_id: String,
) -> Result<(), String> {
    wasm_sources::illustrated::index::cancel(&dir, &selection, &operation_id)
}

pub fn wasm_illustrated_close_index(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    token: String,
) -> Result<(), String> {
    wasm_sources::illustrated::index::close(&dir, &selection, &book_url, &token)
}

pub fn wasm_illustrated_catalog(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
) -> Result<Vec<IllustratedChapter>, String> {
    wasm_sources::illustrated::catalog(&dir, &selection, &book_url)
}

pub fn wasm_illustrated_plan(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    chapter_key: String,
) -> Result<IllustratedPlan, String> {
    wasm_sources::illustrated::plan(&dir, &selection, &book_url, &chapter_key)
}

pub fn wasm_illustrated_image(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    chapter_key: String,
    page_id: String,
    approved_origins: Vec<String>,
    consent: bool,
) -> Result<Vec<u8>, String> {
    wasm_illustrated_read_page(
        dir,
        selection,
        IllustratedRead {
            book_url,
            chapter_key,
            page_id,
            approved_origins,
            consent,
            operation_id: None,
        },
    )
}

pub fn wasm_illustrated_read_page(
    dir: String,
    selection: WasmSourceSelection,
    request: IllustratedRead,
) -> Result<Vec<u8>, String> {
    illustrated_page_variant(dir, selection, request, false)
}

pub fn wasm_illustrated_read_trimmed_page(
    dir: String,
    selection: WasmSourceSelection,
    request: IllustratedRead,
) -> Result<Vec<u8>, String> {
    illustrated_page_variant(dir, selection, request, true)
}

fn illustrated_page_variant(
    dir: String,
    selection: WasmSourceSelection,
    request: IllustratedRead,
    trim: bool,
) -> Result<Vec<u8>, String> {
    let started = std::time::Instant::now();
    let result = wasm_sources::illustrated::read_variant(&dir, &selection, &request, trim);
    if request.consent {
        wasm_sources::health::record(
            &dir,
            &selection.source_id,
            &selection.expected_sha256,
            "source_image",
            result.as_ref().err().map(String::as_str),
            started.elapsed(),
        );
    }
    result
}

pub fn wasm_illustrated_close(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    chapter_key: String,
    page_id: String,
) -> Result<(), String> {
    wasm_sources::illustrated::close(&dir, &selection, &book_url, &chapter_key, &page_id)
}

pub fn video_embedded_subtitles(chunks: Vec<String>) -> Result<Vec<VideoCue>, String> {
    crate::domain::video::subtitles::embedded(chunks)
}

pub fn wasm_source_preferences(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<Option<SourcePreferences>, String> {
    wasm_sources::preferences::read(&dir, &selection)
}

pub fn wasm_source_edit_preference(
    dir: String,
    selection: WasmSourceSelection,
    revision: String,
    key: String,
    values: Vec<String>,
) -> Result<SourcePreferences, String> {
    wasm_sources::preferences::edit(&dir, &selection, &revision, &key, values)
}

pub fn wasm_source_health(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<Vec<SourceHealth>, String> {
    wasm_sources::health::history(&dir, &selection)
}

pub fn book_update_policy(db: String, book_id: u32) -> Result<BookUpdatePolicy, String> {
    crate::data::update_policy::get(&db, book_id)
}

pub fn set_book_update_policy(
    db: String,
    policy: BookUpdatePolicy,
) -> Result<BookUpdatePolicy, String> {
    crate::data::update_policy::set(&db, policy)
}

pub fn bulk_refresh_targets(db: String, book_ids: Vec<u32>) -> Result<Vec<RefreshTarget>, String> {
    crate::data::migration::update::bulk_targets(&db, &book_ids)
}

pub fn offline_media_list(dir: String) -> Result<Vec<OfflineMedia>, String> {
    crate::data::video_playback::offline::list(&dir)
}

pub fn offline_media_library(
    db: String,
    dir: String,
    incognito: bool,
) -> Result<Vec<OfflineMediaStatus>, String> {
    crate::data::video_playback::offline::library(&db, &dir, incognito)
}

pub fn offline_media_start(
    dir: String,
    ticket: String,
    title: String,
    approved: bool,
    incognito: bool,
) -> Result<OfflineMedia, String> {
    crate::data::video_playback::offline::start(&dir, &ticket, &title, approved, incognito)
}

pub fn offline_media_start_episode(
    dir: String,
    ticket: String,
    title: String,
    approved: bool,
    incognito: bool,
    episode: OfflineEpisode,
) -> Result<OfflineMedia, String> {
    crate::data::video_playback::offline::start_episode(
        &dir, &ticket, &title, approved, incognito, episode,
    )
}

pub fn offline_media_resume(
    dir: String,
    id: String,
    ticket: String,
    approved: bool,
    incognito: bool,
) -> Result<OfflineMedia, String> {
    crate::data::video_playback::offline::resume(&dir, &id, &ticket, approved, incognito)
}

pub fn offline_media_save_subtitle(
    dir: String,
    id: String,
    ticket: String,
    index: u32,
    language: String,
    approved: bool,
    incognito: bool,
) -> Result<OfflineMedia, String> {
    crate::data::video_playback::offline::save_subtitle(
        &dir,
        &id,
        &ticket,
        index as usize,
        &language,
        approved,
        incognito,
    )
}

/// Read labels only. A playback ticket selects the snapshot held by that
/// player, so later downloads cannot change local track indices under it.
pub fn offline_media_captions(
    dir: String,
    id: String,
    ticket: Option<String>,
    incognito: bool,
) -> Result<Option<OfflineCaptionList>, String> {
    if incognito {
        return Err("video.permission".into());
    }
    crate::data::video_playback::offline::caption_list(&dir, &id, ticket.as_deref()).map(Some)
}

// The 1.0 bridge passes the caption ticket and replacement index as individual arguments.
#[expect(clippy::too_many_arguments)]
pub fn offline_media_save_caption(
    dir: String,
    id: String,
    ticket: String,
    index: u32,
    language: String,
    revision: String,
    replace: Option<u32>,
    approved: bool,
    incognito: bool,
) -> Result<OfflineCaptionList, String> {
    let request = OfflineCaptionSave {
        ticket,
        index,
        language,
        revision,
        replace,
    };
    crate::data::video_playback::offline::save_caption(&dir, &id, request, approved, incognito)
}

pub fn offline_media_remove_caption(
    dir: String,
    id: String,
    index: u32,
    revision: String,
    approved: bool,
    incognito: bool,
) -> Result<OfflineCaptionList, String> {
    crate::data::video_playback::offline::remove_caption(
        &dir,
        &id,
        index as usize,
        &revision,
        approved,
        incognito,
    )
}

pub fn offline_personal_revision(
    dir: String,
    ticket: String,
    incognito: bool,
) -> Result<Option<String>, String> {
    crate::data::video_playback::offline::personal_revision(&dir, &ticket, incognito)
}

pub fn offline_personal_load(
    dir: String,
    ticket: String,
    revision: String,
    incognito: bool,
) -> Result<PersonalCaptions, String> {
    crate::data::video_playback::offline::personal_load(&dir, &ticket, &revision, incognito)
}

/// Missing revision creates a new track. Only a matching revision can
/// replace or remove an existing track on the selected offline item.
pub fn offline_personal_save(
    dir: String,
    ticket: String,
    revision: Option<String>,
    captions: Option<PersonalCaptions>,
    approved: bool,
    incognito: bool,
) -> Result<Option<String>, String> {
    crate::data::video_playback::offline::personal_save(
        &dir,
        &ticket,
        revision.as_deref(),
        captions,
        approved,
        incognito,
    )
}

pub fn video_caption_tracks(
    ticket: String,
    operation_id: String,
) -> Result<AttachmentCatalog, String> {
    crate::data::video_playback::captions::catalog(&ticket, &operation_id)
}

pub fn video_discover_captions(
    ticket: String,
    operation_id: String,
    provider_id: String,
    approved_origins: Vec<String>,
    consent: bool,
) -> Result<AttachmentCatalog, String> {
    crate::data::video_playback::captions::discover(
        &ticket,
        &operation_id,
        &provider_id,
        approved_origins,
        consent,
    )
}

pub fn video_read_caption(
    ticket: String,
    operation_id: String,
    track_id: String,
    approved_origins: Vec<String>,
    consent: bool,
) -> Result<Vec<VideoCue>, String> {
    crate::data::video_playback::captions::read(
        &ticket,
        &operation_id,
        &track_id,
        approved_origins,
        consent,
    )
}

pub fn video_cancel_caption(ticket: String, operation_id: String) -> Result<(), String> {
    crate::data::video_playback::captions::cancel(&ticket, &operation_id)
}

pub fn video_position(
    db: String,
    dir: String,
    ticket: String,
    incognito: bool,
) -> Result<Option<VideoPosition>, String> {
    crate::data::video_playback::progress::load(&db, &dir, &ticket, incognito)
}

pub fn video_save_position(
    db: String,
    dir: String,
    ticket: String,
    position: VideoPosition,
    ended: bool,
    incognito: bool,
) -> Result<u32, String> {
    crate::data::video_playback::progress::save(&db, &dir, &ticket, position, ended, incognito)
}

pub fn video_clear_positions(db: String, approved: bool) -> Result<(), String> {
    crate::data::video_playback::progress::clear(&db, approved)
}

pub fn offline_media_matching(dir: String, ticket: String) -> Result<Option<OfflineMedia>, String> {
    crate::data::video_playback::offline::matching(&dir, &ticket)
}

pub fn offline_media_pause(dir: String, id: String) -> Result<(), String> {
    crate::data::video_playback::offline::pause(&dir, &id)
}

pub fn offline_media_remove(dir: String, id: String) -> Result<(), String> {
    crate::data::video_playback::offline::remove(&dir, &id)
}

pub fn offline_media_suspend(dir: String) -> Result<(), String> {
    crate::data::video_playback::offline::suspend(&dir)
}

pub fn offline_media_play(dir: String, id: String) -> Result<String, String> {
    crate::data::video_playback::offline::play(&dir, &id)
}

pub fn wasm_discovery_schema(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<DiscoverySchema, String> {
    wasm_sources::discovery::schema(&dir, &selection)
}

pub fn wasm_discovery_query(
    dir: String,
    selection: WasmSourceSelection,
    request: DiscoveryRequest,
    operation_id: String,
    consent: bool,
) -> Result<DiscoveryPage, String> {
    wasm_sources::discovery::query(&dir, &selection, request, &operation_id, consent)
}

pub fn wasm_discovery_cancel(
    dir: String,
    selection: WasmSourceSelection,
    operation_id: String,
) -> Result<(), String> {
    wasm_sources::discovery::cancel(&dir, &selection, &operation_id)
}

pub fn wasm_repository_policy(dir: String, url: String) -> Result<RepositoryPolicy, String> {
    wasm_sources::repositories::policy(&dir, &url)
}

pub fn wasm_repository_configure(
    dir: String,
    url: String,
    policy: RepositoryPolicy,
    approved: bool,
) -> Result<RepositoryPolicy, String> {
    wasm_sources::repositories::configure(&dir, &url, policy, approved)
}

pub fn wasm_repository_review(
    dir: String,
    url: String,
    consent: bool,
) -> Result<RepositoryReview, String> {
    let _ = consent;
    wasm_sources::repositories::review(&dir, &url)
}

pub fn wasm_repository_review_cached(
    dir: String,
    url: String,
    consent: bool,
) -> Result<RepositoryReview, String> {
    let _ = consent;
    wasm_sources::repositories::review_cached(&dir, &url)
}

pub fn wasm_repository_install_set(
    dir: String,
    url: String,
    release: String,
    members: Vec<String>,
    approved: bool,
) -> Result<WasmInstalledSource, String> {
    wasm_sources::repositories::install_set(&dir, &url, &release, &members, approved)
}

pub fn wasm_repository_install(
    dir: String,
    url: String,
    release: String,
    approved: bool,
) -> Result<WasmInstalledSource, String> {
    wasm_sources::repositories::install(&dir, &url, &release, approved)
}

pub fn wasm_repository_screenshot(
    dir: String,
    url: String,
    release: String,
    index: u32,
    consent: bool,
) -> Result<Vec<u8>, String> {
    let _ = consent;
    wasm_sources::repositories::screenshot(&dir, &url, &release, index)
}

pub fn plugin_catalog_for_profile(
    dir: String,
    url: String,
    consent: bool,
) -> Result<Vec<PluginOffer>, String> {
    plugin_consent(consent)?;
    plugins::catalog_for_profile(&dir, &url)
}

pub fn wasm_illustrated_owner(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    book_id: Option<u32>,
) -> Result<Option<IllustratedOwner>, String> {
    use wasm_sources::illustrated::progress;
    if book_id.is_none()
        && let Some(progress) = progress::load_media(&db, &dir, &selection, &book_url)?
    {
        return Ok(Some(IllustratedOwner {
            media: true,
            progress,
        }));
    }
    Ok(
        progress::load(&db, &dir, &selection, &book_url, book_id)?.map(|progress| {
            IllustratedOwner {
                media: false,
                progress,
            }
        }),
    )
}

pub fn wasm_saved_media_position(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    edit: IllustratedEdit,
) -> Result<u32, String> {
    wasm_sources::illustrated::progress::save_media(&db, &dir, &selection, &book_url, &edit)
}

pub fn wasm_illustrated_progress(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    book_id: Option<u32>,
) -> Result<Option<IllustratedProgress>, String> {
    wasm_sources::illustrated::progress::load(&db, &dir, &selection, &book_url, book_id)
}

pub fn wasm_illustrated_save(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    edit: IllustratedEdit,
) -> Result<u32, String> {
    wasm_sources::illustrated::progress::save(&db, &dir, &selection, &book_url, &edit)
}

pub fn video_storyboard_frame(ticket: String, position_ms: u32) -> Result<Vec<u8>, String> {
    crate::data::video_playback::preview(&ticket, position_ms)
}

pub fn wasm_attachment_catalog(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    operation_id: String,
) -> Result<AttachmentCatalog, String> {
    wasm_sources::attachments::catalog(&dir, &selection, &book_url, &operation_id)
}

pub fn wasm_attachment_fetch(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    id: String,
    approved_origins: Vec<String>,
    operation_id: String,
    consent: bool,
) -> Result<Vec<u8>, String> {
    wasm_sources::attachments::fetch(
        &dir,
        &selection,
        &book_url,
        &id,
        approved_origins,
        &operation_id,
        consent,
    )
}

// The 1.0 bridge passes the publication review and approved origins as individual arguments.
#[expect(clippy::too_many_arguments)]
pub fn wasm_attachment_prepare_import(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    id: String,
    approved_origins: Vec<String>,
    operation_id: String,
    consent: bool,
) -> Result<String, String> {
    let request = AttachmentImportRequest {
        book_url,
        id,
        approved_origins,
        operation_id,
    };
    wasm_sources::attachments::prepare_import(&db, &dir, &selection, &request, consent)
}

// The 1.0 bridge passes the publication receipt and consent as individual arguments.
#[expect(clippy::too_many_arguments)]
pub fn wasm_attachment_finish_import(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    id: String,
    approved_origins: Vec<String>,
    operation_id: String,
    receipt: String,
    consent: bool,
) -> Result<u32, String> {
    let request = AttachmentImportRequest {
        book_url,
        id,
        approved_origins,
        operation_id,
    };
    wasm_sources::attachments::finish_import(&db, &dir, &selection, &request, &receipt, consent)
}

pub fn wasm_attachment_cancel(
    dir: String,
    selection: WasmSourceSelection,
    operation_id: String,
) -> Result<(), String> {
    wasm_sources::attachments::cancel(&dir, &selection, &operation_id)
}

/// Read static episodes or obtain the review for an online catalog without IO to a source.
pub fn wasm_video_catalog(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
) -> Result<Option<VideoCatalog>, String> {
    wasm_sources::video::resolver::catalog(&dir, &selection, &book_url).map(Some)
}

/// Fetch an approved index only. Asset resolution and playback have separate grants.
pub fn wasm_video_resolve_catalog(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    token: String,
    operation_id: String,
    consent: bool,
) -> Result<Vec<VideoEpisode>, String> {
    wasm_sources::video::resolver::fetch_catalog(
        &dir,
        &selection,
        &book_url,
        &token,
        &operation_id,
        consent,
    )
}

pub fn wasm_video_resolution_plan(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    choice_id: String,
) -> Result<Option<VideoResolutionReview>, String> {
    wasm_sources::video::resolver::review(&dir, &selection, &book_url, &choice_id)
}

// The 1.0 bridge passes the rendition page and review token as individual arguments.
#[expect(clippy::too_many_arguments)]
pub fn wasm_video_resolve(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    choice_id: String,
    page: u32,
    token: String,
    operation_id: String,
    consent: bool,
) -> Result<VideoQualityPage, String> {
    let request = VideoResolutionRequest {
        book_url,
        choice_id,
        page,
        token,
        operation_id,
    };
    wasm_sources::video::resolver::fetch(&dir, &selection, request, consent)
}

pub fn wasm_video_resolve_cancel(
    dir: String,
    selection: WasmSourceSelection,
    operation_id: String,
) -> Result<(), String> {
    wasm_sources::video::resolver::cancel(&dir, &selection, &operation_id)
}

pub fn wasm_source_begin_sign_in(
    dir: String,
    selection: WasmSourceSelection,
    origin: String,
    review: String,
    allow_renewal: bool,
    consent: bool,
) -> Result<SourceAccountPrompt, String> {
    wasm_sources::access::accounts::begin(
        &dir,
        &selection,
        &origin,
        &review,
        allow_renewal,
        consent,
    )
}

pub fn wasm_source_finish_sign_in(
    dir: String,
    selection: WasmSourceSelection,
    origin: String,
    review: String,
    attempt: String,
    consent: bool,
) -> Result<SourceAccountResult, String> {
    wasm_sources::access::accounts::finish(&dir, &selection, &origin, &review, &attempt, consent)
}

pub fn wasm_source_cancel_sign_in(
    dir: String,
    selection: WasmSourceSelection,
    attempt: String,
) -> Result<(), String> {
    wasm_sources::access::accounts::cancel(&dir, &selection, &attempt)
}

pub fn wasm_source_renew_sign_in(
    dir: String,
    selection: WasmSourceSelection,
    origin: String,
    review: String,
    consent: bool,
) -> Result<(), String> {
    wasm_sources::access::accounts::renew(&dir, &selection, &origin, &review, consent)
}

pub fn wasm_source_forget_sign_in(
    dir: String,
    selection: WasmSourceSelection,
    origin: String,
    review: String,
    consent: bool,
) -> Result<(), String> {
    wasm_sources::access::accounts::forget(&dir, &selection, &origin, &review, consent)
}

pub fn wasm_pause_access(dir: String) -> Result<(), String> {
    wasm_sources::access::pause(&dir);
    Ok(())
}

pub fn provider_online_preview(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    draft: ProviderRecoveryDraft,
    operation_id: String,
    consent: bool,
) -> Result<ProviderOnlinePlan, String> {
    crate::data::migration::online::preview(&db, &dir, &selection, draft, &operation_id, consent)
}

pub fn provider_online_apply(
    db: String,
    dir: String,
    selection: WasmSourceSelection,
    draft: ProviderRecoveryDraft,
    operation_id: String,
    approval: ProviderOnlineApproval,
) -> Result<BookSummary, String> {
    crate::data::migration::online::apply(&db, &dir, &selection, draft, &operation_id, approval)
}

pub fn provider_online_cancel(
    dir: String,
    selection: WasmSourceSelection,
    operation_id: String,
) -> Result<(), String> {
    crate::data::migration::online::cancel(&dir, &selection, &operation_id)
}

pub fn wasm_inspect_bytes(wasm_bytes: Vec<u8>) -> Result<WasmSourceInspect, String> {
    wasm_sources::inspect_bytes(&wasm_bytes)
}

pub fn wasm_install_from_url(
    dir: String,
    wasm_url: String,
    expected_sha256: String,
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
    repository_url: Option<String>,
) -> Result<WasmInstalledSource, String> {
    wasm_sources::install_from_url(
        &dir,
        &wasm_url,
        &expected_sha256,
        approved_origins,
        cover_origins,
        repository_url,
    )
}

/// Check the compiled manifest and digest against the selected repository entry.
pub fn wasm_install_from_url_for_source(
    dir: String,
    entry: WasmRepoEntry,
    repository_url: Option<String>,
) -> Result<WasmInstalledSource, String> {
    wasm_sources::install_from_url_for_source(&dir, entry, repository_url)
}

pub fn wasm_install_from_bytes(
    dir: String,
    wasm_bytes: Vec<u8>,
    approved_origins: Vec<String>,
    cover_origins: Vec<String>,
) -> Result<WasmInstalledSource, String> {
    wasm_sources::install_from_bytes(&dir, &wasm_bytes, approved_origins, cover_origins)
}

pub fn wasm_set_source_enabled(
    dir: String,
    source_id: String,
    enabled: bool,
) -> Result<(), String> {
    wasm_sources::set_source_enabled(&dir, &source_id, enabled)
}

pub fn wasm_source_access(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<Vec<WasmRequestAccess>, String> {
    wasm_sources::access::review(&dir, &selection, None)
}

pub fn wasm_source_set_access(
    dir: String,
    selection: WasmSourceSelection,
    approval: WasmRequestApproval,
) -> Result<Vec<WasmRequestAccess>, String> {
    wasm_sources::access::review(&dir, &selection, Some(approval))
}

pub fn wasm_revoke_access(dir: String) -> Result<(), String> {
    wasm_sources::access::revoke(&dir, None);
    Ok(())
}

pub fn wasm_source_recovery_set(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<Vec<WasmSourceRecovery>, String> {
    wasm_sources::recovery_set(&dir, &selection)
}

pub fn wasm_source_rollback_set(
    dir: String,
    selection: WasmSourceSelection,
    reviewed: Vec<WasmSourceRecovery>,
    consent: bool,
) -> Result<(), String> {
    wasm_sources::rollback_set(&dir, &selection, &reviewed, consent)
}

pub fn wasm_source_rollback_candidate(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<Option<WasmInstalledSource>, String> {
    wasm_sources::rollback_candidate(&dir, &selection)
}

pub fn wasm_source_rollback(
    dir: String,
    selection: WasmSourceSelection,
    reviewed: WasmInstalledSource,
    consent: bool,
) -> Result<WasmInstalledSource, String> {
    wasm_sources::rollback_source(&dir, &selection, reviewed, consent)
}

pub fn wasm_uninstall_source(dir: String, source_id: String) -> Result<(), String> {
    wasm_sources::uninstall_source(&dir, &source_id)
}

pub fn wasm_source_listings(dir: String, source_id: String) -> Result<Vec<WasmListing>, String> {
    wasm_sources::source_listings(&dir, &source_id)
}

/// Read playback choices from the installed guest without a network grant.
pub fn wasm_source_videos(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
) -> Result<Vec<VideoEpisode>, String> {
    wasm_sources::video::catalog(&dir, &selection, &book_url)
}

/// Resolve the selected descriptor before asking for the actual host's consent.
pub fn wasm_source_video_preview(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    choice_id: String,
) -> Result<VideoQuality, String> {
    let asset = wasm_sources::video::select(&dir, &selection, &book_url, &choice_id)?;
    Ok(asset.quality().clone())
}

pub fn video_timeline(ticket: String) -> Result<VideoTimeline, String> {
    crate::data::video_playback::timeline(&ticket)
}

/// Issue a local, temporary player URL for one reviewed media choice.
pub fn wasm_source_play_video(
    dir: String,
    selection: WasmSourceSelection,
    book_url: String,
    choice_id: String,
    approved_host: String,
    consent: bool,
) -> Result<String, String> {
    if !consent {
        return Err("video.permission".into());
    }
    let started = std::time::Instant::now();
    let result =
        wasm_sources::video::select(&dir, &selection, &book_url, &choice_id).and_then(|asset| {
            if approved_host.is_empty() || asset.quality().host != approved_host {
                return Err("video.stale".into());
            }
            crate::data::video_playback::open(asset)
        });
    wasm_sources::health::record(
        &dir,
        &selection.source_id,
        &selection.expected_sha256,
        "source_playback",
        result.as_ref().err().map(String::as_str),
        started.elapsed(),
    );
    result
}

/// Parse a user-selected caption file in memory. No library entry is created.
pub fn video_local_subtitles(bytes: Vec<u8>) -> Result<Vec<VideoCue>, String> {
    crate::domain::video::subtitles::parse(&bytes)
}

/// Load one explicitly selected subtitle track from the active video.
pub fn video_source_subtitles(ticket: String, index: u32) -> Result<Vec<VideoCue>, String> {
    crate::data::video_playback::subtitles(&ticket, index as usize)
}

/// Revoke a playback URL. Safe to repeat during player teardown.
/// Native-only handoff. A remote browser must never start a connection
/// to the server's LAN or learn a second playback capability.
pub fn video_external(ticket: String, position_ms: u32, approved: bool) -> Result<String, String> {
    crate::data::video_playback::destinations::external(&ticket, position_ms, approved)
}

pub fn video_cast(
    ticket: String,
    device_url: String,
    position_ms: u32,
    approved: bool,
) -> Result<String, String> {
    crate::data::video_playback::destinations::cast(&ticket, &device_url, position_ms, approved)
}

pub fn video_destination_control(
    handle: String,
    action: String,
    position_ms: u32,
) -> Result<(), String> {
    crate::data::video_playback::destinations::control(&handle, &action, position_ms)
}

pub fn video_destination_revoke(handle: String) -> Result<(), String> {
    crate::data::video_playback::destinations::revoke_destination(&handle)
}

/// A single playback-scoped origin. Reading a request never contacts it.
pub fn video_redirect_origin(dir: String, ticket: String) -> Result<Option<String>, String> {
    crate::data::video_playback::redirect_origin(&dir, &ticket)
}

/// Resolve only a pending redirect for this profile and current ticket.
pub fn video_redirect_decision(
    dir: String,
    ticket: String,
    origin: String,
    approved: bool,
) -> Result<(), String> {
    crate::data::video_playback::redirect_decision(&dir, &ticket, &origin, approved)
}

pub fn close_video(ticket: String) -> Result<(), String> {
    crate::data::video_playback::close(&ticket)
}

/// Extended projection. The older function keeps returning select menus only.
pub fn wasm_source_filter_fields(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<Vec<WasmFilterField>, String> {
    wasm_sources::source_filter_fields(&dir, &selection)
}

/// Discover guest-owned choices without granting network or account access.
pub fn wasm_source_filters(
    dir: String,
    selection: WasmSourceSelection,
) -> Result<Vec<WasmSourceFilter>, String> {
    wasm_sources::source_filters(&dir, &selection)
}

/// Request one filtered guest page. Supply a listing or a search query.
pub fn wasm_source_filtered_books(
    dir: String,
    selection: WasmSourceSelection,
    listing_id: Option<String>,
    query: Option<String>,
    page: u32,
    filters: Vec<WasmFilterValue>,
) -> Result<WasmBookPage, String> {
    wasm_sources::source_filtered_books(&dir, &selection, listing_id, query, page, filters)
}

pub fn wasm_source_book_list(
    dir: String,
    source_id: String,
    listing_id: String,
    page: u32,
) -> Result<WasmBookPage, String> {
    wasm_sources::source_book_list(&dir, &source_id, &listing_id, page)
}

pub fn wasm_source_search(
    dir: String,
    source_id: String,
    query: String,
    page: u32,
) -> Result<WasmBookPage, String> {
    wasm_sources::source_search(&dir, &source_id, &query, page)
}

pub fn wasm_source_catalog(
    dir: String,
    source_id: String,
    expected_sha256: String,
    book_key: String,
) -> Result<WasmSourceCatalog, String> {
    wasm_sources::source_catalog_checked(
        &dir,
        &source_id,
        &expected_sha256,
        &book_key,
        true,
        &|| false,
    )
}

pub fn wasm_source_book_details(
    dir: String,
    source_id: String,
    book_key: String,
) -> Result<WasmBookDetails, String> {
    wasm_sources::source_book_details(&dir, &source_id, &book_key)
}

pub fn wasm_source_chapters(
    dir: String,
    source_id: String,
    book_key: String,
    page: Option<u32>,
) -> Result<WasmChapterPage, String> {
    wasm_sources::source_chapters(&dir, &source_id, &book_key, page)
}

pub fn wasm_source_chapter_content(
    dir: String,
    source_id: String,
    chapter_key: String,
) -> Result<Vec<WasmChapterPageContent>, String> {
    wasm_sources::source_chapter_content(&dir, &source_id, &chapter_key)
}

pub fn wasm_source_fetch_cover(
    dir: String,
    source_id: String,
    url: String,
) -> Result<Vec<u8>, String> {
    wasm_sources::source_fetch_cover(&dir, &source_id, &url)
}

pub fn wasm_source_get_settings(
    dir: String,
    source_id: String,
) -> Result<Vec<WasmSettingEntry>, String> {
    wasm_sources::source_get_settings(&dir, &source_id)
}

pub fn wasm_source_set_setting(
    dir: String,
    source_id: String,
    key: String,
    value: String,
) -> Result<(), String> {
    wasm_sources::source_set_setting(&dir, &source_id, key, value)
}

pub fn wasm_source_clear_session(
    dir: String,
    source_id: String,
    expected_sha256: String,
) -> Result<(), String> {
    wasm_sources::clear_session(&dir, &source_id, &expected_sha256)
}

pub fn wasm_source_merge_cookies(
    dir: String,
    source_id: String,
    cookies: Vec<WasmCookie>,
) -> Result<(), String> {
    wasm_sources::source_merge_cookies(&dir, &source_id, cookies)
}

/// User agent used by the Rust HTTP client for source requests. Native WebView
/// challenge screens should use the same value so clearance cookies stay valid.
pub fn wasm_source_user_agent() -> String {
    omnira_source_host::http::DEFAULT_USER_AGENT.to_string()
}

/// Read the default, global, per-source, and effective User-Agent configuration.
pub fn wasm_source_user_agent_config(
    dir: String,
    source_id: Option<String>,
) -> Result<WasmUserAgentConfig, String> {
    wasm_sources::source_user_agent_config(&dir, source_id.as_deref())
}

/// Set or clear (`None` or blank) the per-source or global User-Agent override.
pub fn wasm_source_set_user_agent(
    dir: String,
    source_id: Option<String>,
    user_agent: Option<String>,
) -> Result<WasmUserAgentConfig, String> {
    wasm_sources::source_set_user_agent(&dir, source_id.as_deref(), user_agent.as_deref())
}

/// Load a persisted streamed book snapshot for instant cold-start reopening.
pub fn wasm_source_cached_book(
    dir: String,
    source_id: String,
    expected_sha256: String,
    book_url: String,
) -> Result<Option<WasmCachedBook>, String> {
    wasm_sources::source_cached_book(&dir, &source_id, &expected_sha256, &book_url)
}

/// Persist a completed streamed book snapshot across app restarts.
pub fn wasm_source_store_cached_book(
    dir: String,
    source_id: String,
    expected_sha256: String,
    book: WasmCachedBook,
) -> Result<(), String> {
    wasm_sources::source_store_cached_book(&dir, &source_id, &expected_sha256, book)
}

/// Invalidate one persisted streamed book snapshot (e.g., on manual refresh).
pub fn wasm_source_invalidate_cached_book(
    dir: String,
    source_id: String,
    book_url: String,
) -> Result<(), String> {
    wasm_sources::source_invalidate_cached_book(&dir, &source_id, &book_url)
}

/// Inspect or clear persisted streamed book snapshots across all sources
/// without touching cookies, sessions, or saved library books.
pub fn wasm_source_book_cache_stats(
    dir: String,
    clear: bool,
) -> Result<WasmBookCacheStats, String> {
    wasm_sources::source_book_cache_stats(&dir, clear)
}

/// Inspect or clear cached cover images (in-memory thumbnails and disk cover cache)
/// without touching cookies, sessions, or saved library book covers.
pub fn wasm_source_cover_cache_stats(
    dir: String,
    clear: bool,
) -> Result<WasmCoverCacheStats, String> {
    wasm_sources::source_cover_cache_stats(&dir, clear)
}

/// Approve one bounded, single-use handoff for this installation and account.
pub fn wasm_source_begin_webview(
    dir: String,
    source_id: String,
    url: String,
) -> Result<String, String> {
    wasm_sources::source_begin_webview(&dir, &source_id, &url)
}

/// Consume the receipt issued before opening a native WebView.
pub fn wasm_source_cache_webview_checked(
    dir: String,
    source_id: String,
    url: String,
    final_url: String,
    body: String,
    cookies: Vec<WasmCookie>,
    receipt: String,
) -> Result<(), String> {
    wasm_sources::source_cache_webview_checked(
        &dir, &source_id, &url, &final_url, body, cookies, &receipt,
    )
}

/// Legacy wire shape. An unbound solution can never identify the account
/// that opened the browser, so it always fails with source.conflict.
pub fn wasm_source_cache_webview(
    dir: String,
    source_id: String,
    url: String,
    final_url: String,
    body: String,
    cookies: Vec<WasmCookie>,
) -> Result<(), String> {
    wasm_source_cache_webview_checked(dir, source_id, url, final_url, body, cookies, String::new())
}

/// Native legacy import is write-only. The server migrates its own vault.
pub fn import_cloud_credential(db: String, key: String, value: String) -> Result<(), String> {
    crate::data::credentials::import(&db, &key, value)
}

pub fn kv_get_all(db: String) -> Result<Vec<KvEntry>, String> {
    kv::get_all(&db)
}

/// The headless server imports only its own legacy file during prefs_get_all.
pub fn kv_import(db: String, entries: Vec<KvEntry>) -> Result<(), String> {
    kv::import_legacy(&db, kv::LegacySource::Native, entries)
}

pub fn kv_native_imported(db: String) -> Result<bool, String> {
    kv::imported(&db, kv::LegacySource::Native)
}

/// Native Flutter startup only. A missing snapshot requires the OS migration.
pub fn kv_native_initial(db: String) -> Result<Option<Vec<KvEntry>>, String> {
    kv::native_initial(&db)
}

pub fn kv_native_previously_active(db: String) -> Result<bool, String> {
    kv::native_previously_active(&db)
}

pub fn kv_set(
    db: String,
    key: String,
    value_type: String,
    value_json: String,
) -> Result<(), String> {
    kv::set(&db, key, value_type, value_json)
}

pub fn kv_remove(db: String, key: String) -> Result<(), String> {
    kv::remove(&db, key)
}

pub fn kv_clear(db: String, prefix: String, allow_list: Option<Vec<String>>) -> Result<(), String> {
    kv::clear(&db, prefix, allow_list)
}

use crate::data::translations;
use crate::domain::translations::{TranslationRecord, TranslationSummary, TranslationView};

pub fn translation_save(
    db: String,
    entry: TranslationRecord,
    original: Option<String>,
) -> Result<(), String> {
    translations::save(&db, entry, original)
}

pub fn translation_read_view(
    db: String,
    book_id: u32,
    chapter_index: u32,
) -> Result<Option<TranslationView>, String> {
    translations::read_view(&db, book_id, chapter_index)
}

pub fn translation_find_text(
    db: String,
    book_id: u32,
    chapter_index: u32,
    revision: String,
    query: String,
    from_utf16: u32,
    limit: u32,
) -> Result<SearchPage, String> {
    translations::find_text(
        &db,
        book_id,
        chapter_index,
        &revision,
        &query,
        from_utf16,
        limit,
    )
}

pub fn translation_get(
    db: String,
    book_id: u32,
    chapter_index: u32,
    matching: bool,
) -> Result<Option<TranslationRecord>, String> {
    translations::get(&db, book_id, chapter_index, matching)
}

pub fn translation_list(
    db: String,
    book_id: Option<u32>,
) -> Result<Vec<TranslationSummary>, String> {
    translations::list(&db, book_id)
}

pub fn translation_review_delete(
    db: String,
    expected: TranslationSummary,
) -> Result<String, String> {
    translations::review_delete(&db, expected)
}

pub fn translation_delete_reviewed(
    db: String,
    expected: TranslationSummary,
    preview_id: String,
) -> Result<(), String> {
    translations::delete_reviewed(&db, expected, preview_id)
}

pub fn translation_delete(
    db: String,
    book_id: u32,
    chapter_index: Option<u32>,
) -> Result<(), String> {
    translations::delete(&db, book_id, chapter_index)
}

use crate::data::reviews;
use crate::domain::reviews::ReviewRecord;

pub fn review_get(
    db: String,
    book_id: u32,
    chapter_index: Option<u32>,
) -> Result<Option<ReviewRecord>, String> {
    reviews::get(&db, book_id, chapter_index)
}

pub fn review_change(
    db: String,
    expected: Option<ReviewRecord>,
    replacement: Option<ReviewRecord>,
) -> Result<(), String> {
    reviews::change(&db, expected, replacement)
}

pub fn review_save(db: String, entry: ReviewRecord) -> Result<(), String> {
    reviews::save(&db, entry)
}

pub fn review_delete(db: String, book_id: u32, chapter_index: Option<u32>) -> Result<(), String> {
    reviews::delete(&db, book_id, chapter_index)
}

pub fn chapter_reviews(db: String, book_id: u32) -> Result<Vec<ReviewRecord>, String> {
    reviews::chapters(&db, book_id)
}

pub fn chapter_review_count(db: String, book_id: u32) -> Result<u32, String> {
    reviews::chapter_count(&db, book_id)
}

use crate::data::{quote_export, quotes};
use crate::domain::quotes::{QuoteExports, QuoteRecord};

pub fn quote_list(db: String, query: Option<String>) -> Result<Vec<QuoteRecord>, String> {
    quotes::list(&db, query)
}

pub fn quote_count(db: String) -> Result<u32, String> {
    quotes::count(&db)
}

pub fn quote_save(db: String, entry: QuoteRecord) -> Result<QuoteRecord, String> {
    quotes::save(&db, entry)
}

pub fn quote_delete(db: String, id: String, updated_at_ms: i64) -> Result<(), String> {
    quotes::delete(&db, &id, updated_at_ms)
}

pub fn quote_exports(
    db: String,
    id: String,
    updated_at_ms: i64,
    background: u32,
    foreground: u32,
    accent: u32,
) -> Result<QuoteExports, String> {
    quote_export::export(&db, &id, updated_at_ms, background, foreground, accent)
}

use crate::data::category_rules;
use crate::domain::category_rules::{
    CategoryApplicationReview, CategoryOverview, CategoryRuleRecord, RuleApplication,
};

use crate::domain::category_rules::{CategoryOrder, CategoryResetReview, DefaultCategory};

pub fn category_order(db: String) -> Result<CategoryOrder, String> {
    category_rules::order::load(&db)
}

pub fn category_reorder(
    db: String,
    expected: CategoryOrder,
    ids: Vec<u32>,
    show_empty: bool,
) -> Result<CategoryOrder, String> {
    category_rules::order::save(&db, expected, ids, show_empty)
}

pub fn category_reset_review(db: String) -> Result<CategoryResetReview, String> {
    category_rules::reset::preview(&db)
}

pub fn category_reset_apply(db: String, preview_id: String, undo: bool) -> Result<(), String> {
    category_rules::reset::apply(&db, &preview_id, undo)
}

pub fn category_default(db: String) -> Result<DefaultCategory, String> {
    category_rules::default_category(&db)
}
pub fn category_choose_default(
    db: String,
    expected: i64,
    choice: i64,
) -> Result<DefaultCategory, String> {
    category_rules::choose_default(&db, expected, choice)
}
pub fn category_pending(db: String, book_id: u32) -> Result<bool, String> {
    category_rules::pending_choice(&db, book_id)
}
pub fn category_finish(db: String, book_id: u32, category_id: Option<u32>) -> Result<(), String> {
    category_rules::finish_choice(&db, book_id, category_id)
}

pub fn category_pending_batch(db: String, books: Vec<u32>) -> Result<Vec<u32>, String> {
    category_rules::pending_batch(&db, books)
}

pub fn category_finish_batch(
    db: String,
    books: Vec<u32>,
    category_id: Option<u32>,
    expected_name: Option<String>,
) -> Result<(), String> {
    category_rules::finish_batch(&db, books, category_id, expected_name)
}

pub fn category_overview(db: String, book_id: Option<u32>) -> Result<CategoryOverview, String> {
    category_rules::overview(&db, book_id)
}

pub fn category_rule_save(
    db: String,
    entry: CategoryRuleRecord,
) -> Result<CategoryRuleRecord, String> {
    category_rules::save(&db, entry)
}

pub fn category_rule_delete(db: String, id: String, updated_at_ms: i64) -> Result<(), String> {
    category_rules::delete(&db, &id, updated_at_ms)
}

/// Compute the rule set and the changes the reader is about to approve.
pub fn review_category_rules(db: String) -> Result<CategoryApplicationReview, String> {
    category_rules::review_application(&db)
}

pub fn apply_category_rules_reviewed(
    db: String,
    preview_id: String,
) -> Result<RuleApplication, String> {
    category_rules::apply_reviewed(&db, &preview_id)
}

pub fn apply_category_rules(db: String) -> Result<RuleApplication, String> {
    category_rules::apply(&db)
}

use crate::data::collection_page;
use crate::domain::collection_page::{
    AnnotationEntry, ChapterEntry, ChapterPage, ChapterQuery, ChapterText, QuoteSummary,
    ShelfWindow,
};

pub fn shelf_window(db: String, query: ShelfQuery, offset: u32) -> Result<ShelfWindow, String> {
    collection_page::shelf_window(&db, query, offset)
}

/// Seek in catalog order. The caller must still check that the returned
/// title and ordinal belong to the book currently on display.
pub fn adjacent_chapter(
    db: String,
    book_id: u32,
    anchor: u32,
    forward: bool,
    unread_only: bool,
    offline_only: bool,
    skip_repeat: bool,
) -> Result<Option<ChapterEntry>, String> {
    collection_page::adjacent_chapter(
        &db,
        book_id,
        anchor,
        forward,
        unread_only,
        offline_only,
        skip_repeat,
    )
}

pub fn chapter_page(db: String, query: ChapterQuery) -> Result<ChapterPage, String> {
    collection_page::chapter_page(&db, query)
}

pub fn chapter_text(
    db: String,
    book_id: u32,
    index: u32,
    offset: u32,
    limit: u32,
) -> Result<ChapterText, String> {
    collection_page::chapter_text(&db, book_id, index, offset, limit)
}

pub fn category_page(
    db: String,
    book_id: Option<u32>,
    offset: u32,
    limit: u32,
) -> Result<Vec<CategoryEntry>, String> {
    collection_page::category_page(&db, book_id, offset, limit)
}

pub fn category_rule_page(
    db: String,
    offset: u32,
    limit: u32,
) -> Result<Vec<CategoryRuleRecord>, String> {
    collection_page::category_rule_page(&db, offset, limit)
}

pub fn preview_category_rules(db: String) -> Result<RuleApplication, String> {
    collection_page::preview_category_rules(&db)
}

pub fn quote_page(
    db: String,
    query: Option<String>,
    include_text: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<QuoteSummary>, String> {
    collection_page::quote_page(&db, query, include_text, offset, limit)
}

#[allow(clippy::too_many_arguments)]
pub fn annotation_search_page(
    db: String,
    book_id: u32,
    index: Option<u32>,
    query: String,
    color: Option<u32>,
    notes_only: bool,
    include_text: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<AnnotationEntry>, String> {
    crate::data::annotations::annotation_search_page(
        &db,
        book_id,
        index,
        query,
        color,
        notes_only,
        include_text,
        offset,
        limit,
    )
}

pub fn annotation_page(
    db: String,
    book_id: Option<u32>,
    index: Option<u32>,
    include_text: bool,
    offset: u32,
    limit: u32,
) -> Result<Vec<AnnotationEntry>, String> {
    collection_page::annotation_page(&db, book_id, index, include_text, offset, limit)
}

use crate::data::shelf_query;
use crate::domain::category_rules::CategoryEntry;
use crate::domain::shelf_query::{ShelfQuery, ShelfSnapshot};

use crate::domain::shelf_query::BookOrganization;

pub fn book_organization(db: String, book_id: u32) -> Result<BookOrganization, String> {
    shelf_query::organization(&db, book_id)
}
pub fn organize_books(
    db: String,
    book_ids: Vec<u32>,
    archived: Option<bool>,
    pinned: Option<bool>,
) -> Result<(), String> {
    shelf_query::organize(&db, book_ids, archived, pinned)
}

pub fn shelf_query(db: String, query: ShelfQuery) -> Result<ShelfSnapshot, String> {
    measured_query(&db, "shelf_query", || shelf_query::query(&db, query))
}

/// Whole author-label match, scoped to the saved book's current shelf.
pub fn shelf_by_author(
    db: String,
    book_id: u32,
    author: String,
    archived: bool,
    limit: u32,
) -> Result<ShelfSnapshot, String> {
    shelf_query::by_author(&db, book_id, &author, archived, limit)
}

pub fn shelf_page(db: String, ids: Vec<u32>) -> Result<Vec<BookSummary>, String> {
    measured_query(&db, "shelf_page", || shelf_query::page(&db, ids))
}

pub fn shelf_random(db: String) -> Result<Option<BookSummary>, String> {
    shelf_query::random(&db)
}

pub fn shelf_selection_categories(db: String, ids: Vec<u32>) -> Result<Vec<CategoryEntry>, String> {
    shelf_query::selection_categories(&db, ids)
}

use crate::data::reading_rules;
use crate::domain::reading_preferences::{ReadingPreferences, ReadingServer};
use crate::domain::reading_rules::{
    ChapterPreload, ChapterPreloadEntry, OpenedChapter, PreparedChapter, RuleBook, RuleChange,
    RuleKind, TextRule,
};
use crate::domain::similar_titles::{self, SimilarCandidate, SimilarPlan, SimilarQuery};

pub fn similar_plan(query: SimilarQuery) -> Result<SimilarPlan, String> {
    similar_titles::plan(&query)
}

pub fn similar_rank(
    query: SimilarQuery,
    original_url: Option<String>,
    matches: Vec<SimilarCandidate>,
) -> Result<Vec<u32>, String> {
    similar_titles::rank(&query, original_url, matches)
}

pub fn similar_titles(db: String, query: SimilarQuery) -> Result<Vec<u32>, String> {
    crate::data::similar_titles::find(&db, query)
}

pub fn reading_rule_books(
    db: String,
    kind: RuleKind,
    query: String,
    offset: u32,
) -> Result<Vec<RuleBook>, String> {
    reading_rules::books(&db, kind, &query, offset)
}

/// Compare two already rendered, bounded previews without opening a library.
pub fn reading_rule_changes(before: String, after: String) -> Result<Vec<RuleChange>, String> {
    crate::domain::reading_rules::changes(&before, &after)
}

pub fn reading_rule_preview(entry: TextRule, text: String) -> Result<String, String> {
    crate::domain::reading_rules::preview(entry, &text)
}

/// The same ordered transforms used by reading and translation, with an
/// optional unsaved edit and a small sample. No provider is contacted.
pub fn reading_rule_set_preview(
    db: String,
    text: String,
    book_id: Option<u32>,
    glossary: bool,
    draft: Option<TextRule>,
    revision: i64,
) -> Result<String, String> {
    reading_rules::preview_set(&db, &text, book_id, glossary, draft, revision)
}

pub fn reading_cleanup_presets() -> Vec<TextRule> {
    crate::domain::reading_rules::cleanup_presets()
}

/// Prepare a single bounded local chapter without a private translation.
pub fn preload_reader_chapter(
    db: String,
    id: u32,
    index: u32,
) -> Result<Option<ChapterPreload>, String> {
    crate::data::reading::preload(&db, id, index)
}

/// A changed edition or ruleset requires a regular open.
pub fn open_preloaded_chapter(
    db: String,
    id: u32,
    index: u32,
    identity: String,
) -> Result<Option<ChapterPreloadEntry>, String> {
    crate::data::reading::resume_preload(&db, id, index, &identity)
}

/// Read the chapter, its resume position and matching translation together.
pub fn open_reader_chapter(db: String, id: u32, index: u32) -> Result<OpenedChapter, String> {
    crate::data::reading::open(&db, id, index, true)
}

pub fn read_prepared_chapter(db: String, id: u32, index: u32) -> Result<PreparedChapter, String> {
    crate::data::reading::chapter(&db, id, index)
}

/// Read one local PNG from exactly the chapter revision shown to the reader.
pub fn image_book_layout(
    db: String,
    book_id: u32,
    incognito: bool,
) -> Result<ImageBookLayoutState, String> {
    if incognito {
        return Err("imageLayout.unavailable".into());
    }
    crate::data::chapter_images::book_layout(&db, book_id)
}

pub fn save_image_book_layout(
    db: String,
    book_id: u32,
    revision: String,
    layout: Option<ImageBookLayout>,
    incognito: bool,
) -> Result<ImageBookLayoutState, String> {
    if incognito {
        return Err("imageLayout.unavailable".into());
    }
    crate::data::chapter_images::save_book_layout(&db, book_id, &revision, layout)
}

pub fn read_chapter_image(
    db: String,
    id: u32,
    index: u32,
    sequence: u32,
    revision: String,
) -> Result<Vec<u8>, String> {
    crate::data::chapter_images::page(&db, id, index, sequence, &revision)
}

/// Optional lossless reader preview. The revision always names the original.
pub fn read_trimmed_chapter_image(
    db: String,
    id: u32,
    index: u32,
    sequence: u32,
    revision: String,
) -> Result<Vec<u8>, String> {
    crate::data::chapter_images::trimmed_page(&db, id, index, sequence, &revision)
}

pub fn prepare_text(
    db: String,
    book_id: u32,
    text: String,
    glossary: bool,
) -> Result<String, String> {
    crate::data::reading::prepare(&db, book_id, text, glossary)
}

pub fn reading_preferences(db: String) -> Result<ReadingPreferences, String> {
    reading_rules::load(&db)
}

/// Resolve the reset precondition even if a damaged rule cannot be decoded.
pub fn reading_rules_revision(db: String) -> Result<i64, String> {
    reading_rules::revision(&db)
}

pub fn reading_rule_put(
    db: String,
    entry: TextRule,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    reading_rules::put(&db, entry, revision)
}

pub fn reading_rules_set_enabled(
    db: String,
    ids: Vec<String>,
    enabled: bool,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    reading_rules::set_enabled(&db, ids, enabled, revision)
}

pub fn reading_rule_remove(
    db: String,
    id: String,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    reading_rules::remove(&db, id, revision)
}

pub fn reading_rule_move(
    db: String,
    id: String,
    direction: i32,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    reading_rules::move_entry(&db, id, direction, revision)
}

pub fn reading_server_set(
    db: String,
    server: Option<ReadingServer>,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    reading_rules::set_server(&db, server, revision)
}

pub fn reading_reset(db: String, revision: i64) -> Result<ReadingPreferences, String> {
    reading_rules::reset(&db, revision)
}

use crate::data::downloads;
use crate::domain::downloads::{
    DownloadAction, DownloadChallenge, DownloadQueue, DownloadSelection,
};

use crate::domain::storage::{LibraryClearReview, StoragePage, StoragePreview};

/// An omitted approval only reviews the backup. The second call must carry
/// the exact token and the same current, full portable backup.
pub fn storage_clear_books(
    db: String,
    path: String,
    preview_id: Option<String>,
) -> Result<LibraryClearReview, String> {
    let path = std::path::Path::new(&path);
    if restore::legacy_path(path) {
        return Err("libraryClear.backup".into());
    }
    let file = crate::data::ownership::open_guarded(path, std::fs::OpenOptions::new().read(true))
        .map_err(|_| "libraryClear.backup")?;
    crate::data::backup::clear_books(&db, file, preview_id.as_deref())
}

pub fn cover_cache_size(db: String, clear: bool) -> Result<u32, String> {
    wasm_sources::cover_cache_size(&db, clear)
}

pub fn storage_reindex(db: String, categories: bool, approved: bool) -> Result<(), String> {
    downloads::storage::reindex(&db, categories, approved)
}

pub fn storage_list(db: String, cursor: Option<String>, limit: u32) -> Result<StoragePage, String> {
    measured_query(&db, "storage_list", || {
        downloads::storage::list(&db, cursor.as_deref(), limit)
    })
}

pub fn storage_all_preview(db: String) -> Result<StoragePreview, String> {
    measured_query(&db, "storage_all_preview", || {
        downloads::storage::all_preview(&db)
    })
}

pub fn storage_clear_all(db: String, preview_id: String) -> Result<u32, String> {
    measured_query(&db, "storage_clear_all", || {
        downloads::storage::clear_all(&db, &preview_id)
    })
}

pub fn storage_preview(
    db: String,
    book_id: Option<u32>,
    only_read_chapters: bool,
) -> Result<StoragePreview, String> {
    measured_query(&db, "storage_preview", || {
        downloads::storage::preview(&db, book_id, only_read_chapters)
    })
}

pub fn storage_cleanup(
    db: String,
    book_id: Option<u32>,
    only_read_chapters: bool,
    preview_id: String,
) -> Result<u32, String> {
    measured_query(&db, "storage_cleanup", || {
        downloads::storage::cleanup(&db, book_id, only_read_chapters, &preview_id)
    })
}

pub fn cover_accent(db: String, id: u32) -> Result<Option<u32>, String> {
    crate::data::cover::accent(&db, id)
}

pub fn downloads_delay(db: String) -> Result<u32, String> {
    downloads::delay(&db)
}

pub fn downloads_set_delay(db: String, expected: u32, milliseconds: u32) -> Result<(), String> {
    downloads::set_delay(&db, expected, milliseconds)
}

pub fn downloads_load(db: String) -> Result<DownloadQueue, String> {
    downloads::load(&db)
}

/// Inspect the current selection on demand without expanding every queue snapshot.
pub fn downloads_pending_chapters(db: String, book_id: u32) -> Result<Vec<u32>, String> {
    downloads::pending_chapters(&db, book_id)
}

/// Enqueue only unchanged rows from the same reviewed Updates selection.
pub fn queue_reviewed_updates(
    db: String,
    entries: Vec<ReviewedUpdate>,
) -> Result<DownloadQueue, String> {
    downloads::add_reviewed_updates(&db, entries)
}

/// Check the displayed chapter revision and bind consent to the local copies.
pub fn review_download_eviction(
    db: String,
    book_id: u32,
    chapters: Vec<u32>,
    read_revision: String,
) -> Result<String, String> {
    downloads::review_eviction(&db, book_id, chapters, &read_revision)
}

pub fn evict_reviewed_downloads(
    db: String,
    book_id: u32,
    chapters: Vec<u32>,
    review: String,
) -> Result<DownloadQueue, String> {
    downloads::evict_reviewed(&db, book_id, chapters, &review)
}

pub fn downloads_add(
    db: String,
    book_id: u32,
    chapters: Vec<u32>,
) -> Result<DownloadQueue, String> {
    downloads::add(&db, book_id, chapters)
}

/// Pair each ordinal with the opaque token from the same health finding.
/// Queue replacements without evicting any locally readable text.
pub fn downloads_repair(
    db: String,
    book_id: u32,
    chapters: Vec<u32>,
    tokens: Vec<String>,
) -> Result<DownloadQueue, String> {
    downloads::repair(&db, book_id, chapters, tokens)
}

/// Select missing chapters from at most one page of shelf IDs in SQLite.
/// The caller can stop between pages and starts the worker after acceptance.
pub fn downloads_add_books(
    db: String,
    book_ids: Vec<u32>,
    unread_only: bool,
) -> Result<DownloadSelection, String> {
    downloads::add_books(&db, book_ids, unread_only)
}

pub fn downloads_exclude(
    db: String,
    book_id: u32,
    chapters: Vec<u32>,
) -> Result<DownloadQueue, String> {
    downloads::exclude(&db, book_id, chapters)
}

/// One digest per job at the displayed revision. No internal attempt IDs,
/// request data or permissions leave the download owner.
pub fn downloads_review_controls(
    db: String,
    revision: i64,
    book_ids: Vec<u32>,
) -> Result<Vec<String>, String> {
    downloads::review_controls(&db, revision, book_ids)
}

pub fn downloads_control_reviewed(
    db: String,
    operation: DownloadAction,
    book_id: u32,
    review: String,
) -> Result<DownloadQueue, String> {
    downloads::control_reviewed(&db, operation, book_id, &review)
}

pub fn downloads_clear_reviewed(db: String, revision: i64) -> Result<DownloadQueue, String> {
    downloads::clear_reviewed(&db, revision)
}

pub fn downloads_control(
    db: String,
    operation: DownloadAction,
    book_id: Option<u32>,
) -> Result<DownloadQueue, String> {
    downloads::control(&db, operation, book_id)
}

pub fn downloads_work(db: String, dir: String) -> Result<DownloadQueue, String> {
    downloads::work(&db, &dir)
}

/// Idle frames need neither an inventory nor a bridge allocation.
pub fn downloads_poll(db: String, revision: i64) -> Result<Option<DownloadQueue>, String> {
    downloads::poll(&db, revision)
}

/// The native WebView or server owns the authorization step. Re-check the
/// job before accepting a solution from a previously opened verification UI.
pub fn downloads_verify(db: String, expected: DownloadChallenge) -> Result<DownloadQueue, String> {
    downloads::resume_after_challenge(&db, &expected)
}

use crate::data::{reader_fonts, reader_paper};
use crate::domain::reader_font::{ReaderFontInfo, ReaderFontPage, ReaderFontQuery};

/// Prepare the exact, bounded PNG the reader can review before publication.
pub fn reader_paper_prepare(bytes: Vec<u8>) -> Result<Vec<u8>, String> {
    reader_paper::prepare(&bytes)
}

pub fn reader_paper_selection(db: String) -> Result<Option<String>, String> {
    reader_paper::selection(&db)
}

pub fn reader_paper_read(db: String, expected: String) -> Result<Vec<u8>, String> {
    reader_paper::read(&db, &expected)
}

pub fn reader_paper_replace(
    db: String,
    expected: Option<String>,
    bytes: Vec<u8>,
) -> Result<String, String> {
    reader_paper::replace(&db, expected.as_deref(), &bytes)
}

pub fn reader_paper_remove(db: String, expected: String) -> Result<(), String> {
    reader_paper::remove(&db, &expected)
}

pub fn reader_font_catalog(db: String, query: ReaderFontQuery) -> Result<ReaderFontPage, String> {
    reader_fonts::google::catalog(&db, query)
}

pub fn reader_font_preview(
    db: String,
    family: String,
    variant: String,
    script: String,
) -> Result<Vec<u8>, String> {
    reader_fonts::google::preview(&db, &family, &variant, &script)
}

/// Render a fixed specimen, or return None for a cancelled preview.
pub fn reader_font_preview_request(
    db: String,
    family: String,
    variant: String,
    script: String,
    operation_id: String,
) -> Result<Option<Vec<u8>>, String> {
    reader_fonts::google::preview_request(&db, &family, &variant, &script, &operation_id)
}

pub fn reader_font_preview_cancel(db: String, operation_id: String) -> Result<(), String> {
    reader_fonts::google::preview_cancel(&db, &operation_id)
}

pub fn reader_font_download(
    db: String,
    family: String,
    variant: String,
) -> Result<ReaderFontInfo, String> {
    reader_fonts::google::download(&db, &family, &variant)
}

pub fn reader_font_download_request(
    db: String,
    family: String,
    variant: String,
    operation_id: String,
) -> Result<Option<ReaderFontInfo>, String> {
    reader_fonts::google::download_request(&db, &family, &variant, &operation_id)
}

pub fn reader_font_download_cancel(db: String, operation_id: String) -> Result<(), String> {
    reader_fonts::google::download_cancel(&db, &operation_id)
}

pub fn reader_font_favorite(db: String, family: String, value: bool) -> Result<(), String> {
    reader_fonts::google::favorite(&db, &family, value)
}

pub fn reader_font_deselect(db: String, digest: String) -> Result<(), String> {
    reader_fonts::deselect(&db, &digest)
}

pub fn reader_font_forget(db: String, digest: String) -> Result<(), String> {
    reader_fonts::google::forget(&db, &digest)
}

pub fn reader_font_keep(db: String, digest: String) -> Result<(), String> {
    reader_fonts::google::keep_import(&db, &digest)
}

pub fn reader_font_save(
    db: String,
    data: Vec<u8>,
    digest: Option<String>,
) -> Result<ReaderFontInfo, String> {
    reader_fonts::save(&db, &data, digest.as_deref())
}

pub fn reader_font_read(
    db: String,
    digest: String,
    name: Option<String>,
    size: Option<u32>,
) -> Result<Option<Vec<u8>>, String> {
    reader_fonts::read(&db, &digest, name.as_deref(), size)
}

pub fn reader_font_collect(db: String, keep: Vec<String>) -> Result<(), String> {
    reader_fonts::collect(&db, &keep)
}

pub fn validate_wave(header: Vec<u8>, size: u32) -> Result<(), String> {
    crate::domain::waveform::validate(&header, size)
}

use crate::data::{cloud_sync, drive, drive::DrivePreview};
use crate::domain::cloud_sync::{CloudChoice, CloudStrategy, CloudSyncState};
use crate::domain::drive::{DriveAuthorization, DriveBackupChoice, DriveFile, DriveProgress};

pub fn cloud_load(db: String, platform: String) -> Result<CloudSyncState, String> {
    cloud_sync::load(&db, platform)
}

pub fn cloud_revision(db: String) -> Result<i64, String> {
    cloud_sync::revision(&db)
}

pub fn cloud_enqueue_snapshot(db: String, revision: i64) -> Result<CloudSyncState, String> {
    cloud_sync::enqueue_snapshot(&db, revision)
}

pub fn cloud_set_strategy(
    db: String,
    strategy: CloudStrategy,
    revision: i64,
) -> Result<CloudSyncState, String> {
    cloud_sync::set_strategy(&db, strategy, revision)
}

pub fn cloud_resolve(
    db: String,
    id: String,
    choice: CloudChoice,
    revision: i64,
) -> Result<CloudSyncState, String> {
    cloud_sync::resolve(&db, id, choice, revision)
}

pub fn cloud_register_device(
    db: String,
    name: String,
    platform: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    cloud_sync::register_device(&db, name, platform, revision)
}

pub fn cloud_rename_device(
    db: String,
    id: String,
    name: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    cloud_sync::rename_device(&db, id, name, revision)
}

pub fn cloud_revoke_device(
    db: String,
    id: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    cloud_sync::revoke_device(&db, id, revision)
}

pub fn cloud_sync_queue(
    db: String,
    url: String,
    anon_key: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    cloud_sync::sync_queue(&db, url, anon_key, revision)
}

pub fn cloud_sync_library(
    db: String,
    url: String,
    anon_key: String,
    include_manifest: bool,
    revision: i64,
) -> Result<CloudSyncState, String> {
    cloud_sync::sync_library(&db, url, anon_key, include_manifest, revision)
}

pub fn cloud_reset(db: String, revision: i64) -> Result<CloudSyncState, String> {
    cloud_sync::reset(&db, revision)
}

pub fn drive_configure(
    db: String,
    client_id: String,
    account_label: String,
    revision: i64,
) -> Result<CloudSyncState, String> {
    drive::configure(&db, &client_id, &account_label, revision)
}

pub fn drive_begin(db: String, revision: i64, reply: String) -> Result<DriveAuthorization, String> {
    drive::begin(&db, revision, &reply)
}

pub fn drive_cancel_authorization(db: String, revision: i64) -> Result<CloudSyncState, String> {
    drive::cancel_authorization(&db, revision)
}

pub fn drive_exchange(
    db: String,
    callback: String,
    client_secret: Option<String>,
    revision: i64,
) -> Result<CloudSyncState, String> {
    drive::exchange(&db, &callback, client_secret.as_deref(), revision)
}

pub fn drive_save_token(
    db: String,
    access_token: String,
    refresh_token: Option<String>,
    revision: i64,
) -> Result<CloudSyncState, String> {
    drive::save_token(&db, &access_token, refresh_token.as_deref(), revision)
}

pub fn drive_refresh(
    db: String,
    client_secret: Option<String>,
    revision: i64,
) -> Result<CloudSyncState, String> {
    drive::refresh(&db, client_secret.as_deref(), revision)
}

pub fn drive_disconnect(db: String, revision: i64) -> Result<CloudSyncState, String> {
    drive::disconnect(&db, revision)
}

pub fn drive_list(db: String) -> Result<Vec<DriveFile>, String> {
    drive::list(&db)
}

pub fn drive_backup_choices(db: String) -> Result<Vec<DriveBackupChoice>, String> {
    drive::backup_choices(&db)
}

pub fn drive_preview_choice(
    db: String,
    file_id: String,
    transfer: String,
    revision: String,
) -> Result<DrivePreview, String> {
    drive::preview_choice(&db, &file_id, &transfer, &revision)
}

pub fn drive_delete_choice(db: String, file_id: String, revision: String) -> Result<(), String> {
    drive::delete_choice(&db, &file_id, &revision)
}

pub fn drive_upload(db: String, transfer: String) -> Result<DriveFile, String> {
    drive::upload(&db, &transfer)
}

/// Upload only with the account revision confirmed on the approval screen.
pub fn drive_upload_checked(
    db: String,
    transfer: String,
    revision: i64,
) -> Result<DriveFile, String> {
    drive::upload_checked(&db, &transfer, revision)
}

pub fn drive_preview(
    db: String,
    file_id: String,
    transfer: String,
) -> Result<DrivePreview, String> {
    drive::preview(&db, &file_id, &transfer)
}

pub fn drive_apply(db: String, token: String) -> Result<RestoreReport, String> {
    drive::apply(&db, &token)
}

pub fn drive_discard(db: String, token: String) -> Result<(), String> {
    drive::discard(&db, &token)
}

pub fn drive_delete(db: String, file_id: String) -> Result<(), String> {
    drive::delete(&db, &file_id)
}

pub fn drive_cancel(db: String, transfer: String) -> Result<(), String> {
    drive::cancel(&db, &transfer)
}

pub fn drive_progress(db: String, transfer: String) -> Result<Option<DriveProgress>, String> {
    drive::progress(&db, &transfer)
}

/// Native Windows startup only. The server acquires its own launcher lease.
pub fn device_vault_claim_profile(db: String) -> Result<(), String> {
    #[cfg(windows)]
    {
        crate::data::library_access::claim_desktop(&db)
    }
    #[cfg(not(windows))]
    {
        let _ = db;
        Err("profile.unavailable".into())
    }
}

/// Windows only. Authenticate the other launcher's credential before
/// handing the protected profile to the regular native unlock screen.
pub fn device_vault_unlock_profile(db: String, secret: String) -> Result<bool, String> {
    #[cfg(windows)]
    {
        crate::data::library_access::claim_desktop_with_pin(&db, secret)
    }
    #[cfg(not(windows))]
    {
        let _ = (db, secret);
        Err("profile.unavailable".into())
    }
}

// The mobile OS vault holds this opaque key, never a provider credential.
// These three functions are native-only and have no web RPC equivalent.
pub fn device_vault_slot(db: String) -> Result<String, String> {
    crate::data::credentials::device::slot(&db)
}

pub fn device_vault_create(db: String) -> Result<String, String> {
    crate::data::credentials::device::create(&db)
}

pub fn device_vault_unlock(db: String, encoded: String) -> Result<(), String> {
    crate::data::credentials::device::unlock(&db, encoded)
}

use crate::data::source_comparison;
use crate::domain::source_comparison::{ComparisonSource, SourceComparison};

pub fn wasm_compare_start(
    dir: String,
    query: String,
    sources: Vec<ComparisonSource>,
    current_source_id: Option<String>,
) -> Result<String, String> {
    source_comparison::start(&dir, &query, sources, current_source_id)
}

pub fn wasm_compare_poll(
    dir: String,
    token: String,
    challenge_id: Option<String>,
    verified: Option<bool>,
) -> Result<SourceComparison, String> {
    source_comparison::poll(&dir, &token, challenge_id, verified)
}

pub fn wasm_compare_cancel(dir: String, token: String) -> Result<(), String> {
    source_comparison::cancel(&dir, &token)
}

use crate::data::translation_service;
use crate::domain::translation_service::{
    NextTranslation, TranslationAction, TranslationConnectionStatus, TranslationModel,
    TranslationRequest, TranslationState, TranslationTaskRecord,
};

pub fn translation_models(
    db: String,
    provider: String,
    endpoint: String,
    api_key: String,
) -> Result<Vec<TranslationModel>, String> {
    translation_service::models::available(&db, provider, endpoint, api_key)
}

pub fn translation_test_connection(
    db: String,
    provider: String,
    endpoint: String,
    api_key: String,
) -> Result<TranslationConnectionStatus, String> {
    translation_service::models::test_connection(&db, provider, endpoint, api_key, None)
}

pub fn translation_test_connection_v2(
    db: String,
    provider: String,
    endpoint: String,
    api_key: String,
    model: Option<String>,
) -> Result<TranslationConnectionStatus, String> {
    translation_service::models::test_connection(&db, provider, endpoint, api_key, model)
}

/// Approve only the current track's subtitle text at this settings revision.
pub fn translation_subtitle_approve(
    db: String,
    revision: i64,
    api_key: String,
    consent: bool,
) -> Result<String, String> {
    if !consent {
        return Err("translation.rejected".into());
    }
    crate::data::translation_service::catalog::approve_subtitles(&db, revision, api_key)
}

pub fn translation_subtitle_revoke(db: String, token: String) -> Result<(), String> {
    crate::data::translation_service::catalog::revoke(&db, &token)
}

pub fn translation_subtitle_text(
    db: String,
    token: String,
    texts: Vec<String>,
) -> Result<Vec<String>, String> {
    crate::data::translation_service::catalog::translate_subtitles(&db, &token, texts)
}

pub fn translation_catalog_approve(
    db: String,
    revision: i64,
    titles: bool,
    descriptions: bool,
    api_key: String,
) -> Result<String, String> {
    crate::data::translation_service::catalog::approve(&db, revision, titles, descriptions, api_key)
}

pub fn translation_catalog_revoke(db: String, token: String) -> Result<(), String> {
    crate::data::translation_service::catalog::revoke(&db, &token)
}

pub fn translation_catalog_text(
    db: String,
    token: String,
    description: bool,
    texts: Vec<String>,
) -> Result<Vec<String>, String> {
    crate::data::translation_service::catalog::translate(&db, &token, description, texts)
}

pub fn translation_review_next(
    db: String,
    book_id: u32,
    chapter_index: u32,
    revision: i64,
) -> Result<Option<NextTranslation>, String> {
    translation_service::review_next(&db, book_id, chapter_index, revision)
}

pub fn translation_enqueue_next(
    db: String,
    request: TranslationRequest,
    foreground_job: String,
    identity: String,
) -> Result<TranslationState, String> {
    translation_service::enqueue_next(&db, request, foreground_job, identity)
}

pub fn translation_start_exclusive(
    db: String,
    request: TranslationRequest,
    replace_existing: bool,
) -> Result<TranslationState, String> {
    translation_service::start_exclusive(&db, request, replace_existing)
}
pub fn translation_inspect(
    db: String,
    book_id: Option<u32>,
    chapter_index: Option<u32>,
    replace_existing: bool,
) -> Result<TranslationState, String> {
    translation_service::inspect(&db, book_id, chapter_index, replace_existing)
}
pub fn translation_search_page(
    db: String,
    book_id: Option<u32>,
    query: String,
    chapter_number: Option<u32>,
    offset: u32,
    limit: u32,
    inspect_stored: bool,
) -> Result<Vec<TranslationSummary>, String> {
    translations::search_page(
        &db,
        book_id,
        query,
        chapter_number,
        offset,
        limit,
        inspect_stored,
    )
}

pub fn translation_page(
    db: String,
    book_id: Option<u32>,
    offset: u32,
    limit: u32,
    inspect_stored: bool,
) -> Result<Vec<TranslationSummary>, String> {
    translations::page(&db, book_id, offset, limit, inspect_stored)
}
pub fn cloud_status(db: String) -> Result<CloudSyncState, String> {
    cloud_sync::status(&db)
}

pub fn translation_start(
    db: String,
    request: TranslationRequest,
) -> Result<TranslationState, String> {
    translation_service::start(&db, request)
}

pub fn translation_state(db: String) -> Result<TranslationState, String> {
    translation_service::state(&db)
}

/// Compare the exact reviewed background records and clear only those jobs.
/// Saved translations are independent of queue history.
pub fn translation_clear_reviewed(
    db: String,
    tasks: Vec<TranslationTaskRecord>,
) -> Result<TranslationState, String> {
    translation_service::clear_reviewed(&db, tasks)
}

pub fn translation_control(
    db: String,
    action: TranslationAction,
    id: Option<String>,
    api_key: Option<String>,
) -> Result<TranslationState, String> {
    translation_service::control(&db, action, id, api_key)
}

pub fn translation_result(db: String, id: String) -> Result<String, String> {
    translation_service::result(&db, &id)
}

/// Pairs paragraph bounds in UTF-16 code units for lazy two-column readers.
pub fn translation_bilingual_columns(
    original: String,
    translated: String,
) -> Result<Vec<u32>, String> {
    crate::domain::translation_service::bilingual_columns(original, translated)
}

pub fn translation_bilingual(original: String, translated: String) -> Result<String, String> {
    crate::domain::translation_service::bilingual(original, translated)
}

use crate::data::{speech_profiles, speech_service};
use crate::domain::{
    speech_profiles::{SpeechProfile, SpeechProfiles},
    speech_service::{
        SpeechCacheCoverage, SpeechCacheInventory, SpeechDownloadReview, SpeechMetadata,
        SpeechServer,
    },
};

pub fn speech_profiles_load(db_path: String) -> Result<SpeechProfiles, String> {
    speech_profiles::load(&db_path)
}

pub fn speech_profile_save(
    db_path: String,
    profile: SpeechProfile,
    expected_revision: i64,
) -> Result<SpeechProfiles, String> {
    speech_profiles::save(&db_path, profile, expected_revision)
}

pub fn speech_profile_select(
    db_path: String,
    id: Option<String>,
    expected_revision: i64,
) -> Result<SpeechProfiles, String> {
    speech_profiles::select(&db_path, id, expected_revision)
}

pub fn speech_profile_delete(
    db_path: String,
    id: String,
    expected_revision: i64,
) -> Result<SpeechProfiles, String> {
    speech_profiles::delete(&db_path, &id, expected_revision)
}

/// Current eligibility for an exact local v2 position. Returns 0 for
/// ineligible, 1 for a unique heading and 2 for an ambiguous heading.
pub fn speech_legacy_matches(
    db: String,
    book_id: u32,
    index: u32,
    title: String,
) -> Result<u32, String> {
    collection_page::speech_legacy_matches(&db, book_id, index, &title)
}

pub fn speech_find_text(
    text: String,
    query: String,
    from_utf16: u32,
    limit: u32,
) -> Result<SearchPage, String> {
    crate::domain::speech_service::find_text(&text, &query, from_utf16, limit)
}

pub fn speech_passage_ends(text: String) -> Result<Vec<u32>, String> {
    crate::domain::speech_service::passage_ends(&text)
}

pub fn speech_validate(server: SpeechServer) -> Result<SpeechServer, String> {
    speech_service::validate(server)
}

/// Only native callers can resolve protected device keys. The web adapter
/// rejects this operation before constructing a network request.
pub fn speech_authenticated(
    db: String,
    server: SpeechServer,
    passage: String,
    action: String,
    approved: bool,
    request_id: String,
    secret: String,
) -> Result<Vec<u8>, String> {
    crate::data::speech_service::authenticated(
        &db, server, passage, &action, approved, request_id, secret,
    )
}

pub fn speech_discover(
    server: SpeechServer,
    kind: String,
    approved: bool,
    request_id: String,
) -> Result<Vec<String>, String> {
    crate::data::speech_service::discover(server, &kind, approved, request_id)
}

pub fn speech_discover_authenticated(
    server: SpeechServer,
    kind: String,
    approved: bool,
    request_id: String,
    secret: String,
) -> Result<Vec<String>, String> {
    crate::data::speech_service::discover_authenticated(server, &kind, approved, request_id, secret)
}

pub fn speech_probe_authenticated(
    server: SpeechServer,
    passage: String,
    approved: bool,
    request_id: String,
    secret: String,
) -> Result<SpeechMetadata, String> {
    crate::data::speech_service::probe_authenticated(server, passage, approved, request_id, secret)
}

pub fn speech_cache(
    db: String,
    server: SpeechServer,
    passage: String,
    action: String,
    approved: bool,
    request_id: String,
) -> Result<Vec<u8>, String> {
    speech_service::cache(&db, server, passage, &action, approved, request_id)
}

/// Only an exact, previously inspected revision can remove shared audio.
/// This local operation never sends a passage to the voice server.
pub fn speech_cache_chapter(
    db: String,
    server: SpeechServer,
    passage: String,
    platform: String,
    review: Option<String>,
) -> Result<SpeechCacheCoverage, String> {
    speech_service::cache_chapter(&db, server, passage, platform, review)
}

/// An earlier approved download can fill clips shared by later chapters.
/// Only the same or a smaller set of missing clips is eligible.
pub fn speech_cache_reviewed_plan(
    db: String,
    server: SpeechServer,
    passage: String,
    platform: String,
    approval: Option<String>,
) -> Result<SpeechDownloadReview, String> {
    speech_service::cache_reviewed_plan(&db, server, passage, platform, approval)
}

pub fn speech_cache_inventory(db: String) -> Result<SpeechCacheInventory, String> {
    speech_service::cache_inventory(&db)
}

pub fn speech_clear_inventory(db: String, revision: String) -> Result<(), String> {
    speech_service::clear_inventory(&db, &revision)
}

/// Review downloaded WAVs modified at least this many full days ago.
pub fn speech_aged_inventory(db: String, days: u32) -> Result<SpeechCacheInventory, String> {
    speech_service::aged_inventory(&db, days)
}

pub fn speech_clear_aged_inventory(db: String, days: u32, revision: String) -> Result<(), String> {
    speech_service::clear_aged_inventory(&db, days, &revision)
}

pub fn speech_cache_size(db: String, clear: bool) -> Result<u32, String> {
    speech_service::cache_size(&db, clear)
}

/// Return one utterance per missing clip. Rendering still requires its
/// own approved speech request and validates the cache again on write.
pub fn speech_cache_download_plan(
    db: String,
    server: SpeechServer,
    passage: String,
    platform: String,
) -> Result<Vec<u32>, String> {
    speech_service::cache_download_plan(&db, server, passage, platform)
}

pub fn speech_cache_plan(passage: String, platform: String) -> Result<Vec<u32>, String> {
    speech_service::cache_plan(&passage, &platform)
}

pub fn speech_render(
    server: SpeechServer,
    passage: String,
    approved: bool,
    request_id: String,
) -> Result<Vec<u8>, String> {
    speech_service::render(server, passage, approved, request_id)
}

pub fn speech_probe(
    server: SpeechServer,
    passage: String,
    approved: bool,
    request_id: String,
) -> Result<SpeechMetadata, String> {
    speech_service::probe(server, passage, approved, request_id)
}

pub fn speech_cancel(request_id: String) -> Result<(), String> {
    speech_service::cancel(&request_id)
}

use crate::data::sync_config;
use crate::domain::sync_config::{SyncConfigView, SyncDefaults, SyncSettingsPatch};

pub fn sync_config_load(
    db: String,
    defaults: Option<SyncDefaults>,
) -> Result<SyncConfigView, String> {
    sync_config::load(&db, defaults)
}
pub fn sync_config_restore_defaults(
    db: String,
    revision: i64,
    defaults: SyncDefaults,
) -> Result<SyncConfigView, String> {
    sync_config::restore_defaults(&db, revision, defaults)
}

pub fn sync_config_update(
    db: String,
    revision: i64,
    patch: SyncSettingsPatch,
) -> Result<SyncConfigView, String> {
    sync_config::update(&db, revision, patch)
}
pub fn sync_config_probe(
    db: String,
    revision: i64,
    url: String,
    anon_key: Option<String>,
) -> Result<(), String> {
    sync_config::probe(&db, revision, &url, anon_key.as_deref())
}

pub fn sync_config_project(
    db: String,
    revision: i64,
    url: String,
    anon_key: Option<String>,
) -> Result<SyncConfigView, String> {
    sync_config::project(&db, revision, url, anon_key)
}
pub fn sync_config_import(
    db: String,
    revision: i64,
    text: String,
) -> Result<SyncConfigView, String> {
    sync_config::import(&db, revision, text)
}
pub fn sync_config_clear(db: String, revision: i64) -> Result<SyncConfigView, String> {
    sync_config::clear(&db, revision)
}
pub fn sync_config_export(db: String, revision: i64) -> Result<String, String> {
    sync_config::export(&db, revision)
}
use crate::data::cloud_sync::personal as personal_sync;
use crate::domain::personal_sync::{
    PersonalBookmarkReview, PersonalProvider, PersonalReader, PersonalRecovery,
    PersonalRecoveryOptions, PersonalSelection, PersonalStatus, PersonalTrigger,
};

pub fn personal_sync_status(db: String) -> Result<PersonalStatus, String> {
    personal_sync::status(&db)
}

pub fn personal_sync_configure(
    db: String,
    revision: i64,
    url: String,
    key: String,
    config_text: Option<String>,
) -> Result<PersonalStatus, String> {
    personal_sync::configure(&db, revision, url, key, config_text)
}

pub fn personal_sync_probe(
    db: String,
    revision: i64,
    url: String,
    key: Option<String>,
) -> Result<(), String> {
    personal_sync::probe(&db, revision, url, key)
}

pub fn personal_sync_export(db: String, revision: i64) -> Result<String, String> {
    personal_sync::export(&db, revision)
}

pub fn personal_sync_link(
    db: String,
    revision: i64,
    approved_url: String,
) -> Result<PersonalStatus, String> {
    personal_sync::link(&db, revision, approved_url)
}

pub fn personal_sync_sign_in(
    db: String,
    revision: i64,
    approved_url: String,
    login: CommunityLogin,
) -> Result<PersonalStatus, String> {
    personal_sync::sign_in(&db, revision, approved_url, login)
}

pub fn personal_sync_disconnect(
    db: String,
    revision: i64,
    clear: bool,
) -> Result<PersonalStatus, String> {
    personal_sync::disconnect(&db, revision, clear)
}

pub fn personal_sync_activate(
    db: String,
    revision: i64,
    provider: PersonalProvider,
) -> Result<PersonalStatus, String> {
    personal_sync::activate(&db, revision, provider)
}

pub fn personal_sync_select(
    db: String,
    revision: i64,
    selection: PersonalSelection,
    approved_url: String,
) -> Result<PersonalStatus, String> {
    personal_sync::select(&db, revision, selection, approved_url)
}

pub fn personal_sync_recover(
    db: String,
    revision: i64,
    approved_url: String,
    preview_id: Option<String>,
) -> Result<PersonalRecovery, String> {
    personal_sync::recover(&db, revision, &approved_url, preview_id.as_deref())
}

/// Read only bounded labels and counts for eligible titles. A legacy
/// recovery token cannot authorize a selected recovery or vice versa.
pub fn personal_sync_recovery_options(
    db: String,
    revision: i64,
    approved_url: String,
) -> Result<Option<PersonalRecoveryOptions>, String> {
    personal_sync::recovery_options(&db, revision, &approved_url).map(Some)
}

pub fn personal_sync_recover_selected(
    db: String,
    revision: i64,
    approved_url: String,
    preview_id: String,
    slots: Vec<u32>,
) -> Result<PersonalRecovery, String> {
    personal_sync::recover_selected(&db, revision, &approved_url, &preview_id, slots)
}

/// Read-only, bounded bookmark comparison. Older servers have no review operation.
pub fn personal_sync_review_bookmarks(
    db: String,
    revision: i64,
    approved_url: String,
    offset: u32,
) -> Result<Option<PersonalBookmarkReview>, String> {
    personal_sync::review_bookmarks(&db, revision, &approved_url, offset).map(Some)
}

pub fn personal_sync_resolve_bookmarks(
    db: String,
    revision: i64,
    approved_url: String,
    preview_id: String,
    keep: Vec<u32>,
    remove: Vec<u32>,
) -> Result<PersonalStatus, String> {
    personal_sync::resolve_bookmarks(&db, revision, &approved_url, &preview_id, keep, remove)
}

pub fn personal_sync_run(
    db: String,
    revision: i64,
    approved_url: String,
    trigger: PersonalTrigger,
    wifi: bool,
    reader: Option<PersonalReader>,
) -> Result<PersonalStatus, String> {
    personal_sync::run(&db, revision, approved_url, trigger, wifi, reader)
}

pub fn personal_sync_cancel(db: String) {
    personal_sync::cancel(&db)
}

pub fn personal_sync_schema() -> String {
    include_str!("data/cloud_sync/personal/setup.sql").to_owned()
}

pub fn personal_sync_web_dav_url(folder: String) -> Result<String, String> {
    personal_sync::web_dav_url(&folder)
}

pub fn personal_sync_web_dav(
    db: String,
    revision: i64,
    url: String,
    username: String,
    password: String,
) -> Result<PersonalStatus, String> {
    personal_sync::web_dav(&db, revision, url, username, password)
}

pub fn cloud_sync_configured_queue(
    db: String,
    revision: i64,
    config_revision: i64,
    approved_url: String,
) -> Result<CloudSyncState, String> {
    cloud_sync::sync_configured(&db, revision, config_revision, &approved_url, None)
}

pub fn cloud_sync_configured_library(
    db: String,
    revision: i64,
    config_revision: i64,
    approved_url: String,
    include_manifest: bool,
) -> Result<CloudSyncState, String> {
    cloud_sync::sync_configured(
        &db,
        revision,
        config_revision,
        &approved_url,
        Some(include_manifest),
    )
}

use crate::data::tracking;
use crate::domain::tracking::{
    Tracker, TrackerInfo, TrackerTitle, TrackingAuthorization, TrackingChange, TrackingLinkedBook,
    TrackingProgressItem, TrackingSignIn, TrackingSyncPolicy,
};

pub fn tracking_linked(
    db: String,
    tracker: Tracker,
    revision: String,
) -> Result<Vec<TrackingLinkedBook>, String> {
    tracking::linked(&db, tracker, &revision)
}

/// Read stored entries only. Review does not contact a tracking service.
pub fn tracking_review_progress(
    db: String,
    tracker: Tracker,
    revision: String,
    book_ids: Vec<u32>,
) -> Result<Vec<TrackingProgressItem>, String> {
    tracking::review_progress(&db, tracker, &revision, book_ids)
}

/// One explicitly approved forward update and its committed account revision.
pub fn tracking_send_progress(
    db: String,
    tracker: Tracker,
    revision: String,
    item: TrackingProgressItem,
) -> Result<String, String> {
    tracking::send_progress(&db, tracker, &revision, item)
}

pub fn tracking_sync_policy(
    db: String,
    action: String,
    enabled: bool,
    minutes: u32,
    wifi: bool,
) -> Result<TrackingSyncPolicy, String> {
    tracking::sync_policy(&db, &action, enabled, minutes, wifi)
}

pub fn tracking_sync_reviewed(
    db: String,
    action: String,
    expected: TrackingSyncPolicy,
    enabled: bool,
    minutes: u32,
    wifi: bool,
) -> Result<TrackingSyncPolicy, String> {
    tracking::sync_reviewed(&db, &action, &expected, enabled, minutes, wifi)
}

pub fn tracking_record_network(
    db: String,
    book_id: u32,
    chapter: i32,
    total: i32,
    incognito: bool,
    wifi_connected: bool,
) -> Result<(), String> {
    tracking::record_network(&db, book_id, chapter, total, incognito, wifi_connected)
}

pub fn tracking_accounts(db: String, book_id: Option<u32>) -> Result<Vec<TrackerInfo>, String> {
    tracking::accounts(&db, book_id)
}
pub fn tracking_origin(address: String) -> Result<String, String> {
    tracking::origin(&address)
}
pub fn tracking_connect(db: String, input: TrackingSignIn) -> Result<(), String> {
    tracking::connect(&db, input)
}
pub fn tracking_authorize(
    db: String,
    tracker: Tracker,
    client_id: String,
    reply: String,
) -> Result<TrackingAuthorization, String> {
    tracking::authorize(&db, tracker, &client_id, &reply)
}
pub fn tracking_finish(db: String, attempt_id: String) -> Result<(), String> {
    tracking::finish(&db, &attempt_id)
}
pub fn tracking_cancel(db: String, attempt_id: String) -> Result<(), String> {
    tracking::cancel(&db, &attempt_id)
}
pub fn tracking_search(
    db: String,
    tracker: Tracker,
    revision: String,
    query: String,
) -> Result<Vec<TrackerTitle>, String> {
    tracking::search(&db, tracker, &revision, &query)
}
pub fn tracking_change(db: String, change: TrackingChange) -> Result<(), String> {
    tracking::change(&db, change)
}
pub fn tracking_record(
    db: String,
    book_id: u32,
    chapter: i32,
    total: i32,
    incognito: bool,
) -> Result<(), String> {
    tracking::record(&db, book_id, chapter, total, incognito)
}

/// One-time import from a native platform vault. The server handles its own
/// migration and never accepts credentials through this operation.
pub fn tracking_import(db: String, tracker: Tracker, legacy: String) -> Result<bool, String> {
    tracking::import(&db, tracker, legacy)
}

use crate::data::community_translations;
use crate::domain::community_translations::{
    CommunityChapter, CommunityTranslation, CommunityTranslationRequest,
};

pub fn community_translation_endpoint(db: String) -> Result<String, String> {
    community_translations::endpoint(&db)
}

pub fn community_translation_health(db: String, approved_endpoint: String) -> Result<(), String> {
    community_translations::health(&db, &approved_endpoint)
}

pub fn community_translation_prepare(
    db: String,
    dir: String,
    book_id: u32,
    chapter_index: u32,
) -> Result<CommunityChapter, String> {
    community_translations::prepare(&db, &dir, book_id, chapter_index)
}

pub fn community_translation_run(
    db: String,
    dir: String,
    request: CommunityTranslationRequest,
) -> Result<Vec<CommunityTranslation>, String> {
    community_translations::run(&db, &dir, request)
}

use crate::data::community;
use crate::domain::community::{
    AdminUserItem, BadgeCatalogItem, CharacterArtItem, CloudProfile, CommunityAnnouncementDraft,
    CommunityArtDraft, CommunityBookDraft, CommunityBookItem, CommunityChapterItem,
    CommunityGlossaryDraft, CommunityHubSnapshot, CommunityLogin, CommunityModeration,
    CommunityPluginDraft, CommunityProfilePatch, CommunityProofDraft, CommunityReviewDraft,
    CommunitySpend, DailyCheckinResult, DeveloperPluginItem, DiscordDestination, DiscordPost,
    DonationLeaderboardEntry, FeaturePluginItem, LeaderboardEntry, PaymentProofItem, ProfileSocial,
    ProfileSummary, RemoteAchievementItem, RemoteBookReviewItem, RemoteChapterReviewItem,
    RemoteGlossaryEntry, SpiritStoneTransaction, TitleShelf,
};

pub fn community_hub(db: String) -> Result<CommunityHubSnapshot, String> {
    community::hub(&db)
}

pub fn community_own_donation(
    db: String,
    profile_id: String,
) -> Result<Option<DonationLeaderboardEntry>, String> {
    community::own_donation(&db, &profile_id)
}

pub fn community_own_rank(
    db: String,
    profile_id: String,
) -> Result<Option<LeaderboardEntry>, String> {
    community::own_rank(&db, &profile_id)
}

pub fn community_discord_online(db: String) -> Result<Option<i64>, String> {
    community::discord_online(&db)
}

pub fn community_profile_summary(
    db: String,
    today: u32,
    account_level: i64,
    account_xp: i64,
) -> Result<ProfileSummary, String> {
    community::profile_summary(&db, today, account_level, account_xp)
}

pub fn community_profile_social(db: String, profile_id: String) -> Result<ProfileSocial, String> {
    community::profile_social(&db, &profile_id)
}

pub fn community_post_profile_comment(
    db: String,
    profile_id: String,
    text: String,
    approved: bool,
) -> Result<(), String> {
    community::post_profile_comment(&db, &profile_id, &text, approved)
}

pub fn community_profile_avatar(
    db: String,
    profile_id: String,
    url: String,
    approved: bool,
) -> Result<Vec<u8>, String> {
    community::profile_avatar(&db, &profile_id, &url, approved)
}

pub fn community_profile_cover(
    db: String,
    profile_id: String,
    url: String,
    approved: bool,
) -> Result<Vec<u8>, String> {
    community::profile_cover(&db, &profile_id, &url, approved)
}

pub fn community_profile(db: String, force_refresh: bool) -> Result<Option<CloudProfile>, String> {
    community::profile(&db, force_refresh)
}

pub fn community_sign_in(db: String, input: CommunityLogin) -> Result<CloudProfile, String> {
    community::sign_in(&db, input)
}

/// Bind the submitted form to the Auth project shown to the reader.
pub fn community_login_at(
    db: String,
    input: CommunityLogin,
    signup: bool,
    revision: i64,
    approved_url: String,
) -> Result<Option<CloudProfile>, String> {
    community::login_at(&db, input, signup, revision, &approved_url)
}

pub fn community_sign_up(
    db: String,
    input: CommunityLogin,
) -> Result<Option<CloudProfile>, String> {
    community::sign_up(&db, input)
}

pub fn community_sign_out(db: String) -> Result<(), String> {
    community::sign_out(&db)
}

pub fn community_change_password(
    db: String,
    profile_id: String,
    current_password: String,
    new_password: String,
) -> Result<(), String> {
    crate::data::community::change_password(&db, &profile_id, current_password, new_password)
}

pub fn community_reset_password(db: String, email: String) -> Result<(), String> {
    community::reset_password(&db, email)
}

pub fn community_reset_password_at(
    db: String,
    email: String,
    revision: i64,
    approved_url: String,
) -> Result<(), String> {
    community::reset_password_at(&db, email, revision, &approved_url)
}

pub fn community_update_profile(
    db: String,
    input: CommunityProfilePatch,
) -> Result<CloudProfile, String> {
    community::update_profile(&db, input)
}

pub fn community_reading_leaderboard(
    db: String,
    limit: i32,
    offset: i32,
) -> Result<Vec<LeaderboardEntry>, String> {
    community::reading_leaderboard(&db, limit, offset)
}

pub fn community_donation_leaderboard(
    db: String,
    limit: i32,
    offset: i32,
) -> Result<Vec<DonationLeaderboardEntry>, String> {
    community::donation_leaderboard(&db, limit, offset)
}

pub fn community_sync_reviewed_reading_stats(
    db: String,
    today: u32,
    approved: bool,
    speed_approved: bool,
    approval: String,
) -> Result<(), String> {
    community::sync_reviewed_reading_stats(&db, today, approved, speed_approved, &approval)
}

pub fn community_sync_reading_stats_with_speed(
    db: String,
    today: u32,
    approved: bool,
    speed_approved: bool,
) -> Result<(), String> {
    community::sync_reading_stats_with_speed(&db, today, approved, speed_approved)
}

pub fn community_sync_reading_stats(db: String, today: u32, approved: bool) -> Result<(), String> {
    community::sync_reading_stats(&db, today, approved)
}

pub fn community_books(
    db: String,
    query: Option<String>,
    limit: i32,
) -> Result<Vec<CommunityBookItem>, String> {
    community::books(&db, query, limit)
}

pub fn community_chapters(
    db: String,
    book_id: String,
) -> Result<Vec<CommunityChapterItem>, String> {
    community::chapters(&db, book_id)
}

pub fn community_chapter_content(db: String, chapter_id: String) -> Result<String, String> {
    community::chapter_content(&db, chapter_id)
}

pub fn community_publish_book(
    db: String,
    input: CommunityBookDraft,
) -> Result<CommunityBookItem, String> {
    community::publish_book(&db, input)
}

pub fn community_rate_chapter(db: String, chapter_id: String, rating: i32) -> Result<(), String> {
    community::rate_chapter(&db, chapter_id, rating)
}

pub fn community_art(db: String, limit: i32) -> Result<Vec<CharacterArtItem>, String> {
    community::art(&db, limit)
}

use crate::domain::art_generation::{self, ArtModel};

pub fn art_models() -> Vec<ArtModel> {
    art_generation::models()
}

/// Only native callers can submit a one-use Google catalog credential.
pub fn art_available_models(secret: String, approved: bool) -> Result<Vec<ArtModel>, String> {
    crate::data::art_generation::available_models(secret, approved)
}

pub fn art_prompt(
    address: String,
    character: String,
    book: String,
    style: String,
    input: String,
) -> Result<String, String> {
    art_generation::prompt(&address, &character, &book, &style, &input)
}

pub fn art_generate(
    address: String,
    model: String,
    prompt: String,
    approved: bool,
    request_id: String,
) -> Result<Vec<u8>, String> {
    crate::data::art_generation::generate(&address, &model, &prompt, approved, &request_id, None)
}

pub fn art_generate_authenticated(
    address: String,
    model: String,
    prompt: String,
    approved: bool,
    request_id: String,
    secret: String,
) -> Result<Vec<u8>, String> {
    crate::data::art_generation::generate(
        &address,
        &model,
        &prompt,
        approved,
        &request_id,
        Some(secret),
    )
}

pub fn art_cancel(request_id: String) -> Result<(), String> {
    crate::data::art_generation::cancel(&request_id)
}

pub fn community_discord_destination(db: String) -> Result<DiscordDestination, String> {
    community::discord_destination(&db)
}

pub fn community_discord_message(
    kind: String,
    username: String,
    title: String,
    detail: String,
    number: i32,
    titles: Vec<String>,
) -> Result<String, String> {
    community::discord::message(&kind, &username, &title, &detail, number, &titles)
}

pub fn community_discord_image(image: Vec<u8>) -> Result<Vec<u8>, String> {
    community::discord_image(&image)
}

pub fn community_discord_post(db: String, post: DiscordPost, image: Vec<u8>) -> Result<(), String> {
    community::discord_post(&db, post, &image)
}

pub fn community_art_for_book(
    db: String,
    book_title: String,
    approved: bool,
) -> Result<Vec<CharacterArtItem>, String> {
    community::art_for_book(&db, book_title, approved)
}

pub fn community_art_detail(
    db: String,
    art_id: String,
    approved_url: String,
    approved: bool,
) -> Result<Vec<u8>, String> {
    community::art_detail(&db, art_id, approved_url, approved)
}

pub fn community_report_art(
    db: String,
    art_id: String,
    reason: String,
    approved: bool,
) -> Result<(), String> {
    community::report_art(&db, art_id, reason, approved)
}

pub fn community_artwork(db: String, art_id: String) -> Result<Vec<u8>, String> {
    community::artwork(&db, art_id)
}

pub fn community_submit_art(
    db: String,
    input: CommunityArtDraft,
) -> Result<CharacterArtItem, String> {
    community::submit_art(&db, input)
}

pub fn community_toggle_like(db: String, art_id: String) -> Result<bool, String> {
    community::toggle_like(&db, art_id)
}

pub fn community_plugins(db: String) -> Result<Vec<FeaturePluginItem>, String> {
    community::plugins(&db)
}

pub fn community_badges(db: String) -> Result<Vec<BadgeCatalogItem>, String> {
    community::badges(&db)
}

pub fn community_transactions(
    db: String,
    limit: i32,
) -> Result<Vec<SpiritStoneTransaction>, String> {
    community::transactions(&db, limit)
}

pub fn community_check_in(db: String) -> Result<DailyCheckinResult, String> {
    community::check_in(&db)
}

/// Use only the account and project reviewed for this daily check-in.
pub fn community_claim_check_in(
    db: String,
    approval: String,
) -> Result<DailyCheckinResult, String> {
    community::claim_check_in(&db, &approval)
}

pub fn community_titles(db: String) -> Result<TitleShelf, String> {
    community::titles(&db)
}

pub fn community_equip_title(
    db: String,
    scope: String,
    title_id: Option<String>,
) -> Result<(), String> {
    community::equip_title(&db, &scope, title_id)
}

pub fn community_purchase_title(
    db: String,
    scope: String,
    title_id: String,
    cost: i64,
) -> Result<i64, String> {
    community::purchase_title(&db, &scope, &title_id, cost)
}

/// Preview the local signed-in identity and recipient before opening a form.
pub fn community_review_submission(
    db: String,
    kind: String,
) -> Result<crate::domain::community::CommunityReviewApproval, String> {
    community::review_submission(&db, &kind)
}

pub fn community_spend(db: String, input: CommunitySpend) -> Result<i64, String> {
    community::spend(&db, input)
}

pub fn community_submit_proof(db: String, input: CommunityProofDraft) -> Result<(), String> {
    community::submit_proof(&db, input)
}

pub fn community_developer_plugins(db: String) -> Result<Vec<DeveloperPluginItem>, String> {
    community::developer_plugins(&db)
}

pub fn community_register_plugin(
    db: String,
    input: CommunityPluginDraft,
) -> Result<DeveloperPluginItem, String> {
    community::register_plugin(&db, input)
}

pub fn community_pending_proofs(db: String) -> Result<Vec<PaymentProofItem>, String> {
    community::pending_proofs(&db)
}

pub fn community_review_proof(db: String, input: CommunityModeration) -> Result<(), String> {
    community::review_proof(&db, input)
}

pub fn community_pending_art(db: String) -> Result<Vec<CharacterArtItem>, String> {
    community::pending_art(&db)
}

pub fn community_review_art(db: String, input: CommunityModeration) -> Result<(), String> {
    community::review_art(&db, input)
}

pub fn community_admin_users(
    db: String,
    search: Option<String>,
    limit: i32,
) -> Result<Vec<AdminUserItem>, String> {
    community::admin_users(&db, search, limit)
}

pub fn community_assign_badge(db: String, user_id: String, badge_id: String) -> Result<(), String> {
    community::assign_badge(&db, user_id, badge_id)
}

pub fn community_announce(db: String, input: CommunityAnnouncementDraft) -> Result<(), String> {
    community::announce(&db, input)
}

pub fn community_book_reviews(
    db: String,
    book_title: String,
) -> Result<Vec<RemoteBookReviewItem>, String> {
    community::book_reviews(&db, book_title)
}

pub fn community_review_publication(
    db: String,
    input: CommunityReviewDraft,
) -> Result<crate::domain::community::CommunityReviewApproval, String> {
    community::review_publication(&db, input)
}

pub fn community_publish_book_review(
    db: String,
    input: CommunityReviewDraft,
    approval: String,
) -> Result<RemoteBookReviewItem, String> {
    community::publish_book_review(&db, input, approval)
}

pub fn community_publish_chapter_review(
    db: String,
    input: CommunityReviewDraft,
    approval: String,
) -> Result<RemoteChapterReviewItem, String> {
    community::publish_chapter_review(&db, input, approval)
}

pub fn community_submit_book_review(
    db: String,
    input: CommunityReviewDraft,
) -> Result<RemoteBookReviewItem, String> {
    community::submit_book_review(&db, input)
}

pub fn community_chapter_reviews(
    db: String,
    book_title: String,
) -> Result<Vec<RemoteChapterReviewItem>, String> {
    community::chapter_reviews(&db, book_title)
}

pub fn community_submit_chapter_review(
    db: String,
    input: CommunityReviewDraft,
) -> Result<RemoteChapterReviewItem, String> {
    community::submit_chapter_review(&db, input)
}

pub fn community_public_glossary(
    db: String,
    book_key: Option<String>,
) -> Result<Vec<RemoteGlossaryEntry>, String> {
    community::public_glossary(&db, book_key)
}

pub fn community_my_glossary(db: String) -> Result<Vec<RemoteGlossaryEntry>, String> {
    community::my_glossary(&db)
}

pub fn community_sync_glossary(db: String, input: CommunityGlossaryDraft) -> Result<(), String> {
    community::sync_glossary(&db, input)
}

pub fn community_achievements(db: String) -> Result<Vec<RemoteAchievementItem>, String> {
    community::achievements(&db)
}

pub fn community_evaluate_reviewed_achievements(
    db: String,
    approval: String,
) -> Result<Vec<RemoteAchievementItem>, String> {
    community::evaluate_reviewed_achievements(&db, &approval)
}

pub fn community_evaluate_achievements(db: String) -> Result<Vec<RemoteAchievementItem>, String> {
    community::evaluate_achievements(&db)
}

pub fn community_review_reading_glossary(
    db: String,
    revision: i64,
    config_revision: i64,
    approved_url: String,
) -> Result<crate::domain::community::GlossaryUploadReview, String> {
    community::review_reading_glossary(&db, revision, config_revision, approved_url)
}

pub fn community_upload_reviewed_glossary(
    db: String,
    revision: i64,
    config_revision: i64,
    approved_url: String,
    approval: String,
    selected: Vec<String>,
) -> Result<i64, String> {
    community::upload_reviewed_glossary(
        &db,
        revision,
        config_revision,
        approved_url,
        approval,
        selected,
    )
}

pub fn community_sync_reading_glossary(
    db: String,
    revision: i64,
    config_revision: i64,
    approved_url: String,
) -> Result<i64, String> {
    community::sync_reading_glossary(&db, revision, config_revision, approved_url)
}

/// Read-only, bounded checks. A missing or unreadable library must stay intact.
pub fn library_diagnostics(
    db: String,
    check_integrity: bool,
) -> Result<crate::domain::diagnostics::LibraryDiagnostics, String> {
    crate::data::diagnostics::library_diagnostics(&db, check_integrity)
}

/// Opt-in local aggregates only. The client never submits an exception,
/// stack, identifier or user-authored text to this operation.
pub fn local_issue_counts(
    db: String,
    action: String,
    expected: Option<String>,
    framework: u32,
    asynchronous: u32,
    memory: u32,
) -> Result<crate::domain::diagnostics::LocalIssueCounts, String> {
    crate::data::diagnostics::issue_counts(&db, &action, expected, framework, asynchronous, memory)
}

/// Read-only, bounded runtime counters. No application content or identifiers.
pub fn runtime_diagnostics(
    db: String,
) -> Result<crate::domain::diagnostics::RuntimeDiagnostics, String> {
    crate::data::diagnostics::runtime_diagnostics(&db)
}

pub fn source_diagnostics(
    dir: String,
    source_id: String,
) -> Result<crate::domain::diagnostics::SourceDiagnostics, String> {
    crate::data::diagnostics::source_diagnostics(&dir, source_id)
}

pub fn wasm_source_cover_preview(
    db: String,
    dir: String,
    source_id: String,
    expected_sha256: String,
    url: String,
) -> Result<Option<Vec<u8>>, String> {
    crate::data::wasm_sources::source_cover_preview(&db, &dir, &source_id, &expected_sha256, &url)
}
