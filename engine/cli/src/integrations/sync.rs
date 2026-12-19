use super::{guard_revision, page};
use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::{
    cloud_sync::{CloudOperation, CloudSyncState},
    sync_config::SyncConfigView,
};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum SyncCommand {
    /// Inspect local configuration, queue, device and conflict counts. No sign-in or network.
    Status,
    /// Send only previously queued progress unless --library is specified.
    Run(RunArgs),
    /// List conflict kinds and timestamps without titles or summaries.
    Conflicts {
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
}

#[derive(Args)]
pub(crate) struct RunArgs {
    /// Synchronize library metadata including titles and authors instead of the progress queue.
    #[arg(long)]
    library: bool,
    /// Also upload the full list of library book identifiers.
    #[arg(long, requires = "library")]
    include_manifest: bool,
    /// Require this cloud revision from sync status.
    #[arg(long)]
    revision: Option<i64>,
    /// Require this configuration revision from sync status.
    #[arg(long)]
    config_revision: Option<i64>,
}

fn status(state: &CloudSyncState, config: &SyncConfigView) -> Value {
    json!({
        "revision":state.revision,"configRevision":config.revision,"configured":config.configured,
        "readingConfigured":config.reading_url.is_some(),"libraryConfigured":config.library_url.is_some(),
        "requiresReview":config.requires_review,"strategy":state.strategy,
        "queued":state.queue.len(),"conflicts":state.conflicts.len(),"devices":state.devices.len(),
        "failed":state.queue.iter().filter(|row|row.failure.is_some()).count(),
        "lastSyncedAtMs":state.last_synced_at_ms,"report":state.report,
    })
}

pub(crate) fn run(ctx: &Context, command: SyncCommand) -> CliResult<Value> {
    let state: CloudSyncState = serde_json::from_value(ctx.rpc("cloud_status", json!({}))?)?;
    if let SyncCommand::Conflicts { offset } = command {
        let rows = state.conflicts.iter().enumerate().map(|(index, c)| {
            json!({
                "position":index+1,"kind":c.kind,"localUpdatedAtMs":c.local_updated_at_ms,
                "remoteUpdatedAtMs":c.remote_updated_at_ms
            })
        });
        let mut result = page(ctx, offset, rows);
        result["revision"] = json!(state.revision);
        return Ok(result);
    }
    let config: SyncConfigView = serde_json::from_value(ctx.rpc(
        "sync_config_load",
        json!({
            "inspectStored":ctx.dry_run || matches!(command,SyncCommand::Status)
        }),
    )?)?;
    let SyncCommand::Run(args) = command else {
        return Ok(status(&state, &config));
    };
    guard_revision(args.revision, state.revision)?;
    guard_revision(args.config_revision, config.revision)?;
    let (method, scope, destination) = if args.library {
        (
            "cloud_sync_configured_library",
            CloudOperation::Library,
            &config.library_url,
        )
    } else {
        (
            "cloud_sync_configured_queue",
            CloudOperation::Queue,
            &config.reading_url,
        )
    };
    let approved = destination
        .as_deref()
        .filter(|_| !config.requires_review)
        .ok_or_else(|| CliError::new("unavailable"))?;
    if !args.library && state.queue.is_empty() {
        return Err(CliError::new("not_found"));
    }
    if ctx.dry_run {
        return Ok(json!({
            "dryRun":true,"scope":scope,"includeManifest":args.include_manifest,
            "revision":state.revision,"configRevision":config.revision,"queued":state.queue.len(),
        }));
    }

    // Only an approved operation may initialize the default device. Do not
    // adopt another participant's queue changes under an earlier approval.
    let mut revision = state.revision;
    if !state.devices.iter().any(|d| d.is_current) {
        let after: CloudSyncState = serde_json::from_value(ctx.rpc(
            "cloud_load",
            json!({"platform":"cli","consent":ctx.consent}),
        )?)?;
        revision = revision
            .checked_add(1)
            .ok_or_else(|| CliError::new("conflict"))?;
        guard_revision(Some(revision), after.revision)?;
    }
    ctx.check()?;
    ctx.progress("sync", 0, 1);
    let response = ctx.rpc(
        method,
        json!({
            "revision":revision,"configRevision":config.revision,"approvedUrl":approved,
            "includeManifest":args.include_manifest,"consent":ctx.consent
        }),
    );
    ctx.check()?;
    let updated: CloudSyncState = serde_json::from_value(response?)?;
    let report = updated
        .report
        .as_ref()
        .filter(|r| r.operation == scope)
        .ok_or_else(|| CliError::new("contract"))?;
    let result = status(&updated, &config);
    if report.failed > 0 {
        return Err(CliError::new("unavailable").with_details(result));
    }
    ctx.progress("sync", 1, 1);
    Ok(result)
}
