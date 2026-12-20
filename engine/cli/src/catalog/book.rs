use super::{book_summary, chapter_index, choices, distinct, invalid, page, present_book};
use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::collection_page::{
    ChapterConstraint, ChapterFilter, ChapterOrder, ChapterPage, ChapterQuery, MAX_TEXT_BYTES,
};
use nextreader_engine::domain::{PositionUpdate, ReaderPosition, valid_position_revision};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum BookCommand {
    /// Inspect a book and its saved position.
    Info { id: u32 },
    /// List headings, keeping original chapter numbers after sorting.
    Chapters {
        id: u32,
        #[command(flatten)]
        view: ChapterArgs,
    },
    /// Read stored text without changing progress. Continue at nextOffset.
    Read {
        id: u32,
        /// One-based chapter number.
        #[arg(long)]
        chapter: u32,
        /// UTF-8 byte offset on a character boundary.
        #[arg(long, default_value_t = 0)]
        offset: u32,
        /// Byte budget, from 4 to 65536.
        #[arg(long, default_value_t = 16384)]
        limit: u32,
    },
    /// Inspect progress or save a chapter and a fraction from 0 to 1.
    Progress {
        id: u32,
        #[arg(long, requires = "progress")]
        chapter: Option<u32>,
        #[arg(long, requires = "chapter")]
        progress: Option<f64>,
        /// Save only if this revision from book progress still matches.
        #[arg(long, requires = "progress")]
        if_position: Option<String>,
    },
    /// Set chapter flags atomically. Removing bookmarks requires --yes.
    Flags {
        id: u32,
        /// One-based numbers. Repeat or separate with commas.
        #[arg(long = "chapter", value_delimiter = ',', required = true)]
        chapters: Vec<u32>,
        #[arg(long)]
        read: Option<bool>,
        #[arg(long)]
        bookmarked: Option<bool>,
    },
    /// Permanently remove a book and its chapter data. Requires --yes.
    Remove { id: u32 },
}

const SORT: &[(&str, ChapterOrder)] = &[
    ("source", ChapterOrder::Source),
    ("title", ChapterOrder::Title),
    ("bookmarked", ChapterOrder::Bookmarked),
    ("read", ChapterOrder::Read),
];
const FILTERS: &[(&str, ChapterFilter)] = &[
    ("unread", ChapterFilter::Unread),
    ("downloaded", ChapterFilter::Downloaded),
    ("bookmarked", ChapterFilter::Bookmarked),
    ("read", ChapterFilter::Read),
    ("duplicate", ChapterFilter::Duplicate),
    ("locked", ChapterFilter::Locked),
];

#[derive(Args)]
pub(crate) struct ChapterArgs {
    #[arg(long, default_value_t = 0)]
    offset: u32,
    #[arg(long)]
    search: Option<String>,
    #[arg(long,value_parser=choices(SORT),default_value="source")]
    sort: ChapterOrder,
    #[arg(long)]
    descending: bool,
    #[arg(long,value_parser=choices(FILTERS),value_delimiter=',')]
    include: Vec<ChapterFilter>,
    #[arg(long,value_parser=choices(FILTERS),value_delimiter=',')]
    exclude: Vec<ChapterFilter>,
}

pub(super) fn chapters(ctx: &Context, query: ChapterQuery) -> CliResult<Value> {
    page(
        ctx,
        query.offset,
        ctx.rpc("chapter_page", json!({"query":query}))?,
    )
}

fn progress(
    ctx: &Context,
    id: u32,
    chapter: Option<u32>,
    progress: Option<f64>,
    if_position: Option<String>,
) -> CliResult<Value> {
    let position = || -> CliResult<ReaderPosition> {
        Ok(serde_json::from_value(
            ctx.rpc("reader_position", json!({"id":id}))?,
        )?)
    };
    let (chapter, fraction) = match (chapter, progress) {
        (None, None) => {
            let saved = position()?;
            return Ok(json!({
                "id":id,"chapterCount":saved.chapter_count,"chapter":saved.chapter+1,"index":saved.chapter,
                "progress":saved.progress,"lastRead":saved.last_read,"revision":saved.revision,
            }));
        }
        (Some(n), Some(fraction)) if (0.0..=1.0).contains(&fraction) => (n, fraction),
        _ => return Err(invalid()),
    };
    let index = chapter_index(chapter)?;
    if let Some(expected) = if_position {
        if !valid_position_revision(&expected) {
            return Err(invalid());
        }
        if !ctx.dry_run {
            // Check the revision and the target together. A separate chapter
            // lookup could report an invalid target from a different revision.
            let update: PositionUpdate = serde_json::from_value(ctx.rpc(
                "set_position_checked",
                json!({"id":id,"index":index,"progress":fraction,"expectedRevision":expected}),
            )?)?;
            if !update.saved {
                return Err(CliError::new("conflict"));
            }
            let saved = update.current;
            return Ok(json!({
                "id":id,"chapter":saved.chapter+1,"index":saved.chapter,"progress":saved.progress,
                "chapterCount":saved.chapter_count,"revision":saved.revision,"dryRun":false,
            }));
        }
        if position()?.revision != expected {
            return Err(CliError::new("conflict"));
        }
    }
    let query = ChapterQuery {
        book_id: Some(id),
        order: ChapterOrder::Source,
        descending: false,
        filters: Vec::new(),
        search: None,
        offset: index,
        limit: 1,
    };
    let row: ChapterPage =
        serde_json::from_value(ctx.rpc("chapter_page", json!({"query":query}))?)?;
    if chapter > row.total {
        return Err(invalid());
    }
    if !row
        .items
        .first()
        .is_some_and(|entry| entry.index == index && entry.available)
    {
        return Err(CliError::new("unavailable"));
    }
    if !ctx.dry_run {
        ctx.rpc(
            "set_position",
            json!({"id":id,"index":index,"progress":fraction}),
        )?;
    }
    Ok(
        json!({"id":id,"chapter":chapter,"index":index,"progress":fraction,
        "chapterCount":row.total,"dryRun":ctx.dry_run}),
    )
}

pub(super) fn run(ctx: &Context, command: BookCommand) -> CliResult<Value> {
    use BookCommand::*;
    match command {
        Info { id } => {
            let mut item = serde_json::to_value(book_summary(ctx, id)?)?;
            present_book(&mut item)?;
            Ok(item)
        }
        Chapters { id, view } => {
            let filters = view
                .include
                .into_iter()
                .map(|filter| ChapterConstraint {
                    filter,
                    include: true,
                })
                .chain(view.exclude.into_iter().map(|filter| ChapterConstraint {
                    filter,
                    include: false,
                }))
                .collect();
            chapters(
                ctx,
                ChapterQuery {
                    book_id: Some(id),
                    filters,
                    search: view.search,
                    order: view.sort,
                    descending: view.descending,
                    offset: view.offset,
                    limit: ctx.page_size,
                },
            )
        }
        Read {
            id,
            chapter,
            offset,
            limit,
        } => {
            if !(4..=MAX_TEXT_BYTES).contains(&limit) {
                return Err(invalid());
            }
            let index = chapter_index(chapter)?;
            let mut result = ctx.rpc(
                "chapter_text",
                json!({
                    "bookId":id,"index":index,"offset":offset,"limit":limit,
                }),
            )?;
            result["chapter"] = json!(chapter);
            Ok(result)
        }
        Progress {
            id,
            chapter,
            progress: fraction,
            if_position,
        } => progress(ctx, id, chapter, fraction, if_position),
        Flags {
            id,
            chapters,
            read,
            bookmarked,
        } => {
            distinct(&chapters)?;
            if read.is_none() && bookmarked.is_none() {
                return Err(invalid());
            }
            if bookmarked == Some(false) {
                ctx.confirm()?;
            }
            let book = book_summary(ctx, id)?;
            if chapters.iter().any(|n| *n > book.chapter_count) {
                return Err(invalid());
            }
            let indices: Vec<_> = chapters.iter().map(|n| n - 1).collect();
            if !ctx.dry_run {
                ctx.rpc(
                    "batch_chapters",
                    json!({
                        "bookId":id,"indices":indices,"read":read,"bookmarked":bookmarked,
                    }),
                )?;
            }
            Ok(json!({"bookId":id,"chapters":chapters,"read":read,
                "bookmarked":bookmarked,"dryRun":ctx.dry_run}))
        }
        Remove { id } => {
            ctx.confirm()?;
            let saved = book_summary(ctx, id)?;
            if !ctx.dry_run {
                ctx.rpc("remove_book", json!({"id":id}))?;
            }
            Ok(json!({"id":id,"chapterCount":saved.chapter_count,"dryRun":ctx.dry_run}))
        }
    }
}
