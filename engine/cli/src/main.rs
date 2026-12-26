//! The terminal owns parsing and rendering. Application behavior lives in the engine.
mod args;
mod benchmark;
mod catalog;
mod config;
mod context;
mod dev;
mod diagnostics;
mod download;
mod error;
mod files;
mod fixture;
mod integrations;
mod messages;
mod output;
mod plugin;
mod resources;
mod source;
mod transfer;
mod transport;

use args::{Action, Cli};
use clap::{CommandFactory, FromArgMatches, error::ErrorKind};
use context::Context;
use error::{CliError, CliResult};
use nextreader_engine::data::{
    telemetry::{Layer, Metrics, Trace},
    trace_scope,
};
use output::Output;
use serde_json::{Value, json};
use std::{
    io::{self, IsTerminal, Write},
    process::ExitCode,
    time::Instant,
};

fn run(ctx: &Context, command: Action) -> CliResult<Value> {
    ctx.check()?;
    match command {
        Action::Integrations(cmd) => integrations::run(ctx, cmd),
        Action::Source(cmd) => source::run(ctx, cmd),
        Action::Plugin(cmd) => plugin::run(ctx, cmd),
        Action::Download(cmd) => download::run(ctx, cmd),
        Action::Doctor => diagnostics::doctor(ctx, false),
        Action::Diagnostics { command } => diagnostics::run(ctx, command),
        Action::Trace(cmd) => diagnostics::trace(ctx, cmd),
        Action::Config(cmd) => config::run(ctx, cmd),
        Action::Catalog(cmd) => catalog::run(ctx, cmd),
        Action::Database(cmd) => diagnostics::database(ctx, cmd),
        Action::Import(args) => transfer::import(ctx, args),
        Action::Export(args) => transfer::export(ctx, args),
        Action::Backup(cmd) => transfer::backup(ctx, cmd),
        Action::Health(cmd) => transfer::health(ctx, cmd),
        Action::Recovery(cmd) => transfer::recovery(ctx, cmd),
        Action::Dev(cmd) => dev::run(ctx, cmd),
        Action::Benchmark(cmd) => benchmark::run(ctx, cmd),
        Action::Completion { .. } => unreachable!("handled before profile selection"),
    }
}

fn start() -> u8 {
    let started = Instant::now();
    let raw: Vec<_> = std::env::args_os().collect();
    let mut output = Output {
        json: raw.iter().any(|arg| arg == "--json"),
        ..Output::default()
    };
    let color = !output.json
        && !raw.iter().any(|arg| arg == "--no-color")
        && std::env::var_os("NO_COLOR").is_none();
    output.color = color && io::stderr().is_terminal();
    let tree = Cli::command().color(if color {
        clap::ColorChoice::Auto
    } else {
        clap::ColorChoice::Never
    });
    let matches = match tree.try_get_matches_from(raw) {
        Ok(parsed) => parsed,
        Err(error) => {
            if matches!(
                error.kind(),
                ErrorKind::DisplayVersion | ErrorKind::DisplayHelp
            ) {
                if !output.json {
                    let _ = error.print();
                    return 0;
                }
                return if error.kind() == ErrorKind::DisplayVersion {
                    output.finish("version", Ok(json!({"version":env!("CARGO_PKG_VERSION")})))
                } else {
                    output.finish("help", Ok(json!({"help":error.to_string()})))
                };
            }
            // Parser messages can quote arbitrary arguments, including secrets.
            return output.finish("parse", Err(CliError::new("invalid_input")));
        }
    };
    let mut current = &matches;
    let mut names = Vec::new();
    while let Some((name, nested)) = current.subcommand() {
        names.push(name);
        current = nested;
    }
    let command = names.join(" ");
    let Ok(mut cli) = Cli::from_arg_matches(&matches) else {
        return output.finish("parse", Err(CliError::new("invalid_input")));
    };
    output.quiet = cli.globals.quiet;
    output.spanish = cli.globals.locale.as_deref() == Some("es");
    if let Action::Completion { shell } = cli.command {
        let mut script = Vec::new();
        clap_complete::generate(shell, &mut Cli::command(), "nextreader", &mut script);
        if output.json {
            return output.finish(
                "completion",
                Ok(json!({"script":String::from_utf8_lossy(&script)})),
            );
        }
        return match io::stdout().write_all(&script) {
            Ok(()) => 0,
            Err(e) => CliError::io(e).exit(),
        };
    }
    let file_only = matches!(&cli.command, Action::Integrations(cmd) if cmd.file_only());
    if file_only {
        // Keep private file searches independent of profile and server discovery.
        cli.globals.mode = args::Mode::Local;
        cli.globals.profile = None;
        cli.globals.data_dir = None;
    }
    let isolated = file_only || matches!(cli.command, Action::Dev(_) | Action::Benchmark(_));
    if matches!(cli.command, Action::Benchmark(_)) && cli.globals.profile.is_some() {
        return output.finish(&command, Err(CliError::new("invalid_input")));
    }
    let result = context::interrupts()
        .and_then(|_| Context::new(cli.globals, isolated, started))
        .and_then(|mut ctx| {
            output.spanish = ctx.spanish;
            let trace = if isolated
                || ctx.dry_run
                || matches!(
                    cli.command,
                    Action::Diagnostics { .. }
                        | Action::Trace(_)
                        | Action::Doctor
                        | Action::Database(_)
                        | Action::Recovery(_)
                ) {
                None
            } else {
                Trace::start(ctx.root(), None, Layer::Cli, &command)
            };
            ctx.operation_id = trace.as_ref().map(|trace| trace.id().to_owned());
            let result = trace_scope::during(trace.as_ref(), || run(&ctx, cli.command)).map_err(
                |mut error| {
                    // Cooperative workers only see a cancellation flag. Preserve
                    // the reason and any safe checkpoint information on return.
                    if error.code == "interrupted"
                        && let Err(cause) = ctx.check()
                    {
                        error.code = cause.code;
                    }
                    error
                },
            );
            if let Some(trace) = trace {
                output.operation_id = ctx.operation_id.take();
                trace.finish(result.as_ref().err().map(|e| e.code), Metrics::default());
            }
            if ctx.verbose {
                let _ = writeln!(
                    io::stderr().lock(),
                    "{}  {command}  {} ms",
                    messages::label("duration", ctx.spanish),
                    started.elapsed().as_millis()
                );
            }
            result
        });
    output.finish(&command, result)
}

fn main() -> ExitCode {
    // Do not expose paths, provider bodies or debug payloads on a panic.
    std::panic::set_hook(Box::new(|_| {}));
    let code = std::panic::catch_unwind(start).unwrap_or_else(|_| {
        Output {
            json: std::env::args_os().any(|v| v == "--json"),
            ..Output::default()
        }
        .finish("internal", Err(CliError::new("engine")))
    });
    code.into()
}
