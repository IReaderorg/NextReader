//! Installed sources use the same permission checks and runtime as the app.
//! Only offline inspection runs without an open library.
mod catalog;

use crate::{
    CliError, CliResult, Context, files,
    output::{page, safe_text},
};
use nextreader_engine::{
    data::wasm_sources::{
        WasmFilterValue, WasmInstalledSource, check_filter_values, review_module,
    },
    domain::diagnostics::SourceDiagnostics,
};
use nextreader_source_host::repository::{
    WASM_LIMIT, approve_manifest_origins, is_valid_source_id, manifest_origins,
};
use serde_json::{Value, json};
use std::path::{Path, PathBuf};

#[derive(clap::Args)]
pub(crate) struct ProviderPage {
    /// One-based page requested from the module.
    #[arg(long,default_value_t=1,value_parser=clap::value_parser!(u32).range(1..))]
    page: u32,
    /// First item within that provider page.
    #[arg(long, default_value_t = 0)]
    offset: u32,
}

fn parse_choice(raw: &str) -> Result<WasmFilterValue, &'static str> {
    let (id, value) = raw.split_once('=').ok_or("invalid_input")?;
    Ok(WasmFilterValue {
        id: id.into(),
        value: value.into(),
    })
}

#[derive(clap::Subcommand)]
pub(crate) enum SourceCommand {
    /// List installed modules, including disabled ones.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Inspect local WebAssembly with no network or installation.
    Inspect { file: PathBuf },
    /// Install after inspection. Name each approved HTTPS origin and pass --yes --consent.
    Install {
        file: PathBuf,
        #[arg(long = "approve-origin", value_name = "ORIGIN")]
        origins: Vec<String>,
        /// Refuse installation if the previously reviewed module changed.
        #[arg(long, value_name = "HEX")]
        expect_sha256: Option<String>,
    },
    /// Re-enable a module using only its previously approved origins.
    Enable { id: String },
    /// Disable without removing linked books or downloaded chapters.
    Disable { id: String },
    /// Inspect public choice labels from the installed module without a network request.
    Filters {
        id: String,
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Search one enabled module with --consent.
    Search {
        id: String,
        query: String,
        /// Repeat for each guest choice. The guest may ignore filters in search.
        #[arg(long="filter",value_name="ID=OPTION",value_parser=parse_choice)]
        filters: Vec<WasmFilterValue>,
        #[command(flatten)]
        page: ProviderPage,
    },
    /// Show one provider page from its popular listing.
    Popular {
        id: String,
        /// Repeat once per guest choice from source filters.
        #[arg(long="filter",value_name="ID=OPTION",value_parser=parse_choice)]
        filters: Vec<WasmFilterValue>,
        #[command(flatten)]
        page: ProviderPage,
    },
    /// Fetch public metadata for an approved book key.
    Details { id: String, book_key: String },
    /// Fetch a chapter index without retrieving chapter text.
    Chapters {
        id: String,
        book_key: String,
        #[command(flatten)]
        page: ProviderPage,
    },
    /// Compare a title across enabled modules. Repeat --source to restrict the selection.
    Compare {
        query: String,
        #[arg(long = "source")]
        sources: Vec<String>,
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Report installation health without visiting the service.
    Diagnose { id: String },
}

fn metadata(item: &WasmInstalledSource) -> Value {
    json!({"id":item.id,"name":safe_text(&item.name,160),"language":safe_text(&item.lang,16),
        "version":item.version,"enabled":item.enabled,"approvedOriginCount":item.approved_origins.len()})
}

fn module(
    ctx: &Context,
    file: &Path,
    install: Option<(Vec<String>, Option<String>)>,
) -> CliResult<Value> {
    ctx.check()?;
    let bytes = files::read(file, WASM_LIMIT)?;
    let review = review_module(&bytes).map_err(|_| CliError::new("invalid_input"))?;
    let inspected = review.manifest;
    let sha256 = nextreader_source_host::runtime::sha256_hex(&bytes);
    if inspected.nsfw {
        return Err(CliError::new("permission"));
    }
    if !is_valid_source_id(&inspected.id) {
        return Err(CliError::new("invalid_input"));
    }
    let origins = manifest_origins(&inspected.base_urls).map_err(CliError::engine)?;
    let mut info = json!({"id":inspected.id,"name":safe_text(&inspected.name,160),
        "language":safe_text(&inspected.lang,16),"version":inspected.version,
        "sha256":sha256,"origins":origins});
    if let Some(media) = review.media {
        info["media"] = json!(media);
    }
    if !review.page_actions.is_empty() {
        info["pageActions"] = json!(review.page_actions);
    }
    let Some((approved, expected)) = install else {
        return Ok(info);
    };
    if expected
        .as_ref()
        .is_some_and(|expected| expected != &sha256)
    {
        return Err(CliError::new("conflict"));
    }
    approve_manifest_origins(&inspected.base_urls, &approved).map_err(CliError::engine)?;
    if ctx.dry_run {
        info["dryRun"] = true.into();
        info["approvedOrigins"] = json!(approved);
        return Ok(info);
    }
    ctx.confirm()?;
    ctx.require_consent()?;
    ctx.check()?;
    ctx.initialize()?;
    let row: WasmInstalledSource = serde_json::from_value(ctx.rpc(
        "wasm_install_from_bytes",
        json!({
            "wasmBytes":files::encode(&bytes),"expectedSha256":sha256,
            "approvedOrigins":approved,"coverOrigins":[],"consent":true,
        }),
    )?)?;
    if row.id != inspected.id
        || row.sha256 != sha256
        || row.nsfw
        || row.approved_origins != approved
        || !row.cover_origins.is_empty()
    {
        return Err(CliError::new("contract"));
    }
    Ok(metadata(&row))
}

fn installed(ctx: &Context) -> CliResult<Vec<WasmInstalledSource>> {
    let mut rows: Vec<WasmInstalledSource> =
        serde_json::from_value(ctx.rpc("wasm_list_sources", json!({}))?)?;
    rows.retain(|row| !row.nsfw);
    if rows.iter().any(|row| {
        !is_valid_source_id(&row.id)
            || row.sha256.len() != 64
            || !row.sha256.bytes().all(|b| b.is_ascii_hexdigit())
    }) {
        return Err(CliError::new("contract"));
    }
    Ok(rows)
}

fn selected(ctx: &Context, id: &str) -> CliResult<WasmInstalledSource> {
    installed(ctx)?
        .into_iter()
        .find(|row| row.id == id)
        .ok_or_else(|| CliError::new("not_found"))
}

fn reviewed(row: &WasmInstalledSource) -> Value {
    json!({
        "sourceId": row.id, "expectedSha256":row.sha256,
        "expectedOrigins":row.approved_origins, "expectedCoverOrigins":row.cover_origins,
    })
}

fn enabled(ctx: &Context, id: &str, enabled: bool) -> CliResult<Value> {
    let row = selected(ctx, id)?;
    if enabled {
        if row.approved_origins.is_empty() {
            return Err(CliError::new("permission"));
        }
        ctx.require_consent()?;
    }
    ctx.confirm()?;
    let mut args = reviewed(&row);
    args["enabled"] = enabled.into();
    args["consent"] = enabled.into();
    ctx.rpc("wasm_set_source_enabled", args)?;
    Ok(json!({"id":row.id,"enabled":enabled}))
}

fn diagnose(ctx: &Context, id: &str) -> CliResult<Value> {
    let row = selected(ctx, id)?;
    let report: SourceDiagnostics =
        serde_json::from_value(ctx.rpc("source_diagnostics", reviewed(&row))?)?;
    if report.id != id || report.sha256 != row.sha256 {
        return Err(CliError::new("conflict"));
    }
    Ok(
        json!({"id":report.id,"version":report.version,"language":safe_text(&report.language,16),
        "enabled":report.enabled,"sha256":row.sha256,"localInstall":report.local_install,
        "approvedOriginCount":report.approved_origins.len(),"coverOriginCount":report.cover_origins.len()}),
    )
}

pub(crate) fn run(ctx: &Context, command: SourceCommand) -> CliResult<Value> {
    use SourceCommand as Cmd;
    let command = match command {
        Cmd::Inspect { file } => return module(ctx, &file, None),
        Cmd::Install {
            file,
            origins,
            expect_sha256,
        } => return module(ctx, &file, Some((origins, expect_sha256))),
        rest => rest,
    };
    let valid = match &command {
        Cmd::Enable { id }
        | Cmd::Disable { id }
        | Cmd::Diagnose { id }
        | Cmd::Filters { id, .. }
        | Cmd::Popular { id, .. }
        | Cmd::Details { id, .. }
        | Cmd::Chapters { id, .. } => is_valid_source_id(id),
        Cmd::Search { id, query, .. } => is_valid_source_id(id) && catalog::valid_query(query),
        Cmd::Compare { query, sources, .. } => {
            catalog::valid_query(query)
                && sources.len() <= 128
                && sources
                    .iter()
                    .enumerate()
                    .all(|(i, id)| is_valid_source_id(id) && !sources[..i].contains(id))
        }
        _ => true,
    };
    if !valid {
        return Err(CliError::new("invalid_input"));
    }
    if let Cmd::Popular { filters, .. } | Cmd::Search { filters, .. } = &command
        && !filters.is_empty()
    {
        check_filter_values(filters).map_err(CliError::engine)?;
    }
    ctx.sources()?;
    if ctx.dry_run {
        let consent = !matches!(
            &command,
            Cmd::List { .. } | Cmd::Diagnose { .. } | Cmd::Disable { .. } | Cmd::Filters { .. }
        );
        let confirm = matches!(&command, Cmd::Enable { .. } | Cmd::Disable { .. });
        return Ok(json!({"dryRun":true,"requiresConsent":consent,"requiresConfirmation":confirm}));
    }
    match command {
        Cmd::List { offset } => {
            let rows = installed(ctx)?;
            Ok(page(ctx, &rows, offset, metadata))
        }
        Cmd::Enable { id } => enabled(ctx, &id, true),
        Cmd::Disable { id } => enabled(ctx, &id, false),
        Cmd::Diagnose { id } => diagnose(ctx, &id),
        Cmd::Compare {
            query,
            sources,
            offset,
        } => catalog::compare(ctx, &query, &sources, offset),
        Cmd::Filters { id, offset } => catalog::filters(ctx, &id, offset),
        Cmd::Search {
            id,
            query,
            page,
            filters,
        } => catalog::books(ctx, &id, Some(&query), page, &filters),
        Cmd::Popular { id, page, filters } => catalog::books(ctx, &id, None, page, &filters),
        Cmd::Details { id, book_key } => catalog::details(ctx, &id, &book_key),
        Cmd::Chapters { id, book_key, page } => catalog::chapters(ctx, &id, &book_key, page),
        Cmd::Inspect { .. } | Cmd::Install { .. } => unreachable!(),
    }
}
