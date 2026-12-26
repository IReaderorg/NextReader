//! Profile-bound integrations. Only explicit outbound operations take consent.
//! Results are allowlists because the shared DTOs can include private content.
mod preview;
mod speech;
mod sync;
mod tracking;
mod translation;

use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::{reading_preferences::ReadingPreferences, reading_rules::RuleKind};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum IntegrationsCommand {
    /// Translate one saved chapter using the current provider and target.
    Translate(translation::TranslateArgs),
    /// Inspect saved results or retry an individual translation.
    #[command(subcommand)]
    Translation(translation::TranslationCommand),
    /// Inspect glossary metadata or preview the input to translation locally.
    #[command(subcommand)]
    Glossary(RulesCommand),
    /// Inspect reading rule metadata or preview display cleanup locally.
    #[command(subcommand)]
    Rules(RulesCommand),
    /// Find speech offsets, manage local audio, inspect voices or synthesize a passage.
    #[command(subcommand)]
    Speech(speech::SpeechCommand),
    /// Inspect or synchronize the configured account.
    #[command(subcommand)]
    Sync(sync::SyncCommand),
    /// Inspect linked trackers or send one reading update.
    #[command(subcommand)]
    Tracking(tracking::TrackingCommand),
}

impl IntegrationsCommand {
    pub(crate) fn file_only(&self) -> bool {
        matches!(self, Self::Speech(speech::SpeechCommand::Find { .. }))
    }
}

pub(crate) fn run(ctx: &Context, command: IntegrationsCommand) -> CliResult<Value> {
    use IntegrationsCommand::*;
    if let Speech(args @ speech::SpeechCommand::Find { .. }) = command {
        return speech::run(ctx, args);
    }
    let local_preview = matches!(
        &command,
        Glossary(RulesCommand::Preview(_)) | Rules(RulesCommand::Preview(_))
            | Translation(translation::TranslationCommand::Find { .. })
    );
    let local_cache = matches!(&command, Speech(speech::SpeechCommand::Cache(_)));
    if (local_preview || local_cache) && ctx.is_server() {
        return Err(CliError::new("unavailable"));
    }
    if ctx.dry_run || local_preview {
        ctx.read_only()?;
    } else {
        if matches!(
            &command,
            Translate(_)
                | Translation(translation::TranslationCommand::Retry(_))
                | Speech(speech::SpeechCommand::Synthesize(_))
                | Sync(sync::SyncCommand::Run(_))
                | Tracking(tracking::TrackingCommand::Update(_))
        ) {
            ctx.require_consent()?;
        }
        ctx.library()?;
    }
    match command {
        Translate(args) => translation::translate(ctx, args),
        Translation(command) => translation::run(ctx, command),
        Glossary(RulesCommand::List(args)) => rules(ctx, args, true),
        Rules(RulesCommand::List(args)) => rules(ctx, args, false),
        Glossary(RulesCommand::Preview(args)) => preview::run(ctx, args, true),
        Rules(RulesCommand::Preview(args)) => preview::run(ctx, args, false),
        Speech(command) => speech::run(ctx, command),
        Sync(command) => sync::run(ctx, command),
        Tracking(command) => tracking::run(ctx, command),
    }
}

// Reader search pages may include private titles and excerpts. Project only
// the offsets needed to reproduce a hit on the same text.
fn search_offsets(page: nextreader_engine::domain::annotations::SearchPage) -> Value {
    let next = page.next_index.map(|_| page.next_utf16);
    let hits = page
        .hits
        .into_iter()
        .map(|hit| json!({"startUtf16":hit.start_utf16,"endUtf16":hit.end_utf16}))
        .collect::<Vec<_>>();
    json!({"hits":hits,"nextUtf16":next})
}

#[derive(Subcommand)]
pub(crate) enum RulesCommand {
    /// List metadata in editor order. Use --book to include global and book rules.
    List(ListArgs),
    /// Apply saved rules to a local UTF-8 sample. The report omits all text.
    Preview(preview::PreviewArgs),
}

#[derive(Args)]
pub(crate) struct ListArgs {
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..))]
    book: Option<u32>,
    #[arg(long, default_value_t = 0)]
    offset: u32,
}

/// Small collections already capped by the engine (rules, voices, jobs,
// accounts and conflicts). Unbounded summary lists use their own paged RPC.
fn page(ctx: &Context, offset: u32, rows: impl IntoIterator<Item = Value>) -> Value {
    let mut items = Vec::new();
    let mut total = 0usize;
    for row in rows {
        if total >= offset as usize && items.len() < ctx.page_size as usize {
            items.push(row);
        }
        total += 1;
    }
    let end = offset as usize + items.len();
    json!({"total":total,"offset":offset,"nextOffset":(end<total).then_some(end),"items":items})
}

fn guard_revision(expected: Option<i64>, stored: i64) -> CliResult<()> {
    if expected.is_some_and(|revision| revision != stored) {
        return Err(CliError::new("conflict"));
    }
    Ok(())
}

fn preferences(ctx: &Context) -> CliResult<ReadingPreferences> {
    Ok(serde_json::from_value(ctx.rpc(
        "reading_preferences",
        json!({"inspectStored":ctx.dry_run}),
    )?)?)
}

fn rules(ctx: &Context, args: ListArgs, glossary: bool) -> CliResult<Value> {
    let prefs = preferences(ctx)?;
    let rows = prefs
        .rules
        .iter()
        .enumerate()
        .filter(|(_, r)| !glossary || r.kind == RuleKind::Glossary)
        .filter(|(_, r)| args.book.is_none() || r.book_id.is_none() || r.book_id == args.book)
        .map(|(index, r)| {
            json!({
                "position":index+1,"kind":r.kind,"bookId":r.book_id,"enabled":r.enabled,
                "matchCase":r.match_case,"isRegex":r.is_regex,"hasNote":!r.note.is_empty(),
                "termType":(r.kind==RuleKind::Glossary).then_some(r.term_type),
            })
        });
    let mut result = page(ctx, args.offset, rows);
    result["revision"] = json!(prefs.revision);
    result["translationConfigured"] = json!(prefs.server.is_some());
    Ok(result)
}
