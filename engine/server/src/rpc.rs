//! JSON RPC dispatch onto `omnira_engine::api`.

mod binary;
mod cloud;
mod community;
mod comparison;
mod downloads;
mod site;
mod sources;
mod speech;
mod sync_config;
mod terminal;
pub use terminal::{terminal, terminal_with_cancel, transfer};
mod tracking;
mod translation;
mod upload;
pub(crate) use upload::dispatch_document;

use crate::ServerState;
use crate::challenge::{ChallengeRequest, ChallengeSolver, SolvedChallenge, parse_challenge};
use crate::platform;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use omnira_engine::api;
use omnira_engine::data::wasm_sources::{self, WasmCookie};
use omnira_engine::domain::Chapter;
use omnira_engine::domain::activity::ActivityQuery;
use omnira_engine::domain::annotations::AnnotationDraft;
use omnira_engine::domain::attachments::AttachmentImportRequest;
use omnira_engine::domain::linked::LinkedDetails;
use omnira_engine::domain::migration::MigrationDraft;
use omnira_engine::domain::offline_media::OfflineCaptionSave;
use omnira_engine::domain::reader_font::ReaderFontQuery;
use omnira_engine::domain::statistics::{ReadingGoals, ReadingSession};
use omnira_engine::domain::video::VideoResolutionRequest;
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::{Map, Value, json};
use std::path::Path;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

fn missing(key: &str) -> String {
    format!("missing parameter '{key}'")
}

fn invalid(key: &str) -> String {
    format!("invalid parameter '{key}'")
}

fn value<'a>(params: &'a Map<String, Value>, key: &str) -> Result<&'a Value, String> {
    params.get(key).ok_or_else(|| missing(key))
}

fn string(params: &Map<String, Value>, key: &str) -> Result<String, String> {
    value(params, key)?
        .as_str()
        .map(str::to_string)
        .ok_or_else(|| invalid(key))
}

fn opt_string(params: &Map<String, Value>, key: &str) -> Result<Option<String>, String> {
    match params.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(text)) => Ok(Some(text.clone())),
        Some(_) => Err(invalid(key)),
    }
}

fn u32_of(params: &Map<String, Value>, key: &str) -> Result<u32, String> {
    value(params, key)?
        .as_u64()
        .and_then(|n| u32::try_from(n).ok())
        .ok_or_else(|| invalid(key))
}

fn opt_u32(params: &Map<String, Value>, key: &str) -> Result<Option<u32>, String> {
    match params.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(_)) => u32_of(params, key).map(Some),
        Some(_) => Err(invalid(key)),
    }
}

fn bool_of(params: &Map<String, Value>, key: &str) -> Result<bool, String> {
    value(params, key)?.as_bool().ok_or_else(|| invalid(key))
}

fn opt_bool(params: &Map<String, Value>, key: &str) -> Result<Option<bool>, String> {
    match params.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Bool(flag)) => Ok(Some(*flag)),
        Some(_) => Err(invalid(key)),
    }
}

fn f64_of(params: &Map<String, Value>, key: &str) -> Result<f64, String> {
    value(params, key)?.as_f64().ok_or_else(|| invalid(key))
}

fn string_list(params: &Map<String, Value>, key: &str) -> Result<Vec<String>, String> {
    let items = value(params, key)?.as_array().ok_or_else(|| invalid(key))?;
    items
        .iter()
        .map(|item| {
            item.as_str()
                .map(str::to_string)
                .ok_or_else(|| invalid(key))
        })
        .collect()
}

fn u32_list(params: &Map<String, Value>, key: &str) -> Result<Vec<u32>, String> {
    let items = value(params, key)?.as_array().ok_or_else(|| invalid(key))?;
    items
        .iter()
        .map(|item| {
            item.as_u64()
                .and_then(|n| u32::try_from(n).ok())
                .ok_or_else(|| invalid(key))
        })
        .collect()
}

fn bytes(params: &Map<String, Value>, key: &str) -> Result<Vec<u8>, String> {
    let text = value(params, key)?.as_str().ok_or_else(|| invalid(key))?;
    BASE64
        .decode(text.as_bytes())
        .map_err(|_| format!("parameter '{key}' is not valid base64"))
}

fn plugin_bytes(params: &Map<String, Value>, key: &str) -> Result<Vec<u8>, String> {
    use omnira_engine::data::plugins::MAX_BYTES;
    let encoded = params
        .get(key)
        .and_then(Value::as_str)
        .ok_or("plugin.invalid")?;
    if encoded.len() > MAX_BYTES.div_ceil(3) * 4 {
        return Err("plugin.limit".into());
    }
    BASE64.decode(encoded).map_err(|_| "plugin.invalid".into())
}

fn paper_bytes(params: &Map<String, Value>, key: &str) -> Result<Vec<u8>, String> {
    use omnira_engine::data::reader_paper::MAX_BYTES;
    let text = params
        .get(key)
        .and_then(Value::as_str)
        .ok_or("paper.invalid")?;
    if text.len() > MAX_BYTES.div_ceil(3) * 4 {
        return Err("paper.limit".into());
    }
    BASE64.decode(text).map_err(|_| "paper.invalid".into())
}

// Bound the list before deserializing a second copy of the input. The
// engine validates the chapter identities, availability and output budgets.
fn epub_selection(selection: &Value) -> Result<omnira_engine::domain::EpubSelection, String> {
    let count = selection
        .get("indices")
        .and_then(Value::as_array)
        .map(Vec::len);
    if !matches!(count, Some(1..=10_000)) {
        return Err("export.selection".into());
    }
    serde::Deserialize::deserialize(selection).map_err(|_| "export.selection".into())
}

fn typed<T: DeserializeOwned>(params: &Map<String, Value>, key: &str) -> Result<T, String> {
    serde_json::from_value(value(params, key)?.clone())
        .map_err(|e| format!("invalid parameter '{key}': {e}"))
}

// Browser tabs may still have the flat media arguments from an earlier UI.
// Decode exactly one shape into the same strict record. Consent, source
// selection and commit receipts always come from the outer envelope.
fn reviewed_record<T: DeserializeOwned>(
    params: &Map<String, Value>,
    key: &str,
    fields: &[&str],
) -> Result<T, String> {
    if let Some(request) = params.get(key) {
        if !request.is_object() || fields.iter().any(|key| params.contains_key(*key)) {
            return Err(invalid(key));
        }
        return T::deserialize(request).map_err(|_| invalid(key));
    }
    let flat = fields
        .iter()
        .filter_map(|&key| params.get(key).map(|value| (key.to_owned(), value.clone())))
        .collect();
    serde_json::from_value(Value::Object(flat)).map_err(|_| invalid(key))
}

fn encode<T: Serialize>(result: T) -> Result<Value, String> {
    serde_json::to_value(result).map_err(|e| format!("cannot encode result: {e}"))
}

fn b64(bytes: Vec<u8>) -> String {
    BASE64.encode(bytes)
}

fn lock(lock: &Mutex<()>) -> std::sync::MutexGuard<'_, ()> {
    lock.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// A desktop client may start with an export or a library operation before
/// Flutter first requests preferences. Migrate the file before locking the DB
/// since platform migration takes platform_lock followed by db_lock.
fn collection_lock(state: &ServerState) -> Result<std::sync::MutexGuard<'_, ()>, String> {
    if state.prefs_path().exists() {
        platform::prefs_get_all(state)?;
    }
    Ok(lock(&state.db_lock))
}

fn parameter_object<'a>(
    params: &'a Value,
    empty: &'a Map<String, Value>,
) -> Result<&'a Map<String, Value>, String> {
    match params {
        Value::Null => Ok(empty),
        Value::Object(map) => Ok(map),
        _ => Err("'params' must be an object".into()),
    }
}

/// Only an unrecognized method can fall back to ordinary JSON dispatch.
/// A successful empty option is an absent cover, never a request to retry.
pub(crate) fn binary_result(
    state: &ServerState,
    method: &str,
    params: &Value,
) -> Option<Result<Option<Vec<u8>>, String>> {
    use omnira_engine::data::{telemetry::Layer, trace_scope};
    let run = binary::handler(method)?;
    Some(trace_scope::measure(
        &state.db_path(),
        Layer::Engine,
        method,
        || run(state, parameter_object(params, &Map::new())?),
    ))
}

/// Executes one RPC call. `method` uses the engine API's snake_case names.
pub fn dispatch(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    let empty = Map::new();
    let params = parameter_object(params, &empty)?;
    if let Some(run) = binary::handler(method) {
        return Ok(run(state, params)?.map_or(Value::Null, |data| Value::String(b64(data))));
    }
    if method.ends_with("_upload")
        && let Some(document) = upload::Document::parse(method, params)?
    {
        return document.json(state, params);
    }
    let db = || state.db_path();
    let dir = || state.sources_dir();

    match method {
        // ---------------------------------------------------------------- library
        "create_lock_verifier" => encode(api::create_lock_verifier(string(params, "secret")?)?),
        "verify_lock_secret" => encode(api::verify_lock_secret(
            string(params, "secret")?,
            string(params, "verifier")?,
        )?),
        "import_file" => {
            let _guard = lock(&state.db_lock);
            encode(api::import_file(db(), string(params, "path")?)?)
        }
        "check_app_update" => encode(api::check_app_update(
            string(params, "currentVersion")?,
            bool_of(params, "approved")?,
        )?),
        "opds_saved" => {
            let _guard = collection_lock(state)?;
            encode(api::opds_saved(db())?)
        }
        "opds_change_saved" => {
            let _guard = collection_lock(state)?;
            encode(api::opds_change_saved(
                db(),
                string(params, "url")?,
                bool_of(params, "remove")?,
                string(params, "revision")?,
            )?)
        }
        "browse_opds" => {
            let url = string(params, "url")?;
            match opt_string(params, "operationId")? {
                Some(id) => encode(api::browse_opds_request(db(), url, id)?),
                None => encode(api::browse_opds(url)?),
            }
        }
        "import_opds" => {
            // Complete preference migration before the transfer. Never hold
            // the collection lock during remote IO or while requesting cancel.
            drop(collection_lock(state)?);
            let url = string(params, "url")?;
            let format = string(params, "format")?;
            let title = string(params, "title")?;
            match opt_string(params, "operationId")? {
                Some(id) => encode(api::import_opds_request(db(), url, format, title, id)?),
                None => encode(api::import_opds(db(), url, format, title)?),
            }
        }
        "cancel_opds" => encode(api::cancel_opds(db(), string(params, "operationId")?)?),
        "cloud_load"
        | "personal_sync_status"
        | "personal_sync_configure"
        | "personal_sync_probe"
        | "personal_sync_export"
        | "personal_sync_link"
        | "personal_sync_sign_in"
        | "personal_sync_disconnect"
        | "personal_sync_activate"
        | "personal_sync_select"
        | "personal_sync_recover"
        | "personal_sync_recovery_options"
        | "personal_sync_review_bookmarks"
        | "personal_sync_resolve_bookmarks"
        | "personal_sync_recover_selected"
        | "personal_sync_run"
        | "personal_sync_cancel"
        | "personal_sync_schema"
        | "cloud_revision"
        | "cloud_enqueue_snapshot"
        | "cloud_set_strategy"
        | "cloud_resolve"
        | "cloud_register_device"
        | "cloud_rename_device"
        | "cloud_revoke_device"
        | "cloud_sync_queue"
        | "cloud_sync_library"
        | "cloud_sync_configured_queue"
        | "cloud_sync_configured_library"
        | "cloud_reset"
        | "drive_configure"
        | "drive_begin"
        | "drive_cancel_authorization"
        | "drive_exchange"
        | "drive_save_token"
        | "drive_refresh"
        | "drive_disconnect"
        | "drive_list"
        | "drive_backup_choices"
        | "drive_preview_choice"
        | "drive_delete_choice"
        | "drive_upload"
        | "drive_upload_checked"
        | "drive_preview"
        | "drive_apply"
        | "drive_discard"
        | "drive_delete"
        | "drive_cancel"
        | "drive_progress" => cloud::dispatch(state, method, params),
        "cover_accent" => encode(api::cover_accent(db(), u32_of(params, "id")?)?),
        "downloads_delay" => encode(api::downloads_delay(db())?),
        "downloads_set_delay" => {
            let _guard = lock(&state.db_lock);
            encode(api::downloads_set_delay(
                db(),
                u32_of(params, "expected")?,
                u32_of(params, "milliseconds")?,
            )?)
        }
        "downloads_load"
        | "downloads_pending_chapters"
        | "downloads_poll"
        | "queue_reviewed_updates"
        | "review_download_eviction"
        | "evict_reviewed_downloads"
        | "downloads_add"
        | "downloads_repair"
        | "downloads_add_books"
        | "downloads_review_controls"
        | "downloads_control_reviewed"
        | "downloads_clear_reviewed"
        | "downloads_control"
        | "downloads_exclude"
        | "downloads_work"
        | "downloads_verify" => downloads::dispatch(state, method, params),
        "list_books" => {
            let _guard = lock(&state.db_lock);
            encode(api::list_books(db())?)
        }
        "release_idle_library" => {
            let _guard = lock(&state.db_lock);
            api::release_idle_library(db());
            Ok(Value::Null)
        }
        "preload_reader_chapter" => {
            drop(collection_lock(state)?);
            encode(api::preload_reader_chapter(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
            )?)
        }
        "open_preloaded_chapter" => {
            drop(collection_lock(state)?);
            encode(api::open_preloaded_chapter(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
                string(params, "identity")?,
            )?)
        }
        "open_reader_chapter" => {
            drop(collection_lock(state)?);
            encode(api::open_reader_chapter(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
            )?)
        }
        "image_book_layout" => {
            drop(collection_lock(state)?);
            encode(api::image_book_layout(
                db(),
                u32_of(params, "bookId")?,
                bool_of(params, "incognito")?,
            )?)
        }
        "save_image_book_layout" => {
            let _guard = collection_lock(state)?;
            encode(api::save_image_book_layout(
                db(),
                u32_of(params, "bookId")?,
                string(params, "revision")?,
                typed(params, "layout")?,
                bool_of(params, "incognito")?,
            )?)
        }
        "read_prepared_chapter" => {
            // Import old settings before the first read. Rust snapshots the
            // chapter and its rules, then runs filters without this mutex.
            drop(collection_lock(state)?);
            encode(api::read_prepared_chapter(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
            )?)
        }
        "prepare_text" => {
            drop(collection_lock(state)?);
            encode(api::prepare_text(
                db(),
                u32_of(params, "bookId")?,
                string(params, "text")?,
                bool_of(params, "glossary")?,
            )?)
        }
        "reading_preferences" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_preferences(db())?)
        }
        "reading_rules_revision" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_rules_revision(db())?)
        }
        "reading_cleanup_presets" => encode(api::reading_cleanup_presets()),
        "reading_rule_changes" => encode(api::reading_rule_changes(
            string(params, "before")?,
            string(params, "after")?,
        )?),
        "reading_rule_preview" => encode(api::reading_rule_preview(
            typed(params, "entry")?,
            string(params, "text")?,
        )?),
        "reading_rule_set_preview" => {
            drop(collection_lock(state)?);
            encode(api::reading_rule_set_preview(
                db(),
                string(params, "text")?,
                opt_u32(params, "bookId")?,
                bool_of(params, "glossary")?,
                typed(params, "draft").map_err(|_| "rules.invalid")?,
                typed(params, "revision")?,
            )?)
        }
        "reading_rule_books" => {
            drop(collection_lock(state)?);
            encode(api::reading_rule_books(
                db(),
                typed(params, "kind")?,
                string(params, "query")?,
                u32_of(params, "offset")?,
            )?)
        }
        "similar_plan" => encode(api::similar_plan(typed(params, "query")?)?),
        "similar_rank" => encode(api::similar_rank(
            typed(params, "query")?,
            opt_string(params, "originalUrl")?,
            typed(params, "matches")?,
        )?),
        "similar_titles" => {
            drop(collection_lock(state)?);
            encode(api::similar_titles(db(), typed(params, "query")?)?)
        }
        "reading_rule_put" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_rule_put(
                db(),
                typed(params, "entry")?,
                typed(params, "revision")?,
            )?)
        }
        "reading_rules_set_enabled" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_rules_set_enabled(
                db(),
                typed(params, "ids")?,
                bool_of(params, "enabled")?,
                typed(params, "revision")?,
            )?)
        }
        "reading_rule_remove" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_rule_remove(
                db(),
                string(params, "id")?,
                typed(params, "revision")?,
            )?)
        }
        "reading_rule_move" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_rule_move(
                db(),
                string(params, "id")?,
                typed(params, "direction")?,
                typed(params, "revision")?,
            )?)
        }
        "reading_server_set" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_server_set(
                db(),
                typed(params, "server")?,
                typed(params, "revision")?,
            )?)
        }
        "reading_reset" => {
            let _guard = collection_lock(state)?;
            encode(api::reading_reset(db(), typed(params, "revision")?)?)
        }
        "read_chapter" => {
            let _guard = lock(&state.db_lock);
            encode(api::read_chapter(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
            )?)
        }
        "reader_position" => {
            let _guard = lock(&state.db_lock);
            encode(api::reader_position(db(), u32_of(params, "id")?)?)
        }
        "set_position_checked" => {
            let _guard = lock(&state.db_lock);
            encode(api::set_position_checked(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
                f64_of(params, "progress")?,
                string(params, "expectedRevision")?,
            )?)
        }
        "set_position" => {
            let _guard = lock(&state.db_lock);
            encode(api::set_position(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
                f64_of(params, "progress")?,
            )?)
        }
        "save_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::save_book(
                db(),
                string(params, "title")?,
                string(params, "author")?,
                typed::<Vec<Chapter>>(params, "chapters")?,
            )?)
        }
        "contents" => {
            let _guard = lock(&state.db_lock);
            encode(api::contents(db(), u32_of(params, "id")?)?)
        }
        "chapter_heading_at" => {
            let _guard = lock(&state.db_lock);
            encode(api::chapter_heading_at(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
            )?)
        }
        "chapter_health" => {
            let _guard = lock(&state.db_lock);
            encode(api::chapter_health(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "start")?,
            )?)
        }
        "set_favorite" => {
            let _guard = lock(&state.db_lock);
            encode(api::set_favorite(
                db(),
                u32_of(params, "id")?,
                bool_of(params, "value")?,
            )?)
        }
        "bookmark" => {
            let _guard = lock(&state.db_lock);
            encode(api::bookmark(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
                bool_of(params, "value")?,
            )?)
        }
        "art_models" => encode(api::art_models()),
        "art_prompt" => encode(api::art_prompt(
            string(params, "address")?,
            string(params, "character")?,
            string(params, "book")?,
            string(params, "style")?,
            string(params, "input")?,
        )?),
        "art_generate" => {
            drop(collection_lock(state)?);
            encode(b64(api::art_generate(
                string(params, "address")?,
                string(params, "model")?,
                string(params, "prompt")?,
                bool_of(params, "approved")?,
                string(params, "requestId")?,
            )?))
        }
        "art_cancel" => encode(api::art_cancel(string(params, "requestId")?)?),
        "review_book_removal" => {
            let _guard = collection_lock(state)?;
            encode(api::review_book_removal(db(), u32_of(params, "id")?)?)
        }
        "remove_reviewed_book" => {
            let _guard = collection_lock(state)?;
            encode(api::remove_reviewed_book(
                db(),
                u32_of(params, "id")?,
                string(params, "review")?,
            )?)
        }
        "remove_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::remove_book(db(), u32_of(params, "id")?)?)
        }
        "preview_selected_epub" => {
            drop(collection_lock(state)?);
            encode(api::preview_selected_epub(
                db(),
                u32_of(params, "id")?,
                epub_selection(value(params, "selection")?)?,
            )?)
        }
        "category_order" => {
            let _guard = collection_lock(state)?;
            encode(api::category_order(db())?)
        }
        "category_reorder" => {
            let _guard = collection_lock(state)?;
            encode(api::category_reorder(
                db(),
                typed(params, "expected")?,
                typed(params, "ids")?,
                bool_of(params, "showEmpty")?,
            )?)
        }
        "category_reset_review" => {
            let _guard = collection_lock(state)?;
            encode(api::category_reset_review(db())?)
        }
        "category_reset_apply" => {
            let _guard = collection_lock(state)?;
            encode(api::category_reset_apply(
                db(),
                string(params, "previewId")?,
                bool_of(params, "undo")?,
            )?)
        }
        "category_default" => {
            let _guard = collection_lock(state)?;
            encode(api::category_default(db())?)
        }
        "category_choose_default" => {
            let _guard = collection_lock(state)?;
            encode(api::category_choose_default(
                db(),
                typed(params, "expected")?,
                typed(params, "choice")?,
            )?)
        }
        "category_pending_batch" => {
            let _guard = collection_lock(state)?;
            encode(api::category_pending_batch(
                db(),
                u32_list(params, "books")?,
            )?)
        }
        "category_finish_batch" => {
            let _guard = collection_lock(state)?;
            encode(api::category_finish_batch(
                db(),
                u32_list(params, "books")?,
                opt_u32(params, "categoryId")?,
                opt_string(params, "expectedName")?,
            )?)
        }
        "category_pending" => {
            let _guard = collection_lock(state)?;
            encode(api::category_pending(db(), u32_of(params, "bookId")?)?)
        }
        "category_finish" => {
            let _guard = collection_lock(state)?;
            api::category_finish(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "categoryId")?,
            )?;
            encode(())
        }
        "category_overview" => {
            let _guard = collection_lock(state)?;
            encode(api::category_overview(db(), opt_u32(params, "bookId")?)?)
        }
        "category_rule_save" => {
            let _guard = collection_lock(state)?;
            encode(api::category_rule_save(db(), typed(params, "entry")?)?)
        }
        "category_rule_delete" => {
            let _guard = collection_lock(state)?;
            encode(api::category_rule_delete(
                db(),
                string(params, "id")?,
                typed(params, "updatedAtMs")?,
            )?)
        }
        "review_category_rules" => {
            drop(collection_lock(state)?);
            encode(api::review_category_rules(db())?)
        }
        "apply_category_rules_reviewed" => {
            let _guard = collection_lock(state)?;
            encode(api::apply_category_rules_reviewed(
                db(),
                string(params, "previewId")?,
            )?)
        }
        "apply_category_rules" => {
            let _guard = collection_lock(state)?;
            encode(api::apply_category_rules(db())?)
        }
        "create_category" => {
            let _guard = lock(&state.db_lock);
            encode(api::create_category(
                db(),
                string(params, "name")?,
                opt_u32(params, "bookId")?,
            )?)
        }
        "categories_for_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::categories_for_book(db(), u32_of(params, "id")?)?)
        }
        "categories" => {
            let _guard = lock(&state.db_lock);
            encode(api::categories(db())?)
        }
        "category_books" => {
            let _guard = lock(&state.db_lock);
            encode(api::category_books(db(), u32_of(params, "category")?)?)
        }
        "set_membership" => {
            let _guard = lock(&state.db_lock);
            encode(api::set_membership(
                db(),
                u32_of(params, "category")?,
                u32_of(params, "id")?,
                bool_of(params, "value")?,
            )?)
        }
        "delete_category" => {
            let _guard = lock(&state.db_lock);
            encode(api::delete_category(db(), u32_of(params, "category")?)?)
        }
        "restore_backup_status" => encode(api::restore_backup_status(
            db(),
            string(params, "operationId")?,
            bool_of(params, "cancel")?,
        )?),
        "restore_backup" => {
            let path = string(params, "path")?;
            let apply = bool_of(params, "apply")?;
            if apply {
                upload::restore_path(state, Path::new(&path), upload::RestoreMode::Legacy(true))
            } else {
                let _guard = lock(&state.db_lock);
                encode(api::restore_backup(db(), path, apply)?)
            }
        }
        "restore_backup_upload" => {
            upload::Document::Restore(upload::RestoreMode::Legacy(bool_of(params, "apply")?))
                .json(state, params)
        }
        "restore_backup_preview" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::Preview,
        ),
        "restore_backup_checked" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::checked(params)?,
        ),
        "recover_legacy_preview" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::recovery_preview(params)?,
        ),
        "recover_legacy_checked" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::recovery_checked(params)?,
        ),
        "recover_legacy_selected" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::recovery_selected(params)?,
        ),
        "recover_portable_options" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::portable(params, "path", false)?,
        ),
        "recover_portable_selected" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::portable(params, "path", true)?,
        ),
        "recover_portable_illustrated_options" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::illustrated(params, "path", false)?,
        ),
        "recover_portable_illustrated_selected" => upload::restore_path(
            state,
            Path::new(&string(params, "path")?),
            upload::RestoreMode::illustrated(params, "path", true)?,
        ),
        "backup_library_to_folder" => {
            let name = string(params, "name")?;
            let dir = platform::backup_directory(state)?;
            // Migrate old platform preferences first. The exporter then
            // keeps its own SQLite read transaction for the whole snapshot.
            drop(collection_lock(state)?);
            encode(api::backup_library_to_folder(db(), dir, name, false)?)
        }
        "library_activity" => {
            let _guard = lock(&state.db_lock);
            encode(api::library_activity(
                db(),
                bool_of(params, "history")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "library_activity_window" => {
            let _guard = collection_lock(state)?;
            encode(api::library_activity_window(
                db(),
                typed::<ActivityQuery>(params, "query")?,
            )?)
        }
        "library_activity_query" => {
            let _guard = lock(&state.db_lock);
            encode(api::library_activity_query(
                db(),
                typed::<ActivityQuery>(params, "query")?,
            )?)
        }
        "preview_activity_clear" => {
            let _guard = collection_lock(state)?;
            encode(api::preview_activity_clear(
                db(),
                bool_of(params, "history")?,
            )?)
        }
        "clear_activity_reviewed" => {
            let _guard = collection_lock(state)?;
            encode(api::clear_activity_reviewed(
                db(),
                typed(params, "preview")?,
            )?)
        }
        "clear_history" => {
            let _guard = lock(&state.db_lock);
            encode(api::clear_history(db(), opt_u32(params, "id")?)?)
        }
        "change_reviewed_updates" => {
            let _guard = collection_lock(state)?;
            encode(api::change_reviewed_updates(
                db(),
                typed(params, "entries")?,
                opt_bool(params, "read")?,
                opt_bool(params, "bookmarked")?,
            )?)
        }
        "dismiss_reviewed_updates" => {
            let _guard = collection_lock(state)?;
            encode(api::dismiss_reviewed_updates(
                db(),
                typed(params, "entries")?,
            )?)
        }
        "remove_history_selected" => {
            let _guard = collection_lock(state)?;
            encode(api::remove_history_selected(
                db(),
                typed(params, "entries")?,
                bool_of(params, "byBook")?,
            )?)
        }
        "remove_history_entry" => {
            let _guard = collection_lock(state)?;
            encode(api::remove_history_entry(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
            )?)
        }
        "clear_updates" => {
            let _guard = lock(&state.db_lock);
            encode(api::clear_updates(db())?)
        }
        "mark_as_read" => {
            let _guard = lock(&state.db_lock);
            encode(api::mark_as_read(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
                bool_of(params, "value")?,
            )?)
        }
        "add_source_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::add_source_book(
                db(),
                typed::<LinkedDetails>(params, "details")?,
            )?)
        }
        "link_source_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::link_source_book(
                db(),
                typed::<LinkedDetails>(params, "details")?,
            )?)
        }
        "linked_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::linked_book(db(), u32_of(params, "id")?)?)
        }
        "linked_ids" => {
            let _guard = lock(&state.db_lock);
            encode(api::linked_ids(db())?)
        }
        "store_download" => {
            let _guard = lock(&state.db_lock);
            encode(api::store_download(
                db(),
                u32_of(params, "id")?,
                string(params, "url")?,
                string(params, "text")?,
            )?)
        }
        "evict_download" => {
            let _guard = lock(&state.db_lock);
            encode(api::evict_download(
                db(),
                u32_of(params, "id")?,
                string(params, "url")?,
            )?)
        }
        "create_annotation" => {
            let _guard = lock(&state.db_lock);
            encode(api::create_annotation(
                db(),
                typed::<AnnotationDraft>(params, "draft")?,
            )?)
        }
        "edit_annotation" => {
            let _guard = lock(&state.db_lock);
            encode(api::edit_annotation(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "revision")?,
                string(params, "note")?,
                u32_of(params, "color")?,
            )?)
        }
        "delete_annotation" => {
            let _guard = lock(&state.db_lock);
            encode(api::delete_annotation(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "revision")?,
            )?)
        }
        "chapter_highlights" => {
            let _guard = lock(&state.db_lock);
            encode(api::chapter_highlights(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "index")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "list_annotations" => {
            let _guard = lock(&state.db_lock);
            encode(api::list_annotations(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "index")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "find_annotations" => {
            let _guard = lock(&state.db_lock);
            encode(api::find_annotations(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "index")?,
                string(params, "query")?,
                opt_u32(params, "color")?,
                bool_of(params, "notesOnly")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "search_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::search_book(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "index")?,
                string(params, "query")?,
                u32_of(params, "fromIndex")?,
                u32_of(params, "fromUtf16")?,
                u32_of(params, "limit")?,
            )?)
        }
        "review_reader_bookmark" => {
            drop(collection_lock(state)?);
            encode(api::review_reader_bookmark(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "index")?,
            )?)
        }
        "change_reader_bookmark" => {
            let _guard = collection_lock(state)?;
            encode(api::change_reader_bookmark(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "index")?,
                bool_of(params, "value")?,
                string(params, "revision")?,
            )?)
        }
        "open_chapter_catalog" => {
            drop(collection_lock(state)?);
            encode(api::open_chapter_catalog(db(), u32_of(params, "bookId")?)?)
        }
        "chapter_catalog_matches" => {
            let query = typed(params, "query").map_err(|_| "chapterFlags.invalid")?;
            let _guard = lock(&state.db_lock);
            encode(api::chapter_catalog_matches(db(), query)?)
        }
        "chapter_catalog_page" => {
            drop(collection_lock(state)?);
            encode(api::chapter_catalog_page(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "start")?,
                string(params, "stamp")?,
            )?)
        }
        "chapter_catalog_batch" => {
            // Check the request shape before duplicating any stamp strings.
            let stamps = value(params, "stamps")?
                .as_array()
                .ok_or("chapterFlags.invalid")?;
            if !(1..=8).contains(&stamps.len())
                || stamps
                    .iter()
                    .any(|stamp| stamp.as_str().map(str::len) != Some(64))
            {
                return Err("chapterFlags.invalid".into());
            }
            drop(collection_lock(state)?);
            encode(api::chapter_catalog_batch(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "start")?,
                string_list(params, "stamps")?,
            )?)
        }
        "chapter_catalog" => {
            drop(collection_lock(state)?);
            encode(api::chapter_catalog(db(), u32_of(params, "bookId")?)?)
        }
        "change_chapter_flags" => {
            let _guard = collection_lock(state)?;
            encode(api::change_chapter_flags(
                db(),
                u32_of(params, "bookId")?,
                u32_list(params, "indices")?,
                bool_of(params, "bookmark")?,
                bool_of(params, "value")?,
                string(params, "revision")?,
            )?)
        }
        "batch_chapters" => {
            let _guard = lock(&state.db_lock);
            encode(api::batch_chapters(
                db(),
                u32_of(params, "bookId")?,
                u32_list(params, "indices")?,
                opt_bool(params, "read")?,
                opt_bool(params, "bookmarked")?,
            )?)
        }
        "evict_chapters" => {
            let _guard = lock(&state.db_lock);
            encode(api::evict_chapters(
                db(),
                u32_of(params, "bookId")?,
                string_list(params, "urls")?,
            )?)
        }
        "migration_candidates" => {
            let _guard = lock(&state.db_lock);
            encode(api::migration_candidates(
                db(),
                opt_string(params, "sourceId")?,
                u32_of(params, "after")?,
                string(params, "query")?,
            )?)
        }
        "migration_origin" => {
            let _guard = lock(&state.db_lock);
            encode(api::migration_origin(db(), u32_of(params, "bookId")?)?)
        }
        "linked_state" => {
            let _guard = lock(&state.db_lock);
            encode(api::linked_state(db(), u32_of(params, "bookId")?)?)
        }
        "book_links" => {
            let _guard = lock(&state.db_lock);
            encode(api::book_links(db(), u32_of(params, "bookId")?)?)
        }
        "linked_chapter_window" => {
            let ordinals = u32_list(params, "ordinals")?;
            let _guard = lock(&state.db_lock);
            encode(api::linked_chapter_window(
                db(),
                u32_of(params, "bookId")?,
                ordinals,
            )?)
        }
        "linked_catalog" => {
            let _guard = lock(&state.db_lock);
            encode(api::linked_catalog(
                db(),
                string(params, "sourceId")?,
                string(params, "bookUrl")?,
                opt_string(params, "chapterUrl")?,
            )?)
        }
        "refresh_targets" => {
            let ids = u32_list(params, "bookIds")?;
            let _guard = lock(&state.db_lock);
            encode(api::refresh_targets(db(), ids)?)
        }
        "refresh_and_download" => {
            let _guard = lock(&state.db_lock);
            encode(api::refresh_and_download(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
                typed::<LinkedDetails>(params, "details")?,
            )?)
        }
        "refresh_linked_book_counted" => {
            let _guard = lock(&state.db_lock);
            encode(api::refresh_linked_book_counted(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
                typed::<LinkedDetails>(params, "details")?,
            )?)
        }
        "preview_provider_recovery" => {
            let _guard = lock(&state.db_lock);
            encode(api::preview_provider_recovery(
                db(),
                typed(params, "draft")?,
            )?)
        }
        "apply_provider_recovery" => {
            let _guard = lock(&state.db_lock);
            encode(api::apply_provider_recovery(
                db(),
                typed(params, "draft")?,
                string(params, "token")?,
            )?)
        }
        "provider_links" => {
            let _guard = lock(&state.db_lock);
            encode(api::provider_links(db(), u32_of(params, "bookId")?)?)
        }
        "provider_targets" => {
            let _guard = lock(&state.db_lock);
            encode(api::provider_targets(
                db(),
                u32_of(params, "bookId")?,
                string(params, "workKey")?,
                u32_of(params, "revision")?,
            )?)
        }
        "preview_provider_links" => {
            let _guard = lock(&state.db_lock);
            encode(api::preview_provider_links(db(), typed(params, "draft")?)?)
        }
        "apply_provider_links" => {
            let _guard = lock(&state.db_lock);
            encode(api::apply_provider_links(
                db(),
                typed(params, "draft")?,
                string(params, "token")?,
            )?)
        }
        "resolve_external_id" => {
            let _guard = lock(&state.db_lock);
            encode(api::resolve_external_id(
                db(),
                string(params, "scheme")?,
                string(params, "value")?,
            )?)
        }
        "preview_migration" => {
            let _guard = lock(&state.db_lock);
            encode(api::preview_migration(
                db(),
                typed::<MigrationDraft>(params, "draft")?,
            )?)
        }
        "apply_migration" => {
            let _guard = lock(&state.db_lock);
            encode(api::apply_migration(
                db(),
                typed::<MigrationDraft>(params, "draft")?,
                string(params, "token")?,
            )?)
        }
        "undo_migration" => {
            let _guard = lock(&state.db_lock);
            encode(api::undo_migration(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
            )?)
        }
        "store_linked_download" => {
            let _guard = lock(&state.db_lock);
            encode(api::store_linked_download(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
                u32_of(params, "index")?,
                string(params, "url")?,
                string(params, "text")?,
            )?)
        }
        "refresh_linked_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::refresh_linked_book(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
                typed::<LinkedDetails>(params, "details")?,
            )?)
        }
        "evict_linked_chapters" => {
            let _guard = lock(&state.db_lock);
            encode(api::evict_linked_chapters(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
                string_list(params, "urls")?,
            )?)
        }
        "save_linked_cover" => {
            let _guard = lock(&state.db_lock);
            encode(api::save_linked_cover(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
                string(params, "url")?,
                bytes(params, "bytes")?,
            )?)
        }
        "record_reading" => {
            let _guard = lock(&state.db_lock);
            encode(api::record_reading(
                db(),
                typed::<ReadingSession>(params, "session")?,
            )?)
        }
        // Do not open or migrate the collection before a read-only check.
        "local_issue_counts" if state.lan_tls.is_some() => Err("diagnostics.unavailable".into()),
        "local_issue_counts" => {
            let _guard = lock(&state.db_lock);
            encode(api::local_issue_counts(
                db(),
                string(params, "action")?,
                opt_string(params, "expected")?,
                u32_of(params, "framework")?,
                u32_of(params, "asynchronous")?,
                u32_of(params, "memory")?,
            )?)
        }
        "runtime_diagnostics" => encode(api::runtime_diagnostics(db())?),
        "library_diagnostics" => encode(api::library_diagnostics(
            db(),
            bool_of(params, "checkIntegrity")?,
        )?),
        "source_diagnostics" => {
            encode(api::source_diagnostics(dir(), string(params, "sourceId")?)?)
        }
        "wasm_source_cover_preview" => encode(
            api::wasm_source_cover_preview(
                db(),
                dir(),
                string(params, "sourceId")?,
                string(params, "expectedSha256")?,
                string(params, "url")?,
            )?
            .map(b64),
        ),
        "reading_statistics" => {
            let _guard = lock(&state.db_lock);
            encode(api::reading_statistics(db(), u32_of(params, "today")?)?)
        }
        "reading_hours" => {
            drop(collection_lock(state)?);
            encode(api::reading_hours(db(), u32_of(params, "day")?)?)
        }
        "review_reading_reset" => {
            drop(collection_lock(state)?);
            encode(api::review_reading_reset(db())?)
        }
        "apply_reading_reset" => {
            let _guard = collection_lock(state)?;
            encode(api::apply_reading_reset(db(), string(params, "revision")?)?)
        }
        "set_reading_goals" => {
            let _guard = lock(&state.db_lock);
            encode(api::set_reading_goals(
                db(),
                typed::<ReadingGoals>(params, "goals")?,
            )?)
        }
        "replace_reading_goals" => {
            let _guard = lock(&state.db_lock);
            encode(api::replace_reading_goals(
                db(),
                typed::<ReadingGoals>(params, "expected")?,
                typed::<ReadingGoals>(params, "goals")?,
            )?)
        }
        "clear_reading_statistics" => {
            let _guard = lock(&state.db_lock);
            encode(api::clear_reading_statistics(db())?)
        }
        "shelf_window" => {
            let _guard = lock(&state.db_lock);
            encode(api::shelf_window(
                db(),
                typed(params, "query")?,
                u32_of(params, "offset")?,
            )?)
        }
        "adjacent_chapter" => {
            drop(collection_lock(state)?);
            encode(api::adjacent_chapter(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "anchor")?,
                bool_of(params, "forward")?,
                bool_of(params, "unreadOnly")?,
                bool_of(params, "offlineOnly")?,
                bool_of(params, "skipRepeat")?,
            )?)
        }
        "chapter_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::chapter_page(db(), typed(params, "query")?)?)
        }
        "chapter_text" => {
            let _guard = lock(&state.db_lock);
            encode(api::chapter_text(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "index")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "category_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::category_page(
                db(),
                opt_u32(params, "bookId")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "category_rule_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::category_rule_page(
                db(),
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "preview_category_rules" => {
            let _guard = lock(&state.db_lock);
            encode(api::preview_category_rules(db())?)
        }
        "quote_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::quote_page(
                db(),
                opt_string(params, "query")?,
                bool_of(params, "includeText")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "annotation_search_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::annotation_search_page(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "index")?,
                string(params, "query")?,
                opt_u32(params, "color")?,
                bool_of(params, "notesOnly")?,
                bool_of(params, "includeText")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "annotation_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::annotation_page(
                db(),
                opt_u32(params, "bookId")?,
                opt_u32(params, "index")?,
                bool_of(params, "includeText")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
            )?)
        }
        "imported_book_details" => {
            drop(collection_lock(state)?);
            encode(api::imported_book_details(db(), u32_of(params, "bookId")?)?)
        }
        "book_organization" => {
            let _guard = lock(&state.db_lock);
            encode(api::book_organization(db(), u32_of(params, "bookId")?)?)
        }
        "organize_books" => {
            let _guard = lock(&state.db_lock);
            encode(api::organize_books(
                db(),
                u32_list(params, "bookIds")?,
                opt_bool(params, "archived")?,
                opt_bool(params, "pinned")?,
            )?)
        }
        "shelf_query" => {
            let _guard = lock(&state.db_lock);
            encode(api::shelf_query(db(), typed(params, "query")?)?)
        }
        "shelf_by_author" => {
            let _guard = collection_lock(state)?;
            encode(api::shelf_by_author(
                db(),
                u32_of(params, "bookId")?,
                string(params, "author")?,
                bool_of(params, "archived")?,
                u32_of(params, "limit")?,
            )?)
        }
        "shelf_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::shelf_page(db(), u32_list(params, "ids")?)?)
        }
        "storage_list" => {
            let _guard = collection_lock(state)?;
            encode(api::storage_list(
                db(),
                opt_string(params, "cursor")?,
                u32_of(params, "limit")?,
            )?)
        }
        "storage_clear_books" => {
            let _guard = collection_lock(state)?;
            encode(api::storage_clear_books(
                db(),
                string(params, "path")?,
                opt_string(params, "previewId")?,
            )?)
        }
        "storage_all_preview" => {
            let _guard = collection_lock(state)?;
            encode(api::storage_all_preview(db())?)
        }
        "storage_clear_all" => {
            let _guard = collection_lock(state)?;
            encode(api::storage_clear_all(db(), string(params, "previewId")?)?)
        }
        "storage_preview" => {
            let _guard = collection_lock(state)?;
            encode(api::storage_preview(
                db(),
                opt_u32(params, "bookId")?,
                bool_of(params, "onlyReadChapters")?,
            )?)
        }
        "cover_cache_size" => encode(api::cover_cache_size(db(), bool_of(params, "clear")?)?),
        "storage_reindex" => {
            let _guard = collection_lock(state)?;
            encode(api::storage_reindex(
                db(),
                bool_of(params, "categories")?,
                bool_of(params, "approved")?,
            )?)
        }
        "storage_cleanup" => {
            // Bulk cleanup is explicit. Never widen a missing book selection.
            value(params, "bookId")?;
            let _guard = collection_lock(state)?;
            encode(api::storage_cleanup(
                db(),
                opt_u32(params, "bookId")?,
                bool_of(params, "onlyReadChapters")?,
                string(params, "previewId")?,
            )?)
        }
        "shelf_random" => {
            let _guard = lock(&state.db_lock);
            encode(api::shelf_random(db())?)
        }
        "shelf_selection_categories" => {
            let _guard = lock(&state.db_lock);
            encode(api::shelf_selection_categories(
                db(),
                u32_list(params, "ids")?,
            )?)
        }
        "mark_shelf_read" => {
            let _guard = lock(&state.db_lock);
            encode(api::mark_shelf_read(
                db(),
                u32_list(params, "bookIds")?,
                bool_of(params, "read")?,
            )?)
        }
        "restore_shelf_read" => {
            let _guard = lock(&state.db_lock);
            encode(api::restore_shelf_read(db(), string(params, "token")?)?)
        }
        "review_shelf_filing" => {
            let _guard = collection_lock(state)?;
            encode(api::review_shelf_filing(
                db(),
                u32_list(params, "bookIds")?,
                typed(params, "purpose")?,
            )?)
        }
        "change_shelf_categories_checked" => {
            let _guard = collection_lock(state)?;
            encode(api::change_shelf_categories_checked(
                db(),
                u32_list(params, "bookIds")?,
                u32_list(params, "added")?,
                u32_list(params, "removed")?,
                string(params, "revision")?,
            )?)
        }
        "unfile_shelf_checked" => {
            let _guard = collection_lock(state)?;
            encode(api::unfile_shelf_checked(
                db(),
                u32_list(params, "bookIds")?,
                string(params, "revision")?,
            )?)
        }
        "change_shelf_categories" => {
            let _guard = lock(&state.db_lock);
            encode(api::change_shelf_categories(
                db(),
                u32_list(params, "bookIds")?,
                u32_list(params, "added")?,
                u32_list(params, "removed")?,
            )?)
        }
        "unfile_shelf" => {
            let _guard = lock(&state.db_lock);
            encode(api::unfile_shelf(db(), u32_list(params, "bookIds")?)?)
        }

        // ------------------------------------------------------------ WASM sources
        // The player listens on the engine device only. A remote LAN
        // client cannot use, and should never receive, a loopback ticket.
        "wasm_source_videos"
        | "wasm_source_play_video"
        | "video_redirect_origin"
        | "video_redirect_decision"
        | "close_video"
        | "video_source_subtitles"
        | "video_local_subtitles"
        | "wasm_source_video_preview"
        | "video_timeline"
        | "video_storyboard_frame"
        | "video_embedded_subtitles"
        | "wasm_video_catalog"
        | "wasm_video_resolve_catalog"
        | "wasm_video_resolution_plan"
        | "wasm_video_resolve"
        | "wasm_video_resolve_cancel"
        | "offline_media_list"
        | "offline_media_library"
        | "offline_media_play"
        | "offline_media_matching"
        | "offline_personal_revision"
        | "offline_personal_load"
        | "offline_personal_save"
        | "offline_media_start"
        | "offline_media_resume"
        | "offline_media_save_subtitle"
        | "offline_media_captions"
        | "offline_media_save_caption"
        | "offline_media_remove_caption"
        | "offline_media_pause"
        | "offline_media_suspend"
        | "offline_media_remove"
        | "video_caption_tracks"
        | "video_discover_captions"
        | "video_read_caption"
        | "video_cancel_caption"
        | "video_position"
        | "video_save_position"
        | "video_clear_positions"
            if state.lan_tls.is_some() =>
        {
            Err("video.unsupported".into())
        }
        "wasm_source_videos" => encode(api::wasm_source_videos(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
        )?),
        "wasm_source_video_preview" => encode(api::wasm_source_video_preview(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "choiceId")?,
        )?),
        "video_timeline" => encode(api::video_timeline(string(params, "ticket")?)?),
        "wasm_source_play_video" => encode(api::wasm_source_play_video(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "choiceId")?,
            string(params, "approvedHost")?,
            bool_of(params, "consent")?,
        )?),
        "video_local_subtitles" => {
            let encoded = value(params, "bytes")?.as_str().ok_or("video.caption")?;
            if encoded.len() > (2_usize * 1024 * 1024).div_ceil(3) * 4 {
                return Err("video.limit".into());
            }
            encode(api::video_local_subtitles(
                BASE64.decode(encoded).map_err(|_| "video.caption")?,
            )?)
        }
        "video_source_subtitles" => encode(api::video_source_subtitles(
            string(params, "ticket")?,
            u32_of(params, "index")?,
        )?),
        "video_redirect_origin" => encode(api::video_redirect_origin(
            dir(),
            string(params, "ticket")?,
        )?),
        "video_redirect_decision" => encode(api::video_redirect_decision(
            dir(),
            string(params, "ticket")?,
            string(params, "origin")?,
            bool_of(params, "approved")?,
        )?),
        "close_video" => encode(api::close_video(string(params, "ticket")?)?),
        "plugin_list" => encode(api::plugin_list(dir())?),
        "plugin_inspect" => encode(api::plugin_inspect(plugin_bytes(params, "bytes")?)?),
        "plugin_catalog" => encode(api::plugin_catalog_for_profile(
            dir(),
            string(params, "url")?,
            bool_of(params, "consent")?,
        )?),
        "plugin_import" => encode(api::plugin_import(
            dir(),
            plugin_bytes(params, "bytes")?,
            string(params, "sha256")?,
            u32_of(params, "revision")?,
            bool_of(params, "consent")?,
        )?),
        "plugin_preview_install" => encode(api::plugin_preview_install(
            dir(),
            string(params, "url")?,
            string(params, "id")?,
            string(params, "sha256")?,
            u32_of(params, "revision")?,
            bool_of(params, "consent")?,
        )?),
        "plugin_install_reviewed" => encode(api::plugin_install_reviewed(
            dir(),
            string(params, "url")?,
            string(params, "id")?,
            string(params, "sha256")?,
            u32_of(params, "revision")?,
            string(params, "token")?,
            bool_of(params, "consent")?,
        )?),
        "plugin_tool_info" => encode(api::plugin_tool_info(
            dir(),
            string(params, "id")?,
            u32_of(params, "revision")?,
        )?),
        "plugin_run_tool" => {
            if params
                .get("bytes")
                .and_then(Value::as_str)
                .is_none_or(|s| s.len() > (4 * 1024 * 1024usize).div_ceil(3) * 4)
            {
                return Err("plugin.limit".into());
            }
            encode(api::plugin_run_tool(
                dir(),
                string(params, "id")?,
                u32_of(params, "revision")?,
                string(params, "sha256")?,
                string(params, "text")?,
                bytes(params, "bytes")?,
                opt_string(params, "approvedOrigin")?,
                bool_of(params, "consent")?,
            )?)
        }
        "plugin_install" => encode(api::plugin_install(
            dir(),
            string(params, "url")?,
            string(params, "id")?,
            string(params, "sha256")?,
            u32_of(params, "revision")?,
            bool_of(params, "consent")?,
        )?),
        "plugin_upgrade" => encode(api::plugin_upgrade(
            dir(),
            string(params, "url")?,
            string_list(params, "digests")?,
            u32_of(params, "revision")?,
            bool_of(params, "consent")?,
        )?),
        "plugin_change" => encode(api::plugin_change(
            dir(),
            string(params, "id")?,
            string(params, "action")?,
            u32_of(params, "revision")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_list_repositories" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_list_repositories(dir())?)
        }
        "wasm_add_repository" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_add_repository(dir(), string(params, "url")?)?)
        }
        "wasm_remove_repository" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_remove_repository(dir(), string(params, "url")?)?)
        }
        "wasm_fetch_repository_index" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_fetch_repository_index_for_preview(
                dir(),
                string(params, "url")?,
            )?)
        }
        "wasm_fetch_repository_index_for_preview" => encode(
            api::wasm_fetch_repository_index_for_preview(dir(), string(params, "url")?)?,
        ),
        "wasm_fetch_repository_index_cached" => encode(api::wasm_fetch_repository_index_cached(
            dir(),
            string(params, "url")?,
        )?),
        "wasm_repository_icon" => encode(
            api::wasm_repository_icon(
                dir(),
                string(params, "repositoryUrl")?,
                string(params, "sourceId")?,
                string(params, "moduleSha256")?,
                string(params, "iconUrl")?,
            )?
            .map(b64),
        ),
        "wasm_source_icon" => encode(
            api::wasm_source_icon(
                dir(),
                string(params, "sourceId")?,
                string(params, "moduleSha256")?,
            )?
            .map(b64),
        ),
        "wasm_compare_start" | "wasm_compare_poll" | "wasm_compare_cancel" => {
            comparison::dispatch(state, method, params)
        }
        "wasm_book_page_open" => {
            if !bool_of(params, "plain")? {
                return Err("page.permission".into());
            }
            encode(api::wasm_book_page_open(
                db(),
                dir(),
                u32_of(params, "bookId")?,
                u32_of(params, "revision")?,
                string(params, "sourceId")?,
                string(params, "bookUrl")?,
                true,
            )?)
        }

        "wasm_book_page_prepare" => encode(api::wasm_book_page_prepare(
            db(),
            dir(),
            string(params, "sessionId")?,
            string(params, "pageId")?,
            string(params, "action")?,
        )?),

        "wasm_book_page_apply" => {
            let _guard = lock(&state.db_lock);
            encode(api::wasm_book_page_apply(
                db(),
                dir(),
                string(params, "sessionId")?,
                string(params, "pageId")?,
                string(params, "action")?,
                string(params, "receipt")?,
            )?)
        }

        "wasm_book_page_discard" => encode(api::wasm_book_page_discard(
            db(),
            dir(),
            string(params, "sessionId")?,
            string(params, "receipt")?,
        )?),

        "wasm_book_page_close" => encode(api::wasm_book_page_close(
            db(),
            dir(),
            string(params, "sessionId")?,
        )?),
        "wasm_legacy_match" => {
            let _guard = lock(&state.db_lock);
            encode(api::wasm_legacy_match(
                db(),
                dir(),
                u32_of(params, "bookId")?,
            )?)
        }
        "wasm_list_source_profiles" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_list_source_profiles(dir())?)
        }
        "wasm_list_sources" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_list_sources(dir())?)
        }
        "wasm_inspect_variants" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_inspect_variants(bytes(params, "wasmBytes")?)?)
        }
        "wasm_install_variant" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_install_variant(
                dir(),
                bytes(params, "wasmBytes")?,
                string(params, "sourceId")?,
                string(params, "sha256")?,
                string_list(params, "approvedOrigins")?,
                string_list(params, "coverOrigins")?,
                bool_of(params, "consent")?,
            )?)
        }
        "wasm_source_video_options" => encode(api::wasm_source_video_options(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "choiceId")?,
            u32_of(params, "page")?,
        )?),
        "wasm_saved_media_review" => encode(api::wasm_saved_media_review(
            db(),
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
        )?),
        "wasm_saved_media_add" => encode(api::wasm_saved_media_add(
            db(),
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            typed(params, "reviewed")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_saved_media_page" => encode(api::wasm_saved_media_page(
            db(),
            string(params, "query")?,
            opt_u32(params, "before")?,
        )?),
        "wasm_library_media" => encode(api::wasm_library_media(
            db(),
            string(params, "mode")?,
            string(params, "search")?,
            opt_u32(params, "before")?,
            u32_of(params, "limit")?,
        )?),
        "wasm_media_visits" => encode(api::wasm_media_visits(
            db(),
            string(params, "search")?,
            opt_string(params, "before")?,
            u32_of(params, "limit")?,
            bool_of(params, "latest")?,
        )?),
        "wasm_media_visit_target" => encode(api::wasm_media_visit_target(
            db(),
            dir(),
            typed(params, "selection")?,
            string(params, "token")?,
            typed(params, "episodeKeys")?,
        )?),
        "wasm_media_visit_remove" => encode(api::wasm_media_visit_remove(
            db(),
            string(params, "token")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_illustrated_visit" => encode(api::wasm_illustrated_visit(
            db(),
            dir(),
            typed(params, "selection")?,
            typed(params, "request")?,
        )?),
        "wasm_saved_media_cache_artwork" => encode(api::wasm_saved_media_cache_artwork(
            db(),
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            u32_of(params, "savedId")?,
            string(params, "imageUrl")?,
        )?),
        "wasm_saved_media_remove" => encode(api::wasm_saved_media_remove(
            db(),
            typed(params, "item")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_illustrated_owner" => encode(api::wasm_illustrated_owner(
            db(),
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            opt_u32(params, "bookId")?,
        )?),
        "wasm_saved_media_position" => encode(api::wasm_saved_media_position(
            db(),
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            typed(params, "edit")?,
        )?),
        "wasm_source_identity" => encode(api::wasm_source_identity(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
        )?),
        "wasm_illustrated_open_chapter" => encode(api::wasm_illustrated_open_chapter(
            db(),
            dir(),
            typed(params, "selection")?,
            typed(params, "request")?,
        )?),
        "wasm_illustrated_index" => encode(api::wasm_illustrated_index(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
        )?),
        "wasm_illustrated_resolve_index" => encode(api::wasm_illustrated_resolve_index(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "token")?,
            string_list(params, "approvedOrigins")?,
            string(params, "operationId")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_illustrated_resolve_plan" => encode(api::wasm_illustrated_resolve_plan(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "token")?,
            string(params, "chapterKey")?,
            string_list(params, "approvedOrigins")?,
            string(params, "operationId")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_illustrated_cancel_lookup" => encode(api::wasm_illustrated_cancel_lookup(
            dir(),
            typed(params, "selection")?,
            string(params, "operationId")?,
        )?),
        "wasm_illustrated_close_index" => encode(api::wasm_illustrated_close_index(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "token")?,
        )?),
        "wasm_illustrated_catalog" => encode(api::wasm_illustrated_catalog(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
        )?),
        "wasm_illustrated_plan" => encode(api::wasm_illustrated_plan(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "chapterKey")?,
        )?),
        "wasm_illustrated_close" => encode(api::wasm_illustrated_close(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "chapterKey")?,
            string(params, "pageId")?,
        )?),
        "video_embedded_subtitles" => encode(api::video_embedded_subtitles(string_list(
            params, "chunks",
        )?)?),
        "wasm_source_preferences" => encode(api::wasm_source_preferences(
            dir(),
            typed(params, "selection")?,
        )?),
        "wasm_source_edit_preference" => encode(api::wasm_source_edit_preference(
            dir(),
            typed(params, "selection")?,
            string(params, "revision")?,
            string(params, "key")?,
            string_list(params, "values")?,
        )?),
        "wasm_source_health" => {
            encode(api::wasm_source_health(dir(), typed(params, "selection")?)?)
        }
        "book_update_policy" => {
            let _guard = lock(&state.db_lock);
            encode(api::book_update_policy(db(), u32_of(params, "bookId")?)?)
        }
        "set_book_update_policy" => {
            let _guard = lock(&state.db_lock);
            encode(api::set_book_update_policy(db(), typed(params, "policy")?)?)
        }
        "bulk_refresh_targets" => {
            let _guard = lock(&state.db_lock);
            encode(api::bulk_refresh_targets(
                db(),
                u32_list(params, "bookIds")?,
            )?)
        }
        "offline_media_list" => encode(api::offline_media_list(dir())?),
        "offline_media_library" => {
            let _guard = lock(&state.db_lock);
            encode(api::offline_media_library(
                db(),
                dir(),
                bool_of(params, "incognito")?,
            )?)
        }
        "offline_personal_revision" => encode(api::offline_personal_revision(
            dir(),
            string(params, "ticket")?,
            bool_of(params, "incognito")?,
        )?),
        "offline_personal_load" => encode(api::offline_personal_load(
            dir(),
            string(params, "ticket")?,
            string(params, "revision")?,
            bool_of(params, "incognito")?,
        )?),
        "offline_personal_save" => {
            // Deletion requires an explicit null, a reviewed version and approval.
            if !params.contains_key("captions") {
                return Err("video.invalid".into());
            }
            encode(api::offline_personal_save(
                dir(),
                string(params, "ticket")?,
                opt_string(params, "revision")?,
                typed(params, "captions").map_err(|_| "video.invalid")?,
                bool_of(params, "approved")?,
                bool_of(params, "incognito")?,
            )?)
        }
        "offline_media_start" => {
            let ticket = string(params, "ticket")?;
            let title = string(params, "title")?;
            let approved = bool_of(params, "approved")?;
            let incognito = bool_of(params, "incognito")?;
            if params.contains_key("episode") {
                let episode = typed(params, "episode").map_err(|_| "video.invalid")?;
                encode(api::offline_media_start_episode(
                    dir(),
                    ticket,
                    title,
                    approved,
                    incognito,
                    episode,
                )?)
            } else {
                encode(api::offline_media_start(
                    dir(),
                    ticket,
                    title,
                    approved,
                    incognito,
                )?)
            }
        }
        "offline_media_resume" => encode(api::offline_media_resume(
            dir(),
            string(params, "id")?,
            string(params, "ticket")?,
            bool_of(params, "approved")?,
            bool_of(params, "incognito")?,
        )?),
        "offline_media_save_subtitle" => encode(api::offline_media_save_subtitle(
            dir(),
            string(params, "id")?,
            string(params, "ticket")?,
            u32_of(params, "index")?,
            string(params, "language")?,
            bool_of(params, "approved")?,
            bool_of(params, "incognito")?,
        )?),
        "offline_media_captions" => encode(api::offline_media_captions(
            dir(),
            string(params, "id")?,
            opt_string(params, "ticket")?,
            bool_of(params, "incognito")?,
        )?),
        "offline_media_save_caption" => {
            let request: OfflineCaptionSave = reviewed_record(
                params,
                "request",
                &["ticket", "index", "language", "revision", "replace"],
            )?;
            encode(api::offline_media_save_caption(
                dir(),
                string(params, "id")?,
                request.ticket,
                request.index,
                request.language,
                request.revision,
                request.replace,
                bool_of(params, "approved")?,
                bool_of(params, "incognito")?,
            )?)
        }
        "offline_media_remove_caption" => encode(api::offline_media_remove_caption(
            dir(),
            string(params, "id")?,
            u32_of(params, "index")?,
            string(params, "revision")?,
            bool_of(params, "approved")?,
            bool_of(params, "incognito")?,
        )?),
        "video_caption_tracks" => encode(api::video_caption_tracks(
            omnira_engine::data::check_caption_ticket(&dir(), string(params, "ticket")?)?,
            string(params, "operationId")?,
        )?),
        "video_discover_captions" => encode(api::video_discover_captions(
            omnira_engine::data::check_caption_ticket(&dir(), string(params, "ticket")?)?,
            string(params, "operationId")?,
            string(params, "providerId")?,
            typed(params, "approvedOrigins")?,
            bool_of(params, "consent")?,
        )?),
        "video_read_caption" => encode(api::video_read_caption(
            omnira_engine::data::check_caption_ticket(&dir(), string(params, "ticket")?)?,
            string(params, "operationId")?,
            string(params, "trackId")?,
            typed(params, "approvedOrigins")?,
            bool_of(params, "consent")?,
        )?),
        "video_cancel_caption" => encode(api::video_cancel_caption(
            string(params, "ticket")?,
            string(params, "operationId")?,
        )?),
        "video_position" => {
            let _guard = lock(&state.db_lock);
            encode(api::video_position(
                db(),
                dir(),
                string(params, "ticket")?,
                bool_of(params, "incognito")?,
            )?)
        }
        "video_save_position" => {
            let _guard = lock(&state.db_lock);
            encode(api::video_save_position(
                db(),
                dir(),
                string(params, "ticket")?,
                typed(params, "position")?,
                bool_of(params, "ended")?,
                bool_of(params, "incognito")?,
            )?)
        }
        "video_clear_positions" => {
            let _guard = lock(&state.db_lock);
            encode(api::video_clear_positions(
                db(),
                bool_of(params, "approved")?,
            )?)
        }
        "offline_media_matching" => encode(api::offline_media_matching(
            dir(),
            string(params, "ticket")?,
        )?),
        "offline_media_pause" => encode(api::offline_media_pause(dir(), string(params, "id")?)?),
        "offline_media_remove" => encode(api::offline_media_remove(dir(), string(params, "id")?)?),
        "offline_media_suspend" => encode(api::offline_media_suspend(dir())?),
        "offline_media_play" => encode(api::offline_media_play(dir(), string(params, "id")?)?),
        "wasm_discovery_schema" => encode(api::wasm_discovery_schema(
            dir(),
            typed(params, "selection")?,
        )?),
        "wasm_discovery_cancel" => encode(api::wasm_discovery_cancel(
            dir(),
            typed(params, "selection")?,
            string(params, "operationId")?,
        )?),
        "wasm_repository_policy" => {
            encode(api::wasm_repository_policy(dir(), string(params, "url")?)?)
        }
        "wasm_repository_configure" => encode(api::wasm_repository_configure(
            dir(),
            string(params, "url")?,
            typed(params, "policy")?,
            bool_of(params, "approved")?,
        )?),
        "wasm_repository_review" => encode(api::wasm_repository_review(
            dir(),
            string(params, "url")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_repository_review_cached" => encode(api::wasm_repository_review_cached(
            dir(),
            string(params, "url")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_repository_install_set" => encode(api::wasm_repository_install_set(
            dir(),
            string(params, "url")?,
            string(params, "release")?,
            typed(params, "members")?,
            bool_of(params, "approved")?,
        )?),
        "wasm_repository_install" => encode(api::wasm_repository_install(
            dir(),
            string(params, "url")?,
            string(params, "release")?,
            bool_of(params, "approved")?,
        )?),
        "wasm_repository_screenshot" => encode(b64(api::wasm_repository_screenshot(
            dir(),
            string(params, "url")?,
            string(params, "release")?,
            u32_of(params, "index")?,
            bool_of(params, "consent")?,
        )?)),
        "plugin_catalog_for_profile" => encode(api::plugin_catalog_for_profile(
            dir(),
            string(params, "url")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_illustrated_progress" => {
            let _guard = lock(&state.db_lock);
            encode(api::wasm_illustrated_progress(
                db(),
                dir(),
                typed(params, "selection")?,
                string(params, "bookUrl")?,
                opt_u32(params, "bookId")?,
            )?)
        }
        "wasm_illustrated_save" => {
            let _guard = lock(&state.db_lock);
            encode(api::wasm_illustrated_save(
                db(),
                dir(),
                typed(params, "selection")?,
                string(params, "bookUrl")?,
                typed(params, "edit")?,
            )?)
        }
        "video_storyboard_frame" => encode(b64(api::video_storyboard_frame(
            string(params, "ticket")?,
            u32_of(params, "positionMs")?,
        )?)),
        "wasm_attachment_catalog" => encode(api::wasm_attachment_catalog(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "operationId")?,
        )?),
        "wasm_attachment_fetch" => encode(b64(api::wasm_attachment_fetch(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "id")?,
            string_list(params, "approvedOrigins")?,
            string(params, "operationId")?,
            bool_of(params, "consent")?,
        )?)),
        "wasm_attachment_prepare_import" => {
            let request: AttachmentImportRequest = reviewed_record(
                params,
                "request",
                &["bookUrl", "id", "approvedOrigins", "operationId"],
            )?;
            encode(api::wasm_attachment_prepare_import(
                db(),
                dir(),
                typed(params, "selection")?,
                request.book_url,
                request.id,
                request.approved_origins,
                request.operation_id,
                bool_of(params, "consent")?,
            )?)
        }
        "wasm_attachment_finish_import" => {
            let _guard = collection_lock(state)?;
            let request: AttachmentImportRequest = reviewed_record(
                params,
                "request",
                &["bookUrl", "id", "approvedOrigins", "operationId"],
            )?;
            encode(api::wasm_attachment_finish_import(
                db(),
                dir(),
                typed(params, "selection")?,
                request.book_url,
                request.id,
                request.approved_origins,
                request.operation_id,
                string(params, "receipt")?,
                bool_of(params, "consent")?,
            )?)
        }
        "wasm_attachment_cancel" => encode(api::wasm_attachment_cancel(
            dir(),
            typed(params, "selection")?,
            string(params, "operationId")?,
        )?),
        "wasm_video_catalog" => encode(api::wasm_video_catalog(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
        )?),
        "wasm_video_resolve_catalog" => encode(api::wasm_video_resolve_catalog(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "token")?,
            string(params, "operationId")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_video_resolution_plan" => encode(api::wasm_video_resolution_plan(
            dir(),
            typed(params, "selection")?,
            string(params, "bookUrl")?,
            string(params, "choiceId")?,
        )?),
        "wasm_video_resolve" => {
            let request: VideoResolutionRequest = reviewed_record(
                params,
                "request",
                &["bookUrl", "choiceId", "page", "token", "operationId"],
            )?;
            encode(api::wasm_video_resolve(
                dir(),
                typed(params, "selection")?,
                request.book_url,
                request.choice_id,
                request.page,
                request.token,
                request.operation_id,
                bool_of(params, "consent")?,
            )?)
        }
        "wasm_video_resolve_cancel" => encode(api::wasm_video_resolve_cancel(
            dir(),
            typed(params, "selection")?,
            string(params, "operationId")?,
        )?),
        "wasm_source_begin_sign_in" => encode(api::wasm_source_begin_sign_in(
            dir(),
            typed(params, "selection")?,
            string(params, "origin")?,
            string(params, "review")?,
            bool_of(params, "allowRenewal")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_source_finish_sign_in" => encode(api::wasm_source_finish_sign_in(
            dir(),
            typed(params, "selection")?,
            string(params, "origin")?,
            string(params, "review")?,
            string(params, "attempt")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_source_cancel_sign_in" => encode(api::wasm_source_cancel_sign_in(
            dir(),
            typed(params, "selection")?,
            string(params, "attempt")?,
        )?),
        "wasm_source_renew_sign_in" => encode(api::wasm_source_renew_sign_in(
            dir(),
            typed(params, "selection")?,
            string(params, "origin")?,
            string(params, "review")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_source_forget_sign_in" => encode(api::wasm_source_forget_sign_in(
            dir(),
            typed(params, "selection")?,
            string(params, "origin")?,
            string(params, "review")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_pause_access" => encode(api::wasm_pause_access(dir())?),
        "provider_online_preview" => encode(api::provider_online_preview(
            db(),
            dir(),
            typed(params, "selection")?,
            typed(params, "draft")?,
            string(params, "operationId")?,
            bool_of(params, "consent")?,
        )?),
        "provider_online_apply" => encode(api::provider_online_apply(
            db(),
            dir(),
            typed(params, "selection")?,
            typed(params, "draft")?,
            string(params, "operationId")?,
            typed(params, "approval")?,
        )?),
        "provider_online_cancel" => encode(api::provider_online_cancel(
            dir(),
            typed(params, "selection")?,
            string(params, "operationId")?,
        )?),
        "wasm_inspect_bytes" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_inspect_bytes(bytes(params, "wasmBytes")?)?)
        }
        "wasm_install_from_url" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_install_from_url(
                dir(),
                string(params, "wasmUrl")?,
                string(params, "expectedSha256")?,
                string_list(params, "approvedOrigins")?,
                string_list(params, "coverOrigins")?,
                opt_string(params, "repositoryUrl")?,
            )?)
        }
        "wasm_install_from_url_for_source" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_install_from_url_for_source(
                dir(),
                typed(params, "entry")?,
                opt_string(params, "repositoryUrl")?,
            )?)
        }
        "wasm_install_from_bytes" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_install_from_bytes(
                dir(),
                bytes(params, "wasmBytes")?,
                string_list(params, "approvedOrigins")?,
                string_list(params, "coverOrigins")?,
            )?)
        }
        "wasm_set_source_enabled" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_set_source_enabled(
                dir(),
                string(params, "sourceId")?,
                bool_of(params, "enabled")?,
            )?)
        }
        "wasm_open_source_site" | "wasm_close_source_site" => site::dispatch(state, method, params),
        "wasm_source_access" | "wasm_source_set_access" | "wasm_revoke_access"
            if state.lan_tls.is_some() =>
        {
            Err("source.permission".into())
        }
        "wasm_source_access" => {
            encode(api::wasm_source_access(dir(), typed(params, "selection")?)?)
        }
        "wasm_source_set_access" => {
            let approval =
                typed::<omnira_engine::data::wasm_sources::WasmRequestApproval>(params, "approval")
                    .map_err(|_| "source.permission")?;
            if !approval.bearer.is_empty() || !approval.refresh_bearer.is_empty() {
                return Err("source.permission".into());
            }
            encode(api::wasm_source_set_access(
                dir(),
                typed(params, "selection")?,
                approval,
            )?)
        }
        "wasm_revoke_access" => {
            state.site_visits.revoke(None);
            encode(api::wasm_revoke_access(dir())?)
        }
        "wasm_source_recovery_set" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_recovery_set(
                dir(),
                typed(params, "selection")?,
            )?)
        }
        "wasm_source_rollback_set" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_rollback_set(
                dir(),
                typed(params, "selection")?,
                typed(params, "reviewed")?,
                bool_of(params, "consent")?,
            )?)
        }
        "wasm_source_rollback_candidate" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_rollback_candidate(
                dir(),
                typed(params, "selection")?,
            )?)
        }
        "wasm_source_rollback" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_rollback(
                dir(),
                typed(params, "selection")?,
                typed(params, "reviewed")?,
                bool_of(params, "consent")?,
            )?)
        }
        "wasm_uninstall_source" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_uninstall_source(
                dir(),
                string(params, "sourceId")?,
            )?)
        }
        "wasm_discovery_query"
        | "wasm_source_listings"
        | "wasm_source_filter_fields"
        | "wasm_source_filters"
        | "wasm_source_filtered_books"
        | "wasm_source_book_list"
        | "wasm_source_search"
        | "wasm_source_book_details"
        | "wasm_source_catalog"
        | "wasm_source_chapters"
        | "wasm_source_chapter_content" => sources::dispatch(state, method, params, None),
        "wasm_source_fetch_cover" => {
            let _guard = lock(&state.source_lock);
            encode(b64(api::wasm_source_fetch_cover(
                dir(),
                string(params, "sourceId")?,
                string(params, "url")?,
            )?))
        }
        "wasm_source_get_settings" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_get_settings(
                dir(),
                string(params, "sourceId")?,
            )?)
        }
        "wasm_source_set_setting" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_set_setting(
                dir(),
                string(params, "sourceId")?,
                string(params, "key")?,
                string(params, "value")?,
            )?)
        }
        "wasm_source_clear_session" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_clear_session(
                dir(),
                string(params, "sourceId")?,
                string(params, "expectedSha256")?,
            )?)
        }
        "wasm_source_merge_cookies" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_merge_cookies(
                dir(),
                string(params, "sourceId")?,
                typed::<Vec<WasmCookie>>(params, "cookies").map_err(|_| "source.invalid")?,
            )?)
        }
        "wasm_source_user_agent" => encode(api::wasm_source_user_agent()),
        "wasm_source_user_agent_config" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_user_agent_config(
                dir(),
                opt_string(params, "sourceId")?,
            )?)
        }
        "wasm_source_set_user_agent" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_set_user_agent(
                dir(),
                opt_string(params, "sourceId")?,
                opt_string(params, "userAgent")?,
            )?)
        }
        "wasm_source_cached_book" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_cached_book(
                dir(),
                string(params, "sourceId")?,
                string(params, "expectedSha256")?,
                string(params, "bookUrl")?,
            )?)
        }
        "wasm_source_store_cached_book" => {
            let _guard = lock(&state.source_lock);
            let book: omnira_engine::data::wasm_sources::WasmCachedBook =
                serde_json::from_value(value(params, "book")?.clone())
                    .map_err(|_| invalid("book"))?;
            encode(api::wasm_source_store_cached_book(
                dir(),
                string(params, "sourceId")?,
                string(params, "expectedSha256")?,
                book,
            )?)
        }
        "wasm_source_invalidate_cached_book" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_invalidate_cached_book(
                dir(),
                string(params, "sourceId")?,
                string(params, "bookUrl")?,
            )?)
        }
        "wasm_source_book_cache_stats" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_book_cache_stats(
                dir(),
                bool_of(params, "clear")?,
            )?)
        }
        "wasm_source_cover_cache_stats" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_cover_cache_stats(
                dir(),
                bool_of(params, "clear")?,
            )?)
        }
        "wasm_source_begin_webview" => {
            if params.len() != 2 {
                return Err("source.permission".into());
            }
            let _guard = lock(&state.source_lock);
            let receipt = api::wasm_source_begin_webview(
                dir(),
                string(params, "sourceId")?,
                string(params, "url")?,
            )?;
            encode(legacy_webview_receipt(receipt)?)
        }
        "wasm_source_cache_webview_checked" => {
            if params.len() != 6 {
                return Err("source.permission".into());
            }
            let receipt = legacy_webview_receipt(string(params, "receipt")?)?;
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_cache_webview_checked(
                dir(),
                string(params, "sourceId")?,
                string(params, "url")?,
                string(params, "finalUrl")?,
                string(params, "body")?,
                typed::<Vec<WasmCookie>>(params, "cookies").map_err(|_| "source.invalid")?,
                receipt,
            )?)
        }
        "wasm_source_cache_webview" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_cache_webview(
                dir(),
                string(params, "sourceId")?,
                string(params, "url")?,
                string(params, "finalUrl")?,
                string(params, "body")?,
                typed::<Vec<WasmCookie>>(params, "cookies").map_err(|_| "source.invalid")?,
            )?)
        }
        // -------------------------------------------------------- server platform
        "vault_read" => encode(platform::vault_read(
            state,
            &string(params, "namespace")?,
            &string(params, "key")?,
        )?),
        "vault_replace" => encode(platform::vault_replace(
            state,
            &string(params, "namespace")?,
            &string(params, "key")?,
            opt_string(params, "value")?,
        )?),
        "storage_backup_dir" => {
            let (id, label) = platform::storage_backup_dir(state)?;
            Ok(json!({ "id": id, "label": label }))
        }
        "storage_write_backup" => {
            let path = platform::storage_write_backup(
                state,
                &string(params, "name")?,
                &bytes(params, "data")?,
            )?;
            encode(path)
        }
        // A personal reader backdrop belongs to the local UI only.
        name if name.starts_with("reader_paper_") && state.config.lan.is_some() => {
            Err("paper.unavailable".into())
        }
        "reader_paper_prepare" => encode(b64(api::reader_paper_prepare(paper_bytes(
            params, "bytes",
        )?)?)),
        "reader_paper_selection" => encode(api::reader_paper_selection(db())?),
        "reader_paper_read" => encode(b64(api::reader_paper_read(
            db(),
            string(params, "expected")?,
        )?)),
        "reader_paper_replace" => encode(api::reader_paper_replace(
            db(),
            opt_string(params, "expected")?,
            paper_bytes(params, "bytes")?,
        )?),
        "reader_paper_remove" => {
            encode(api::reader_paper_remove(db(), string(params, "expected")?)?)
        }
        "reader_font_catalog" => encode(api::reader_font_catalog(
            db(),
            typed::<ReaderFontQuery>(params, "query")?,
        )?),
        "reader_font_preview" => encode(b64(api::reader_font_preview(
            db(),
            string(params, "family")?,
            string(params, "variant")?,
            string(params, "script")?,
        )?)),
        "reader_font_preview_request" => encode(
            api::reader_font_preview_request(
                db(),
                string(params, "family")?,
                string(params, "variant")?,
                string(params, "script")?,
                string(params, "operationId")?,
            )?
            .map(b64),
        ),
        "reader_font_preview_cancel" => encode(api::reader_font_preview_cancel(
            db(),
            string(params, "operationId")?,
        )?),
        "reader_font_download" => encode(api::reader_font_download(
            db(),
            string(params, "family")?,
            string(params, "variant")?,
        )?),
        "reader_font_download_request" => encode(api::reader_font_download_request(
            db(),
            string(params, "family")?,
            string(params, "variant")?,
            string(params, "operationId")?,
        )?),
        "reader_font_download_cancel" => encode(api::reader_font_download_cancel(
            db(),
            string(params, "operationId")?,
        )?),
        "reader_font_favorite" => encode(api::reader_font_favorite(
            db(),
            string(params, "family")?,
            bool_of(params, "value")?,
        )?),
        "reader_font_deselect" => {
            encode(api::reader_font_deselect(db(), string(params, "digest")?)?)
        }
        "reader_font_forget" => encode(api::reader_font_forget(db(), string(params, "digest")?)?),
        "reader_font_keep" => encode(api::reader_font_keep(db(), string(params, "digest")?)?),
        "reader_font_save" => encode(api::reader_font_save(
            db(),
            bytes(params, "data")?,
            opt_string(params, "digest")?,
        )?),
        "reader_font_read" => encode(
            api::reader_font_read(
                db(),
                string(params, "digest")?,
                opt_string(params, "name")?,
                opt_u32(params, "size")?,
            )?
            .map(b64),
        ),
        "reader_font_collect" => {
            drop(collection_lock(state)?);
            encode(api::reader_font_collect(
                db(),
                string_list(params, "keep")?,
            )?)
        }
        "validate_wave" => encode(api::validate_wave(
            bytes(params, "header")?,
            u32_of(params, "size")?,
        )?),
        "font_save" => encode(platform::font_save(
            state,
            &string(params, "digest")?,
            &bytes(params, "data")?,
        )?),
        "font_read" => encode(platform::font_read(state, &string(params, "digest")?)?.map(b64)),
        "font_collect" => {
            drop(collection_lock(state)?);
            encode(platform::font_collect(
                state,
                &string_list(params, "keep")?,
            )?)
        }
        "prefs_get_all" => encode(platform::prefs_get_all(state)?),
        "prefs_set" => encode(platform::prefs_set(
            state,
            &string(params, "key")?,
            &string(params, "valueType")?,
            value(params, "value")?.clone(),
        )?),
        "prefs_remove" => encode(platform::prefs_remove(state, &string(params, "key")?)?),
        "prefs_clear" => {
            let prefix = opt_string(params, "prefix")?.unwrap_or_else(|| "flutter.".into());
            let allow = match params.get("allowList") {
                None | Some(Value::Null) => None,
                Some(_) => Some(string_list(params, "allowList")?),
            };
            encode(platform::prefs_clear(state, &prefix, allow.as_deref())?)
        }
        "sync_config_load"
        | "sync_config_restore_defaults"
        | "sync_config_update"
        | "sync_config_probe"
        | "sync_config_project"
        | "sync_config_import"
        | "sync_config_clear"
        | "sync_config_export" => sync_config::dispatch(state, method, params),
        "community_hub"
        | "community_profile_summary"
        | "community_profile_social"
        | "community_post_profile_comment"
        | "community_profile_avatar"
        | "community_profile_cover"
        | "community_profile"
        | "community_own_donation"
        | "community_own_rank"
        | "community_discord_online"
        | "community_sign_in"
        | "community_login_at"
        | "community_sign_up"
        | "community_sign_out"
        | "community_change_password"
        | "community_reset_password"
        | "community_reset_password_at"
        | "community_update_profile"
        | "community_reading_leaderboard"
        | "community_donation_leaderboard"
        | "community_sync_reviewed_reading_stats"
        | "community_sync_reading_stats_with_speed"
        | "community_sync_reading_stats"
        | "community_books"
        | "community_chapters"
        | "community_chapter_content"
        | "community_publish_book"
        | "community_rate_chapter"
        | "community_art"
        | "community_discord_message"
        | "community_discord_image"
        | "community_discord_destination"
        | "community_discord_post"
        | "community_artwork"
        | "community_art_detail"
        | "community_art_for_book"
        | "community_report_art"
        | "community_submit_art"
        | "community_toggle_like"
        | "community_plugins"
        | "community_badges"
        | "community_transactions"
        | "community_check_in"
        | "community_claim_check_in"
        | "community_titles"
        | "community_equip_title"
        | "community_purchase_title"
        | "community_spend"
        | "community_submit_proof"
        | "community_developer_plugins"
        | "community_register_plugin"
        | "community_pending_proofs"
        | "community_review_proof"
        | "community_pending_art"
        | "community_review_art"
        | "community_admin_users"
        | "community_assign_badge"
        | "community_announce"
        | "community_book_reviews"
        | "community_review_submission"
        | "community_review_publication"
        | "community_publish_book_review"
        | "community_publish_chapter_review"
        | "community_submit_book_review"
        | "community_chapter_reviews"
        | "community_submit_chapter_review"
        | "community_public_glossary"
        | "community_my_glossary"
        | "community_sync_glossary"
        | "community_review_reading_glossary"
        | "community_upload_reviewed_glossary"
        | "community_sync_reading_glossary"
        | "community_achievements"
        | "community_evaluate_reviewed_achievements"
        | "community_evaluate_achievements" => community::dispatch(state, method, params),
        "tracking_accounts"
        | "tracking_origin"
        | "tracking_connect"
        | "tracking_authorize"
        | "tracking_finish"
        | "tracking_cancel"
        | "tracking_search"
        | "tracking_change"
        | "tracking_record"
        | "tracking_linked"
        | "tracking_review_progress"
        | "tracking_send_progress"
        | "tracking_sync_reviewed"
        | "tracking_sync_policy"
        | "tracking_record_network" => tracking::dispatch(state, method, params),
        "speech_profiles_load"
        | "speech_profile_save"
        | "speech_profile_delete"
        | "speech_profile_select"
        | "speech_legacy_matches"
        | "speech_find_text"
        | "speech_passage_ends"
        | "speech_validate"
        | "speech_cache"
        | "speech_cache_chapter"
        | "speech_cache_size"
        | "speech_cache_inventory"
        | "speech_clear_inventory"
        | "speech_aged_inventory"
        | "speech_clear_aged_inventory"
        | "speech_cache_reviewed_plan"
        | "speech_cache_download_plan"
        | "speech_cache_plan"
        | "speech_render"
        | "speech_discover"
        | "speech_probe"
        | "speech_cancel" => speech::dispatch(state, method, params),
        "cloud_status" => {
            let _guard = lock(&state.db_lock);
            encode(api::cloud_status(db())?)
        }
        "translation_read_view" => {
            drop(collection_lock(state)?);
            encode(api::translation_read_view(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "chapterIndex")?,
            )?)
        }
        "translation_find_text" => {
            drop(collection_lock(state)?);
            encode(api::translation_find_text(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "chapterIndex")?,
                string(params, "revision")?,
                string(params, "query")?,
                u32_of(params, "fromUtf16")?,
                u32_of(params, "limit")?,
            )?)
        }
        "translation_search_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_search_page(
                db(),
                opt_u32(params, "bookId")?,
                string(params, "query")?,
                opt_u32(params, "chapterNumber")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
                opt_bool(params, "inspectStored")?.unwrap_or(false),
            )?)
        }
        "translation_page" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_page(
                db(),
                opt_u32(params, "bookId")?,
                u32_of(params, "offset")?,
                u32_of(params, "limit")?,
                opt_bool(params, "inspectStored")?.unwrap_or(false),
            )?)
        }
        "translation_inspect" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_inspect(
                db(),
                opt_u32(params, "bookId")?,
                opt_u32(params, "chapterIndex")?,
                bool_of(params, "replaceExisting")?,
            )?)
        }
        "community_translation_endpoint" => {
            drop(collection_lock(state)?);
            encode(api::community_translation_endpoint(db())?)
        }
        "community_translation_health" => {
            drop(collection_lock(state)?);
            encode(api::community_translation_health(
                db(),
                string(params, "approvedEndpoint")?,
            )?)
        }
        "community_translation_prepare" => {
            drop(collection_lock(state)?);
            encode(api::community_translation_prepare(
                db(),
                dir(),
                u32_of(params, "bookId")?,
                u32_of(params, "chapterIndex")?,
            )?)
        }
        "community_translation_run" => {
            drop(collection_lock(state)?);
            encode(api::community_translation_run(
                db(),
                dir(),
                typed(params, "request")?,
            )?)
        }
        "translation_models"
        | "translation_test_connection"
        | "translation_test_connection_v2"
        | "translation_subtitle_approve"
        | "translation_subtitle_revoke"
        | "translation_subtitle_text"
        | "translation_catalog_approve"
        | "translation_catalog_revoke"
        | "translation_catalog_text"
        | "translation_review_next"
        | "translation_enqueue_next"
        | "translation_start_exclusive"
        | "translation_start"
        | "translation_state"
        | "translation_clear_reviewed"
        | "translation_control"
        | "translation_result"
        | "translation_bilingual_columns"
        | "translation_bilingual" => translation::dispatch(state, method, params),
        "translation_save" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_save(
                db(),
                typed(params, "entry")?,
                opt_string(params, "original")?,
            )?)
        }
        "translation_get" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_get(
                db(),
                u32_of(params, "bookId")?,
                u32_of(params, "chapterIndex")?,
                opt_bool(params, "matching")?.unwrap_or(false),
            )?)
        }
        "translation_list" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_list(db(), opt_u32(params, "bookId")?)?)
        }
        "translation_review_delete" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_review_delete(
                db(),
                typed(params, "expected")?,
            )?)
        }
        "translation_delete_reviewed" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_delete_reviewed(
                db(),
                typed(params, "expected")?,
                string(params, "previewId")?,
            )?)
        }
        "translation_delete" => {
            let _guard = lock(&state.db_lock);
            encode(api::translation_delete(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "chapterIndex")?,
            )?)
        }
        "quote_list" => {
            let _guard = collection_lock(state)?;
            encode(api::quote_list(db(), opt_string(params, "query")?)?)
        }
        "quote_count" => {
            let _guard = collection_lock(state)?;
            encode(api::quote_count(db())?)
        }
        "quote_save" => {
            let _guard = collection_lock(state)?;
            encode(api::quote_save(db(), typed(params, "entry")?)?)
        }
        "quote_delete" => {
            let _guard = collection_lock(state)?;
            encode(api::quote_delete(
                db(),
                string(params, "id")?,
                typed(params, "updatedAtMs")?,
            )?)
        }
        "quote_exports" => {
            let _guard = collection_lock(state)?;
            encode(api::quote_exports(
                db(),
                string(params, "id")?,
                typed(params, "updatedAtMs")?,
                u32_of(params, "background")?,
                u32_of(params, "foreground")?,
                u32_of(params, "accent")?,
            )?)
        }
        "review_get" => {
            let _guard = collection_lock(state)?;
            encode(api::review_get(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "chapterIndex")?,
            )?)
        }
        "review_change" => {
            // Both fields are mandatory. Only an explicit null can create or
            // delete a record, and parsing errors never include review text.
            let expected = typed(params, "expected").map_err(|_| "review.invalid")?;
            let replacement = typed(params, "replacement").map_err(|_| "review.invalid")?;
            let _guard = collection_lock(state)?;
            encode(api::review_change(db(), expected, replacement)?)
        }
        "review_save" => {
            let _guard = collection_lock(state)?;
            encode(api::review_save(db(), typed(params, "entry")?)?)
        }
        "review_delete" => {
            let _guard = collection_lock(state)?;
            encode(api::review_delete(
                db(),
                u32_of(params, "bookId")?,
                opt_u32(params, "chapterIndex")?,
            )?)
        }
        "chapter_reviews" => {
            let _guard = collection_lock(state)?;
            encode(api::chapter_reviews(db(), u32_of(params, "bookId")?)?)
        }
        "chapter_review_count" => {
            let _guard = collection_lock(state)?;
            encode(api::chapter_review_count(db(), u32_of(params, "bookId")?)?)
        }
        other => Err(format!("unknown RPC method '{other}'")),
    }
}

/// Builds the JSON envelope returned by `POST /rpc`.
///
/// When the server runs with a [`ChallengeSolver`] (desktop window mode) and a
/// source call fails because it needs a verified browser page, the solver
/// opens the verification UI, the rendered page and cookies are cached in the
/// engine, and the call is retried before answering the web UI.
pub fn envelope(state: &ServerState, method: &str, params: &Value) -> Value {
    use omnira_engine::data::{telemetry::Layer, trace_scope};
    match trace_scope::measure(&state.db_path(), Layer::Engine, method, || {
        run_with_challenge(state, method, params)
    }) {
        // Move large legacy base64 strings straight into their envelope.
        Ok(result) => Value::Object(Map::from_iter([
            ("ok".into(), Value::Bool(true)),
            ("result".into(), result),
        ])),
        Err(error) => json!({ "ok": false, "error": error }),
    }
}

fn run_with_challenge(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    if let Some(solver) = state.challenge_solver.as_deref()
        && site::is_local(state)
        && let Some(map) = params.as_object()
        && sources::interactive_read(method, map)
    {
        return sources::dispatch(state, method, map, Some(solver));
    }
    dispatch(state, method, params)
}

/// A rendered-page request can never be a sign-in. The isolated sign-in
/// surface uses its own explicit confirmation and never captures HTML.
fn legacy_webview_receipt(receipt: String) -> Result<String, String> {
    if receipt.starts_with("session1.") || receipt.starts_with("verify1.") {
        return Err("source.unsupported".into());
    }
    Ok(receipt)
}

fn begin_legacy_webview(dir: &str, source_id: &str, marker: &str) -> Result<String, String> {
    wasm_sources::source_begin_webview_read(dir, source_id, marker).and_then(legacy_webview_receipt)
}

/// No source or collection mutex may be held while the user is in the
/// WebView. A cancelled job must not persist a late page or cookie.
fn verify_challenge(
    state: &ServerState,
    source_id: &str,
    marker: &str,
    still_current: impl Fn() -> Result<(), String>,
) -> Result<bool, String> {
    let Some(request) = parse_challenge(marker) else {
        return Ok(false);
    };
    let Some(solver) = state.challenge_solver.as_deref() else {
        return Ok(false);
    };
    let (selected, receipt) = {
        let _guard = lock(&state.source_lock);
        let selected = sources::active(&state.sources_dir(), source_id)?;
        let receipt = begin_legacy_webview(&state.sources_dir(), source_id, marker)?;
        (selected, receipt)
    };
    // Downloads and comparisons resume a host-bound document. Windows
    // supplies its own Fetch labels when there is no foreground widget.
    still_current()?;
    let result = site::fetch_document(solver, &Default::default(), &request, None);
    still_current()?;
    let Ok(Some(solved)) = result else {
        return Ok(false);
    };
    let stored = store_verified_page(
        state,
        &selected,
        &request,
        solved,
        receipt,
        PageOwner::Job(&still_current),
    );
    // A job can also be superseded while the verified page is being stored.
    still_current()?;
    Ok(stored.is_ok())
}

enum PageOwner<'a> {
    Visit(&'a AtomicBool),
    Job(&'a dyn Fn() -> Result<(), String>),
}

fn store_verified_page(
    state: &ServerState,
    selected: &wasm_sources::WasmInstalledSource,
    request: &ChallengeRequest,
    solved: SolvedChallenge,
    receipt: String,
    owner: PageOwner<'_>,
) -> Result<(), String> {
    let _guard = lock(&state.source_lock);
    if let PageOwner::Visit(cancelled) = owner {
        check_visit(cancelled)?;
    }
    if sources::active(&state.sources_dir(), &selected.id)? != *selected {
        return Err("source.conflict".into());
    }
    let cookies = solved
        .cookies
        .into_iter()
        .map(|cookie| omnira_source_host::cookies::StoredCookie {
            name: cookie.name,
            value: cookie.value,
            domain: cookie.domain,
            path: cookie.path,
            secure: cookie.secure,
            expires_at_unix: cookie.expires_at_unix,
        })
        .collect();
    // A job check can call back into the engine. Only the cheap visit flag
    // may be read inside the engine's final publication guard.
    let cancelled = match owner {
        PageOwner::Visit(flag) => {
            check_visit(flag)?;
            Some(flag)
        }
        PageOwner::Job(current) => {
            current()?;
            None
        }
    };
    wasm_sources::source_cache_webview_if_current(
        &state.sources_dir(),
        &selected.id,
        &request.url,
        wasm_sources::VerifiedSourcePage {
            final_url: solved.final_url,
            body: solved.html,
            cookies,
        },
        &receipt,
        &|| cancelled.is_none_or(|flag| !flag.load(Ordering::Acquire)),
    )
}

/// Number of verification rounds allowed for one RPC call before giving up.
const MAX_CHALLENGE_ATTEMPTS: usize = 3;

fn check_visit(cancelled: &AtomicBool) -> Result<(), String> {
    if cancelled.load(Ordering::Acquire) {
        return Err("source.cancelled".into());
    }
    Ok(())
}

fn retry_with_challenge(
    solver: &dyn ChallengeSolver,
    cancelled: &std::sync::Arc<std::sync::atomic::AtomicBool>,
    review: Option<&sources::Review>,
    mut run: impl FnMut() -> Result<Value, String>,
    mut store: impl FnMut(&ChallengeRequest, SolvedChallenge) -> Result<(), String>,
) -> Result<Value, String> {
    let active = || check_visit(cancelled);
    let mut seen = std::collections::HashSet::new();
    active()?;
    let mut result = run();
    for _ in 0..MAX_CHALLENGE_ATTEMPTS {
        active()?;
        let Err(error) = &result else {
            return result;
        };
        let Some(request) = parse_challenge(error) else {
            return result;
        };
        if !seen.insert(request.url.clone()) {
            return Err("source.verification".into());
        }
        let labels = review.and_then(|review| review.labels.clone());
        let rendered = review.is_some_and(|review| {
            review
                .receipt
                .borrow()
                .as_deref()
                .is_some_and(|key| key.starts_with("read1."))
        });
        let session = review.and_then(|review| {
            let binding = review.receipt.borrow();
            let key = binding.as_deref()?;
            if key.starts_with("session1.") {
                Some(None)
            } else {
                key.strip_prefix("verify1.")
                    .map(|value| value.split_once('|').map(|(_, origin)| origin.to_owned()))
            }
        });
        let solved = if let Some(api) = &session {
            site::complete_session(
                solver,
                cancelled,
                &request,
                labels.ok_or("source.authentication")?,
                api.as_deref(),
            )?
        } else if rendered {
            site::fetch_document(solver, cancelled, &request, labels)?.ok_or("source.cancelled")?
        } else {
            if review.is_some() {
                return Err("source.conflict".into());
            }
            solver
                .solve_scoped_labeled(request.clone(), cancelled.clone(), labels)?
                .ok_or("source.cancelled")?
        };
        active()?;
        let stored = store(&request, solved);
        active()?;
        stored?;
        result = run();
        if rendered || session.is_some() {
            active()?;
            // An accepted document or session permits a single replay of the
            // same command. A second interruption must not reopen the browser.
            if result
                .as_ref()
                .is_err_and(|err| parse_challenge(err).is_some())
            {
                return Err(if rendered || session.flatten().is_some() {
                    "source.verification"
                } else {
                    "source.authentication"
                }
                .into());
            }
            return result;
        }
    }
    active()?;
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::challenge::{ChallengeCookie, SolvedChallenge};
    use std::sync::Mutex;

    #[test]
    fn release_idle_library_only_uses_the_server_database() {
        let dir = tempfile::tempdir().expect("temporary database");
        let state = ServerState::new(crate::ServerConfig::new(dir.path())).expect("server");
        dispatch(&state, "list_books", &json!({})).expect("open library");
        let params = json!({"db": "ignored.sqlite3"});
        dispatch(&state, "release_idle_library", &params).expect("release handles");
        dir.close().expect("the database must not be held open");
    }

    #[test]
    fn storage_cleanup_never_widens_a_missing_or_malformed_book_choice() {
        let dir = tempfile::tempdir().expect("private fixture");
        let state = ServerState::new(crate::ServerConfig::new(dir.path())).expect("server");
        let page =
            dispatch(&state, "storage_list", &json!({"cursor": null,"limit":1})).expect("page");
        assert_eq!(page["protectedChapters"], 0);
        assert!(page["nextCursor"].is_null());
        let preview = dispatch(
            &state,
            "storage_preview",
            &json!({"bookId":null,"onlyReadChapters":true}),
        )
        .expect("preview");
        let mut request = json!({"onlyReadChapters":true,"previewId":preview["previewId"]});
        assert!(dispatch(&state, "storage_cleanup", &request).is_err());
        request["bookId"] = json!("0");
        assert!(dispatch(&state, "storage_cleanup", &request).is_err());
        request["bookId"] = Value::Null;
        request["onlyReadChapters"] = json!(false);
        assert_eq!(
            dispatch(&state, "storage_cleanup", &request).unwrap_err(),
            "downloads.invalid"
        );
        request["onlyReadChapters"] = json!(true);
        assert_eq!(
            dispatch(&state, "storage_cleanup", &request).expect("empty cleanup"),
            0
        );
        api::release_idle_library(state.db_path());
    }

    fn marker_error(url: &str) -> String {
        format!(
            "Cloudflare challenge on {url} requires WebView verification: OMNIRA_WEBVIEW_REQUIRED:{{\"url\":\"{url}\",\"wait_selector\":\"#chapter-body\",\"timeout_ms\":15000}}"
        )
    }

    fn solved_page() -> SolvedChallenge {
        SolvedChallenge {
            final_url: "https://example.org/sort/most-popular".into(),
            html: "<html><body><div id=\"chapter-body\"><p>Verified text.</p></div></body></html>"
                .into(),
            cookies: vec![ChallengeCookie {
                name: "cf_clearance".into(),
                value: "token".into(),
                domain: "example.org".into(),
                path: "/".into(),
                secure: true,
                expires_at_unix: None,
            }],
        }
    }

    struct FakeSolver {
        outcome: Mutex<Result<Option<SolvedChallenge>, String>>,
        calls: Mutex<Vec<ChallengeRequest>>,
    }

    impl FakeSolver {
        fn returning(outcome: Result<Option<SolvedChallenge>, String>) -> Self {
            Self {
                outcome: Mutex::new(outcome),
                calls: Mutex::new(Vec::new()),
            }
        }

        fn calls(&self) -> Vec<ChallengeRequest> {
            self.calls.lock().expect("calls lock").clone()
        }
    }

    impl ChallengeSolver for FakeSolver {
        fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
            self.calls.lock().expect("calls lock").push(request.clone());
            self.outcome.lock().expect("outcome lock").clone()
        }
    }

    #[test]
    fn scoped_job_fetch_uses_the_document_window_and_never_returns_credentials() {
        struct DocumentWindow;
        impl ChallengeSolver for DocumentWindow {
            fn solve(&self, _: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
                panic!("a reviewed job must not use legacy cookie capture")
            }

            fn solve_scoped_labeled(
                &self,
                request: ChallengeRequest,
                cancelled: std::sync::Arc<AtomicBool>,
                labels: Option<crate::challenge::SiteLabels>,
            ) -> Result<Option<SolvedChallenge>, String> {
                assert!(labels.is_none());
                assert!(!cancelled.load(Ordering::Acquire));
                assert_eq!(request.wait_selector.as_deref(), Some("#chapter-body"));
                // A platform return is untrusted even for a document-only job.
                let mut page = solved_page();
                page.final_url = request.url;
                Ok(Some(page))
            }
        }
        let url = "https://example.org/chapter?edition=es";
        let request = parse_challenge(&marker_error(url)).expect("request");
        let page = site::fetch_document(&DocumentWindow, &Default::default(), &request, None)
            .expect("approved Fetch")
            .expect("document");
        assert_eq!(page.final_url, url);
        assert_eq!(page.html, solved_page().html);
        assert!(page.cookies.is_empty());
    }

    #[test]
    fn closed_or_empty_document_cannot_resume_a_job() {
        let request = parse_challenge(&marker_error("https://example.org/sort/most-popular"))
            .expect("request");
        let closed = FakeSolver::returning(Ok(None));
        assert_eq!(
            site::fetch_document(&closed, &Default::default(), &request, None),
            Ok(None)
        );
        let mut empty = solved_page();
        empty.html = "  ".into();
        let solver = FakeSolver::returning(Ok(Some(empty)));
        assert_eq!(
            site::fetch_document(&solver, &Default::default(), &request, None).unwrap_err(),
            "source.verification"
        );
        assert_eq!((closed.calls().len(), solver.calls().len()), (1, 1));
    }

    #[test]
    fn stale_window_or_store_failure_never_surfaces_as_a_retryable_error() {
        struct LateError;
        impl ChallengeSolver for LateError {
            fn solve(&self, _: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
                panic!("must use cancellable capture")
            }
            fn solve_current(
                &self,
                _: &ChallengeRequest,
                cancelled: std::sync::Arc<AtomicBool>,
            ) -> Result<Option<SolvedChallenge>, String> {
                cancelled.store(true, Ordering::Release);
                Err("source.unavailable".into())
            }
        }
        let request = parse_challenge(&marker_error("https://example.org/book")).expect("request");
        assert_eq!(
            site::fetch_document(&LateError, &Default::default(), &request, None).unwrap_err(),
            "source.cancelled"
        );
        let flag = std::sync::Arc::new(AtomicBool::new(false));
        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let mut runs = 0;
        let result = retry_with_challenge(
            &solver,
            &flag,
            None,
            || {
                runs += 1;
                Err(marker_error("https://example.org/sort/most-popular"))
            },
            |_, _| {
                flag.store(true, Ordering::Release);
                Err("source.unavailable".into())
            },
        );
        assert_eq!(result.unwrap_err(), "source.cancelled");
        assert_eq!((runs, solver.calls().len()), (1, 1));
    }

    #[test]
    fn session_receipt_stops_verification_before_the_persistent_worker() {
        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let error = retry_with_challenge(
            &solver,
            &Default::default(),
            None,
            || {
                legacy_webview_receipt("session1.synthetic".into())?;
                Err(marker_error("https://example.org/chapter"))
            },
            |_, _| panic!("a session must never enter the page cache"),
        )
        .expect_err("isolated consent unavailable");
        assert_eq!(error, "source.unsupported");
        assert!(solver.calls().is_empty());
    }

    #[test]
    fn checked_delivery_rejects_sessions_before_reading_page_data() {
        let dir = tempfile::tempdir().expect("private fixture");
        let state = ServerState::new(crate::ServerConfig::new(dir.path())).expect("server");
        let method = "wasm_source_cache_webview_checked";
        let mut params = json!({
            "sourceId": "example",
            "url": "https://example.org/session1.chapter",
            "finalUrl": "https://example.org/session1.chapter",
            "body": "",
            "cookies": false,
            "receipt": "session1.synthetic"
        });
        assert_eq!(
            dispatch(&state, method, &params).unwrap_err(),
            "source.unsupported"
        );
        // The marker belongs to the receipt only. Legacy requests still
        // validate the cookie list even when the URL contains that text.
        params["receipt"] = json!("0123456789abcdef0123456789abcdef");
        assert_eq!(
            dispatch(&state, method, &params).unwrap_err(),
            "source.invalid"
        );
    }

    #[test]
    fn retries_after_solver_returns_page_and_stores_solution() {
        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let mut runs = 0;
        let mut stored: Vec<(ChallengeRequest, SolvedChallenge)> = Vec::new();

        let result = retry_with_challenge(
            &solver,
            &Default::default(),
            None,
            || {
                runs += 1;
                if runs == 1 {
                    Err(marker_error("https://example.org/sort/most-popular"))
                } else {
                    Ok(json!({ "books": [] }))
                }
            },
            |request, solved| {
                stored.push((request.clone(), solved));
                Ok(())
            },
        )
        .expect("retry succeeds");

        assert_eq!(result, json!({ "books": [] }));
        assert_eq!(runs, 2, "initial call plus one retry");
        let calls = solver.calls();
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].url, "https://example.org/sort/most-popular");
        assert_eq!(calls[0].wait_selector.as_deref(), Some("#chapter-body"));
        assert_eq!(calls[0].timeout_ms, Some(15_000));
        assert_eq!(stored.len(), 1);
        assert_eq!(
            stored[0].1.final_url,
            "https://example.org/sort/most-popular"
        );
        assert!(stored[0].1.html.contains("Verified text."));
        assert_eq!(stored[0].1.cookies[0].name, "cf_clearance");
    }

    #[test]
    fn cancelled_verification_surfaces_clear_error() {
        let solver = FakeSolver::returning(Ok(None));
        let mut runs = 0;
        let mut stores = 0;
        let error = retry_with_challenge(
            &solver,
            &Default::default(),
            None,
            || {
                runs += 1;
                Err(marker_error("https://example.org/a"))
            },
            |_, _| {
                stores += 1;
                Ok(())
            },
        )
        .expect_err("cancel fails the call");
        assert!(error.contains("cancelled"), "{error}");
        assert_eq!(runs, 1);
        assert_eq!(stores, 0);
        assert_eq!(solver.calls().len(), 1);
    }

    #[test]
    fn non_challenge_errors_are_not_sent_to_solver() {
        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let error = retry_with_challenge(
            &solver,
            &Default::default(),
            None,
            || Err("HTTP 404 fetching https://example.org".into()),
            |_, _| Ok(()),
        )
        .expect_err("passthrough error");
        assert_eq!(error, "HTTP 404 fetching https://example.org");
        assert!(solver.calls().is_empty());
    }

    #[test]
    fn repeated_document_is_not_opened_or_saved_twice() {
        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let mut writes = 0;
        let result = retry_with_challenge(
            &solver,
            &Default::default(),
            None,
            || Err(marker_error("https://example.org/a")),
            |_, _| {
                writes += 1;
                Ok(())
            },
        );
        assert_eq!(result.unwrap_err(), "source.verification");
        assert_eq!(solver.calls().len(), 1);
        assert_eq!(writes, 1);
    }

    #[test]
    fn stale_request_never_stores_or_retries() {
        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let closed = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let result = retry_with_challenge(
            &solver,
            &closed,
            None,
            || {
                closed.store(true, std::sync::atomic::Ordering::Release);
                Err(marker_error("https://example.org/a"))
            },
            |_, _| panic!("cancelled read cannot store"),
        );
        assert_eq!(result.unwrap_err(), "source.cancelled");
        assert!(solver.calls().is_empty());
    }

    #[test]
    fn close_while_waiting_for_the_source_lock_discards_the_return() {
        let dir = tempfile::tempdir().expect("private fixture");
        let state = ServerState::new(crate::ServerConfig::new(dir.path())).expect("server");
        let key = "a".repeat(32);
        let visit = state.site_visits.begin(key.clone()).expect("manual visit");
        let selected = serde_json::from_value(json!({
            "id": "example", "name": "Example", "lang": "en", "version": 1,
            "abi": 1, "nsfw": false, "enabled": true, "sha256": "a".repeat(64),
            "approvedOrigins": ["https://example.org"], "coverOrigins": [], "description": ""
        }))
        .expect("selection");
        let request = parse_challenge(&marker_error("https://example.org/sort/most-popular"))
            .expect("challenge");
        let held = lock(&state.source_lock);
        let (ready, waiting) = std::sync::mpsc::sync_channel(0);
        std::thread::scope(|scope| {
            let worker = scope.spawn(|| {
                check_visit(&visit.cancelled).expect("current when the window returned");
                ready.send(()).expect("ready");
                store_verified_page(
                    &state,
                    &selected,
                    &request,
                    solved_page(),
                    "unused".into(),
                    PageOwner::Visit(&visit.cancelled),
                )
            });
            waiting.recv().expect("window returned");
            dispatch(&state, "wasm_close_source_site", &json!({"visit": key})).expect("close");
            drop(held);
            let result = worker.join().expect("return");
            // Cancellation wins even over the now-missing installation.
            assert_eq!(result.unwrap_err(), "source.cancelled");
        });
    }

    #[test]
    fn only_scoped_consented_discovery_queries_reserve_a_visit() {
        let dir = tempfile::tempdir().expect("private fixture");
        let solver = std::sync::Arc::new(FakeSolver::returning(Ok(None)));
        let state =
            ServerState::with_challenge(crate::ServerConfig::new(dir.path()), Some(solver.clone()))
                .expect("server");
        let key = "b".repeat(32);
        let busy = state.site_visits.reading(&key).expect("another read");
        let mut params = json!({
            "sourceVisit": key,
            "visitSelection": {"sourceId": "fixture"},
            "selection": {"sourceId": "fixture"},
            "consent": true
        });
        let call = |method, params: &Value| run_with_challenge(&state, method, params).unwrap_err();
        assert_eq!(call("wasm_discovery_query", &params), "source.conflict");
        assert_ne!(call("wasm_discovery_cancel", &params), "source.conflict");
        drop(busy);
        // The source must come from the nested selection, just like a filtered read.
        assert_eq!(call("wasm_discovery_query", &params), "source.disabled");
        params["consent"] = false.into();
        assert_ne!(call("wasm_discovery_query", &params), "source.disabled");
        params["consent"] = true.into();
        params
            .as_object_mut()
            .expect("request")
            .remove("visitSelection");
        assert_ne!(call("wasm_discovery_query", &params), "source.disabled");
        assert!(solver.calls().is_empty());
    }

    #[test]
    fn distinct_challenges_stop_after_three_attempts() {
        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let mut runs = 0;
        let mut stores = 0;
        let error = retry_with_challenge(
            &solver,
            &Default::default(),
            None,
            || {
                runs += 1;
                Err(marker_error(&format!("https://example.org/{runs}")))
            },
            |_, _| {
                stores += 1;
                Ok(())
            },
        )
        .expect_err("still challenged");
        assert!(error.contains("OMNIRA_WEBVIEW_REQUIRED:"));
        assert_eq!(runs, 4, "initial call plus three retries");
        assert_eq!(stores, 3);
        assert_eq!(solver.calls().len(), 3);
    }

    #[test]
    fn solver_and_store_failures_are_reported() {
        let failing_solver = FakeSolver::returning(Err("window unavailable".into()));
        let error = retry_with_challenge(
            &failing_solver,
            &Default::default(),
            None,
            || Err(marker_error("https://example.org/a")),
            |_, _| Ok(()),
        )
        .expect_err("solver failure");
        assert_eq!(error, "window unavailable");

        let solver = FakeSolver::returning(Ok(Some(solved_page())));
        let error = retry_with_challenge(
            &solver,
            &Default::default(),
            None,
            || Err(marker_error("https://example.org/a")),
            |_, _| Err("disk full".into()),
        )
        .expect_err("store failure");
        assert_eq!(error, "disk full");
    }
}
