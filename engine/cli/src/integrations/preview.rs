//! Local samples never pass through an RPC, provider or command-line argument.
use crate::{CliError, CliResult, Context, files, transfer};
use clap::Args;
use nextreader_engine::api;
use serde_json::{Value, json};
use std::{
    io::{IsTerminal, Read},
    path::PathBuf,
    sync::mpsc::{self, RecvTimeoutError},
    time::Duration,
};

const SAMPLE_BYTES: u64 = 8192;

#[derive(Args)]
pub(crate) struct PreviewArgs {
    /// A UTF-8 file of up to 8192 bytes.
    #[arg(long, required_unless_present = "stdin", conflicts_with = "stdin")]
    input: Option<PathBuf>,
    /// Read a non-interactive UTF-8 pipe through EOF, including newlines.
    #[arg(long)]
    stdin: bool,
    /// Include this book's rules. Omit for global rules only.
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
    book: Option<u32>,
    /// Require the settings revision shown by rules list.
    #[arg(long, value_parser = clap::value_parser!(i64).range(0..))]
    revision: Option<i64>,
    /// Report one-based line numbers and UTF-8 byte counts for up to 128 changed blocks.
    #[arg(long)]
    changes: bool,
    /// Explicitly save the transformed text to a new .txt file.
    #[arg(long, short = 'o')]
    output: Option<PathBuf>,
}

// Read off the command thread so an unclosed pipe still respects Ctrl+C
// and the normal CLI deadline. Preserve whitespace for line filters.
pub(super) fn pipe(ctx: &Context, limit: u64) -> CliResult<Vec<u8>> {
    if std::io::stdin().is_terminal() {
        return Err(CliError::new("permission"));
    }
    let (send, receive) = mpsc::sync_channel(0);
    std::thread::Builder::new().spawn(move || {
        let mut bytes = Vec::new();
        let result = std::io::stdin()
            .lock()
            .take(limit + 1)
            .read_to_end(&mut bytes);
        let _ = send.send(result.map(|_| bytes));
    })?;
    loop {
        ctx.check()?;
        match receive.recv_timeout(Duration::from_millis(75)) {
            Ok(result) => {
                let bytes = result?;
                if bytes.len() as u64 > limit {
                    return Err(CliError::new("limit"));
                }
                return Ok(bytes);
            }
            Err(RecvTimeoutError::Timeout) => (),
            Err(RecvTimeoutError::Disconnected) => return Err(CliError::new("storage")),
        }
    }
}

pub(super) fn run(ctx: &Context, args: PreviewArgs, glossary: bool) -> CliResult<Value> {
    if let Some(path) = &args.output {
        transfer::output_path(path, "txt")?;
    }
    let bytes = match (&args.input, args.stdin) {
        (Some(path), false) => files::read(path, SAMPLE_BYTES)?,
        (None, true) => pipe(ctx, SAMPLE_BYTES)?,
        _ => return Err(CliError::new("invalid_input")),
    };
    let text = String::from_utf8(bytes).map_err(|_| CliError::new("invalid_input"))?;
    ctx.check()?;
    let revision = match args.revision {
        Some(expected) => expected,
        None => api::reading_rules_revision(ctx.db()).map_err(CliError::engine)?,
    };
    let result = api::reading_rule_set_preview(
        ctx.db(),
        text.clone(),
        args.book,
        glossary,
        None,
        revision,
    )
    .map_err(super::rule_error)?;
    ctx.check()?;
    let mut report = json!({
        "bookId":args.book, "revision":revision, "glossary":glossary,
        "inputBytes":text.len(), "outputBytes":result.len(), "changed":text != result,
        "written":args.output.is_some() && !ctx.dry_run, "dryRun":ctx.dry_run,
    });
    if args.changes {
        let changes = api::reading_rule_changes(text, result.clone()).map_err(super::rule_error)?;
        report["changes"] = Value::Array(
            changes
                .into_iter()
                .map(|block| {
                    json!({
                        "beforeLine": block.before_line,
                        "afterLine": block.after_line,
                        "beforeBytes": block.before.len(),
                        "afterBytes": block.after.len(),
                    })
                })
                .collect(),
        );
        ctx.check()?;
    }
    if let Some(path) = &args.output
        && !ctx.dry_run
    {
        files::save(path, result.as_bytes())?;
    }
    Ok(report)
}
