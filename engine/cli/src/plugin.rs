//! Data-only packages have no source grants. Only catalog and install use a network.
use crate::{
    CliError, CliResult, Context, files,
    output::{page, safe_text},
};
use nextreader_engine::{
    api,
    data::plugins,
    domain::plugins::{PluginItem, PluginLibrary, PluginOffer},
};
use nextreader_source_host::repository::is_valid_source_id;
use serde_json::{Value, json};
use std::path::{Path, PathBuf};

#[derive(clap::Args)]
pub(crate) struct Review {
    /// Lowercase SHA-256 from the reviewed local file or catalog entry.
    #[arg(long, value_name = "HEX", value_parser = checksum)]
    expect_sha256: String,
    /// Current plugin revision from plugin list.
    #[arg(long)]
    revision: u32,
}

#[derive(clap::Args)]
pub(crate) struct Installed {
    #[arg(value_parser = plugin_id)]
    id: String,
    /// Current plugin revision from plugin list.
    #[arg(long)]
    revision: u32,
}

#[derive(clap::Subcommand)]
pub(crate) enum PluginCommand {
    /// Show validated metadata, provider origins and digest without opening a profile.
    Inspect { file: PathBuf },
    /// Page through installed packages, including disabled ones.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Install or update a reviewed local JSON package offline with --yes --consent.
    Import {
        file: PathBuf,
        #[command(flatten)]
        review: Review,
    },
    /// Fetch supported packages from a public HTTPS repository index with --consent.
    Catalog {
        #[arg(value_parser = catalog_url)]
        url: String,
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Install or update a catalog package by ID and digest with --yes --consent.
    Install {
        #[arg(value_parser = catalog_url)]
        url: String,
        #[arg(value_parser = plugin_id)]
        id: String,
        #[command(flatten)]
        review: Review,
    },
    /// Enable an installed package with --yes --consent.
    Enable(Installed),
    /// Disable without removing the package or its rollback copy with --yes.
    Disable(Installed),
    /// Restore the previous version offline with --yes --consent.
    Rollback(Installed),
    /// Remove the installed and rollback copies with --yes.
    Remove(Installed),
}

fn checksum(raw: &str) -> Result<String, &'static str> {
    plugins::digest(raw)
        .then(|| raw.into())
        .ok_or("invalid_input")
}

fn catalog_url(raw: &str) -> Result<String, &'static str> {
    plugins::repository(raw)
        .map(String::from)
        .map_err(|_| "invalid_input")
}

fn plugin_id(raw: &str) -> Result<String, &'static str> {
    (is_valid_source_id(raw) && raw.as_bytes()[0].is_ascii_alphanumeric())
        .then(|| raw.into())
        .ok_or("invalid_input")
}

fn metadata(info: &PluginOffer) -> Value {
    json!({
        "id": info.id, "kind": info.kind, "name": safe_text(&info.name, 96),
        "author": safe_text(&info.author, 96), "version": info.version,
        "abi": info.abi, "sha256": info.sha256, "size": info.size,
    })
}

fn installed(item: &PluginItem) -> Value {
    let mut report = metadata(&item.info);
    report["enabled"] = item.enabled.into();
    report["localInstall"] = item.repository_url.is_none().into();
    report["rollbackVersion"] = json!(item.rollback_version);
    report
}

fn library(result: Value) -> CliResult<PluginLibrary> {
    let state: PluginLibrary = serde_json::from_value(result)?;
    for item in &state.installed {
        plugins::metadata(&item.info).map_err(|_| CliError::new("contract"))?;
    }
    Ok(state)
}

fn changed(
    result: Value,
    revision: u32,
    id: &str,
    matches: impl FnOnce(Option<&PluginItem>) -> bool,
) -> CliResult<Value> {
    let state = library(result)?;
    let item = state.installed.iter().find(|row| row.info.id == id);
    if Some(state.revision) != revision.checked_add(1) || !matches(item) {
        return Err(CliError::new("contract"));
    }
    let mut report = item.map_or_else(|| json!({"id":id}), installed);
    report["revision"] = state.revision.into();
    Ok(report)
}

fn preview(consent: bool, confirm: bool) -> Value {
    json!({"dryRun":true,"requiresConsent":consent,"requiresConfirmation":confirm})
}

fn local(ctx: &Context, file: &Path, review: Option<Review>) -> CliResult<Value> {
    let bytes = files::read(file, plugins::MAX_BYTES as u64)?;
    let item = api::plugin_inspect(bytes.clone()).map_err(CliError::engine)?;
    let mut report = metadata(&item.info);
    // The local parser accepts only canonical provider origins. Never print
    // paths, URLs from a server response, voice parameters or the raw file.
    let origin = item
        .speech
        .as_ref()
        .map(|voice| &voice.address)
        .or_else(|| item.translation.as_ref().map(|provider| &provider.endpoint));
    report["origins"] = json!(origin.as_slice());
    let Some(review) = review else {
        return Ok(report);
    };
    if item.info.sha256 != review.expect_sha256 {
        return Err(CliError::new("conflict"));
    }
    if ctx.dry_run {
        report["dryRun"] = true.into();
        return Ok(report);
    }
    ctx.confirm()?;
    ctx.require_consent()?;
    ctx.initialize()?;
    let result = ctx.rpc(
        "plugin_import",
        json!({"bytes":files::encode(&bytes), "sha256":review.expect_sha256,
            "revision":review.revision, "consent":true}),
    )?;
    changed(result, review.revision, &item.info.id, |saved| {
        saved.is_some_and(|row| row.info == item.info && row.repository_url.is_none())
    })
}

fn change(ctx: &Context, item: Installed, action: &str) -> CliResult<Value> {
    let consent = matches!(action, "enable" | "rollback");
    if ctx.dry_run {
        return Ok(preview(consent, true));
    }
    ctx.confirm()?;
    if consent {
        ctx.require_consent()?;
    }
    ctx.sources()?;
    let result = ctx.rpc(
        "plugin_change",
        json!({"id":item.id, "action":action, "revision":item.revision, "consent":true}),
    )?;
    changed(result, item.revision, &item.id, |row| match action {
        "enable" => row.is_some_and(|item| item.enabled),
        "disable" => row.is_some_and(|item| !item.enabled),
        "rollback" => row.is_some_and(|item| item.rollback_version.is_none()),
        "remove" => row.is_none(),
        _ => false,
    })
}

pub(crate) fn run(ctx: &Context, command: PluginCommand) -> CliResult<Value> {
    use PluginCommand as Cmd;
    match command {
        Cmd::Inspect { file } => local(ctx, &file, None),
        Cmd::Import { file, review } => local(ctx, &file, Some(review)),
        Cmd::List { offset } => {
            ctx.sources()?;
            let state = library(ctx.rpc("plugin_list", json!({}))?)?;
            let mut result = page(ctx, &state.installed, offset, installed);
            result["revision"] = state.revision.into();
            Ok(result)
        }
        Cmd::Catalog { url, offset } => {
            if ctx.dry_run {
                return Ok(preview(true, false));
            }
            ctx.require_consent()?;
            ctx.sources()?;
            let offers: Vec<PluginOffer> = serde_json::from_value(
                ctx.rpc("plugin_catalog", json!({"url":url,"consent":true}))?,
            )?;
            for info in &offers {
                plugins::metadata(info).map_err(|_| CliError::new("contract"))?;
            }
            Ok(page(ctx, &offers, offset, metadata))
        }
        Cmd::Install { url, id, review } => {
            if ctx.dry_run {
                return Ok(preview(true, true));
            }
            ctx.confirm()?;
            ctx.require_consent()?;
            ctx.initialize()?;
            let result = ctx.rpc(
                "plugin_install",
                json!({"url":url,"id":id,"sha256":review.expect_sha256,
                    "revision":review.revision,"consent":true}),
            )?;
            changed(result, review.revision, &id, |saved| {
                saved.is_some_and(|row| {
                    row.info.sha256 == review.expect_sha256
                        && row.repository_url.as_deref() == Some(url.as_str())
                })
            })
        }
        Cmd::Enable(item) => change(ctx, item, "enable"),
        Cmd::Disable(item) => change(ctx, item, "disable"),
        Cmd::Rollback(item) => change(ctx, item, "rollback"),
        Cmd::Remove(item) => change(ctx, item, "remove"),
    }
}
