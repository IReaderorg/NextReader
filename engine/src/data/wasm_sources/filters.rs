//! Guest choices are immutable metadata. Only an authenticated book request
//! receives the source's approved origins, settings, browser state and cache.
use super::{
    NetworkPolicy, SourceContext, SourceInstaller, WasmBookPage, WasmFilterField, WasmFilterValue,
    WasmSourceFilter, WasmSourceSelection, host, map_book_page, source_guard, source_write_guard,
};
use crate::data::{telemetry::Layer, trace_scope};
use nextreader_source_host::webview::WEBVIEW_REQUIRED_MARKER;
use nextreader_source_sdk::protocol::{
    ABI_VERSION, FilterDef, FilterValue, SourceRequest, SourceResponse,
};
use std::collections::HashSet;

#[cfg(test)]
mod tests;

const INVALID: &str = "source.invalid";
const LIMIT: &str = "catalog.limit";
const STALE: &str = "source.conflict";
const MAX_FILTERS: usize = 16;
const MAX_OPTIONS: usize = 128;
const MAX_BYTES: usize = 64 * 1024;

fn identifier(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 64
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
}

fn visible(text: &str) -> bool {
    !text.trim().is_empty()
        && !text
            .chars()
            // A terminal would replace line separators and direction controls,
            // making the displayed choice differ from the value the guest accepts.
            .any(|c| c.is_control() || matches!(c,'\u{2028}'..='\u{202e}'|'\u{2066}'..='\u{2069}'))
}

fn choices(definitions: Vec<FilterDef>) -> Result<Vec<WasmFilterField>, String> {
    Ok(fields(definitions)?
        .into_iter()
        .filter(|row| row.kind == "select")
        .collect())
}

fn fields(definitions: Vec<FilterDef>) -> Result<Vec<WasmFilterField>, String> {
    if definitions.len() > MAX_FILTERS {
        return Err(LIMIT.into());
    }
    let mut ids = HashSet::new();
    let mut remaining = MAX_BYTES;
    let mut result = Vec::new();
    for definition in definitions {
        let id = match &definition {
            FilterDef::Select { id, .. }
            | FilterDef::Text { id, .. }
            | FilterDef::Toggle { id, .. } => id,
        };
        if !identifier(id) || !ids.insert(id.clone()) {
            return Err(INVALID.into());
        }
        let (id, label, kind, options, default_toggle) = match definition {
            FilterDef::Select { id, label, options } => (id, label, "select", options, None),
            FilterDef::Text { id, label } => (id, label, "text", Vec::new(), None),
            FilterDef::Toggle { id, label, default } => {
                (id, label, "toggle", Vec::new(), Some(default))
            }
        };
        if options.len() > MAX_OPTIONS || label.len() > 256 {
            return Err(LIMIT.into());
        }
        if (kind == "select" && options.is_empty()) || !visible(&label) {
            return Err(INVALID.into());
        }
        remaining = remaining.checked_sub(id.len() + label.len()).ok_or(LIMIT)?;
        let mut unique = HashSet::new();
        for value in &options {
            if value.len() > 256 {
                return Err(LIMIT.into());
            }
            if !visible(value) || !unique.insert(value) {
                return Err(INVALID.into());
            }
            remaining = remaining.checked_sub(value.len()).ok_or(LIMIT)?;
        }
        result.push(WasmFilterField {
            id,
            label,
            kind: kind.into(),
            options,
            default_toggle,
        });
    }
    Ok(result)
}

/// Also used by the CLI to reject malformed dry runs without executing a guest.
pub fn check_filter_values(requested: &[WasmFilterValue]) -> Result<(), String> {
    if requested.len() > MAX_FILTERS {
        return Err(LIMIT.into());
    }
    if requested.is_empty() {
        return Err(INVALID.into());
    }
    let mut ids = HashSet::new();
    for field in requested {
        if field.value.len() > 256 {
            return Err(LIMIT.into());
        }
        if !identifier(&field.id) || !visible(&field.value) || !ids.insert(&field.id) {
            return Err(INVALID.into());
        }
    }
    Ok(())
}

fn validate(
    offered: &[WasmFilterField],
    requested: Vec<WasmFilterValue>,
) -> Result<Vec<FilterValue>, String> {
    let mut result = Vec::new();
    for filter in offered {
        if let Some(input) = requested.iter().find(|input| input.id == filter.id) {
            let allowed = match filter.kind.as_str() {
                "text" => input.value.len() <= 256 && visible(&input.value),
                "toggle" => matches!(input.value.as_str(), "true" | "false"),
                "select" => filter.options.contains(&input.value),
                _ => false,
            };
            if !allowed {
                return Err(INVALID.into());
            }
            result.push(FilterValue {
                id: filter.id.clone(),
                value: input.value.clone(),
            });
        }
    }
    // Reject fields that are absent from this guest's current choices.
    if result.is_empty() || result.len() != requested.len() {
        return Err(INVALID.into());
    }
    Ok(result)
}

/// Replay the choices shown by the reader and the exact selections it
/// would forward to the guest, without opening a registry or sending a query.
#[cfg(feature = "cli-dev")]
pub fn reader_filters(
    definitions: Vec<FilterDef>,
    selected: Option<Vec<WasmFilterValue>>,
) -> Result<(Vec<WasmFilterField>, Vec<FilterValue>), String> {
    if let Some(fields) = &selected {
        check_filter_values(fields)?;
    }
    let offered = fields(definitions)?;
    let values = match selected {
        Some(fields) => validate(&offered, fields)?,
        None => Vec::new(),
    };
    Ok((offered, values))
}

fn review(installer: &SourceInstaller, selected: &WasmSourceSelection) -> Result<(), String> {
    if !super::is_valid_source_id(&selected.source_id) || selected.expected_sha256.len() != 64 {
        return Err(INVALID.into());
    }
    if installer
        .list_sources()
        .map_err(|_| STALE)?
        .iter()
        .any(|row| {
            row.enabled
                && row.abi == ABI_VERSION
                && row.id == selected.source_id
                && row.sha256 == selected.expected_sha256
                && !row.approved_origins.is_empty()
                && row.approved_origins == selected.expected_origins
                && row.cover_origins == selected.expected_cover_origins
        })
    {
        Ok(())
    } else {
        Err(STALE.into())
    }
}

pub fn source_filters(
    dir: &str,
    selection: &WasmSourceSelection,
) -> Result<Vec<WasmSourceFilter>, String> {
    let offered = inspect_filters(dir, selection, choices)?;
    Ok(offered
        .into_iter()
        .map(|field| WasmSourceFilter {
            id: field.id,
            label: field.label,
            options: field.options,
        })
        .collect())
}

pub fn source_filter_fields(
    dir: &str,
    selection: &WasmSourceSelection,
) -> Result<Vec<WasmFilterField>, String> {
    inspect_filters(dir, selection, fields)
}

fn offline_definitions(source: &str, bytes: &[u8]) -> Result<Vec<FilterDef>, String> {
    let mut isolated = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    host()
        .for_source(source)?
        .filters(bytes, &mut isolated)
        .map_err(|_| INVALID.into())
}

/// Do not disclose even a syntactically valid language suffix unless this
/// exact module offers it as a choice without network or account access.
pub(super) fn offers_language(source: &str, bytes: &[u8], language: &str) -> Result<bool, String> {
    Ok(choices(offline_definitions(source, bytes)?)?
        .iter()
        .any(|field| field.id == "language" && field.options.iter().any(|value| value == language)))
}

fn inspect_filters(
    dir: &str,
    selection: &WasmSourceSelection,
    project: fn(Vec<FilterDef>) -> Result<Vec<WasmFilterField>, String>,
) -> Result<Vec<WasmFilterField>, String> {
    let installer = SourceInstaller::new(dir);
    let bytes = {
        let _guard = source_guard();
        review(&installer, selection)?;
        installer
            .read_wasm(&selection.source_id)
            .map_err(|_| STALE)?
    };
    let started = std::time::Instant::now();
    let result = trace_scope::measure(dir, Layer::Source, "source_filters", || {
        project(offline_definitions(&selection.source_id, &bytes)?)
    });
    let _guard = source_guard();
    review(&installer, selection)?;
    super::health::record(
        dir,
        &selection.source_id,
        &selection.expected_sha256,
        "source_filters",
        result.as_ref().err().map(String::as_str),
        started.elapsed(),
    );
    result
}

fn request(
    listing_id: Option<String>,
    query: Option<String>,
    page: u32,
    requested: Vec<WasmFilterValue>,
    mut inspect: impl FnMut(SourceRequest) -> Result<SourceResponse, String>,
) -> Result<SourceRequest, String> {
    if page == 0 {
        return Err(INVALID.into());
    }
    let SourceResponse::Filters {
        filters: definitions,
    } = inspect(SourceRequest::Filters)?
    else {
        return Err(INVALID.into());
    };
    let filters = validate(&fields(definitions)?, requested)?;
    match (listing_id, query) {
        (Some(listing_id), None) if identifier(&listing_id) => {
            let SourceResponse::Listings { listings } = inspect(SourceRequest::Listings)? else {
                return Err(INVALID.into());
            };
            if listings.len() > 64 {
                return Err(LIMIT.into());
            }
            if !listings.iter().any(|listing| listing.id == listing_id) {
                return Err(INVALID.into());
            }
            Ok(SourceRequest::BookList {
                listing_id,
                page,
                filters,
            })
        }
        (None, Some(query))
            if query.len() <= 2048
                && !query.trim().is_empty()
                && !query.chars().any(char::is_control) =>
        {
            Ok(SourceRequest::Search {
                query,
                page,
                filters,
            })
        }
        _ => Err(INVALID.into()),
    }
}

fn page_result(response: SourceResponse) -> Result<WasmBookPage, String> {
    let SourceResponse::BookPage { page } = response else {
        return Err(INVALID.into());
    };
    if page.books.len() > 512 {
        return Err(LIMIT.into());
    }
    let mut remaining = 2 * 1024 * 1024usize;
    for book in &page.books {
        for field in [
            Some(&book.key),
            Some(&book.title),
            book.author.as_ref(),
            book.cover_url.as_ref(),
        ]
        .into_iter()
        .flatten()
        {
            if field.len() > 4096 {
                return Err(LIMIT.into());
            }
            remaining = remaining.checked_sub(field.len()).ok_or(LIMIT)?;
        }
    }
    Ok(map_book_page(page))
}

pub fn source_filtered_books(
    dir: &str,
    selection: &WasmSourceSelection,
    listing_id: Option<String>,
    query: Option<String>,
    page: u32,
    filters: Vec<WasmFilterValue>,
) -> Result<WasmBookPage, String> {
    check_filter_values(&filters)?;
    let installer = SourceInstaller::new(dir);
    let (mut session, bytes, mut context, pages) = {
        let _guard = source_guard();
        review(&installer, selection)?;
        let (session, bytes, mut context) = installer.catalog_session(
            &selection.source_id,
            Some(&selection.expected_sha256),
            true,
        )?;
        let pages = super::access::begin_pages(dir, &session, &mut context);
        (session, bytes, context, pages)
    };
    let module = host().prepare(&bytes).map_err(|_| INVALID)?;
    let digest = module.sha256();
    if digest != selection.expected_sha256 {
        return Err(STALE.into());
    }
    let request = request(listing_id, query, page, filters, |input| {
        let mut isolated = SourceContext::new(NetworkPolicy::strict(Vec::new()));
        host()
            .for_source(&selection.source_id)?
            .execute_prepared(&module, &input, &mut isolated)
            .map_err(|_| INVALID.into())
    })?;
    {
        let _guard = source_guard();
        session.verify(&installer, false)?;
    }
    let started = std::time::Instant::now();
    let result = trace_scope::measure(dir, Layer::Source, "source_filtered_books", || {
        super::access::foreground(dir)
            .for_source(&selection.source_id)?
            .execute_prepared(&module, &request, &mut context)
            .map_err(|error| super::catalog::execution_error(&error, session.origins(), true))
            .and_then(page_result)
    });
    let _guard = source_write_guard();
    if result.is_ok()
        || result
            .as_ref()
            .is_err_and(|e| e.starts_with(WEBVIEW_REQUIRED_MARKER))
    {
        session.finish(&installer, &context)?;
        if result.is_ok() {
            super::pagination::finish(pages, &mut context);
        }
    } else {
        session.verify(&installer, false)?;
    }
    super::health::record(
        dir,
        &selection.source_id,
        &selection.expected_sha256,
        "source_filtered_books",
        result.as_ref().err().map(String::as_str),
        started.elapsed(),
    );
    result
}
