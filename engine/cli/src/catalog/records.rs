use super::{book, chapter_index, invalid, page};
use crate::{CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::activity::{ActivityQuery, ActivityScope};
use nextreader_engine::domain::collection_page::{
    ChapterConstraint, ChapterFilter, ChapterOrder, ChapterQuery,
};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum UpdatesCommand {
    /// Most recently added chapters first, optionally filtered before paging.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
        /// Restrict to books in one category ID.
        #[arg(long, conflicts_with = "uncategorized")]
        category: Option<u32>,
        /// Restrict to books without any category.
        #[arg(long)]
        uncategorized: bool,
    },
    /// Clear the Updates feed while keeping books, chapters and Date Fetched. Requires --yes.
    Clear,
}

#[derive(Subcommand)]
pub(crate) enum HistoryCommand {
    /// Most recent visits first.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
}

#[derive(Args)]
pub(crate) struct StatsArgs {
    /// Override today's UTC date as days since 1970-01-01.
    #[arg(long,value_parser=clap::value_parser!(u32).range(0..=2_932_896))]
    day: Option<u32>,
}

#[derive(Subcommand)]
pub(crate) enum QuotesCommand {
    /// List saved quote metadata. Attribution and private text are opt-in.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
        /// Match a literal phrase in the quote, book title or author.
        #[arg(long)]
        search: Option<String>,
        #[arg(long)]
        include_text: bool,
    },
}

#[derive(Subcommand)]
pub(crate) enum AnnotationsCommand {
    /// List stored highlights without loading chapter bodies.
    List {
        #[arg(long)]
        book: Option<u32>,
        #[arg(long, requires = "book")]
        chapter: Option<u32>,
        #[arg(long, default_value_t = 0)]
        offset: u32,
        /// Include private notes and highlighted passages.
        #[arg(long)]
        include_text: bool,
    },
}

#[derive(Subcommand)]
pub(crate) enum BookmarksCommand {
    /// List bookmarked chapters, ordered by book ID and source ordinal.
    List {
        #[arg(long)]
        book: Option<u32>,
        #[arg(long, default_value_t = 0)]
        offset: u32,
        #[arg(long)]
        descending: bool,
    },
}

pub(super) fn stats(ctx: &Context, args: StatsArgs) -> CliResult<Value> {
    let today = match args.day {
        Some(day) => day,
        None => {
            let elapsed = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_err(|_| invalid())?;
            u32::try_from(elapsed.as_secs() / 86_400).map_err(|_| invalid())?
        }
    };
    ctx.rpc("reading_statistics", json!({"today":today}))
}

pub(super) fn updates(ctx: &Context, command: UpdatesCommand) -> CliResult<Value> {
    match command {
        UpdatesCommand::List {
            offset,
            category,
            uncategorized,
        } => {
            if category == Some(0) {
                return Err(invalid());
            }
            let scope = match (category, uncategorized) {
                (Some(_), _) => ActivityScope::Category,
                (None, true) => ActivityScope::Uncategorized,
                (None, false) => ActivityScope::All,
            };
            let query = ActivityQuery {
                history: false,
                offset,
                limit: ctx.page_size,
                scope,
                category_id: category,
            };
            page(
                ctx,
                offset,
                ctx.rpc("library_activity_query", json!({ "query": query }))?,
            )
        }
        UpdatesCommand::Clear => {
            ctx.confirm()?;
            if ctx.dry_run {
                return Ok(json!({ "cleared": false, "dryRun": true }));
            }
            ctx.rpc("clear_updates", json!({}))?;
            Ok(json!({ "cleared": true, "dryRun": false }))
        }
    }
}

pub(super) fn history(
    ctx: &Context,
    HistoryCommand::List { offset }: HistoryCommand,
) -> CliResult<Value> {
    page(
        ctx,
        offset,
        ctx.rpc(
            "library_activity",
            json!({
                "history":true,"offset":offset,"limit":ctx.page_size,
            }),
        )?,
    )
}

pub(super) fn quotes(
    ctx: &Context,
    QuotesCommand::List {
        offset,
        search,
        include_text,
    }: QuotesCommand,
) -> CliResult<Value> {
    page(
        ctx,
        offset,
        ctx.rpc(
            "quote_page",
            json!({
                "query":search,"includeText":include_text,"offset":offset,"limit":ctx.page_size,
            }),
        )?,
    )
}

pub(super) fn annotations(
    ctx: &Context,
    AnnotationsCommand::List {
        book,
        chapter,
        offset,
        include_text,
    }: AnnotationsCommand,
) -> CliResult<Value> {
    let index = chapter.map(chapter_index).transpose()?;
    page(ctx,offset,ctx.rpc("annotation_page",json!({
        "bookId":book,"index":index,"includeText":include_text,"offset":offset,"limit":ctx.page_size,
    }))?)
}

pub(super) fn bookmarks(
    ctx: &Context,
    BookmarksCommand::List {
        book,
        offset,
        descending,
    }: BookmarksCommand,
) -> CliResult<Value> {
    book::chapters(
        ctx,
        ChapterQuery {
            book_id: book,
            order: ChapterOrder::Source,
            descending,
            search: None,
            offset,
            limit: ctx.page_size,
            filters: vec![ChapterConstraint {
                filter: ChapterFilter::Bookmarked,
                include: true,
            }],
        },
    )
}
