use super::{ListArgs, page};
use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::tracking::{
    Reading, ReadingStatus, Tracker, TrackerInfo, TrackingAction, TrackingChange,
};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum TrackingCommand {
    /// Inspect account health. Add --book to check links without revealing remote titles.
    List(ListArgs),
    /// Update one existing book link through its configured account.
    Update(UpdateArgs),
}

#[derive(Args)]
pub(crate) struct UpdateArgs {
    /// Provider key from tracking list.
    #[arg(long,value_parser=tracker)]
    tracker: Tracker,
    #[arg(long,value_parser=clap::value_parser!(u32).range(1..))]
    book: u32,
    /// Number of chapters read on this provider.
    #[arg(long,value_parser=clap::value_parser!(i32).range(1..))]
    chapter: i32,
    /// Reading, complete, hold, dropped, planned or repeating. Omit to keep the current status.
    #[arg(long,value_parser=status)]
    status: Option<ReadingStatus>,
    /// Rating from 1 to 10 on providers supporting scores. Omit to keep the current score.
    #[arg(long,value_parser=clap::value_parser!(i32).range(1..=10))]
    score: Option<i32>,
}

fn tracker(name: &str) -> Result<Tracker, &'static str> {
    Tracker::ALL
        .into_iter()
        .find(|t| t.key().eq_ignore_ascii_case(name))
        .ok_or("invalid_input")
}

fn status(name: &str) -> Result<ReadingStatus, &'static str> {
    serde_json::from_value(Value::String(name.to_ascii_lowercase())).map_err(|_| "invalid_input")
}

pub(crate) fn run(ctx: &Context, command: TrackingCommand) -> CliResult<Value> {
    let book = match &command {
        TrackingCommand::List(args) => args.book,
        TrackingCommand::Update(args) => Some(args.book),
    };
    let accounts: Vec<TrackerInfo> = serde_json::from_value(ctx.rpc(
        "tracking_accounts",
        json!({
            "bookId":book,"inspectStored":ctx.dry_run
        }),
    )?)?;
    match command {
        TrackingCommand::List(args) => {
            let rows=accounts.into_iter().map(|account|json!({
                "tracker":account.tracker,"connected":account.connected,"unreadable":account.unreadable,
                "issue":account.issue,"links":account.count,"scores":account.scores,
                "rereading":account.rereading,"linked":book.map(|_|account.link.is_some()),
                "automatic":account.link.map(|link|link.automatic),
            }));
            Ok(page(ctx, args.offset, rows))
        }
        TrackingCommand::Update(args) => {
            let account = accounts
                .into_iter()
                .find(|a| a.tracker == args.tracker)
                .ok_or_else(|| CliError::new("unavailable"))?;
            if account.unreadable {
                return Err(CliError::new("permission"));
            }
            if !account.connected {
                return Err(CliError::new("unavailable"));
            }
            let link = account.link.ok_or_else(|| CliError::new("not_found"))?;
            let reading = Reading {
                chapter: args.chapter,
                status: args
                    .status
                    .or_else(|| link.last.map(|last| last.status))
                    .unwrap_or(ReadingStatus::Reading),
                score: args.score,
            };
            let change = TrackingChange {
                tracker: args.tracker,
                revision: account.revision,
                action: TrackingAction::Send,
                book_id: book,
                title: None,
                enabled: None,
                reading: Some(reading),
                review_key: None,
            };
            change
                .validate()
                .map_err(|issue| CliError::engine(issue.public()))?;
            if link.last.is_some_and(|last| reading.chapter < last.chapter) {
                ctx.confirm()?;
            }
            if !ctx.dry_run {
                ctx.check()?;
                ctx.progress("tracking", 0, 1);
                let result = ctx.rpc(
                    "tracking_change",
                    json!({"change":change,"consent":ctx.consent}),
                );
                ctx.check()?;
                if !result?.is_null() {
                    return Err(CliError::new("contract"));
                }
                ctx.progress("tracking", 1, 1);
            }
            Ok(json!({
                "dryRun":ctx.dry_run,"bookId":book,"tracker":args.tracker,"sent":!ctx.dry_run
            }))
        }
    }
}
