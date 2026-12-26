//! Native commands may read a transient key from a non-interactive pipe.
//! A server invocation only submits a keyless request to the saved endpoint.
mod jobs;

use super::{ListArgs, guard_revision, page, preferences};
use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::data::translations;
use nextreader_engine::domain::{
    translation_service::{
        TranslationAction as Action, TranslationIssue as Issue, TranslationRequest,
        TranslationState as State, TranslationTaskStatus as Status,
    },
    translations::TranslationSummary,
    valid_position_revision,
};
use serde_json::{Value, json};
use std::io::{BufRead, IsTerminal, Read};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::time::Duration;
use zeroize::Zeroizing;

const KEY_BYTES: usize = 4096;

#[derive(Subcommand)]
pub(crate) enum TranslationCommand {
    /// List saved translations without returning private chapter text.
    List {
        #[command(flatten)]
        args: ListArgs,
        /// Match a title, one-based chapter number or exact language code.
        #[arg(long)]
        search: Option<String>,
    },
    /// Find a literal phrase in one current saved translation. Local mode only.
    Find {
        #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
        book: u32,
        /// One-based chapter number.
        #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
        chapter: u32,
        /// Read one line of up to 256 UTF-8 bytes from a pipe.
        #[arg(long)]
        query_stdin: bool,
        /// Resume at nextUtf16 from the previous page.
        #[arg(long, default_value_t = 0)]
        from_utf16: u32,
        /// Revision returned by the first page. Required when resuming.
        #[arg(long)]
        if_revision: Option<String>,
    },
    /// List persistent jobs and their retry IDs. Foreground UI work stays private.
    Queue(ListArgs),
    /// Remove finished queue entries only. Review with --dry-run, apply with --yes.
    Clear {
        /// Opaque ID from translation queue. Repeat for up to 256 distinct jobs.
        #[arg(long = "id", required = true)]
        ids: Vec<String>,
    },
    /// Resume a failed or cancelled job under its original settings and glossary choice.
    Retry(RetryArgs),
}

#[derive(Args)]
pub(crate) struct TranslateArgs {
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..))]
    book: u32,
    /// One-based chapter number. Replacing a saved translation needs --yes.
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..))]
    chapter: u32,
    /// Allow the provider to receive applicable glossary entries.
    #[arg(long)]
    glossary: bool,
    #[command(flatten)]
    provider: ProviderArgs,
}

#[derive(Args)]
pub(crate) struct RetryArgs {
    /// Opaque ID from translation queue. Interrupted sessions require --yes.
    #[arg(long)]
    id: String,
    #[command(flatten)]
    provider: ProviderArgs,
}

#[derive(Args)]
struct ProviderArgs {
    /// Must match the target language already configured in Omnira.
    #[arg(long)]
    target: String,
    /// Pin the current settings revision from rules list.
    #[arg(long)]
    revision: Option<i64>,
    /// Read one transient API key from a pipe in local mode only.
    #[arg(long)]
    key_stdin: bool,
}

impl ProviderArgs {
    fn check(&self, ctx: &Context) -> CliResult<i64> {
        if self.key_stdin && ctx.is_server() {
            return Err(CliError::new("unavailable"));
        }
        let prefs = preferences(ctx)?;
        let server = prefs.server.ok_or_else(|| CliError::new("unavailable"))?;
        if !server.target.eq_ignore_ascii_case(&self.target) {
            return Err(CliError::new("conflict"));
        }
        guard_revision(self.revision, prefs.revision)?;
        Ok(prefs.revision)
    }
}

/// Keep a stalled pipe subject to the same interrupt and deadline as the job.
/// The process can exit without joining a blocked stdin read.
pub(super) fn private_line(ctx: &Context, max_bytes: usize) -> CliResult<String> {
    if std::io::stdin().is_terminal() {
        return Err(CliError::new("permission"));
    }
    let (send, recv) = mpsc::sync_channel(0);
    std::thread::Builder::new().spawn(move || {
        // Allow a CRLF terminator and one byte to detect an overlong line.
        let mut bytes = Zeroizing::new(Vec::with_capacity(max_bytes + 3));
        let result = std::io::stdin()
            .lock()
            .take((max_bytes + 3) as u64)
            .read_until(b'\n', &mut bytes);
        let _ = send.send(result.map(|_| bytes));
    })?;
    loop {
        ctx.check()?;
        match recv.recv_timeout(Duration::from_millis(75)) {
            Ok(result) => {
                let bytes = result?;
                let value =
                    std::str::from_utf8(&bytes).map_err(|_| CliError::new("invalid_input"))?;
                let value = value
                    .strip_suffix("\r\n")
                    .or_else(|| value.strip_suffix('\n'))
                    .unwrap_or(value);
                if value.trim().is_empty()
                    || value.len() > max_bytes
                    || value.chars().any(char::is_control)
                {
                    return Err(CliError::new("invalid_input"));
                }
                ctx.check()?;
                return Ok(value.to_owned());
            }
            Err(RecvTimeoutError::Timeout) => (),
            Err(RecvTimeoutError::Disconnected) => return Err(CliError::new("storage")),
        }
    }
}

pub(crate) fn translate(ctx: &Context, args: TranslateArgs) -> CliResult<Value> {
    let revision = args.provider.check(ctx)?;
    let index = args.chapter - 1;
    if ctx.dry_run || args.provider.key_stdin {
        preview_slot(ctx, args.book, index)?;
    }
    if ctx.dry_run {
        return Ok(
            json!({"dryRun":true,"bookId":args.book,"chapter":args.chapter,
            "revision":revision,"glossary":args.glossary,"replaceExisting":ctx.yes}),
        );
    }
    let mut request = TranslationRequest {
        book_id: args.book,
        chapter_indices: vec![index],
        text: None,
        use_glossary: args.glossary,
        revision,
        approved: true,
        api_key: String::new(),
    };
    jobs::run(ctx, |attempt| {
        if args.provider.key_stdin {
            request.api_key = private_line(ctx, KEY_BYTES)?;
            return attempt.start(&ctx.db(), request).map_err(CliError::engine);
        }
        Ok(serde_json::from_value(ctx.rpc(
            "translation_start_exclusive",
            json!({"submission":request,"replaceExisting":ctx.yes,"requestId":attempt.request_id}),
        )?)?)
    })
}

fn preview_slot(ctx: &Context, book: u32, index: u32) -> CliResult<()> {
    ctx.rpc(
        "translation_state",
        json!({
            "inspectStored":true,"bookId":book,"chapterIndex":index,"replaceExisting":ctx.yes
        }),
    )?;
    Ok(())
}

pub(super) fn state(ctx: &Context) -> CliResult<State> {
    Ok(serde_json::from_value(ctx.rpc(
        "translation_state",
        json!({"inspectStored":ctx.dry_run}),
    )?)?)
}

pub(super) fn opaque(id: &str) -> bool {
    id.len() == 32 && id.bytes().all(|c| c.is_ascii_hexdigit())
}

fn clear(ctx: &Context, ids: &[String]) -> CliResult<Value> {
    if ids.len() > 256 {
        return Err(CliError::new("limit"));
    }
    let mut selected = std::collections::HashSet::with_capacity(ids.len());
    if ids.is_empty()
        || ids
            .iter()
            .any(|id| !opaque(id) || !selected.insert(id.as_str()))
    {
        return Err(CliError::new("invalid_input"));
    }
    ctx.confirm()?;
    let current = state(ctx)?;
    let mut tasks = Vec::with_capacity(ids.len());
    for id in ids {
        let job = jobs::find(&current, id)?;
        // A task owned by another reader can appear failed while still active.
        if job.issue == Some(Issue::Interrupted)
            || !matches!(
                job.status,
                Status::Completed | Status::Failed | Status::Cancelled
            )
        {
            return Err(CliError::new("busy"));
        }
        tasks.push(job);
    }
    ctx.check()?;
    if ctx.dry_run {
        let items: Vec<_> = tasks.into_iter().map(jobs::summary).collect();
        return Ok(json!({"dryRun":true,"selected":ids.len(),"removed":0,"items":items}));
    }

    // Send one exact reviewed selection. Never retry a write or use the
    // older translation_control clear-all action on an unsupported host.
    let remaining: State = serde_json::from_value(ctx.rpc(
        "translation_clear_reviewed",
        json!({"tasks":tasks,"confirmed":true}),
    )?)?;
    if remaining
        .tasks
        .iter()
        .any(|job| selected.contains(job.id.as_str()))
    {
        return Err(CliError::new("contract"));
    }
    Ok(json!({"dryRun":false,"selected":ids.len(),"removed":ids.len()}))
}

fn retry(ctx: &Context, args: RetryArgs) -> CliResult<Value> {
    if !opaque(&args.id) {
        return Err(CliError::new("invalid_input"));
    }
    let current = state(ctx)?;
    let job = jobs::find(&current, &args.id)?;
    if current.paused || !matches!(job.status, Status::Failed | Status::Cancelled) {
        return Err(CliError::new("busy"));
    }
    guard_revision(Some(job.revision), args.provider.check(ctx)?)?;
    if job.issue == Some(Issue::Interrupted) {
        // Another process may still be alive. Never take over automatically.
        ctx.confirm()?;
    } else {
        let index = job.chapter_index.ok_or_else(|| CliError::new("contract"))?;
        preview_slot(ctx, job.book_id, index)?;
    }
    if ctx.dry_run {
        let mut plan = jobs::summary(job);
        plan["dryRun"] = json!(true);
        return Ok(plan);
    }
    jobs::run(ctx, |attempt| {
        if args.provider.key_stdin {
            let secret = private_line(ctx, KEY_BYTES)?;
            return attempt
                .retry(&ctx.db(), args.id, Some(secret))
                .map_err(CliError::engine);
        }
        Ok(serde_json::from_value(ctx.rpc(
            "translation_control",
            json!({"action":Action::Retry,"jobId":args.id,"consent":ctx.consent,
                "replaceExisting":ctx.yes,"requestId":attempt.request_id}),
        )?)?)
    })
}

fn find(
    ctx: &Context,
    book: u32,
    index: u32,
    from_utf16: u32,
    expected: Option<String>,
) -> CliResult<Value> {
    let db = ctx.db();
    let revision = match expected {
        Some(value) if valid_position_revision(&value) => value,
        None if from_utf16 == 0 => {
            translations::read_view(&db, book, index)
                .map_err(CliError::engine)?
                .ok_or_else(|| CliError::new("not_found"))?
                .revision
        }
        _ => return Err(CliError::new("invalid_input")),
    };
    ctx.check()?;
    let query = Zeroizing::new(private_line(ctx, 256)?);
    let page = translations::find_text(
        &db,
        book,
        index,
        &revision,
        &query,
        from_utf16,
        ctx.page_size.min(100),
    )
    .map_err(|error| match error.as_str() {
        "translation.changed" => CliError::new("conflict"),
        "Refresh to search the current text." => CliError::new("invalid_input"),
        _ => CliError::engine(error),
    })?;
    ctx.check()?;
    let mut result = super::search_offsets(page);
    result["index"] = index.into();
    result["revision"] = revision.into();
    Ok(result)
}

pub(crate) fn run(ctx: &Context, command: TranslationCommand) -> CliResult<Value> {
    match command {
        TranslationCommand::Find {
            book,
            chapter,
            query_stdin,
            from_utf16,
            if_revision,
        } => {
            if !query_stdin {
                return Err(CliError::new("invalid_input"));
            }
            find(ctx, book, chapter - 1, from_utf16, if_revision)
        }
        TranslationCommand::Clear { ids } => clear(ctx, &ids),
        TranslationCommand::Retry(args) => retry(ctx, args),
        TranslationCommand::Queue(args) => {
            let state = state(ctx)?;
            let jobs = state
                .tasks
                .iter()
                .filter(|t| !t.foreground && args.book.is_none_or(|book| book == t.book_id))
                .map(jobs::summary);
            let mut queue = page(ctx, args.offset, jobs);
            queue["paused"] = json!(state.paused);
            Ok(queue)
        }
        TranslationCommand::List { args, search } => {
            let mut params = json!({
                "bookId": args.book,
                "offset": args.offset,
                "limit": ctx.page_size,
                "inspectStored": ctx.dry_run
            });
            let result = if let Some(term) = search {
                let text = term.trim();
                if text.is_empty() || text.chars().count() > 256 {
                    return Err(CliError::new("invalid_input"));
                }
                let chapter = text
                    .strip_prefix('#')
                    .unwrap_or(text)
                    .parse::<u32>()
                    .ok()
                    .filter(|number| *number > 0);
                params["query"] = json!(text);
                params["chapterNumber"] = json!(chapter);
                ctx.rpc("translation_search_page", params)?
            } else {
                ctx.rpc("translation_page", params)?
            };
            let rows: Vec<TranslationSummary> = serde_json::from_value(result)?;
            let end = args
                .offset
                .checked_add(ctx.page_size)
                .ok_or_else(|| CliError::new("invalid_input"))?;
            if rows.len() > ctx.page_size as usize {
                return Err(CliError::new("contract"));
            }
            let next = (rows.len() == ctx.page_size as usize).then_some(end);
            let items = rows
                .into_iter()
                .map(|r| {
                    json!({
                        "bookId":r.book_id,"chapter":u64::from(r.chapter_index)+1,
                        "updatedAtMs":r.updated_at_ms,"charCount":r.char_count
                    })
                })
                .collect::<Vec<_>>();
            Ok(json!({"offset":args.offset,"nextOffset":next,"items":items}))
        }
    }
}
