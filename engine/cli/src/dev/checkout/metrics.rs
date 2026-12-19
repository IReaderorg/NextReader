//! Metrics belong to the verification ledger. Only reviewed machine fields
//! cross the process boundary, never log lines or free-form Python messages.
use super::Checkout;
use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::BTreeMap;

#[derive(Subcommand)]
pub(crate) enum MetricsCommand {
    /// Summarize build commands in recent verification receipts.
    Builds(History),
    /// Summarize test commands in recent verification receipts.
    Tests(History),
    /// Review waits, contention, repeated checks and mixed outcomes.
    Bottlenecks(History),
    /// Compare two completed runs with matching inputs and checks.
    Compare {
        #[command(flatten)]
        checkout: Checkout,
        /// Earlier verification run ID, 32 lowercase hexadecimal characters.
        #[arg(long)]
        before: String,
        /// Later verification run ID, 32 lowercase hexadecimal characters.
        #[arg(long)]
        after: String,
    },
}

#[derive(Args)]
pub(crate) struct History {
    #[command(flatten)]
    checkout: Checkout,
    /// Number of recent receipts to include, from 1 to 64.
    #[arg(long, value_parser = clap::value_parser!(u8).range(1..=64))]
    limit: Option<u8>,
}

fn run_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

pub(crate) fn run(ctx: &Context, command: MetricsCommand) -> CliResult<Value> {
    match command {
        MetricsCommand::Builds(args) => history(ctx, args, "builds"),
        MetricsCommand::Tests(args) => history(ctx, args, "tests"),
        MetricsCommand::Bottlenecks(args) => history(ctx, args, "bottlenecks"),
        MetricsCommand::Compare {
            checkout,
            before,
            after,
        } => {
            if !run_id(&before) || !run_id(&after) || before == after {
                return Err(CliError::new("invalid_input"));
            }
            let options = [("--before", before.as_str()), ("--after", after.as_str())];
            let Some((code, report)) = checkout.request(ctx, "metrics", "compare", &options)?
            else {
                return Ok(json!({"dryRun":true,"operation":"compare"}));
            };
            compare(code, report, &before, &after)
        }
    }
}

fn history(ctx: &Context, args: History, action: &'static str) -> CliResult<Value> {
    let count = args.limit.map(|limit| limit.to_string());
    let limit = count.as_deref().map(|limit| ("--limit", limit));
    let Some((code, report)) = args
        .checkout
        .request(ctx, "metrics", action, limit.as_slice())?
    else {
        return Ok(json!({"dryRun":true,"operation":action}));
    };
    if code != 0 {
        return Err(CliError::new("contract"));
    }
    if report["status"] == "unavailable"
        && let Some(reason @ ("noHistory" | "noMatchingChecks")) = report["reason"].as_str()
    {
        return Ok(json!({"status":"unavailable","operation":action,"reason":reason}));
    }
    if report["status"] != "ok" {
        return Err(CliError::new("contract"));
    }
    let data: Summary = serde_json::from_value(report)?;
    if data.runs.is_empty()
        || data.runs.len() > usize::from(args.limit.unwrap_or(64))
        || !data.runs.iter().all(Run::valid)
        || data.contributors.len() > 10
        || data.longest_waits.len() > 5
        || data
            .contributors
            .iter()
            .chain(&data.longest_waits)
            .any(|row| !check_id(&row.id))
        || (action == "bottlenecks"
            && (data.verification.is_none()
                || data.estimated_idle.is_none()
                || data.plans_by_level.is_none()))
    {
        return Err(CliError::new("contract"));
    }
    let mut result = serde_json::to_value(data)?;
    result["status"] = "ok".into();
    result["operation"] = action.into();
    Ok(result)
}

fn compare(code: i32, report: Value, before: &str, after: &str) -> CliResult<Value> {
    match (code, report["status"].as_str()) {
        (1, Some("unavailable")) if report["reason"] == "missingRun" => {
            Err(CliError::new("not_found").with_details(json!({"reason":"missingRun"})))
        }
        (1, Some("incompatible")) => {
            let reasons = report["reasons"]
                .as_array()
                .ok_or_else(|| CliError::new("contract"))?;
            if reasons.is_empty()
                || reasons.len() > 8
                || reasons.iter().any(|reason| {
                    !matches!(
                        reason.as_str(),
                        Some(
                            "changedInputs"
                                | "differentInputs"
                                | "differentEnvironment"
                                | "differentChecks"
                                | "incomplete"
                                | "reused"
                                | "unknownDevice"
                                | "missingTiming"
                        )
                    )
                })
            {
                return Err(CliError::new("contract"));
            }
            Err(CliError::new("incompatible").with_details(json!({"reasons":reasons})))
        }
        (0, Some("ok")) => {
            let data: Comparison = serde_json::from_value(report)?;
            if data.before.run_id != before
                || data.after.run_id != after
                || !data.before.valid()
                || !data.after.valid()
                || data.contributors.len() > 10
                || data.contributors.iter().any(|row| !check_id(&row.id))
            {
                return Err(CliError::new("contract"));
            }
            let mut result = serde_json::to_value(data)?;
            result["status"] = "ok".into();
            result["operation"] = "compare".into();
            Ok(result)
        }
        _ => Err(CliError::new("contract")),
    }
}

// Public check identifiers only. Unknown identifiers fail closed until the
// CLI adapter is updated alongside the verification planner.
fn check_id(key: &str) -> bool {
    matches!(
        key,
        "rust.fixture"
            | "rust.format"
            | "rust.clippy"
            | "rust.test"
            | "server.test"
            | "sources.test"
            | "sdk.test"
            | "source-cli.test"
            | "cli.test"
            | "server.build"
            | "web.lan"
            | "flutter.pub"
            | "flutter.format"
            | "flutter.analyze"
            | "flutter.test"
            | "web.build"
            | "windows.package"
            | "native.windows"
            | "android.build"
            | "android.unit"
            | "android.package"
            | "native.android"
            | "tooling.verification"
            | "tooling.architecture"
            | "contracts.models"
            | "l10n.test"
            | "l10n.check"
            | "architecture"
            | "performance.regression"
    )
}

#[derive(Serialize, Deserialize, Eq, PartialEq, Ord, PartialOrd)]
#[serde(rename_all = "lowercase")]
enum Level {
    Fast,
    Feature,
    Milestone,
    Release,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Run {
    run_id: String,
    command: String,
    status: String,
    levels: Vec<Level>,
    jobs: Vec<u8>,
    clean: bool,
    unchanged: bool,
    recorded_at_ms: u64,
    wall_ms: u64,
    check_ms: u64,
    idle_ms: Option<u64>,
}

impl Run {
    fn valid(&self) -> bool {
        run_id(&self.run_id)
            && matches!(self.command.as_str(), "verify" | "test")
            && matches!(self.status.as_str(), "passed" | "failed" | "no_changes")
            && (1..=2).contains(&self.levels.len())
            && self.levels.len() == self.jobs.len()
            && self.jobs.iter().all(|n| (1..=3).contains(n))
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Summary {
    runs: Vec<Run>,
    changed_runs: u64,
    outcomes: Outcomes,
    repetition: Repetition,
    execution: Timing,
    ready_wait: Timing,
    contended_checks: Option<u64>,
    contention_samples: u64,
    reuse_percent: Option<f64>,
    contributors: Vec<Check>,
    longest_waits: Vec<Check>,
    #[serde(skip_serializing_if = "Option::is_none")]
    verification: Option<Timing>,
    #[serde(skip_serializing_if = "Option::is_none")]
    estimated_idle: Option<Timing>,
    #[serde(skip_serializing_if = "Option::is_none")]
    plans_by_level: Option<BTreeMap<Level, Timing>>,
}

#[derive(Serialize, Deserialize)]
struct Outcomes {
    passed: u64,
    failed: u64,
    reused: u64,
    blocked: u64,
    unavailable: u64,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Repetition {
    after_failure: u64,
    recovered: u64,
    repeat_passes: u64,
    mixed_outcome_groups: u64,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Timing {
    count: u64,
    total_ms: Option<u64>,
    p50_ms: Option<u64>,
    p95_ms: Option<u64>,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Check {
    id: String,
    #[serde(flatten)]
    timing: Timing,
    ready_wait_ms: Option<u64>,
    contended: Option<u64>,
    failed: u64,
    mixed_outcome_groups: u64,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
enum EvidenceScope {
    Clean,
    LocalUncommitted,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Comparison {
    before: Run,
    after: Run,
    contributors: Vec<Change>,
    evidence_scope: EvidenceScope,
    eligible_for_publication: bool,
    delta_ms: i64,
    change_percent: f64,
    speedup: f64,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Change {
    id: String,
    level: Level,
    before_ms: u64,
    after_ms: u64,
    delta_ms: i64,
}
