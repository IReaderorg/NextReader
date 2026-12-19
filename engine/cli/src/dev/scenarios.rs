//! Small, bounded workflows run the public application operations against
//! one independent temporary profile per scenario.
mod checkpoints;
mod library;
mod providers;
mod recovery;
mod replay;
mod source;

pub(super) use replay::reproduce;

use crate::{
    CliError, CliResult, Context,
    fixture::{Fixture, Preset, Recipe, VERSION},
};
use clap::{Subcommand, ValueEnum};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::path::PathBuf;

#[derive(Subcommand)]
pub(crate) enum ScenarioCommand {
    /// List the stable scenario names.
    List,
    /// Run one scenario or all headless scenarios.
    Run {
        #[arg(value_enum, required_unless_present = "all", conflicts_with = "all")]
        name: Option<Scenario>,
        #[arg(long)]
        all: bool,
        /// Existing fixture_novel module for the optional, loopback-only source scenario.
        #[arg(long, value_name = "PATH")]
        fixture_wasm: Option<PathBuf>,
        /// Also retain sanitized reproductions of passing standalone cases.
        #[arg(long, conflicts_with_all = ["no_record", "fixture_wasm"])]
        record: bool,
        /// Skip capture, including temporary timing traces.
        #[arg(long)]
        no_record: bool,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize, ValueEnum)]
#[serde(rename_all = "kebab-case")]
pub(crate) enum Scenario {
    LibraryRoundtrip,
    ShelfSelection,
    DownloadAndRead,
    BackupRestore,
    BackupRecovery,
    SourceReplacement,
    ReaderAnnotations,
    ReaderSettings,
    TranslationReopen,
    TranslationRetry,
    SpeechSession,
    SyncConflict,
    SyncReconnect,
    SourceLifecycle,
}

type Trial = Result<(), Failure>;
type Check<'a> = dyn FnMut(bool, &'static str) -> Trial + 'a;
enum Failure {
    Check(&'static str),
    Engine(String),
    File(std::io::Error),
    Operation(CliError),
}

impl Failure {
    fn classify(self) -> (CliError, &'static str) {
        match self {
            Self::Check(stage) => (CliError::new("contract"), stage),
            Self::Engine(error) => (CliError::engine(error), "engine"),
            Self::File(error) => (CliError::io(error), "file"),
            Self::Operation(error) => (error, "operation"),
        }
    }
}

impl From<CliError> for Failure {
    fn from(error: CliError) -> Self {
        Self::Operation(error)
    }
}
impl From<String> for Failure {
    fn from(error: String) -> Self {
        Self::Engine(error)
    }
}
impl From<std::io::Error> for Failure {
    fn from(error: std::io::Error) -> Self {
        Self::File(error)
    }
}

fn require(condition: bool, stage: &'static str) -> Trial {
    condition.then_some(()).ok_or(Failure::Check(stage))
}

impl Scenario {
    fn standalone() -> Vec<Self> {
        Self::value_variants()
            .iter()
            .copied()
            .filter(|case| *case != Self::SourceLifecycle)
            .collect()
    }
    fn trial(self, ctx: &Context, fixture: &Fixture, check: &mut Check<'_>) -> Trial {
        match self {
            Self::LibraryRoundtrip => library::roundtrip(fixture, check),
            Self::ShelfSelection => library::selection(fixture, check),
            Self::DownloadAndRead => checkpoints::download(fixture, check),
            Self::BackupRestore => library::backup(fixture, check),
            Self::BackupRecovery => recovery::run(fixture, check),
            Self::SourceReplacement => checkpoints::replacement(fixture, check),
            Self::ReaderAnnotations => library::reader(fixture, check),
            Self::ReaderSettings => library::settings(fixture, check),
            Self::TranslationReopen => checkpoints::translation(fixture, check),
            Self::TranslationRetry => providers::translation(ctx, fixture, check),
            Self::SpeechSession => providers::speech(ctx, fixture, check),
            Self::SyncConflict => checkpoints::conflict(fixture, check),
            Self::SyncReconnect => providers::reconnect(ctx, fixture, check),
            Self::SourceLifecycle => Err(Failure::Check("fixtureUnavailable")),
        }
    }
}

pub(super) fn run(ctx: &Context, command: ScenarioCommand) -> CliResult<Value> {
    let optional = Scenario::SourceLifecycle;
    let ScenarioCommand::Run {
        name,
        all,
        fixture_wasm,
        record,
        no_record,
    } = command
    else {
        return Ok(json!({
            "scenarios":Scenario::standalone(),
            "optionalScenarios":[{"name":optional,"requires":"fixtureWasm"}],
        }));
    };
    let mut skipped = Vec::new();
    let selected = match (name, all, fixture_wasm.is_some()) {
        (Some(Scenario::SourceLifecycle), false, false) => return Err(source::unavailable()),
        (Some(name), false, true) if name != optional => {
            return Err(CliError::new("invalid_input"));
        }
        (Some(name), false, _) => vec![name],
        (None, true, true) => Scenario::value_variants().to_vec(),
        (None, true, false) => {
            skipped.push(json!({"scenario":optional,"reason":"fixtureUnavailable"}));
            Scenario::standalone()
        }
        _ => return Err(CliError::new("invalid_input")),
    };
    let capture = if no_record {
        replay::Capture::Never
    } else if record {
        replay::Capture::Always
    } else {
        replay::Capture::Failures
    };
    let mut recordings = Vec::new();
    let mut passed = 0;
    if !ctx.dry_run {
        for scenario in &selected {
            ctx.check()?;
            if *scenario == optional {
                // A caller-supplied module is never a replay input.
                let module =
                    source::load(fixture_wasm.as_deref().ok_or_else(source::unavailable)?)?;
                let fixture = super::scoped(ctx, Recipe::preset(Preset::Empty, 0))?;
                source::lifecycle(ctx, &fixture, &module).map_err(|error| {
                    let (error, stage) = error.classify();
                    error.with_details(json!({"scenario":scenario,"stage":stage}))
                })?;
            } else if let Some(id) = replay::run(ctx, *scenario, capture)? {
                recordings.push(json!({"scenario":scenario,"reproductionId":id}));
            }
            passed += 1;
            ctx.progress("scenario", passed, selected.len() as u64);
        }
        ctx.check()?;
    }
    let mut report = json!({"scenarios":selected, "passed":passed, "skipped":skipped, "dryRun":ctx.dry_run, "fixtureVersion":VERSION});
    if record {
        report["recordings"] = Value::Array(recordings);
    }
    Ok(report)
}
