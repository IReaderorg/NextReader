use crate::{CliError, CliResult, Context, args::DatabaseCommand, files, resources};
use clap::{Subcommand, ValueEnum};
use nextreader_engine::data::telemetry::{self, Level};
use std::path::PathBuf;
mod performance;
use nextreader_engine::{
    data::sqlite::SCHEMA_VERSION,
    domain::diagnostics::{LibraryDiagnostics, LibraryHealth},
};
use serde_json::{Value, json};

pub(crate) fn valid(result: &LibraryDiagnostics) -> CliResult<()> {
    use LibraryHealth::*;
    let code = match result.status {
        Healthy | Counted => return Ok(()),
        Missing => "not_found",
        TimedOut => "timeout",
        Busy => "busy",
        Unavailable => "unavailable",
        Damaged | Inconsistent => "damaged",
        NeedsUpgrade | NewerSchema => "incompatible",
    };
    Err(CliError::new(code).with_details(json!({"status":result.status,"schemaVersion":result.schema_version,"targetSchema":SCHEMA_VERSION})))
}

pub(crate) fn database(ctx: &Context, command: DatabaseCommand) -> CliResult<Value> {
    let verify = matches!(command, DatabaseCommand::Verify);
    let stats = ctx.diagnostics(verify)?;
    if verify {
        valid(&stats)?;
    }
    let mut value = serde_json::to_value(stats)?;
    value["targetSchema"] = SCHEMA_VERSION.into();
    if matches!(command, DatabaseCommand::MigrationStatus) {
        value
            .as_object_mut()
            .expect("diagnostics object")
            .remove("counts");
    }
    Ok(value)
}

pub(crate) fn doctor(ctx: &Context, extended: bool) -> CliResult<Value> {
    let data = ctx.diagnostics(false)?;
    let mut report = json!({
        "version":env!("CARGO_PKG_VERSION"),"platform":env!("NEXTREADER_TARGET"),
        "mode":if ctx.is_server() {"server"}else{"local"},
        "database":data,"targetSchema":SCHEMA_VERSION,
        "offline":true,"authRequired":false,
        "developmentProfile":ctx.profile.is_some()
    });
    if extended {
        let process = resources::snapshot();
        report["runtime"] = json!({"profile":env!("NEXTREADER_PROFILE"),"rust":env!("NEXTREADER_RUSTC"),"availableThreads":std::thread::available_parallelism().ok().map(|n|n.get()),"binaryBytes":std::env::current_exe().and_then(std::fs::metadata).ok().map(|file|file.len())});
        report["runtime"]["cliProcess"] = json!({
            "cpuUs":process.cpu_us,"residentBytes":process.resident_bytes,"peakBytes":process.peak_bytes
        });
        if valid(&data).is_ok() {
            match ctx.runtime() {
                Ok(snapshot) => report["storageAndQueues"] = serde_json::to_value(snapshot)?,
                Err(error) => report["runtimeError"] = error.code.into(),
            }
        }
    }
    Ok(report)
}

#[derive(Subcommand)]
pub(crate) enum Command {
    /// Summarize bounded local timings and failures by operation and layer.
    Performance,
    /// Report persisted job counts without starting or restarting any worker.
    Workers,
    /// Check database integrity and the supported schema.
    Database,
    /// Count persisted source cache files without reading their content.
    Cache,
    /// Save a private local summary. No raw events or operation identifiers.
    Export {
        #[arg(long, default_value = "nextreader-diagnostics.json")]
        output: PathBuf,
    },
    /// Set local tracing. Changing an active level clears the recording and requires --yes.
    Configure {
        #[arg(long, value_enum)]
        level: Recording,
    },
}

#[derive(Clone, Copy, ValueEnum)]
pub(crate) enum Recording {
    Off,
    Timings,
    Detailed,
}

#[derive(Subcommand)]
pub(crate) enum TraceCommand {
    /// Show retained spans in completion order for one 32-digit hexadecimal ID.
    Show { operation_id: String },
}

pub(crate) fn trace(ctx: &Context, command: TraceCommand) -> CliResult<Value> {
    let TraceCommand::Show { operation_id } = command;
    if !telemetry::valid_id(&operation_id) {
        return Err(CliError::new("invalid_input"));
    }
    ctx.read_only()?;
    let events = telemetry::events(ctx.root(), Some(&operation_id)).map_err(CliError::engine)?;
    if events.is_empty() {
        return Err(CliError::new("not_found"));
    }
    Ok(json!({"operationId":operation_id,"events":events}))
}

pub(crate) fn run(ctx: &Context, command: Option<Command>) -> CliResult<Value> {
    let Some(command) = command else {
        return doctor(ctx, true);
    };
    match command {
        Command::Database => database(ctx, DatabaseCommand::Verify),
        Command::Workers => {
            let r = ctx.runtime()?;
            Ok(json!({
                "queuedDownloads":r.queued_downloads, "pausedDownloads":r.paused_downloads,
                "failedDownloads":r.failed_downloads, "queuedChapters":r.queued_chapters,
                "pausedChapters":r.paused_chapters, "failedChapters":r.failed_chapters,
                "queuedTranslations":r.queued_translations,"runningTranslations":r.running_translations,
                "completedTranslations":r.completed_translations,"failedTranslations":r.failed_translations,
                "cancelledTranslations":r.cancelled_translations,"translationsPaused":r.translations_paused
            }))
        }
        Command::Cache => {
            let r = ctx.runtime()?;
            Ok(
                json!({"sourceCacheFiles":r.source_cache_files,"sourceCacheBytes":r.source_cache_bytes,
                "sourceCacheTruncated":r.source_cache_truncated}),
            )
        }
        Command::Configure { level } => {
            ctx.library()?;
            let level = match level {
                Recording::Timings => Level::Timings,
                Recording::Detailed => Level::Detailed,
                Recording::Off => Level::Off,
            };
            let (before, events) = telemetry::snapshot(ctx.root()).map_err(CliError::engine)?;
            ctx.check()?;
            if !ctx.dry_run {
                telemetry::configure_checked(ctx.root(), level, ctx.yes)
                    .map_err(CliError::engine)?;
            }
            Ok(json!({"previous":before,"level":level,"dryRun":ctx.dry_run,
                "clearsRecording":before!=level && before!=Level::Off,
                "retainedEventsBefore":events.len()}))
        }
        Command::Performance => {
            ctx.read_only()?;
            performance::summary(ctx)
        }
        Command::Export { output } => {
            // A damaged or absent database can still produce a useful, safe
            // doctor report. Do not initialize it or include its traces.
            let mut diagnostics = doctor(ctx, true)?;
            if matches!(
                diagnostics["database"]["status"].as_str(),
                Some("counted" | "healthy")
            ) {
                ctx.read_only()?;
                diagnostics["performance"] = performance::summary(ctx)?;
            }
            let bytes = serde_json::to_vec_pretty(&json!({"version":1,"diagnostics":diagnostics}))?;
            ctx.check()?;
            if !ctx.dry_run {
                files::save(&output, &bytes)?;
            }
            Ok(json!({"bytes":bytes.len(),"dryRun":ctx.dry_run,"saved":!ctx.dry_run}))
        }
    }
}
