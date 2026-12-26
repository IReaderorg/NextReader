use crate::{benchmark::BenchmarkCommand, config::ConfigCommand, dev::DevCommand};
use clap::{Args, Parser, Subcommand, ValueEnum};
use clap_complete::Shell;
use std::path::PathBuf;

#[derive(Clone, Copy, PartialEq, Eq, ValueEnum, Default)]
pub(crate) enum Mode {
    /// Use the engine here. Writes require exclusive access to the profile.
    Local,
    /// Require the loopback server registered in the selected directory.
    Server,
    /// Use a registered server when present, otherwise use the local engine.
    #[default]
    Auto,
}

#[derive(Parser)]
#[command(
    name = "nextreader",
    version,
    propagate_version = true,
    about = "Read, diagnose and automate a NextReader library",
    after_help = "Start with nextreader doctor --json. Use dev profile create NAME for an isolated library. Run COMMAND --help for examples and options."
)]
pub(crate) struct Cli {
    #[command(flatten)]
    pub(crate) globals: Globals,
    #[command(subcommand)]
    pub(crate) command: Action,
}

#[derive(Args, Default)]
pub(crate) struct Globals {
    /// Return one versioned machine-readable document on stdout.
    #[arg(long, global = true)]
    pub(crate) json: bool,
    /// Include progress and execution time on stderr.
    #[arg(long, short = 'v', global = true, conflicts_with = "quiet")]
    pub(crate) verbose: bool,
    /// Suppress progress and normal human output. JSON and errors remain.
    #[arg(long, short = 'q', global = true)]
    pub(crate) quiet: bool,
    /// Select the application's storage directory.
    #[arg(long, global = true, conflicts_with = "profile")]
    pub(crate) data_dir: Option<PathBuf>,
    /// Use a previously created, isolated development profile.
    #[arg(long, global = true)]
    pub(crate) profile: Option<String>,
    /// Select the engine process. Never discovers arbitrary hosts.
    #[arg(long, global = true, value_enum, default_value = "auto")]
    pub(crate) mode: Mode,
    /// Validate or preview changes without committing them.
    #[arg(long, global = true)]
    pub(crate) dry_run: bool,
    /// Disable terminal colors.
    #[arg(long, global = true)]
    pub(crate) no_color: bool,
    /// Cooperative time limit, in seconds or with ms, s or m suffix.
    #[arg(long,global=true,value_parser=timeout)]
    pub(crate) timeout: Option<u64>,
    /// Confirm the requested destructive operation.
    #[arg(long, global = true)]
    pub(crate) yes: bool,
    /// Approve the requested installation or data transfer to the selected source or provider.
    #[arg(long, global = true)]
    pub(crate) consent: bool,
    /// Language for human-readable messages.
    #[arg(long,global=true,value_parser=["en","es"])]
    pub(crate) locale: Option<String>,
    /// Maximum records per page.
    #[arg(long,global=true,value_parser=clap::value_parser!(u32).range(1..=128))]
    pub(crate) page_size: Option<u32>,
}

#[derive(Subcommand)]
pub(crate) enum Action {
    #[command(flatten)]
    Integrations(crate::integrations::IntegrationsCommand),
    /// Manage installed WebAssembly sources and query approved providers.
    #[command(subcommand)]
    Source(crate::source::SourceCommand),
    /// Inspect and manage optional themes, voices and translation presets.
    #[command(subcommand)]
    Plugin(crate::plugin::PluginCommand),
    /// Manage persistent chapter downloads. Local work runs in the foreground.
    #[command(subcommand)]
    Download(crate::download::DownloadCommand),
    /// Import an EPUB, CBZ, PDF, TXT or Markdown book.
    Import(crate::transfer::ImportArgs),
    /// Export a fully downloaded book as EPUB.
    Export(crate::transfer::ExportArgs),
    /// Create, inspect, preview and restore portable or legacy backups.
    #[command(subcommand)]
    Backup(crate::transfer::BackupCommand),
    /// Check locally available chapter content.
    #[command(subcommand)]
    Health(crate::transfer::HealthCommand),
    /// Inspect a profile without modifying it.
    #[command(subcommand)]
    Recovery(crate::transfer::RecoveryCommand),
    #[command(flatten)]
    Catalog(crate::catalog::CatalogCommand),
    /// Check the selected profile without creating, upgrading or repairing it.
    Doctor,
    /// Report technical facts and counts without credentials or book contents.
    Diagnostics {
        #[command(subcommand)]
        command: Option<crate::diagnostics::Command>,
    },
    /// Inspect a recorded operation using its opaque identifier.
    #[command(subcommand)]
    Trace(crate::diagnostics::TraceCommand),
    /// Manage the non-sensitive terminal preferences for this profile.
    #[command(subcommand)]
    Config(ConfigCommand),
    /// Inspect a database using the engine's read-only connection.
    #[command(subcommand)]
    Database(DatabaseCommand),
    /// Generate a shell completion script on stdout.
    Completion {
        #[arg(value_enum)]
        shell: Shell,
    },
    /// Exercise isolated fixtures, scenarios and contract checks.
    #[command(subcommand)]
    Dev(DevCommand),
    /// Measure engine performance using disposable synthetic libraries.
    #[command(subcommand)]
    Benchmark(BenchmarkCommand),
}

#[derive(Subcommand)]
pub(crate) enum DatabaseCommand {
    /// Show database health and aggregate counts.
    Info,
    /// Check SQLite, relational and application invariants.
    Verify,
    /// Compare the stored and supported schema versions without upgrading.
    MigrationStatus,
}

pub(crate) fn timeout(text: &str) -> Result<u64, &'static str> {
    let (digits, factor) = if let Some(value) = text.strip_suffix("ms") {
        (value, 1)
    } else if let Some(value) = text.strip_suffix('m') {
        (value, 60_000)
    } else {
        (text.strip_suffix('s').unwrap_or(text), 1_000)
    };
    digits
        .parse::<u64>()
        .ok()
        .and_then(|n| n.checked_mul(factor))
        .filter(|n| (1..=86_400_000).contains(n))
        .ok_or("time out of range")
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::CommandFactory;
    #[test]
    fn valid_tree_and_timeout_range() {
        Cli::command().debug_assert();
        assert_eq!(timeout("3m"), Ok(180_000));
        assert_eq!(timeout("2"), Ok(2000));
        assert_eq!(timeout("1ms"), Ok(1));
        for value in ["0", "-1", "1.5", "1441m", "18446744073709551615"] {
            assert!(timeout(value).is_err());
        }
    }
}
