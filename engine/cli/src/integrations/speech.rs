use super::{guard_revision, page};
use crate::{CliError, CliResult, Context, files};
use clap::{Args, Subcommand};
use nextreader_engine::{
    api,
    domain::{
        collection_page::ChapterText,
        speech_profiles::SpeechProfiles,
        speech_service::{MAX_PASSAGE_UTF16, validate_passage},
        valid_position_revision, waveform,
    },
};
use serde_json::{Value, json};
use std::{
    io::Write,
    path::PathBuf,
    sync::mpsc::{self, RecvTimeoutError},
    thread,
    time::Duration,
};

#[derive(Subcommand)]
pub(crate) enum SpeechCommand {
    /// Review or remove downloaded speech clips in a local profile.
    #[command(subcommand)]
    Cache(CacheCommand),
    /// Find UTF-16 offsets in a local speech file without accessing a profile or server.
    Find {
        /// Exact prepared or translated UTF-8 text, up to 2 MiB.
        #[arg(long)]
        input: PathBuf,
        /// Read one private line of up to 256 UTF-8 bytes from a pipe.
        #[arg(long)]
        query_stdin: bool,
        /// Resume at nextUtf16 on the same text.
        #[arg(long, default_value_t = 0)]
        from_utf16: u32,
        /// Maximum hits to return.
        #[arg(long, default_value_t = 50, value_parser = clap::value_parser!(u32).range(1..=100))]
        limit: u32,
    },
    /// List voice numbers and provider kinds. Names and addresses stay private.
    Profiles {
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Save a single passage from a chapter or a short UTF-8 file as PCM WAV.
    Synthesize(SynthesizeArgs),
}

#[derive(Subcommand)]
pub(crate) enum CacheCommand {
    /// Show total clips, bytes and the revision needed to clear this selection.
    Inventory(CacheScope),
    /// Review with --dry-run or remove with --revision-stdin and --yes.
    Clear {
        #[command(flatten)]
        scope: CacheScope,
        /// Read the reviewed inventory revision from a non-interactive pipe.
        #[arg(long)]
        revision_stdin: bool,
    },
}

#[derive(Args)]
pub(crate) struct CacheScope {
    /// Select files last modified at least this many full days ago. Omit for all clips.
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..=365))]
    days: Option<u32>,
}

#[derive(Args)]
pub(crate) struct SynthesizeArgs {
    /// Use a short UTF-8 file instead of --book and --chapter.
    #[arg(long, conflicts_with = "book")]
    input: Option<PathBuf>,
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..),required_unless_present="input",requires="chapter")]
    book: Option<u32>,
    /// One-based chapter number.
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..),requires="book")]
    chapter: Option<u32>,
    /// UTF-8 byte position from a previous nextOffset. Defaults to zero.
    #[arg(long, requires = "book")]
    offset: Option<u32>,
    /// Voice number from speech profiles. Omit to use the active voice.
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..),requires="revision")]
    voice: Option<u32>,
    /// Require the saved voice list to have this revision.
    #[arg(long)]
    revision: Option<i64>,
    /// Publish a new file without replacing an existing path.
    #[arg(long)]
    output: PathBuf,
}

pub(crate) fn run(ctx: &Context, command: SpeechCommand) -> CliResult<Value> {
    let profiles = || -> CliResult<SpeechProfiles> {
        Ok(serde_json::from_value(ctx.rpc(
            "speech_profiles_load",
            json!({"inspectStored":ctx.dry_run}),
        )?)?)
    };
    match command {
        SpeechCommand::Cache(command) => cache(ctx, command),
        SpeechCommand::Find {
            input,
            query_stdin,
            from_utf16,
            limit,
        } => {
            if !query_stdin {
                return Err(CliError::new("invalid_input"));
            }
            let text = String::from_utf8(files::read(&input, 2 * 1024 * 1024)?)
                .map_err(|_| CliError::new("invalid_input"))?;
            if text.contains('\0') {
                return Err(CliError::new("invalid_input"));
            }
            ctx.check()?;
            let query = super::translation::private_line(ctx, 256)?;
            let result = api::speech_find_text(text, query, from_utf16, limit)
                .map_err(|_| CliError::new("invalid_input"))?;
            ctx.check()?;
            Ok(super::search_offsets(result))
        }
        SpeechCommand::Profiles { offset } => {
            let profiles = profiles()?;
            let rows = profiles.items.iter().enumerate().map(|(index, profile)| {
                json!({
                    "voice": index + 1,
                    "kind": profile.server.kind,
                    "active": Some(&profile.id) == profiles.active_id.as_ref()
                })
            });
            let mut list = page(ctx, offset, rows);
            list["revision"] = json!(profiles.revision);
            Ok(list)
        }
        SpeechCommand::Synthesize(args) => synthesize(ctx, profiles()?, args),
    }
}

fn cache(ctx: &Context, command: CacheCommand) -> CliResult<Value> {
    let (scope, clear, revision_stdin) = match command {
        CacheCommand::Inventory(scope) => (scope, false, false),
        CacheCommand::Clear {
            scope,
            revision_stdin,
        } => {
            ctx.confirm()?;
            (scope, !ctx.dry_run, revision_stdin)
        }
    };
    let expected = if revision_stdin {
        let revision = super::translation::private_line(ctx, 64)?;
        if !valid_position_revision(&revision) {
            return Err(CliError::new("invalid_input"));
        }
        Some(revision)
    } else {
        None
    };
    ctx.check()?;
    if clear {
        // Never obtain a fresh revision on behalf of a destructive request.
        let revision = expected.ok_or_else(|| CliError::new("invalid_input"))?;
        match scope.days {
            Some(days) => api::speech_clear_aged_inventory(ctx.db(), days, revision),
            None => api::speech_clear_inventory(ctx.db(), revision),
        }
        .map_err(CliError::engine)?;
        return Ok(json!({"applied":true,"days":scope.days}));
    }

    let review = match scope.days {
        Some(days) => api::speech_aged_inventory(ctx.db(), days),
        None => api::speech_cache_inventory(ctx.db()),
    }
    .map_err(CliError::engine)?;
    ctx.check()?;
    if expected.is_some_and(|revision| revision != review.revision) {
        return Err(CliError::new("conflict"));
    }
    let mut result = json!({
        "dryRun":ctx.dry_run, "days":scope.days, "clips":review.clips, "bytes":review.bytes,
    });
    if !revision_stdin {
        result["revision"] = review.revision.into();
    }
    Ok(result)
}

/// Keep each approval scoped to one engine-selected passage. The UTF-16
/// boundary is converted back to a byte offset for the next chapter slice.
fn passage(ctx: &Context, args: &SynthesizeArgs) -> CliResult<(String, Option<u32>)> {
    if let Some(path) = &args.input {
        let text = String::from_utf8(files::read(path, (3 * MAX_PASSAGE_UTF16) as u64)?)
            .map_err(|_| CliError::new("invalid_input"))?;
        return Ok((text, None));
    }
    let book = args.book.ok_or_else(|| CliError::new("invalid_input"))?;
    let index = args.chapter.ok_or_else(|| CliError::new("invalid_input"))? - 1;
    let offset = args.offset.unwrap_or_default();
    let slice: ChapterText = serde_json::from_value(ctx.rpc(
        "chapter_text",
        json!({
            "bookId":book,"index":index,"offset":offset,"limit":4096
        }),
    )?)?;
    if slice.book_id != book
        || slice.index != index
        || slice.offset != offset
        || slice.text.len() > 4096
    {
        return Err(CliError::new("contract"));
    }
    let ends = api::speech_passage_ends(slice.text.clone()).map_err(CliError::engine)?;
    let end = ends.first().ok_or_else(|| CliError::new("invalid_input"))?;
    let units = slice
        .text
        .encode_utf16()
        .take(*end as usize)
        .collect::<Vec<_>>();
    let text = String::from_utf16(&units).map_err(|_| CliError::new("contract"))?;
    let next = offset
        .checked_add(text.len() as u32)
        .filter(|n| *n <= slice.total_bytes)
        .ok_or_else(|| CliError::new("contract"))?;
    Ok((text, (next < slice.total_bytes).then_some(next)))
}

fn synthesize(ctx: &Context, profiles: SpeechProfiles, args: SynthesizeArgs) -> CliResult<Value> {
    guard_revision(args.revision, profiles.revision)?;
    let index = match args.voice {
        Some(voice) => voice as usize - 1,
        None => profiles
            .items
            .iter()
            .position(|p| Some(&p.id) == profiles.active_id.as_ref())
            .ok_or_else(|| CliError::new("unavailable"))?,
    };
    let profile = profiles
        .items
        .get(index)
        .ok_or_else(|| CliError::new("not_found"))?;
    let (text, next) = passage(ctx, &args)?;
    validate_passage(&text).map_err(CliError::engine)?;
    let mut report = json!({
        "voice":index+1,"revision":profiles.revision,"kind":profile.server.kind,
        "nextOffset":next,"dryRun":ctx.dry_run
    });
    if ctx.dry_run {
        if args.output.symlink_metadata().is_ok() {
            return Err(CliError::new("conflict"));
        }
        return Ok(report);
    }
    files::publish(&args.output, |file| {
        ctx.check()?;
        ctx.progress("speech", 0, 1);
        let encoded = render(ctx, &profile.id, profiles.revision, text)?;
        let bytes = files::decode(encoded.as_str().ok_or_else(|| CliError::new("contract"))?)?;
        let audio = waveform::validate_payload(&bytes).map_err(|_| CliError::new("contract"))?;
        ctx.check()?;
        file.write_all(&bytes)?;
        report["bytes"] = json!(audio.bytes);
        report["durationSeconds"] = json!(audio.duration_seconds);
        ctx.check()
    })?;
    ctx.progress("speech", 1, 1);
    Ok(report)
}

/// The engine also handles cancellation arriving before render starts. In
/// local mode the rendering thread is blocking, so another thread must signal.
fn render(ctx: &Context, voice_id: &str, revision: i64, text: String) -> CliResult<Value> {
    let request_id = ctx.request_id()?;
    thread::scope(|scope| {
        let (done, stop) = mpsc::channel::<()>();
        let id = &request_id;
        thread::Builder::new().spawn_scoped(scope, move || {
            while matches!(
                stop.recv_timeout(Duration::from_millis(75)),
                Err(RecvTimeoutError::Timeout)
            ) && !ctx.cancelled()
            {}
            if ctx.cancelled() {
                let _ = ctx.cleanup("speech_cancel", json!({"requestId":id}));
            }
        })?;
        let response = ctx.rpc(
            "speech_render",
            json!({
                "voiceId":voice_id,"revision":revision,"passage":text,"approved":true,"requestId":id
            }),
        );
        drop(done);
        ctx.check()?;
        response
    })
}
