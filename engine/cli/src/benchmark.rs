//! Synthetic CLI workloads. No command here resolves or opens a user profile.
mod measure;
mod report;
pub(crate) use measure::percentile;
mod workloads;

use crate::{CliError, CliResult, Context, files, fixture::FixtureSpec};
use clap::{Args, Subcommand, ValueEnum};
use report::{Identity, Report, VERSION};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::path::PathBuf;

const DEFAULT_ITERATIONS: u32 = 7;
const MAX_ITERATIONS: u32 = 100;
const MAX_REPORT_BYTES: u64 = 256 * 1024;

#[derive(Subcommand)]
pub(crate) enum BenchmarkCommand {
    /// Launch this executable and open engine preferences as distinct measurements.
    Startup(Options),
    /// Time the first shelf, page hydration and opening a downloaded chapter.
    Library(Options),
    /// Search titles and authors on the synthetic shelf.
    Search(Options),
    /// Count records and run the bounded integrity check.
    Database(Options),
    /// Import a synthetic EPUB through the engine.
    Import(Options),
    /// Stream a portable snapshot to temporary storage.
    Backup(Options),
    /// Select missing linked chapters without starting network workers.
    Downloads(Options),
    /// Look up a saved translation with original-text matching, offline.
    Translation(Options),
    /// Apply deterministic text replacements in the Rust engine.
    Rules(Options),
    /// Read shelf, search and chapter data through a private loopback server.
    Http(Options),
    /// Run every group against a disposable fixture.
    All(Options),
    /// Create an immutable report or compare a compatible workload.
    #[command(subcommand)]
    Baseline(BaselineCommand),
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, ValueEnum, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Workload {
    Startup,
    Library,
    Search,
    Database,
    Import,
    Backup,
    Downloads,
    Translation,
    Rules,
    Http,
    #[default]
    All,
}

#[derive(Args, Default)]
pub(crate) struct Options {
    /// Books in the temporary library (1–10,000, normally 100).
    #[arg(long)]
    books: Option<u32>,
    /// Total chapters (normally ten per book, up to 100,000).
    #[arg(long)]
    chapters: Option<u32>,
    /// Warm samples after one initial call (1–100, normally 7).
    #[arg(long)]
    iterations: Option<u32>,
}

#[derive(Args)]
pub(crate) struct BaselineArgs {
    /// Baseline JSON file. Save never replaces an existing file.
    #[arg(long, default_value = "nextreader-benchmark.json")]
    file: PathBuf,
    /// Save defaults to all. Compare inherits omitted options from the file.
    #[arg(long, value_enum)]
    workload: Option<Workload>,
    #[command(flatten)]
    options: Options,
}

#[derive(Subcommand)]
pub(crate) enum BaselineCommand {
    /// Save a new versioned snapshot.
    Save(BaselineArgs),
    /// Rerun a baseline and fail on median regressions above both tolerances.
    Compare {
        #[command(flatten)]
        baseline: BaselineArgs,
        /// Allowed increase in the warm median, in percent.
        #[arg(long, default_value_t = 20)]
        threshold_percent: u32,
        /// Also allow absolute increases up to this many microseconds.
        #[arg(long, default_value_t = 1_000)]
        min_delta_us: u64,
    },
}

impl Options {
    fn resolve(self, workload: Option<Workload>, report: Option<&Report>) -> CliResult<Identity> {
        let version = report.map_or(VERSION, |r| r.report_version);
        let previous = report.map(|r| &r.identity);
        let iterations = self
            .iterations
            .or_else(|| previous.map(|p| p.iterations))
            .unwrap_or(DEFAULT_ITERATIONS);
        if !(1..=MAX_ITERATIONS).contains(&iterations) {
            return Err(CliError::new("invalid_input"));
        }
        let spec = FixtureSpec::resolve(
            self.books.or_else(|| previous.map(|p| p.books)),
            self.chapters.or_else(|| previous.map(|p| p.chapters)),
        )?;
        let workload = workload
            .or_else(|| previous.map(|p| p.workload))
            .unwrap_or_default();
        Ok(Identity::current(workload, spec, iterations, version))
    }
}

pub(crate) fn run(ctx: &Context, command: BenchmarkCommand) -> CliResult<Value> {
    use BenchmarkCommand::*;
    ctx.check()?;
    let (workload, options) = match command {
        Startup(o) => (Workload::Startup, o),
        Library(o) => (Workload::Library, o),
        Search(o) => (Workload::Search, o),
        Database(o) => (Workload::Database, o),
        Import(o) => (Workload::Import, o),
        Backup(o) => (Workload::Backup, o),
        Downloads(o) => (Workload::Downloads, o),
        Translation(o) => (Workload::Translation, o),
        Rules(o) => (Workload::Rules, o),
        Http(o) => (Workload::Http, o),
        All(o) => (Workload::All, o),
        Baseline(BaselineCommand::Save(args)) => {
            let identity = args.options.resolve(args.workload, None)?;
            if ctx.dry_run {
                return Ok(identity.preview("save", VERSION));
            }
            let report = workloads::run(ctx, identity, VERSION)?;
            let bytes = serde_json::to_vec(&report)?;
            if bytes.len() as u64 > MAX_REPORT_BYTES {
                return Err(CliError::new("limit"));
            }
            ctx.check()?;
            files::save(&args.file, &bytes)?;
            return Ok(serde_json::to_value(report)?);
        }
        Baseline(BaselineCommand::Compare {
            baseline,
            threshold_percent,
            min_delta_us,
        }) => {
            let bytes = files::read(&baseline.file, MAX_REPORT_BYTES)?;
            let previous = Report::decode(&bytes)?;
            let identity = baseline
                .options
                .resolve(baseline.workload, Some(&previous))?;
            if previous.identity != identity {
                return Err(CliError::new("incompatible"));
            }
            if ctx.dry_run {
                return Ok(identity.preview("compare", previous.report_version));
            }
            let report = workloads::run(ctx, identity, previous.report_version)?;
            let comparison = report.compare(&previous, threshold_percent, min_delta_us)?;
            let mut value = serde_json::to_value(report)?;
            let failed = comparison.regressions != 0;
            value["comparison"] = json!(comparison);
            if failed {
                return Err(CliError::new("regression").with_details(value));
            }
            return Ok(value);
        }
    };
    let identity = options.resolve(Some(workload), None)?;
    if ctx.dry_run {
        return Ok(identity.preview("measure", VERSION));
    }
    Ok(serde_json::to_value(workloads::run(
        ctx, identity, VERSION,
    )?)?)
}
