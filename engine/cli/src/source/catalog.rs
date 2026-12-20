use super::{
    CliError, CliResult, Context, ProviderPage, WasmInstalledSource, installed, reviewed,
    safe_text, selected,
};
use nextreader_engine::{
    data::wasm_sources::{
        WasmBookDetails, WasmBookPage, WasmChapterPage, WasmFilterValue, WasmSourceFilter,
    },
    domain::source_comparison::SourceComparison,
};
use nextreader_source_host::repository::manifest_origins;
use serde_json::{Value, json};
use std::{collections::HashSet, thread, time::Duration};

pub(super) fn page<T>(
    ctx: &Context,
    rows: &[T],
    offset: u32,
    project: impl Fn(&T) -> Value,
) -> Value {
    let items = rows
        .iter()
        .skip(offset as usize)
        .take(ctx.page_size as usize)
        .map(project)
        .collect::<Vec<_>>();
    let end = offset as usize + items.len();
    json!({"items":items,"total":rows.len(),"offset":offset,"nextOffset":(end<rows.len()).then_some(end)})
}

fn provider_page(mut report: Value, id: &str, number: u32, more: bool) -> Value {
    report["sourceId"] = json!(id);
    report["page"] = number.into();
    report["pageCount"] = report["total"].take();
    if let Some(fields) = report.as_object_mut() {
        fields.remove("total");
    }
    report["nextPage"] = json!(if more && report["nextOffset"].is_null() {
        number.checked_add(1)
    } else {
        None
    });
    report
}

fn active(ctx: &Context, id: &str) -> CliResult<WasmInstalledSource> {
    ctx.require_consent()?;
    let row = selected(ctx, id)?;
    if !row.enabled || row.approved_origins.is_empty() {
        return Err(CliError::new("permission"));
    }
    Ok(row)
}

pub(super) fn valid_query(query: &str) -> bool {
    !query.trim().is_empty() && query.len() <= 2048 && !query.chars().any(char::is_control)
}

// Keep opaque IDs and ordinary public book paths usable. Signed URLs and
// query credentials must never be copied into terminal history or output.
fn public_key<'a>(origins: &[String], key: &'a str) -> Option<&'a str> {
    if key.is_empty()
        || key.len() > 4096
        || safe_text(key, 4096) != key
        || key.contains(['?', '#', '@', '\\'])
        || key.starts_with("//")
    {
        return None;
    }
    if key.contains(':')
        && !manifest_origins(&[key.to_owned()]).is_ok_and(|values| {
            values
                .first()
                .is_some_and(|origin| origins.contains(origin))
        })
    {
        return None;
    }
    Some(key)
}

fn author(value: &Option<String>) -> Option<String> {
    value.as_deref().map(|name| safe_text(name, 160))
}

pub(super) fn filters(ctx: &Context, id: &str, offset: u32) -> CliResult<Value> {
    let row = selected(ctx, id)?;
    let offered: Vec<WasmSourceFilter> = serde_json::from_value(
        ctx.rpc("wasm_source_filters", json!({"selection":reviewed(&row)}))?,
    )?;
    let mut report = page(ctx, &offered, offset, |field| {
        json!({
            "id":safe_text(&field.id,64),
            "label":safe_text(&field.label,256),
            "options":field.options.iter().map(|value|safe_text(value,256)).collect::<Vec<_>>(),
        })
    });
    report["sourceId"] = row.id.into();
    Ok(report)
}

pub(super) fn books(
    ctx: &Context,
    id: &str,
    query: Option<&str>,
    request: ProviderPage,
    filters: &[WasmFilterValue],
) -> CliResult<Value> {
    let row = active(ctx, id)?;
    let selection = reviewed(&row);
    let mut args = if filters.is_empty() {
        selection
    } else {
        json!({"selection":selection,"filters":filters})
    };
    args["consent"] = true.into();
    args["page"] = request.page.into();
    let method = if let Some(query) = query {
        args["query"] = json!(query.trim());
        "wasm_source_search"
    } else {
        args["listingId"] = json!("popular");
        "wasm_source_book_list"
    };
    let method = if filters.is_empty() {
        method
    } else {
        "wasm_source_filtered_books"
    };
    let reply: WasmBookPage = serde_json::from_value(ctx.rpc(method, args)?)?;
    let report = page(ctx, &reply.books, request.offset, |book| {
        json!({
            "key":public_key(&row.approved_origins,&book.key),
            "title":safe_text(&book.title,256),"author":author(&book.author)
        })
    });
    Ok(provider_page(report, id, request.page, reply.has_next_page))
}

pub(super) fn details(ctx: &Context, id: &str, key: &str) -> CliResult<Value> {
    let row = active(ctx, id)?;
    let key = public_key(&row.approved_origins, key).ok_or_else(|| CliError::new("permission"))?;
    let mut args = reviewed(&row);
    args["consent"] = true.into();
    args["bookKey"] = key.into();
    let item: WasmBookDetails = serde_json::from_value(ctx.rpc("wasm_source_book_details", args)?)?;
    Ok(
        json!({"sourceId":row.id,"key":public_key(&row.approved_origins,&item.key),
        "title":safe_text(&item.title,256),"author":author(&item.author),
        "status":item.status.as_ref().map(|text|safe_text(text,48)),
        "genres":item.genres.iter().take(24).map(|name|safe_text(name,80)).collect::<Vec<_>>() }),
    )
}

pub(super) fn chapters(
    ctx: &Context,
    id: &str,
    key: &str,
    request: ProviderPage,
) -> CliResult<Value> {
    let row = active(ctx, id)?;
    let key = public_key(&row.approved_origins, key).ok_or_else(|| CliError::new("permission"))?;
    let mut args = reviewed(&row);
    args["consent"] = true.into();
    args["bookKey"] = key.into();
    args["page"] = request.page.into();
    let result: WasmChapterPage = serde_json::from_value(ctx.rpc("wasm_source_chapters", args)?)?;
    let report = page(ctx, &result.chapters, request.offset, |chapter| {
        json!({
            "title":safe_text(&chapter.title,256),"number":chapter.number,"dateUpload":chapter.date_upload
        })
    });
    Ok(provider_page(
        report,
        id,
        request.page,
        result.has_next_page,
    ))
}

pub(super) fn compare(ctx: &Context, query: &str, ids: &[String], offset: u32) -> CliResult<Value> {
    ctx.require_consent()?;
    let query = query.trim();
    let filter = ids.iter().collect::<HashSet<_>>();
    let rows = installed(ctx)?
        .into_iter()
        .filter(|row| {
            row.enabled
                && !row.approved_origins.is_empty()
                && (filter.is_empty() || filter.contains(&row.id))
        })
        .collect::<Vec<_>>();
    if rows.is_empty() || !filter.is_empty() && filter.len() != rows.len() {
        return Err(CliError::new("not_found"));
    }
    if rows.len() > 128 {
        return Err(CliError::new("limit"));
    }
    let sources = rows
        .iter()
        .map(|row| {
            json!({"id":row.id,"sha256":row.sha256,
            "expectedOrigins":row.approved_origins,"expectedCoverOrigins":row.cover_origins})
        })
        .collect::<Vec<_>>();
    let token: String = serde_json::from_value(ctx.rpc(
        "wasm_compare_start",
        json!({
            "query":query,"sources":sources,"currentSourceId":null,"consent":true
        }),
    )?)?;
    let result = wait(ctx, &token, &rows, offset);
    // Cleanup has a separate short deadline, so Ctrl+C can still release a
    // server-side comparison and any waiting verification request.
    let cleanup = ctx.cleanup("wasm_compare_cancel", json!({"token":token}));
    let report = result?;
    cleanup?;
    Ok(report)
}

fn wait(ctx: &Context, token: &str, rows: &[WasmInstalledSource], offset: u32) -> CliResult<Value> {
    let mut done = None;
    loop {
        ctx.check()?;
        let state: SourceComparison =
            serde_json::from_value(ctx.rpc("wasm_compare_poll", json!({"token":token}))?)?;
        if state.challenge.is_some() {
            return Err(CliError::new("verification_required"));
        }
        if done != Some(state.done) {
            ctx.progress("comparison", state.done.into(), state.total.into());
            done = Some(state.done);
        }
        if state.finished {
            if state.unavailable.len() == rows.len() {
                return Err(CliError::new("unavailable"));
            }
            let mut result = page(ctx, &state.entries, offset, |entry| {
                let source = rows.iter().find(|row| row.id == entry.source_id);
                json!({"sourceId":source.map(|row|&row.id),
                    "key":source.and_then(|row|public_key(&row.approved_origins,&entry.book_key)),
                    "title":safe_text(&entry.title,256),"author":author(&entry.author),
                    "chapterCount":entry.chapter_count,"titleScore":entry.title_score})
            });
            result["unavailableCount"] = json!(state.unavailable.len());
            return Ok(result);
        }
        thread::sleep(Duration::from_millis(150));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn public_keys_never_emit_query_credentials_or_cross_origin_urls() {
        let origins = ["https://fixture.example.test".to_owned()];
        for key in [
            "https://other.invalid/private",
            "book?access_token=secret",
            "//other.test",
            "https://user:secret@fixture.example.test/book",
            "book\nname",
            "#private",
        ] {
            assert!(public_key(&origins, key).is_none());
        }
        for key in ["1", "/book/2", "https://fixture.example.test/book/3"] {
            assert_eq!(public_key(&origins, key), Some(key));
        }
    }
}
