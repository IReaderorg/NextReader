//! Explicit terminal surface. Preserve the normal request validation and
//! avoid opening unattended verification windows on a CLI call.
use super::{ServerState, Value, dispatch, lock};
use nextreader_engine::data::{library_access, ownership};
use std::io::ErrorKind;
pub mod transfer;
mod update;

/// Reject links, unexpected files and interrupted libraries. An orphaned
/// journal is a recovery case, never authorization to start a new library.
fn database_present(state: &ServerState) -> Result<bool, String> {
    let mut present = false;
    for suffix in ["", "-journal", "-wal", "-shm"] {
        let path = state
            .config
            .data_dir
            .join(format!("library.sqlite3{suffix}"));
        match ownership::database_metadata(&path) {
            Ok(_) if suffix.is_empty() => present = true,
            Ok(_) if !present => return Err("profile.damaged".into()),
            Ok(_) => (),
            Err(e) if e.kind() == ErrorKind::NotFound => (),
            Err(e) if e.kind() == ErrorKind::PermissionDenied => {
                return Err("profile.unsafe".into());
            }
            Err(_) => return Err("profile.storage".into()),
        }
    }
    Ok(present)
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
        "terminal_import_book" | "terminal_backup_restore" => {
            transfer::dispatch(state, method, params)
        }
        "wasm_list_sources"
        | "wasm_install_from_bytes"
        | "wasm_set_source_enabled"
        | "source_diagnostics"
        | "wasm_source_book_list"
        | "wasm_source_search"
        | "wasm_source_book_details"
        | "wasm_source_chapters"
        | "wasm_compare_start"
        | "wasm_compare_poll"
        | "wasm_compare_cancel" => super::sources::terminal(state, method, params),
        _ if !existing => Err("profile.missing".into()),
        "downloads_load" | "downloads_poll" | "downloads_add_books" | "downloads_control" => {
            super::downloads::terminal(state, method, params)
        }
        "terminal_update_plan" | "terminal_update_book" => {
            update::dispatch(state, method, params, cancelled)
        }
        "terminal_export_book" | "terminal_backup_create" => {
            transfer::dispatch(state, method, params)
        }
        "chapter_health" | "shelf_query" => dispatch(state, method, params),
        "shelf_window"
        | "chapter_page"
        | "chapter_text"
        | "category_page"
        | "category_rule_page"
        | "preview_category_rules"
        | "quote_page"
        | "annotation_page"
        | "shelf_page"
        | "mark_shelf_read"
        | "unfile_shelf"
        | "create_category"
        | "change_shelf_categories"
        | "apply_category_rules"
        | "reading_statistics"
        | "library_activity"
        | "set_position"
        | "batch_chapters"
        | "remove_book" => dispatch(state, method, params),
        _ => Err("platform.unavailable".into()),
    }
}
