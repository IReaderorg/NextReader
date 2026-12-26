//! Library commands use the same named operations in local and server mode.
mod book;
mod category;
mod records;
mod shelf;
mod storage;
mod update;

use crate::{CliError, CliResult, Context};
use clap::{
    Args, Subcommand,
    builder::{PossibleValuesParser, TypedValueParser},
};
use nextreader_engine::domain::{
    BookSummary,
    collection_page::{MAX_BOOK_METADATA_BYTES, MAX_HEADING_BYTES},
    shelf_query::MAX_PAGE,
};
use serde_json::{Value, json};
use std::collections::HashSet;

use book::BookCommand;
use category::CategoryCommand;
use records::{
    AnnotationsCommand, BookmarksCommand, HistoryCommand, QuotesCommand, StatsArgs, UpdatesCommand,
};
use shelf::LibraryCommand;

#[derive(Subcommand)]
pub(crate) enum CatalogCommand {
    /// Refresh linked books after reviewing the plan with --dry-run. Requires --consent.
    Update {
        /// Select the entire linked library.
        #[arg(long)]
        all: bool,
    },
    /// Search, organize, update or export the library.
    #[command(subcommand)]
    Library(LibraryCommand),
    /// Review offline chapters and remove approved downloads.
    #[command(subcommand)]
    Storage(storage::StorageCommand),
    /// Inspect a book, read chapters or update reading progress.
    #[command(subcommand)]
    Book(BookCommand),
    /// Manage collections and apply saved rules.
    #[command(subcommand)]
    Category(CategoryCommand),
    /// Inspect recently added chapters, optionally filtered by category.
    #[command(subcommand)]
    Updates(UpdatesCommand),
    /// Inspect recently visited chapters.
    #[command(subcommand)]
    History(HistoryCommand),
    /// Show reading time, goals and statistics.
    Stats(StatsArgs),
    /// Inspect saved quotations.
    #[command(subcommand)]
    Quotes(QuotesCommand),
    /// Inspect or export highlights and notes.
    #[command(subcommand)]
    Annotations(AnnotationsCommand),
    /// Inspect or export saved chapter bookmarks.
    #[command(subcommand)]
    Bookmarks(BookmarksCommand),
}

pub(crate) fn run(ctx: &Context, command: CatalogCommand) -> CliResult<Value> {
    use CatalogCommand::*;
    match &command {
        Update { all: false } => return Err(invalid()),
        Library(LibraryCommand::Stats) => (),
        Book(BookCommand::Info {
            include_metadata: true,
            ..
        })
        | Book(BookCommand::ByAuthor { .. })
        | Annotations(AnnotationsCommand::Export { .. })
        | Bookmarks(BookmarksCommand::Export(_)) => {
            if ctx.is_server() {
                return Err(CliError::new("unavailable"));
            }
            ctx.read_only()?;
        }
        _ if ctx.dry_run => ctx.read_only()?,
        _ => ctx.library()?,
    }
    match command {
        Update { .. } => update::run(ctx),
        Library(cmd) => shelf::run(ctx, cmd),
        Storage(cmd) => storage::run(ctx, cmd),
        Book(cmd) => book::run(ctx, cmd),
        Category(cmd) => category::run(ctx, cmd),
        Updates(cmd) => records::updates(ctx, cmd),
        History(cmd) => records::history(ctx, cmd),
        Stats(args) => records::stats(ctx, args),
        Quotes(cmd) => records::quotes(ctx, cmd),
        Annotations(cmd) => records::annotations(ctx, cmd),
        Bookmarks(cmd) => records::bookmarks(ctx, cmd),
    }
}

/// Keep command spelling and help together without duplicating engine enums.
fn choices<T: Copy + Send + Sync + 'static>(
    values: &'static [(&'static str, T)],
) -> impl TypedValueParser<Value = T> {
    PossibleValuesParser::new(values.iter().map(|(key, _)| *key)).try_map(move |key| {
        values
            .iter()
            .find(|(name, _)| *name == key)
            .map(|(_, value)| *value)
            .ok_or("invalid_input")
    })
}

fn invalid() -> CliError {
    CliError::new("invalid_input")
}
fn contract() -> CliError {
    CliError::new("contract")
}

fn chapter_index(chapter: u32) -> CliResult<u32> {
    chapter.checked_sub(1).ok_or_else(invalid)
}

fn distinct(ids: &[u32]) -> CliResult<()> {
    if ids.len() > MAX_PAGE {
        return Err(CliError::new("limit"));
    }
    if ids.is_empty() || ids.contains(&0) || ids.iter().collect::<HashSet<_>>().len() != ids.len() {
        return Err(invalid());
    }
    Ok(())
}

#[derive(Args)]
pub(crate) struct Selection {
    /// One to 128 distinct book IDs. Repeat or separate with commas.
    #[arg(long = "book", required = true, value_delimiter = ',')]
    ids: Vec<u32>,
}

#[derive(Args)]
pub(crate) struct FilingSelection {
    #[command(flatten)]
    selection: Selection,
    /// Require the same state reviewed by --dry-run. Never refresh implicitly.
    #[arg(long)]
    filing_revision: Option<String>,
}

impl FilingSelection {
    fn validate(&self, ctx: &Context) -> CliResult<()> {
        distinct(&self.selection.ids)?;
        if self.filing_revision.as_ref().is_some_and(|s| {
            ctx.dry_run || s.len() != 64 || !s.bytes().all(|b| matches!(b,b'0'..=b'9'|b'a'..=b'f'))
        }) {
            return Err(invalid());
        }
        Ok(())
    }

    fn review(
        &self,
        ctx: &Context,
        purpose: nextreader_engine::domain::shelf::FilingPurpose,
    ) -> CliResult<nextreader_engine::domain::shelf::FilingReview> {
        let value = ctx.rpc(
            "review_shelf_filing",
            json!({"bookIds": self.selection.ids,"purpose":purpose}),
        )?;
        serde_json::from_value(value).map_err(|_| contract())
    }
}

fn selection(ctx: &Context, ids: &[u32]) -> CliResult<Vec<BookSummary>> {
    distinct(ids)?;
    let books: Vec<BookSummary> =
        serde_json::from_value(ctx.rpc("shelf_page", json!({"ids":ids}))?)?;
    if books.len() != ids.len() || books.iter().zip(ids).any(|(book, id)| book.id != *id) {
        return Err(contract());
    }
    Ok(books)
}

fn book_summary(ctx: &Context, id: u32) -> CliResult<BookSummary> {
    // shelf_page reports a stale selection when a requested ID is gone.
    // A single, explicit lookup should return not_found.
    match selection(ctx, &[id]) {
        Ok(mut rows) => rows.pop().ok_or_else(contract),
        Err(error) if error.code == "conflict" => Err(CliError::new("not_found")),
        Err(error) => Err(error),
    }
}

fn present_book(book: &mut Value) -> CliResult<()> {
    let index = book["chapter"].as_u64().ok_or_else(contract)?;
    let title = book["title"].as_str().ok_or_else(contract)?;
    let author = book["author"].as_str().ok_or_else(contract)?;
    if title.len() + author.len() > MAX_BOOK_METADATA_BYTES {
        return Err(CliError::new("limit"));
    }
    book["index"] = json!(index);
    book["chapter"] = json!(index + 1);
    Ok(())
}

/// Keep the stable ordinal as index. Expose one-based chapter numbers on
/// every user-facing row so they can be passed directly to --chapter.
fn page(ctx: &Context, offset: u32, mut result: Value) -> CliResult<Value> {
    if result.is_array() {
        let items = result.take();
        result = json!({"items":items});
    }
    let rows = result["items"].as_array_mut().ok_or_else(contract)?;
    if rows.len() > ctx.page_size as usize {
        return Err(contract());
    }
    for item in rows.iter_mut() {
        if item.get("chapterCount").is_some() {
            present_book(item)?;
            continue;
        }
        if let Some(index) = item.get("index").and_then(Value::as_u64) {
            item["chapter"] = json!(index + 1);
        }
        if item["title"]
            .as_str()
            .is_some_and(|s| s.len() > MAX_HEADING_BYTES)
        {
            return Err(CliError::new("limit"));
        }
    }
    let count = rows.len() as u32;
    let end = offset.checked_add(count).ok_or_else(invalid)?;
    let more = result["total"]
        .as_u64()
        .map_or(count == ctx.page_size, |total| u64::from(end) < total);
    result["offset"] = json!(offset);
    result["nextOffset"] = json!(more.then_some(end));
    Ok(result)
}
