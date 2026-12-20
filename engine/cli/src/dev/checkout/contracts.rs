//! Only aggregate evidence from the selected checkout can cross the CLI.
//! The existing dynamic check remains usable without a checkout or Python.
use super::Checkout;
use crate::{CliError, CliResult, Context, dev::contracts::verify};
use clap::Subcommand;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    path::PathBuf,
};

#[derive(Subcommand)]
pub(crate) enum ContractCommand {
    /// Compare native and RPC behavior. Optionally audit a trusted checkout too.
    Verify {
        /// Trust this absolute local NextReader checkout to run its tool/dev.py.
        #[arg(long, value_name = "TRUSTED_ABSOLUTE_DIRECTORY")]
        project: Option<PathBuf>,
    },
    /// Count operation and test references by feature in one trusted checkout.
    Coverage(Checkout),
    /// Compare current declarations with a local Git revision, defaulting to HEAD.
    Diff {
        #[command(flatten)]
        checkout: Checkout,
        /// Branch, tag or commit with optional ancestry selectors such as HEAD~2.
        #[arg(long, value_name = "REF")]
        base: Option<String>,
    },
}

pub(crate) fn run(ctx: &Context, command: ContractCommand) -> CliResult<Value> {
    match command {
        ContractCommand::Verify { project: None } => verify(ctx),
        ContractCommand::Verify {
            project: Some(project),
        } => {
            let audit = review(ctx, Checkout { project }, "verify", None)?;
            let mut result = verify(ctx)?;
            result["audit"] = audit;
            Ok(result)
        }
        ContractCommand::Coverage(checkout) => review(ctx, checkout, "coverage", None),
        ContractCommand::Diff { checkout, base } => review(ctx, checkout, "diff", base.as_deref()),
    }
}

fn valid_base(base: &str) -> bool {
    if base.is_empty()
        || base.len() > 255
        || base.contains("..")
        || (matches!(base.len(), 40 | 64) && base.bytes().all(|b| b == b'0'))
    {
        return false;
    }
    let (name, suffix) = base.split_at(base.find(['~', '^']).unwrap_or(base.len()));
    name.split('/').all(|part| {
        !part.is_empty()
            && !part.starts_with(['.', '-'])
            && !part.ends_with('.')
            && !part.ends_with(".lock")
            && part
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
    }) && suffix
        .split(['~', '^'])
        .all(|n| n.len() <= 6 && n.bytes().all(|b| b.is_ascii_digit()))
}

fn review(
    ctx: &Context,
    checkout: Checkout,
    action: &'static str,
    base: Option<&str>,
) -> CliResult<Value> {
    if base.is_some_and(|value| !valid_base(value)) {
        return Err(CliError::new("invalid_input"));
    }
    let option = base.map(|value| ("--base", value));
    let Some((code, report)) = checkout.request(ctx, "contracts", action, option.as_slice())?
    else {
        return Ok(json!({"dryRun":true,"operation":action}));
    };
    project(action, code, report)
}

fn project(action: &str, code: i32, report: Value) -> CliResult<Value> {
    let failed = match (code, report["status"].as_str()) {
        (0, Some("ok")) => false,
        (1, Some("failed")) => true,
        (2, Some("invalid")) => return Err(CliError::new("invalid_input")),
        (7, Some("unavailable")) if report["reason"] == "missingFlutter" => {
            return Err(
                CliError::new("unavailable").with_details(json!({"reason":"missingFlutter"}))
            );
        }
        _ => return Err(CliError::new("contract")),
    };
    let data: Summary = serde_json::from_value(report)?;
    if !data.valid(action, failed) {
        return Err(CliError::new("contract"));
    }
    let mut result = serde_json::to_value(data)?;
    result["operation"] = action.into();
    result["status"] = if failed { "failed" } else { "ok" }.into();
    if failed {
        return Err(CliError::new("contract").with_details(result));
    }
    Ok(result)
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Summary {
    counts: Counts,
    freshness: Freshness,
    findings: BTreeMap<Finding, u32>,
    change_kinds: BTreeMap<Change, u32>,
    matrix: Vec<Row>,
}

#[derive(Serialize, Deserialize)]
struct Counts {
    #[serde(flatten)]
    evidence: Evidence,
    models: u32,
    routes: u32,
    terminal: u32,
    errors: u32,
    warnings: u32,
    changes: u32,
}

#[derive(Serialize, Deserialize)]
struct Row {
    feature: Feature,
    #[serde(flatten)]
    evidence: Evidence,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Evidence {
    rust: u32,
    http: u32,
    web_adapters: u32,
    flutter: u32,
    cli: u32,
    native_only: u32,
    tests: u32,
    native_tests: u32,
    http_tests: u32,
    flutter_tests: u32,
    cli_tests: u32,
}

impl Evidence {
    fn dimensions(&self) -> [u32; 11] {
        [
            self.rust,
            self.http,
            self.web_adapters,
            self.flutter,
            self.cli,
            self.native_only,
            self.tests,
            self.native_tests,
            self.http_tests,
            self.flutter_tests,
            self.cli_tests,
        ]
    }
    fn valid(&self) -> bool {
        (1..=100_000).contains(&self.rust)
            && self.dimensions().iter().all(|n| *n <= self.rust)
            && [
                self.native_tests,
                self.http_tests,
                self.flutter_tests,
                self.cli_tests,
            ]
            .iter()
            .all(|n| *n <= self.tests)
    }
}

impl Summary {
    fn valid(&self, action: &str, failed: bool) -> bool {
        let counts = &self.counts;
        let evidence = &counts.evidence;
        let issues = u64::from(counts.errors) + u64::from(counts.warnings);
        if failed != (counts.errors > 0)
            || !evidence.valid()
            || evidence.flutter == 0
            || evidence.web_adapters == 0
            || evidence.http > counts.routes
            || (!failed && matches!(self.freshness, Freshness::Stale))
            || (matches!(self.freshness, Freshness::Missing) && issues == 0)
            || self.findings.values().copied().map(u64::from).sum::<u64>() != issues
            || u64::from(*self.findings.get(&Finding::Omitted).unwrap_or(&0))
                != issues.saturating_sub(128)
            || self
                .change_kinds
                .values()
                .copied()
                .map(u64::from)
                .sum::<u64>()
                != u64::from(counts.changes)
            || *self.change_kinds.get(&Change::Omitted).unwrap_or(&0)
                != counts.changes.saturating_sub(256)
            || *self.change_kinds.get(&Change::Breaking).unwrap_or(&0) > counts.errors
            || (action != "diff" && counts.changes != 0)
        {
            return false;
        }
        if action != "coverage" {
            return self.matrix.is_empty();
        }
        let mut seen = BTreeSet::new();
        let mut totals = [0; 11];
        for row in &self.matrix {
            if !seen.insert(row.feature) || !row.evidence.valid() {
                return false;
            }
            for (sum, n) in totals.iter_mut().zip(row.evidence.dimensions()) {
                *sum += n;
            }
        }
        totals == evidence.dimensions()
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Freshness {
    Current,
    Missing,
    Stale,
}

#[derive(Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "camelCase")]
enum Finding {
    Generation,
    Dispatch,
    Clients,
    Compatibility,
    Declarations,
    Omitted,
}

#[derive(Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "camelCase")]
enum Change {
    Added,
    Breaking,
    Omitted,
}

#[derive(Clone, Copy, Serialize, Deserialize, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "camelCase")]
enum Feature {
    Diagnostics,
    Security,
    Preferences,
    Backup,
    Downloads,
    Sources,
    Translation,
    Rules,
    Speech,
    Tracking,
    Sync,
    Community,
    Statistics,
    Migration,
    Notebook,
    Library,
    Other,
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_inconsistent_evidence_and_never_relays_report_extras() {
        let row = json!({"feature":"library","rust":1,"http":1,"flutter":1,"webAdapters":1,
            "cli":0,"nativeOnly":0,"tests":1,"nativeTests":1,"httpTests":0,"flutterTests":0,"cliTests":0});
        let mut counts = row.clone();
        for key in [
            "models", "routes", "terminal", "errors", "warnings", "changes",
        ] {
            counts[key] = json!(u32::from(key == "routes"));
        }
        let mut report = json!({"status":"ok","counts":counts,"matrix":[row],"changeKinds":{},
            "freshness":"current","findings":{},"freeform":"untrusted-path"});
        assert!(
            !project("coverage", 0, report.clone())
                .expect("summary")
                .to_string()
                .contains("untrusted-path")
        );
        for field in ["feature", "rust", "webAdapters", "tests"] {
            let mut bad = report.clone();
            bad["matrix"][0][field] = if field == "feature" {
                json!("untrusted-path")
            } else {
                json!(0)
            };
            assert_eq!(
                project("coverage", 0, bad)
                    .expect_err("reject inconsistent evidence")
                    .code,
                "contract"
            );
        }
        report["freshness"] = json!("stale");
        assert!(project("coverage", 0, report).is_err());
    }
}
