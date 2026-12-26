//! Explicit terminal surface. Preserve the normal request validation and
//! avoid opening unattended verification windows on a CLI call.
use super::{ServerState, Value, dispatch, lock};
use nextreader_engine::data::{library_access, ownership};
mod integrations;
pub mod transfer;
mod update;

/// Reject links, unexpected files and interrupted libraries. An orphaned
/// journal is a recovery case, never authorization to start a new library.
fn database_present(state: &ServerState) -> Result<bool, String> {
    ownership::database_files(&state.config.data_dir.join("library.sqlite3"))
        .map(|entry| entry.is_some())
}

pub fn terminal(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    terminal_with_cancel(state, method, params, &|| false)
}

pub fn terminal_with_cancel(
    state: &ServerState,
    method: &str,
    params: &Value,
    cancelled: &dyn Fn() -> bool,
) -> Result<Value, String> {
    use nextreader_engine::data::{telemetry::Layer, trace_scope};
    trace_scope::measure(&state.db_path(), Layer::Engine, method, || {
        dispatch_checked(state, method, params, cancelled)
    })
}

fn dispatch_checked(
    state: &ServerState,
    method: &str,
    params: &Value,
    cancelled: &dyn Fn() -> bool,
) -> Result<Value, String> {
    if matches!(method, "library_diagnostics" | "runtime_diagnostics") {
        return dispatch(state, method, params);
    }
    {
        let _guard = lock(&state.platform_lock);
        library_access::require_terminal_access(&state.config.data_dir)?;
    }
    let existing = database_present(state)?;
    match method {
        "terminal_access" => Ok(Value::Bool(existing)),
        "terminal_import_book" | "terminal_backup_restore" | "terminal_backup_restore_checked" => {
            transfer::dispatch(state, method, params)
        }
        "plugin_list" | "plugin_catalog" | "plugin_import" | "plugin_install" | "plugin_change" => {
            dispatch(state, method, params)
        }
        "wasm_list_sources"
        | "wasm_install_from_bytes"
        | "wasm_set_source_enabled"
        | "source_diagnostics"
        | "wasm_source_filter_fields"
        | "wasm_source_filters"
        | "wasm_source_filtered_books"
        | "wasm_source_book_list"
        | "wasm_source_search"
        | "wasm_source_book_details"
        | "wasm_source_chapters"
        | "wasm_compare_start"
        | "wasm_compare_poll"
        | "wasm_compare_cancel" => super::sources::terminal(state, method, params),
        _ if !existing => Err("profile.missing".into()),
        "terminal_category_review" => {
            drop(super::collection_lock(state)?);
            let plan = super::api::review_category_rules(state.db_path())?;
            Ok(serde_json::json!({
                "assigned": plan.assigned,
                "rulesEvaluated": plan.rules.len(),
                "previewId": plan.preview_id,
            }))
        }
        "terminal_chapter_flag_review" => {
            let params = params.as_object().ok_or("collection.invalid")?;
            let id = super::u32_of(params, "bookId")?;
            let bookmark = super::bool_of(params, "bookmark")?;
            let value = super::bool_of(params, "value")?;
            let count = super::value(params, "indices")?
                .as_array()
                .ok_or("collection.invalid")?
                .len();
            if !(1..=nextreader_engine::domain::shelf_query::MAX_PAGE).contains(&count) {
                return Err("collection.invalid".into());
            }
            let mut indices = super::u32_list(params, "indices")?;
            indices.sort_unstable();
            if indices.windows(2).any(|p| p[0] == p[1]) {
                return Err("collection.invalid".into());
            }
            drop(super::collection_lock(state)?);
            // The terminal can inspect counts without materializing chapter
            // titles or exposing flags for any other chapter.
            let (revision, pending) = nextreader_engine::data::annotations::review_chapter_flags(
                &state.db_path(),
                id,
                &indices,
                bookmark,
                value,
            )?;
            Ok(serde_json::json!({"revision":revision,"selected":count,"pending":pending}))
        }
        "terminal_chapter_images" => {
            let params = params.as_object().ok_or("collection.invalid")?;
            drop(super::collection_lock(state)?);
            let chapter = super::api::read_prepared_chapter(
                state.db_path(),
                super::u32_of(params, "id")?,
                super::u32_of(params, "index")?,
            )?;
            super::encode(chapter.images)
        }
        "downloads_load"
        | "downloads_pending_chapters"
        | "downloads_poll"
        | "downloads_add_books"
        | "downloads_repair"
        | "downloads_control" => super::downloads::terminal(state, method, params),
        "terminal_update_plan" | "terminal_update_book" => {
            update::dispatch(state, method, params, cancelled)
        }
        "terminal_export_book"
        | "terminal_export_selected_epub"
        | "terminal_export_styled_epub"
        | "terminal_recover_legacy_checked"
        | "terminal_recover_legacy_selected"
        | "terminal_recover_portable_selected"
        | "terminal_recover_portable_illustrated_selected"
        | "terminal_backup_create"
        | "terminal_backup_create_without_covers" => transfer::dispatch(state, method, params),
        "reading_preferences"
        | "translation_page"
        | "translation_search_page"
        | "translation_start_exclusive"
        | "translation_state"
        | "translation_clear_reviewed"
        | "translation_control"
        | "speech_profiles_load"
        | "speech_render"
        | "speech_cancel"
        | "cloud_status"
        | "cloud_load"
        | "sync_config_load"
        | "cloud_sync_configured_queue"
        | "cloud_sync_configured_library"
        | "tracking_accounts"
        | "tracking_change" => integrations::call(state, method, params, cancelled),
        "chapter_health" | "shelf_query" => dispatch(state, method, params),
        "shelf_window"
        | "chapter_page"
        | "adjacent_chapter"
        | "chapter_text"
        | "read_chapter_image"
        | "read_trimmed_chapter_image"
        | "category_page"
        | "category_rule_page"
        | "preview_category_rules"
        | "quote_page"
        | "annotation_page"
        | "annotation_search_page"
        | "shelf_page"
        | "storage_list"
        | "storage_preview"
        | "storage_cleanup"
        | "mark_shelf_read"
        | "review_shelf_filing"
        | "change_shelf_categories_checked"
        | "unfile_shelf_checked"
        | "unfile_shelf"
        | "create_category"
        | "change_shelf_categories"
        | "apply_category_rules_reviewed"
        | "apply_category_rules"
        | "reading_statistics"
        | "reading_hours"
        | "library_activity"
        | "library_activity_query"
        | "library_activity_window"
        | "preview_activity_clear"
        | "clear_activity_reviewed"
        | "dismiss_reviewed_updates"
        | "clear_history"
        | "remove_history_entry"
        | "clear_updates"
        | "reader_position"
        | "set_position_checked"
        | "set_position"
        | "review_reader_bookmark"
        | "change_reader_bookmark"
        | "change_chapter_flags"
        | "batch_chapters"
        | "remove_book" => dispatch(state, method, params),
        _ => Err("platform.unavailable".into()),
    }
}
