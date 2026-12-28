//! The same bounded byte operations back JSON and negotiated HTTP responses.
//! Resolve the method before parsing parameters or touching the engine.
use super::{
    ServerState, api, bool_of, bytes, collection_lock, epub_selection, lock, opt_u32, string,
    string_list, typed, u32_of, value,
};
use serde_json::{Map, Value};

pub(super) type Handler = fn(&ServerState, &Map<String, Value>) -> Result<Option<Vec<u8>>, String>;

pub(super) fn handler(method: &str) -> Option<Handler> {
    let run: Handler = match method {
        "cover" => |state, params| {
            let _guard = lock(&state.db_lock);
            api::cover(state.db_path(), u32_of(params, "id")?)
        },
        "shelf_cover" => |state, params| {
            // Complete any profile migration before the read. The image
            // worker must not hold the database lock during a resize.
            drop(collection_lock(state)?);
            api::shelf_cover(
                state.db_path(),
                u32_of(params, "id")?,
                u32_of(params, "maxWidth")?,
            )
        },
        "cover_thumbnail" => |_, params| api::cover_thumbnail(bytes(params, "bytes")?).map(Some),
        "read_chapter_image" => |state, params| {
            api::read_chapter_image(
                state.db_path(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
                u32_of(params, "sequence")?,
                string(params, "revision")?,
            )
            .map(Some)
        },
        "read_trimmed_chapter_image" => |state, params| {
            api::read_trimmed_chapter_image(
                state.db_path(),
                u32_of(params, "id")?,
                u32_of(params, "index")?,
                u32_of(params, "sequence")?,
                string(params, "revision")?,
            )
            .map(Some)
        },
        "wasm_illustrated_read_trimmed_page" => |state, params| {
            api::wasm_illustrated_read_trimmed_page(
                state.sources_dir(),
                typed(params, "selection")?,
                typed(params, "request")?,
            )
            .map(Some)
        },
        "wasm_illustrated_read_page" => |state, params| {
            api::wasm_illustrated_read_page(
                state.sources_dir(),
                typed(params, "selection")?,
                typed(params, "request")?,
            )
            .map(Some)
        },
        "wasm_illustrated_image" => |state, params| {
            api::wasm_illustrated_image(
                state.sources_dir(),
                typed(params, "selection")?,
                string(params, "bookUrl")?,
                string(params, "chapterKey")?,
                string(params, "pageId")?,
                string_list(params, "approvedOrigins")?,
                bool_of(params, "consent")?,
            )
            .map(Some)
        },
        "export_book" => |state, params| {
            let _guard = lock(&state.db_lock);
            api::export_book(state.db_path(), u32_of(params, "id")?).map(Some)
        },
        "export_book_with_options" => |state, params| {
            let _guard = lock(&state.db_lock);
            api::export_book_with_options(
                state.db_path(),
                u32_of(params, "id")?,
                typed(params, "options")?,
            )
            .map(Some)
        },
        "export_selected_epub" => |state, params| {
            drop(collection_lock(state)?);
            let revision = value(params, "revision")?
                .as_str()
                .filter(|value| nextreader_engine::domain::valid_position_revision(value))
                .ok_or("export.stale")?;
            api::export_selected_epub(
                state.db_path(),
                u32_of(params, "id")?,
                epub_selection(value(params, "selection")?)?,
                revision.to_owned(),
                typed(params, "options")?,
            )
            .map(Some)
        },
        "export_styled_epub" => |state, params| {
            drop(collection_lock(state)?);
            let selection = params
                .get("selection")
                .filter(|input| !input.is_null())
                .map(epub_selection)
                .transpose()?;
            api::export_styled_epub(
                state.db_path(),
                u32_of(params, "id")?,
                typed(params, "options")?,
                typed(params, "typography")?,
                bool_of(params, "wholeBook")?,
                selection,
                super::opt_string(params, "revision")?,
            )
            .map(Some)
        },
        "export_notebook" => |state, params| {
            if state.lan_tls.is_some() {
                return Err("notebook.unavailable".into());
            }
            drop(collection_lock(state)?);
            api::export_notebook(
                state.db_path(),
                u32_of(params, "bookId")?,
                string(params, "query")?,
                opt_u32(params, "index")?,
                opt_u32(params, "color")?,
                bool_of(params, "notesOnly")?,
                bool_of(params, "bookmarks")?,
                bool_of(params, "markdown")?,
            )
            .map(Some)
        },
        "backup_library" => |state, _| {
            let _guard = collection_lock(state)?;
            api::backup_library(state.db_path()).map(Some)
        },
        "backup_library_custom" => |state, params| {
            let _guard = collection_lock(state)?;
            api::backup_library_custom(
                state.db_path(),
                typed(params, "covers")?,
                typed(params, "annotations")?,
                typed(params, "translations")?,
                typed(params, "reviews")?,
                typed(params, "quotes")?,
                typed(params, "readingRules")?,
                typed(params, "statistics")?,
                typed(params, "categories")?,
                typed(params, "downloads")?,
                typed(params, "cloud")?,
            )
            .map(Some)
        },
        _ => return None,
    };
    Some(run)
}
