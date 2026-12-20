//! Developer commands never resolve the ordinary library, its preferences,
//! credentials or a configured remote server.
mod checkout;
mod contracts;
mod profiles;
mod scenarios;
mod services;
mod snapshots;

use crate::{
    CliError, CliResult, Context,
    fixture::{self, Fixture, FixtureSpec, Preset, Recipe, VERSION, profile},
};
use clap::{Args, Subcommand};
use nextreader_engine::data::{dev_fixture, sqlite::SCHEMA_VERSION};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum DevCommand {
    /// Manage isolated development profiles and their owned databases.
    #[command(subcommand)]
    Profile(ProfileCommand),
    /// Create reproducible temporary or named synthetic libraries.
    #[command(subcommand)]
    Fixture(FixtureCommand),
    /// Exercise repeatable application workflows without a reader account.
    #[command(subcommand)]
    Scenario(scenarios::ScenarioCommand),
    /// Re-run one recorded synthetic scenario in a fresh temporary profile.
    Reproduce { id: String },
    /// Simulate remote services on loopback in a disposable namespace.
    #[command(subcommand)]
    Services(services::ServicesCommand),
    /// Read local verification metrics from an explicitly trusted checkout.
    #[command(subcommand)]
    Metrics(checkout::metrics::MetricsCommand),
    /// Inspect source boundaries and dependencies in an explicitly trusted checkout.
    #[command(subcommand)]
    Architecture(checkout::architecture::ArchitectureCommand),
    /// Compare native and server behavior or audit an explicitly trusted checkout.
    #[command(subcommand)]
    Contracts(checkout::contracts::ContractCommand),
    /// Exercise production upgrades against historical SQLite schemas.
    #[command(subcommand)]
    Migration(MigrationCommand),
    /// Probe headless capabilities using a temporary synthetic library.
    Diagnostics,
}

#[derive(Subcommand)]
pub(crate) enum ProfileCommand {
    /// Create a new profile. Defaults to an empty current-schema database.
    Create {
        name: String,
        #[command(flatten)]
        options: RecipeOptions,
    },
    /// List only recognized profile names in the developer home.
    List,
    /// Inspect a profile without migrating or repairing it.
    Inspect { name: String },
    /// Replace an owned profile with a fresh fixture. Requires --yes.
    Reset {
        name: String,
        #[command(flatten)]
        options: RecipeOptions,
    },
}

#[derive(Subcommand)]
pub(crate) enum FixtureCommand {
    /// Manage immutable, reusable synthetic databases.
    #[command(subcommand)]
    Snapshot(snapshots::SnapshotCommand),
    /// Verify a temporary fixture, or retain it with --keep or --profile NAME.
    Create {
        /// Keep a generated profile instead of deleting the temporary fixture.
        #[arg(long)]
        keep: bool,
        #[command(flatten)]
        options: RecipeOptions,
    },
}

#[derive(Subcommand)]
pub(crate) enum MigrationCommand {
    /// Check read-only inspection, interrupted upgrade rollback and repeat reopen.
    Test,
}

#[derive(Args)]
pub(crate) struct RecipeOptions {
    /// Select a built-in fixture. Omit for custom dimensions.
    #[arg(long, conflicts_with_all = ["books", "chapters", "categories"],
        value_parser = ["empty", "small", "large", "rtl", "offline", "migration",
             "corrupted", "downloads", "conflicts", "accessibility", "reader",
             "translation", "speech"])]
    preset: Option<String>,
    /// Number of books in a custom library, from 1 to 10000.
    #[arg(long)]
    books: Option<u32>,
    /// Total chapter count, up to 100000 with 1 to 10000 per book.
    #[arg(long)]
    chapters: Option<u32>,
    /// Number of synthetic categories, up to 10000.
    #[arg(long)]
    categories: Option<u32>,
    /// Reproducible corpus seed. The benchmark baseline uses 0.
    #[arg(long, default_value_t = 0)]
    seed: u32,
}

impl RecipeOptions {
    fn resolve(self, default: Preset) -> CliResult<Recipe> {
        if self.books.is_some() || self.chapters.is_some() || self.categories.is_some() {
            let spec = FixtureSpec::resolve(self.books, self.chapters)?;
            return Recipe::custom(
                spec.books,
                spec.chapters,
                self.categories.unwrap_or(0),
                self.seed,
            )
            .map_err(fixture::error);
        }
        let preset = match self.preset {
            Some(name) => serde_json::from_value(Value::String(name))
                .map_err(|_| CliError::new("invalid_input"))?,
            None => default,
        };
        Ok(Recipe::preset(preset, self.seed))
    }
}

pub(crate) fn run(ctx: &Context, command: DevCommand) -> CliResult<Value> {
    ctx.check()?;
    if ctx.profile.is_some()
        && !matches!(&command, DevCommand::Fixture(_) | DevCommand::Services(_))
    {
        return Err(CliError::new("invalid_input"));
    }
    match command {
        DevCommand::Profile(command) => match command {
            ProfileCommand::Create { name, options } => {
                profiles::create(ctx, Some(&name), options.resolve(Preset::Empty)?)
            }
            ProfileCommand::List => Ok(json!({"profiles":profile::list()?})),
            ProfileCommand::Inspect { name } => profiles::inspect(&name),
            ProfileCommand::Reset { name, options } => {
                profiles::reset(ctx, &name, options.resolve(Preset::Empty)?)
            }
        },
        DevCommand::Fixture(FixtureCommand::Snapshot(command)) => snapshots::run(ctx, command),
        DevCommand::Fixture(FixtureCommand::Create { keep, options }) => {
            let recipe = options.resolve(Preset::Small)?;
            if keep || ctx.profile.is_some() {
                return profiles::create(ctx, ctx.profile.as_deref(), recipe);
            }
            if ctx.dry_run {
                return Ok(profiles::plan(None, recipe, false));
            }
            let fixture = scoped(ctx, recipe)?;
            let database = fixture::verify(fixture.root(), recipe)?;
            ctx.check()?;
            Ok(json!({"kept":false, "dryRun":false, "fixture":recipe,
                      "fixtureVersion":VERSION, "database":database}))
        }
        DevCommand::Scenario(command) => scenarios::run(ctx, command),
        DevCommand::Reproduce { id } => scenarios::reproduce(ctx, &id),
        DevCommand::Services(command) => services::run(ctx, command),
        DevCommand::Metrics(command) => checkout::metrics::run(ctx, command),
        DevCommand::Architecture(command) => checkout::architecture::run(ctx, command),
        DevCommand::Contracts(command) => checkout::contracts::run(ctx, command),
        DevCommand::Migration(MigrationCommand::Test) => {
            if !ctx.dry_run {
                let tested = dev_fixture::verify_migrations(|| ctx.cancelled());
                ctx.check()?;
                tested.map_err(fixture::error)?;
            }
            Ok(
                json!({"dryRun":ctx.dry_run,"fromVersions":dev_fixture::HISTORICAL_VERSIONS,
                      "currentVersion":SCHEMA_VERSION,"rollbackVerified":!ctx.dry_run,
                      "reopenVerified":!ctx.dry_run}),
            )
        }
        DevCommand::Diagnostics => {
            let spec = FixtureSpec::resolve(Some(2), Some(6))?;
            if ctx.dry_run {
                return Ok(json!({"dryRun":true,"fixtureVersion":VERSION}));
            }
            let fixture = Fixture::create(spec, || ctx.cancelled());
            ctx.check()?;
            let fixture = fixture?;
            let recipe = Recipe::custom(spec.books, spec.chapters, 0, 0).map_err(fixture::error)?;
            let report = fixture::verify(fixture.root(), recipe)?;
            let sources_empty = std::fs::read_dir(fixture.source_dir())?.next().is_none();
            Ok(
                json!({"fixtureVersion":VERSION, "database":report, "temporary":true,
                "books":spec.books,"chapters":spec.chapters,"sourcesEmpty":sources_empty,
                "historicalVersions":dev_fixture::HISTORICAL_VERSIONS}),
            )
        }
    }
}

fn scoped(ctx: &Context, recipe: Recipe) -> CliResult<Fixture> {
    ctx.progress("fixtureSeed", 0, u64::from(recipe.books));
    let created = Fixture::from_recipe(recipe, || ctx.cancelled());
    ctx.check()?;
    let fixture = created?;
    ctx.progress(
        "fixtureSeed",
        u64::from(recipe.books),
        u64::from(recipe.books),
    );
    Ok(fixture)
}
