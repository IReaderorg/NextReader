//! Expose aggregate evidence from a trusted checkout. Source locations, feature
//! names, dependency names and sample findings stay in the local Python report.
use super::Checkout;
use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Subcommand)]
pub(crate) enum ArchitectureCommand {
    /// Fail when the checkout introduces a blocking regression.
    Check(Inspection),
    /// Count new, inherited and resolved findings by rule.
    Report(Inspection),
    /// Summarize production edges, cycles and NextReader workspace dependencies.
    Dependencies(Inspection),
}

#[derive(Args)]
pub(crate) struct Inspection {
    #[command(flatten)]
    checkout: Checkout,
    /// Local branch, tag or commit to compare against. Defaults to HEAD.
    #[arg(long, value_name = "REF")]
    base: Option<String>,
}

pub(crate) fn run(ctx: &Context, command: ArchitectureCommand) -> CliResult<Value> {
    let (action, input) = match command {
        ArchitectureCommand::Check(input) => ("check", input),
        ArchitectureCommand::Report(input) => ("report", input),
        ArchitectureCommand::Dependencies(input) => ("dependencies", input),
    };
    let Some((code, report)) =
        input
            .checkout
            .audit(ctx, "architecture", action, input.base.as_deref())?
    else {
        return Ok(json!({"dryRun":true,"operation":action}));
    };
    project(action, code, report)
}

fn project(action: &str, code: i32, report: Value) -> CliResult<Value> {
    let failed = match (code, report["status"].as_str()) {
        (0, Some("ok")) => false,
        (1, Some("failed")) if action == "check" => true,
        (0, Some("failed")) if action != "check" => true,
        (2, Some("invalid")) => return Err(CliError::new("invalid_input")),
        _ => return Err(CliError::new("contract")),
    };
    let data: Summary = serde_json::from_value(report)?;
    if !data.valid(action, failed) {
        return Err(CliError::new("contract"));
    }
    let mut result = serde_json::to_value(data)?;
    result["operation"] = action.into();
    result["status"] = if failed { "failed" } else { "ok" }.into();
    if failed && action == "check" {
        return Err(CliError::new("architecture_regression").with_details(result));
    }
    Ok(result)
}

#[derive(Serialize, Deserialize)]
struct Summary {
    summary: Counts,
    rules: BTreeMap<String, Counts>,
    #[serde(skip_serializing_if = "Option::is_none")]
    dependencies: Option<Dependencies>,
}

#[derive(Serialize, Deserialize)]
struct Counts {
    new: u32,
    existing: u32,
    resolved: u32,
    blocking: u32,
}

impl Counts {
    fn totals(&self) -> [u64; 4] {
        [self.new, self.existing, self.resolved, self.blocking].map(u64::from)
    }
}

impl Summary {
    fn valid(&self, action: &str, failed: bool) -> bool {
        if failed != (self.summary.blocking > 0)
            || self.dependencies.is_some() != (action != "check")
        {
            return false;
        }
        let mut totals = [0; 4];
        for (rule, counts) in &self.rules {
            if !known_rule(rule) || counts.blocking > counts.new {
                return false;
            }
            for (sum, n) in totals.iter_mut().zip(counts.totals()) {
                *sum += n;
            }
        }
        totals == self.summary.totals()
            && self.dependencies.as_ref().is_none_or(Dependencies::valid)
    }
}

fn known_rule(name: &str) -> bool {
    matches!(
        name,
        "backup.compatibility"
            | "cargo.cycle"
            | "cargo.direction"
            | "cargo.features"
            | "contracts"
            | "dart.boundary"
            | "dart.featureCoupling"
            | "dart.importCycle"
            | "dart.network"
            | "dart.processing"
            | "dart.uiLiteral"
            | "dart.vendor"
            | "localization.invalid"
            | "localization.missing"
            | "manifest.dependency"
            | "manifest.invalid"
            | "rust.database"
            | "rust.domain"
            | "schema.history"
            | "schema.missing"
            | "schema.regressed"
            | "schema.unchanged"
            | "other"
    )
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Dependencies {
    cargo_edges: u32,
    pub_edges: u32,
    feature_edges: u32,
    feature_imports: u32,
    edge_count: u32,
    cargo_cycles: u32,
    dart_cycles: u32,
    cycle_count: u32,
    workspace: Vec<Edge>,
}

impl Dependencies {
    fn valid(&self) -> bool {
        let edges = [self.cargo_edges, self.pub_edges, self.feature_edges];
        edges.into_iter().map(u64::from).sum::<u64>() == u64::from(self.edge_count)
            && self.feature_imports >= self.feature_edges
            && self.cargo_cycles.checked_add(self.dart_cycles) == Some(self.cycle_count)
            && self.workspace.len() <= self.cargo_edges as usize
            && self.workspace.iter().collect::<BTreeSet<_>>().len() == self.workspace.len()
    }
}

#[derive(Serialize, Deserialize, Eq, PartialEq, Ord, PartialOrd)]
struct Edge {
    source: Package,
    target: Package,
}

#[derive(Serialize, Deserialize, Eq, PartialEq, Ord, PartialOrd)]
enum Package {
    #[serde(rename = "nextreader_cli")]
    Cli,
    #[serde(rename = "nextreader_engine")]
    Engine,
    #[serde(rename = "nextreader_server")]
    Server,
    #[serde(rename = "nextreader_source_cli")]
    SourceCli,
    #[serde(rename = "nextreader_source_host")]
    SourceHost,
    #[serde(rename = "nextreader_source_sdk")]
    SourceSdk,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inconsistent_dependency_counts_and_checkout_names_do_not_escape() {
        let counts = json!({"new":0,"existing":0,"resolved":0,"blocking":0});
        let edge = json!({"source":"nextreader_cli","target":"nextreader_engine"});
        let report = json!({"status":"ok","summary":counts,"rules":{},
            "dependencies":{"edgeCount":2,"featureEdges":0,"featureImports":0,"pubEdges":0,"cargoEdges":2,
                "cargoCycles":0,"dartCycles":0,"cycleCount":0,"workspace":[edge],"extras":"private-string"}});
        assert!(
            !project("report", 0, report.clone())
                .expect("summary")
                .to_string()
                .contains("private-string")
        );
        for (key, value) in [
            ("edgeCount", json!(1)),
            ("cycleCount", json!(1)),
            ("workspace", json!([edge, edge])),
            (
                "workspace",
                json!([{"source":"private-string","target":"nextreader_engine"}]),
            ),
        ] {
            let mut bad = report.clone();
            bad["dependencies"][key] = value;
            assert_eq!(
                project("report", 0, bad).expect_err("invalid report").code,
                "contract"
            );
        }
    }
}
