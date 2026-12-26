use super::{book, chapter_index, invalid, page};
use crate::{CliError, CliResult, Context, files, transfer};
use clap::{Args, Subcommand};
use nextreader_engine::api;
use nextreader_engine::domain::activity::{ActivityQuery, ActivityScope};
use nextreader_engine::domain::collection_page::{
    ChapterConstraint, ChapterFilter, ChapterOrder, ChapterQuery,
};
use nextreader_engine::domain::statistics::ReadingHour;
use serde_json::{Value, json};
use std::path::PathBuf;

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
    /// Most recent visits first, optionally filtered or grouped before paging.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
        /// Match a literal phrase in the book or chapter title.
        #[arg(long)]
        search: Option<String>,
        /// Show only the most recently visited chapter for each book.
        #[arg(long)]
        group_by_novel: bool,
        /// Inclusive lower timestamp bound (Unix seconds).
        #[arg(long)]
        since: Option<f64>,
        /// Exclusive upper timestamp bound (Unix seconds).
        #[arg(long)]
        until: Option<f64>,
    },
    /// Remove a single chapter or one book from reading history. Requires --yes.
    Remove {
        #[arg(long)]
        book: u32,
        /// 1-based chapter number. Omit to clear all history for this book.
        #[arg(long)]
        chapter: Option<u32>,
    },
    /// Clear all reading history while keeping progress and bookmarks. Requires --yes.
    Clear,
}

#[derive(Args)]
pub(crate) struct StatsArgs {
    /// Override today's UTC date as days since 1970-01-01.
    #[arg(long,value_parser=clap::value_parser!(u32).range(0..=2_932_896))]
    day: Option<u32>,
    /// Include reading and listening totals by local start hour for that day.
    #[arg(long)]
    hours: bool,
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

#[derive(Args)]
pub(crate) struct NotebookOutput {
    /// Export matching entries for one local book.
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
    book: u32,
    /// Apply the same literal search as list, up to 256 characters.
    #[arg(long)]
    search: Option<String>,
    /// A new .md or .txt file. The terminal prints only a summary.
    #[arg(long)]
    output: PathBuf,
}

#[derive(Subcommand)]
pub(crate) enum AnnotationsCommand {
    /// List stored highlights without loading chapter bodies.
    List {
        #[arg(long)]
        book: Option<u32>,
        #[arg(long, requires = "book")]
        chapter: Option<u32>,
        /// Match a literal phrase in the passage or note, up to 256 characters.
        #[arg(long, requires = "book")]
        search: Option<String>,
        /// Restrict to one highlight color (0 through 5).
        #[arg(long, requires = "book", value_parser = clap::value_parser!(u32).range(0..=5))]
        color: Option<u32>,
        /// Only include highlights with a note. Private text remains opt-in.
        #[arg(long, requires = "book")]
        notes_only: bool,
        #[arg(long, default_value_t = 0)]
        offset: u32,
        /// Include private notes and highlighted passages.
        #[arg(long)]
        include_text: bool,
    },
    /// Export private notes and highlighted passages locally, across all pages.
    Export {
        #[command(flatten)]
        destination: NotebookOutput,
        /// Restrict to one 1-based chapter number.
        #[arg(long)]
        chapter: Option<u32>,
        /// Restrict to one highlight color (0 through 5).
        #[arg(long, value_parser = clap::value_parser!(u32).range(0..=5))]
        color: Option<u32>,
        /// Only include highlights with a note.
        #[arg(long)]
        notes_only: bool,
    },
}

#[derive(Subcommand)]
pub(crate) enum BookmarksCommand {
    /// List bookmarked chapters, ordered by book ID and source ordinal.
    List {
        #[arg(long)]
        book: Option<u32>,
        /// Match chapter titles in this book before paging.
        #[arg(long, requires = "book")]
        search: Option<String>,
        #[arg(long, default_value_t = 0)]
        offset: u32,
        #[arg(long)]
        descending: bool,
    },
    /// Export matching bookmarked chapter titles locally, across all pages.
    Export(NotebookOutput),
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
    let mut result = ctx.rpc("reading_statistics", json!({"today":today}))?;
    // Labels come from individual books, whereas CLI stats are aggregate only.
    if let Some(insights) = result.get_mut("insights").and_then(Value::as_object_mut) {
        insights.remove("favoriteGenres");
    }
    if args.hours {
        let rows = ctx.rpc("reading_hours", json!({"day": today}))?;
        if rows.as_array().is_none_or(|rows| rows.len() > 25) {
            return Err(super::contract());
        }
        let hours: Vec<ReadingHour> = serde_json::from_value(rows)?;
        result
            .as_object_mut()
            .ok_or_else(super::contract)?
            .insert("hours".into(), serde_json::to_value(hours)?);
    }
    Ok(result)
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
                search: None,
                group_by_novel: None,
                since: None,
                until: None,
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

pub(super) fn history(ctx: &Context, command: HistoryCommand) -> CliResult<Value> {
    match command {
        HistoryCommand::List {
            offset,
            search,
            group_by_novel,
            since,
            until,
        } => {
            if search.is_none() && !group_by_novel && since.is_none() && until.is_none() {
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
            } else {
                let query = ActivityQuery {
                    history: true,
                    offset,
                    limit: ctx.page_size,
                    scope: ActivityScope::All,
                    category_id: None,
                    search,
                    group_by_novel: group_by_novel.then_some(true),
                    since,
                    until,
                };
                page(
                    ctx,
                    offset,
                    ctx.rpc("library_activity_query", json!({ "query": query }))?,
                )
            }
        }
        HistoryCommand::Remove { book, chapter } => {
            if book == 0 {
                return Err(invalid());
            }
            let index = chapter.map(chapter_index).transpose()?;
            ctx.confirm()?;
            if ctx.dry_run {
                return Ok(json!({
                    "removed": false,
                    "dryRun": true,
                    "bookId": book,
                    "chapter": chapter,
                }));
            }
            match index {
                Some(idx) => {
                    ctx.rpc("remove_history_entry", json!({"id": book, "index": idx}))?;
                }
                None => {
                    ctx.rpc("clear_history", json!({"id": book}))?;
                }
            }
            Ok(json!({
                "removed": true,
                "dryRun": false,
                "bookId": book,
                "chapter": chapter,
            }))
        }
        HistoryCommand::Clear => {
            ctx.confirm()?;
            if ctx.dry_run {
                return Ok(json!({ "cleared": false, "dryRun": true }));
            }
            ctx.rpc("clear_history", json!({"id": null}))?;
            Ok(json!({ "cleared": true, "dryRun": false }))
        }
    }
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

fn export_notebook(
    ctx: &Context,
    args: NotebookOutput,
    chapter: Option<u32>,
    color: Option<u32>,
    notes_only: bool,
    bookmarks: bool,
) -> CliResult<Value> {
    let index = chapter.map(chapter_index).transpose()?;
    let format = match args.output.extension().and_then(|ext| ext.to_str()) {
        Some(ext) if ext.eq_ignore_ascii_case("md") => "md",
        Some(ext) if ext.eq_ignore_ascii_case("txt") => "txt",
        _ => return Err(invalid()),
    };
    transfer::output_path(&args.output, format)?;
    ctx.check()?;
    let bytes = api::export_notebook(
        ctx.db(),
        args.book,
        args.search.unwrap_or_default(),
        index,
        color,
        notes_only,
        bookmarks,
        format == "md",
    )
    .map_err(|code| match code.as_str() {
        "notebook.empty" => CliError::new("not_found"),
        "notebook.limit" => CliError::new("limit"),
        "notebook.changed" => CliError::new("conflict"),
        "notebook.invalid" => invalid(),
        "notebook.unavailable" => CliError::new("unavailable"),
        _ => CliError::engine(code),
    })?;
    ctx.check()?;
    if !ctx.dry_run {
        files::save(&args.output, &bytes)?;
    }
    Ok(json!({
        "format":format, "bytes":bytes.len(),
        "written":!ctx.dry_run, "dryRun":ctx.dry_run,
    }))
}

pub(super) fn annotations(ctx: &Context, command: AnnotationsCommand) -> CliResult<Value> {
    match command {
        AnnotationsCommand::Export {
            destination,
            chapter,
            color,
            notes_only,
        } => export_notebook(ctx, destination, chapter, color, notes_only, false),
        AnnotationsCommand::List {
            book,
            chapter,
            search,
            color,
            notes_only,
            offset,
            include_text,
        } => {
            let index = chapter.map(chapter_index).transpose()?;
            let rows = if search.is_some() || color.is_some() || notes_only {
                // A server without filtered reads must not silently return every mark.
                let book = book.ok_or_else(invalid)?;
                ctx.rpc(
                    "annotation_search_page",
                    json!({
                        "bookId": book, "index": index, "query": search.unwrap_or_default(),
                        "color": color, "notesOnly": notes_only, "includeText": include_text,
                        "offset": offset, "limit": ctx.page_size,
                    }),
                )?
            } else {
                ctx.rpc(
                    "annotation_page",
                    json!({
                        "bookId": book, "index": index, "includeText": include_text,
                        "offset": offset, "limit": ctx.page_size,
                    }),
                )?
            };
            page(ctx, offset, rows)
        }
    }
}

pub(super) fn bookmarks(ctx: &Context, command: BookmarksCommand) -> CliResult<Value> {
    match command {
        BookmarksCommand::Export(args) => export_notebook(ctx, args, None, None, false, true),
        BookmarksCommand::List {
            book,
            search,
            offset,
            descending,
        } => book::chapters(
            ctx,
            ChapterQuery {
                book_id: book,
                order: ChapterOrder::Source,
                descending,
                search,
                offset,
                limit: ctx.page_size,
                filters: vec![ChapterConstraint {
                    filter: ChapterFilter::Bookmarked,
                    include: true,
                }],
            },
        ),
    }
}
