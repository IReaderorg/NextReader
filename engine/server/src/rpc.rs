//! JSON RPC dispatch onto `nextreader_engine::api`.

use crate::ServerState;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use nextreader_engine::api;
use nextreader_engine::data::wasm_sources::WasmCookie;
use nextreader_engine::domain::Chapter;
use nextreader_engine::domain::annotations::AnnotationDraft;
use nextreader_engine::domain::linked::LinkedDetails;
use nextreader_engine::domain::migration::MigrationDraft;
use nextreader_engine::domain::statistics::{ReadingGoals, ReadingSession};
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::{Map, Value, json};
use std::fs;
use std::path::Path;
use std::sync::Mutex;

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
    let text = string(params, key)?;
    BASE64
        .decode(text.as_bytes())
        .map_err(|_| format!("parameter '{key}' is not valid base64"))
}

fn typed<T: DeserializeOwned>(params: &Map<String, Value>, key: &str) -> Result<T, String> {
    serde_json::from_value(value(params, key)?.clone())
        .map_err(|e| format!("invalid parameter '{key}': {e}"))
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

fn sanitize_name(name: &str) -> String {
    let base = Path::new(name)
        .file_name()
        .and_then(|part| part.to_str())
        .unwrap_or("upload.bin");
    let cleaned: String = base
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let trimmed = cleaned.trim_matches('.');
    if trimmed.is_empty() {
        "upload.bin".into()
    } else {
        trimmed.chars().take(80).collect()
    }
}

/// Writes uploaded bytes into the server's uploads directory, runs `use_path`
/// against the temporary file, and removes it afterwards.
fn with_upload<T>(
    state: &ServerState,
    name: &str,
    data: Vec<u8>,
    use_path: impl FnOnce(&str) -> Result<T, String>,
) -> Result<T, String> {
    let dir = state.uploads_dir().join(state.next_upload_id().to_string());
    fs::create_dir_all(&dir).map_err(|e| format!("cannot prepare uploads directory: {e}"))?;
    let file = dir.join(sanitize_name(name));
    fs::write(&file, &data).map_err(|e| format!("cannot store upload: {e}"))?;
    let path = file.to_string_lossy().into_owned();
    let outcome = use_path(&path);
    let _ = fs::remove_dir_all(&dir);
    outcome
}

/// Executes one RPC call. `method` uses the engine API's snake_case names.
pub fn dispatch(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    let empty = Map::new();
    let params = match params {
        Value::Null => &empty,
        Value::Object(map) => map,
        _ => return Err("'params' must be an object".into()),
    };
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
        "import_upload" => {
            let _guard = lock(&state.db_lock);
            let name = opt_string(params, "name")?.unwrap_or_else(|| "book.epub".into());
            let data = bytes(params, "data")?;
            let path = db();
            with_upload(state, &name, data, |file| {
                encode(api::import_file(path.clone(), file.to_string())?)
            })
        }
        "list_books" => {
            let _guard = lock(&state.db_lock);
            encode(api::list_books(db())?)
        }
        "read_chapter" => {
            let _guard = lock(&state.db_lock);
            encode(api::read_chapter(
                db(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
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
        "cover_thumbnail" => encode(b64(api::cover_thumbnail(bytes(params, "bytes")?)?)),
        "cover" => {
            let _guard = lock(&state.db_lock);
            encode(api::cover(db(), u32_of(params, "id")?)?.map(b64))
        }
        "remove_book" => {
            let _guard = lock(&state.db_lock);
            encode(api::remove_book(db(), u32_of(params, "id")?)?)
        }
        "export_book" => {
            let _guard = lock(&state.db_lock);
            encode(b64(api::export_book(db(), u32_of(params, "id")?)?))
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
        "restore_backup" => {
            let _guard = lock(&state.db_lock);
            let path = db();
            encode(api::restore_backup(
                path,
                string(params, "path")?,
                bool_of(params, "apply")?,
            )?)
        }
        "restore_backup_upload" => {
            let _guard = lock(&state.db_lock);
            let name = opt_string(params, "name")?.unwrap_or_else(|| "backup.nrb".into());
            let data = bytes(params, "data")?;
            let apply = bool_of(params, "apply")?;
            let path = db();
            with_upload(state, &name, data, |file| {
                encode(api::restore_backup(path.clone(), file.to_string(), apply)?)
            })
        }
        "backup_library" => {
            let _guard = lock(&state.db_lock);
            encode(b64(api::backup_library(db())?))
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
        "clear_history" => {
            let _guard = lock(&state.db_lock);
            encode(api::clear_history(db(), opt_u32(params, "id")?)?)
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
        "migration_origin" => {
            let _guard = lock(&state.db_lock);
            encode(api::migration_origin(db(), u32_of(params, "bookId")?)?)
        }
        "linked_state" => {
            let _guard = lock(&state.db_lock);
            encode(api::linked_state(db(), u32_of(params, "bookId")?)?)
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
        "reading_statistics" => {
            let _guard = lock(&state.db_lock);
            encode(api::reading_statistics(db(), u32_of(params, "today")?)?)
        }
        "set_reading_goals" => {
            let _guard = lock(&state.db_lock);
            encode(api::set_reading_goals(
                db(),
                typed::<ReadingGoals>(params, "goals")?,
            )?)
        }
        "clear_reading_statistics" => {
            let _guard = lock(&state.db_lock);
            encode(api::clear_reading_statistics(db())?)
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
            encode(api::wasm_fetch_repository_index(string(params, "url")?)?)
        }
        "wasm_list_sources" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_list_sources(dir())?)
        }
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
        "wasm_uninstall_source" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_uninstall_source(
                dir(),
                string(params, "sourceId")?,
            )?)
        }
        "wasm_source_listings" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_listings(
                dir(),
                string(params, "sourceId")?,
            )?)
        }
        "wasm_source_book_list" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_book_list(
                dir(),
                string(params, "sourceId")?,
                string(params, "listingId")?,
                u32_of(params, "page")?,
            )?)
        }
        "wasm_source_search" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_search(
                dir(),
                string(params, "sourceId")?,
                string(params, "query")?,
                u32_of(params, "page")?,
            )?)
        }
        "wasm_source_book_details" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_book_details(
                dir(),
                string(params, "sourceId")?,
                string(params, "bookKey")?,
            )?)
        }
        "wasm_source_chapters" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_chapters(
                dir(),
                string(params, "sourceId")?,
                string(params, "bookKey")?,
                opt_u32(params, "page")?,
            )?)
        }
        "wasm_source_chapter_content" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_chapter_content(
                dir(),
                string(params, "sourceId")?,
                string(params, "chapterKey")?,
            )?)
        }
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
        "wasm_source_merge_cookies" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_merge_cookies(
                dir(),
                string(params, "sourceId")?,
                typed::<Vec<WasmCookie>>(params, "cookies")?,
            )?)
        }
        "wasm_source_user_agent" => encode(api::wasm_source_user_agent()),
        "wasm_source_cache_webview" => {
            let _guard = lock(&state.source_lock);
            encode(api::wasm_source_cache_webview(
                dir(),
                string(params, "sourceId")?,
                string(params, "url")?,
                string(params, "finalUrl")?,
                string(params, "body")?,
                typed::<Vec<WasmCookie>>(params, "cookies")?,
            )?)
        }
        other => Err(format!("unknown RPC method '{other}'")),
    }
}

/// Builds the JSON envelope returned by `POST /rpc`.
pub fn envelope(state: &ServerState, method: &str, params: &Value) -> Value {
    match dispatch(state, method, params) {
        Ok(result) => json!({ "ok": true, "result": result }),
        Err(error) => json!({ "ok": false, "error": error }),
    }
}
