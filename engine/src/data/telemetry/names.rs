//! Classify trusted application labels and untrusted input into a closed vocabulary.
//! No caller-supplied prefix, suffix, URL, source ID or error detail is persisted.

pub(super) fn operation(name: &str) -> &'static str {
    if name.len() > 96 {
        return "other";
    }
    let name = name.strip_prefix("nextreader ").unwrap_or(name);
    match name {
        "recover_legacy_preview"
        | "recover_legacy_options"
        | "recover_legacy_selected"
        | "recover_legacy_selected_upload"
        | "recover_legacy_preview_upload"
        | "recover_legacy_checked"
        | "recover_legacy_checked_upload"
        | "terminal_recover_legacy_selected"
        | "terminal_recover_legacy_checked" => "backup",
        "storage_list" | "storage_preview" | "storage_cleanup" | "storage list"
        | "storage preview" | "storage cleanup" => "downloads",
        "store_download" | "evict_download" | "store_linked_download" | "evict_linked_chapters" => {
            "downloads"
        }
        "export_book" | "library export" | "quote_exports" => "export",
        "prepare_text"
        | "mark_as_read"
        | "set_position"
        | "clear_history"
        | "remove_history_entry"
        | "clear_updates"
        | "chapter_text" => "reading",
        "reading_statistics" | "clear_reading_statistics" => "statistics",
        "link_source_book" | "library update" => "migration",
        "create_annotation"
        | "edit_annotation"
        | "delete_annotation"
        | "list_annotations"
        | "find_annotations"
        | "annotation_search_page" => "annotations",
        "set_favorite"
        | "remove_book"
        | "save_book"
        | "list_books"
        | "create_category"
        | "delete_category"
        | "change_shelf_categories"
        | "preview_category_rules"
        | "apply_category_rules" => "library",
        _ => {
            match name.split(['_', ' ', '.', '-']).next().unwrap_or("") {
                "book" | "library" | "shelf" | "categories" | "category" | "contents"
                | "search" => "library",
                "read" | "reading" | "reader" | "history" | "chapter" | "bookmark"
                | "bookmarks" => "reading",
                "annotation" | "annotations" | "quote" | "quotes" | "review" => "annotations",
                "download" | "downloads" => "downloads",
                "import" => "import",
                "export" => "export",
                "backup" | "restore" => "backup",
                "database" | "sqlite" | "transaction" | "commit" => "database",
                "cache" | "cover" => "cache",
                "source" | "sources" | "wasm" | "comparison" => "source",
                "refresh" | "migration" | "linked" => "migration",
                "stats" | "statistics" => "statistics",
                "translate" | "translation" | "rules" | "glossary" => "translation",
                "speech" => "speech",
                "config" | "preferences" | "prefs" => "config",
                "cloud" | "drive" | "sync" => "sync",
                "tracker" | "tracking" => "tracking",
                "community" => "community",
                "worker" | "queue" => "worker",
                "diagnostics" | "doctor" | "recovery" | "health" => "diagnostics",
                _ => "other",
            }
        }
    }
}

pub(super) fn error(code: &str) -> &str {
    match code {
        // Canonical CLI failures and a small set of lower-layer categories.
        "invalid_input"
        | "limit"
        | "not_found"
        | "permission"
        | "confirmation_required"
        | "consent_required"
        | "verification_required"
        | "conflict"
        | "busy"
        | "damaged"
        | "storage"
        | "unavailable"
        | "incompatible"
        | "regression"
        | "contract"
        | "timeout"
        | "interrupted"
        | "engine"
        | "database"
        | "network"
        | "provider"
        | "failure" => code,
        "profile.busy" | "collection.busy" | "database is locked" => "busy",
        "profile.unsafe" | "profile.locked" => "permission",
        "profile.damaged" | "database.corrupt" => "damaged",
        "profile.storage" | "collection.storage" | "downloads.storage" | "database.storage" => {
            "storage"
        }
        "database.query" | "database.transaction" | "database.commit" => "database",
        "service.network" | "source.network" => "network",
        "service.timeout" | "source.timeout" | "database.timeout" => "timeout",
        "service.limit" | "collection.limit" | "downloads.limit" | "source.limit" => "limit",
        "service.cancelled"
        | "downloads.cancelled"
        | "speech.cancelled"
        | "translation.cancelled"
        | "source.cancelled"
        | "cancelled" => "interrupted",
        "service.response"
        | "service.invalid"
        | "translation.provider"
        | "speech.provider"
        | "provider.response" => "provider",
        "collection.invalid" | "refresh.invalid" | "downloads.invalid" => "invalid_input",
        "collection.missing" | "downloads.missing" => "not_found",
        "refresh.stale" | "downloads.stale" | "rules.stale" | "collection.stale" => "conflict",
        "collection.unavailable" | "platform.unavailable" | "downloads.unavailable" => {
            "unavailable"
        }
        _ => "failure",
    }
}
