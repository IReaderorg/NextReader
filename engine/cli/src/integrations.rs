//! Profile-bound integrations. Only explicit outbound operations take consent.
//! Results are allowlists because the shared DTOs can include private content.
mod preview;
mod speech;
mod sync;
mod tracking;
mod translation;

use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::{
    api,
    domain::{
        reading_preferences::ReadingPreferences,
        reading_rules::{self, MAX_RULES, RuleKind},
    },
};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum IntegrationsCommand {
    /// Translate one saved chapter using the current provider and target.
    Translate(translation::TranslateArgs),
    /// Inspect saved results or retry an individual translation.
    #[command(subcommand)]
    Translation(translation::TranslationCommand),
    /// Inspect or toggle glossary entries and preview translation input locally.
    #[command(subcommand)]
    Glossary(RulesCommand),
    /// Inspect or toggle saved reading rules and preview display cleanup locally.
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
        Glossary(RulesCommand::Preview(_))
            | Rules(RulesCommand::Preview(_))
            | Translation(translation::TranslationCommand::Find { .. })
    );
    let local_only = match &command {
        Glossary(cmd) | Rules(cmd) => !matches!(
            cmd,
            RulesCommand::List {
                include_ids: false,
                ..
            }
        ),
        Speech(speech::SpeechCommand::Cache(_)) => true,
        _ => local_preview,
    };
    if local_only && ctx.is_server() {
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
        Glossary(cmd) => rules(ctx, cmd, true),
        Rules(cmd) => rules(ctx, cmd, false),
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
    List {
        #[command(flatten)]
        args: ListArgs,
        /// Include saved IDs for selecting a batch. Local mode only.
        #[arg(long)]
        include_ids: bool,
    },
    /// Enable selected rules locally. Review with --dry-run, apply with --yes.
    Enable(RuleBatch),
    /// Disable selected rules locally. Review with --dry-run, apply with --yes.
    Disable(RuleBatch),
    /// Apply saved rules to a local UTF-8 sample. The report omits all text.
    Preview(preview::PreviewArgs),
}

#[derive(Args)]
pub(crate) struct RuleBatch {
    /// Pipe one exact ID per line for 1 to 512 rules in the same kind and scope.
    #[arg(long)]
    ids_stdin: bool,
    /// Require the settings revision from list --include-ids.
    #[arg(long, value_parser = clap::value_parser!(i64).range(0..))]
    revision: i64,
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

fn rules(ctx: &Context, command: RulesCommand, glossary: bool) -> CliResult<Value> {
    let (args, include_ids) = match command {
        RulesCommand::List { args, include_ids } => (args, include_ids),
        RulesCommand::Preview(args) => return preview::run(ctx, args, glossary),
        RulesCommand::Enable(args) => return set_rules(ctx, args, glossary, true),
        RulesCommand::Disable(args) => return set_rules(ctx, args, glossary, false),
    };
    let prefs = if include_ids {
        api::reading_preferences(ctx.db()).map_err(rule_error)?
    } else {
        preferences(ctx)?
    };
    let rows = prefs
        .rules
        .iter()
        .enumerate()
        .filter(|(_, r)| !glossary || r.kind == RuleKind::Glossary)
        .filter(|(_, r)| args.book.is_none() || r.book_id.is_none() || r.book_id == args.book)
        .map(|(index, r)| {
            let mut item = json!({
                "position":index+1,"kind":r.kind,"bookId":r.book_id,"enabled":r.enabled,
                "matchCase":r.match_case,"isRegex":r.is_regex,"hasNote":!r.note.is_empty(),
                "termType":(r.kind==RuleKind::Glossary).then_some(r.term_type),
            });
            if include_ids {
                item["id"] = r.id.as_str().into();
            }
            item
        });
    let mut result = page(ctx, args.offset, rows);
    result["revision"] = json!(prefs.revision);
    result["translationConfigured"] = json!(prefs.server.is_some());
    Ok(result)
}

fn rule_error(code: String) -> CliError {
    match code.as_str() {
        "rules.invalid" | "rules.pattern" | "rules.duplicate" => CliError::new("invalid_input"),
        "rules.tooLong" | "rules.expansion" | "rules.complexity" => CliError::new("limit"),
        _ => CliError::engine(code),
    }
}

fn set_rules(ctx: &Context, args: RuleBatch, glossary: bool, enabled: bool) -> CliResult<Value> {
    if !args.ids_stdin {
        return Err(CliError::new("invalid_input"));
    }
    ctx.confirm()?;
    // Keep whitespace in opaque IDs. A malformed line must invalidate the entire batch.
    let bytes = preview::pipe(ctx, MAX_RULES as u64 * 512)?;
    let text = std::str::from_utf8(&bytes).map_err(|_| CliError::new("invalid_input"))?;
    let mut pending = std::collections::HashSet::new();
    for id in text.lines() {
        if pending.len() == MAX_RULES {
            return Err(CliError::new("limit"));
        }
        if !reading_rules::valid_selected_id(id) || !pending.insert(id) {
            return Err(CliError::new("invalid_input"));
        }
    }
    let selected = pending.len();
    if selected == 0 {
        return Err(CliError::new("invalid_input"));
    }
    ctx.check()?;
    let mut prefs = api::reading_preferences(ctx.db()).map_err(rule_error)?;
    guard_revision(Some(args.revision), prefs.revision)?;
    let mut scope = None;
    let mut changed = 0;
    for rule in &mut prefs.rules {
        if !pending.remove(rule.id.as_str()) {
            continue;
        }
        let key = (rule.kind, rule.book_id);
        if (glossary && rule.kind != RuleKind::Glossary) || scope.is_some_and(|s| s != key) {
            return Err(CliError::new("invalid_input"));
        }
        scope = Some(key);
        if rule.enabled != enabled {
            rule.enabled = enabled;
            changed += 1;
        }
    }
    if !pending.is_empty() {
        return Err(CliError::new("conflict"));
    }
    ctx.check()?;
    let revision = if ctx.dry_run {
        reading_rules::validate(&prefs.rules).map_err(rule_error)?;
        ctx.check()?;
        prefs.revision
    } else {
        let ids = text.lines().map(str::to_owned).collect();
        api::reading_rules_set_enabled(ctx.db(), ids, enabled, args.revision)
            .map_err(rule_error)?
            .revision
    };
    Ok(json!({"selected":selected,"changed":changed,"revision":revision}))
}
