//! Small, bounded workflows run the public application operations against
//! one independent temporary profile per scenario.
mod checkpoints;
mod library;

use crate::{
    CliError, CliResult, Context,
    fixture::{Fixture, Preset, Recipe, VERSION},
};
use clap::{Subcommand, ValueEnum};
use serde::Serialize;
use serde_json::{Value, json};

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
    },
}

#[derive(Clone, Copy, Serialize, ValueEnum)]
#[serde(rename_all = "kebab-case")]
pub(crate) enum Scenario {
    LibraryRoundtrip,
    ShelfSelection,
    DownloadAndRead,
    BackupRestore,
    SourceReplacement,
    ReaderAnnotations,
    TranslationReopen,
    SyncConflict,
}

type Trial = Result<(), Failure>;
enum Failure {
    Check(&'static str),
    Engine(String),
    File(std::io::Error),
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
    fn case(self) -> (Preset, fn(&Fixture) -> Trial) {
        match self {
            Self::LibraryRoundtrip => (Preset::Small, library::roundtrip),
            Self::ShelfSelection => (Preset::Small, library::selection),
            Self::DownloadAndRead => (Preset::Downloads, checkpoints::download),
            Self::BackupRestore => (Preset::Small, library::backup),
            Self::SourceReplacement => (Preset::Small, checkpoints::replacement),
            Self::ReaderAnnotations => (Preset::Reader, library::reader),
            Self::TranslationReopen => (Preset::Translation, checkpoints::translation),
            Self::SyncConflict => (Preset::Conflicts, checkpoints::conflict),
        }
    }

    fn execute(self, ctx: &Context) -> CliResult<()> {
        let (preset, execute) = self.case();
        let fixture = super::scoped(ctx, Recipe::preset(preset, 0))?;
        execute(&fixture).map_err(|error| {
            let (error, stage) = match error {
                Failure::Check(stage) => (CliError::new("contract"), stage),
                Failure::Engine(error) => (CliError::engine(error), "engine"),
                Failure::File(error) => (CliError::io(error), "file"),
            };
            error.with_details(json!({"scenario":self, "stage":stage}))
        })
    }
}

pub(super) fn run(ctx: &Context, command: ScenarioCommand) -> CliResult<Value> {
    let selected = match command {
        ScenarioCommand::List => return Ok(json!({"scenarios":Scenario::value_variants()})),
        ScenarioCommand::Run {
            name: Some(name),
            all: false,
        } => vec![name],
        ScenarioCommand::Run {
            name: None,
            all: true,
        } => Scenario::value_variants().to_vec(),
        _ => return Err(CliError::new("invalid_input")),
    };
    let mut passed = 0;
    if !ctx.dry_run {
        for scenario in &selected {
            ctx.check()?;
            scenario.execute(ctx)?;
            passed += 1;
            ctx.progress("scenario", passed, selected.len() as u64);
        }
        ctx.check()?;
    }
    Ok(
        json!({"scenarios":selected, "passed":passed, "dryRun":ctx.dry_run, "fixtureVersion":VERSION}),
    )
}
