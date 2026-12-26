use super::{
    book_summary, chapter_index, choices, contract, distinct, invalid, page, present_book,
};
use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::collection_page::{
    ChapterConstraint, ChapterEntry, ChapterFilter, ChapterOrder, ChapterPage, ChapterQuery,
    MAX_HEADING_BYTES, MAX_TEXT_BYTES,
};
use nextreader_engine::domain::{
    PositionUpdate, ReaderPosition,
    annotations::{ChapterFlagChange, ReaderBookmark},
    reading_rules::ChapterImages,
    valid_position_revision,
};
use serde_json::{Value, json};
use std::path::PathBuf;

#[derive(Subcommand)]
pub(crate) enum BookCommand {
    /// Inspect a book and its saved position.
    Info {
        id: u32,
        /// Include private imported metadata and synopsis. Local mode only.
        #[arg(long)]
        include_metadata: bool,
    },
    /// List other book IDs with the same full author label and archive status. Local mode only.
    ByAuthor {
        #[arg(value_parser = clap::value_parser!(u32).range(1..))]
        id: u32,
        /// Start at this result offset. Continue with nextOffset.
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// List headings, keeping original chapter numbers after sorting.
    Chapters {
        id: u32,
        #[command(flatten)]
        view: ChapterArgs,
    },
    /// Find the next eligible chapter without opening it or changing history.
    Adjacent {
        #[arg(value_parser = clap::value_parser!(u32).range(1..))]
        id: u32,
        /// One-based chapter to start from, excluded from the results.
        #[arg(long, value_parser = clap::value_parser!(u32).range(1..=100_000))]
        chapter: u32,
        /// Search toward the start of the book.
        #[arg(long)]
        previous: bool,
        /// Skip chapters already read.
        #[arg(long)]
        unread: bool,
        /// Only consider chapters available offline.
        #[arg(long)]
        offline: bool,
        /// Skip headings that repeat the current nonempty heading.
        #[arg(long)]
        skip_repeat: bool,
    },
    /// Read stored text or inspect chapter images without changing progress.
    Read {
        id: u32,
        /// One-based chapter number.
        #[arg(long)]
        chapter: u32,
        /// UTF-8 byte offset for text or zero-based item offset for --images.
        #[arg(long, default_value_t = 0, conflicts_with = "image_sequence")]
        offset: u32,
        /// Text byte budget, from 4 to 65536. Continue at nextOffset.
        #[arg(long, default_value_t = 16384, conflicts_with_all = ["images", "image_sequence"])]
        limit: u32,
        /// List stored image positions in UTF-16 units. Continue at nextOffset.
        #[arg(long, conflicts_with = "image_sequence")]
        images: bool,
        /// Save one PNG by its exact sequence from --images, including zero.
        #[arg(long, requires_all = ["if_images", "output"])]
        image_sequence: Option<u32>,
        /// Remove plain outer whitespace from this PNG when safe. Keep the stored page intact.
        #[arg(long, requires = "image_sequence")]
        trim_borders: bool,
        /// Require the image revision returned by --images.
        #[arg(long, requires = "image_sequence")]
        if_images: Option<String>,
        /// New .png destination for --image-sequence.
        #[arg(long, short = 'o', requires = "image_sequence")]
        output: Option<PathBuf>,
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
        /// Preview one flag, returning only counts and its current revision.
        #[arg(long, conflicts_with = "revision")]
        review: bool,
        /// Apply one flag only if its revision from --review still matches.
        #[arg(long)]
        revision: Option<String>,
        /// Scope --review or --revision to one chapter's bookmark. Use on both calls.
        #[arg(long, requires = "bookmarked", conflicts_with = "read")]
        chapter_scope: bool,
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

fn valid_images_revision(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn images_page(ctx: &Context, id: u32, index: u32, offset: u32) -> CliResult<Value> {
    let images: Option<ChapterImages> = serde_json::from_value(
        ctx.rpc("terminal_chapter_images", json!({"id":id,"index":index}))?,
    )?;
    let (revision, rows) = match images {
        Some(set) if valid_images_revision(&set.revision) && !set.items.is_empty() => {
            (Some(set.revision), set.items)
        }
        Some(_) => return Err(contract()),
        None => (None, Vec::new()),
    };
    // The engine bounds the manifest. Only project numeric metadata for
    // this page. Never forward private alternative text or unknown fields.
    let total = rows.len();
    let items: Vec<_> = rows
        .into_iter()
        .skip(offset as usize)
        .take(ctx.page_size as usize)
        .map(|p| {
            json!({
                "sequence":p.sequence, "offsetUtf16":p.offset, "width":p.width,
                "height":p.height, "sizeBytes":p.bytes,
            })
        })
        .collect();
    page(
        ctx,
        offset,
        json!({
            "bookId":id,"chapter":index+1,"index":index,"revision":revision,"total":total,"items":items
        }),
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

fn reviewed_flags(
    ctx: &Context,
    id: u32,
    indices: &[u32],
    bookmark: bool,
    value: bool,
    revision: Option<&str>,
    chapter_scope: bool,
) -> CliResult<Value> {
    if id == 0 || revision.is_some_and(|s| !valid_position_revision(s)) {
        return Err(invalid());
    }
    let apply = revision.filter(|_| !ctx.dry_run);
    if apply.is_some() && bookmark && !value {
        ctx.confirm()?;
    }
    let mut params = json!({"bookId":id,"indices":indices,"bookmark":bookmark,"value":value});
    let scoped = if chapter_scope {
        let &[index] = indices else {
            return Err(invalid());
        };
        if !bookmark || index >= 100_000 {
            return Err(invalid());
        }
        let current = reader_bookmark(
            ctx.rpc("review_reader_bookmark", json!({"bookId":id,"index":index}))?,
            index,
        )?;
        if revision.is_some_and(|expected| expected != current.revision.as_str()) {
            return Err(CliError::new("conflict"));
        }
        let pending = current.row.bookmarked != value;
        if apply.is_none() {
            return Ok(json!({
                "revision":current.revision,"selected":1,"pending":u32::from(pending),
            }));
        }
        Some((index, pending))
    } else {
        None
    };
    if let Some(expected) = apply {
        // Never fall back to batch_chapters on hosts without checked writes.
        let result: ChapterFlagChange = if let Some((index, pending)) = scoped {
            let saved = reader_bookmark(
                ctx.rpc(
                    "change_reader_bookmark",
                    json!({"bookId":id,"index":index,"value":value,"revision":expected}),
                )?,
                index,
            )?;
            if saved.row.bookmarked != value {
                return Err(contract());
            }
            ChapterFlagChange {
                changed: if pending { vec![index] } else { Vec::new() },
                revision: saved.revision,
            }
        } else {
            params["revision"] = json!(expected);
            serde_json::from_value(ctx.rpc("change_chapter_flags", params)?)?
        };
        if !valid_position_revision(&result.revision)
            || result.changed.len() > indices.len()
            || result.changed.windows(2).any(|p| p[0] >= p[1])
            || result.changed.iter().any(|i| !indices.contains(i))
        {
            return Err(contract());
        }
        let chapters: Vec<_> = result.changed.into_iter().map(|i| i + 1).collect();
        return Ok(json!({
            "revision":result.revision,"selected":indices.len(),
            "applied":chapters.len(),"chapters":chapters,
        }));
    }
    let review = ctx.rpc("terminal_chapter_flag_review", params)?;
    let current = review["revision"]
        .as_str()
        .filter(|s| valid_position_revision(s))
        .ok_or_else(contract)?;
    let pending = review["pending"].as_u64().ok_or_else(contract)?;
    if review["selected"].as_u64() != Some(indices.len() as u64) || pending > indices.len() as u64 {
        return Err(contract());
    }
    if revision.is_some_and(|expected| expected != current) {
        return Err(CliError::new("conflict"));
    }
    Ok(json!({"revision":current,"selected":indices.len(),"pending":pending}))
}

fn reader_bookmark(response: Value, index: u32) -> CliResult<ReaderBookmark> {
    let bookmark: ReaderBookmark = serde_json::from_value(response).map_err(|_| contract())?;
    if index >= bookmark.total || !valid_position_revision(&bookmark.revision) {
        return Err(contract());
    }
    if !bookmark.row.available {
        return Err(CliError::new("unavailable"));
    }
    Ok(bookmark)
}

pub(super) fn run(ctx: &Context, command: BookCommand) -> CliResult<Value> {
    use BookCommand::*;
    match command {
        Info {
            id,
            include_metadata,
        } => {
            let mut item = serde_json::to_value(book_summary(ctx, id)?)?;
            present_book(&mut item)?;
            if include_metadata {
                let details = nextreader_engine::api::imported_book_details(ctx.db(), id)
                    .map_err(CliError::engine)?;
                ctx.check()?;
                item["importedDetails"] = details.map_or(Value::Null, |details| {
                    json!({
                        "synopsis": details.synopsis,
                        "genres": details.genres,
                        "publisher": details.publisher,
                        "language": details.language,
                        "series": details.series,
                    })
                });
            }
            Ok(item)
        }
        ByAuthor { id, offset } => {
            if ctx.is_server() {
                return Err(CliError::new("unavailable"));
            }
            let anchor = book_summary(ctx, id)?;
            // Only IDs are displayed, so request the smallest metadata page.
            let matches = nextreader_engine::api::shelf_by_author(
                ctx.db(),
                id,
                anchor.author,
                anchor.archived,
                1,
            )
            .map_err(CliError::engine)?;
            ctx.check()?;
            Ok(crate::output::page(
                ctx,
                &matches.ids,
                offset,
                |id| json!({"id":id}),
            ))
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
        Adjacent {
            id,
            chapter,
            previous,
            unread,
            offline,
            skip_repeat,
        } => {
            let anchor = chapter_index(chapter)?;
            let result: Option<ChapterEntry> = serde_json::from_value(ctx.rpc(
                "adjacent_chapter",
                json!({
                    "bookId":id, "anchor":anchor, "forward":!previous,
                    "unreadOnly":unread, "offlineOnly":offline, "skipRepeat":skip_repeat,
                }),
            )?)
            .map_err(|_| contract())?;
            let Some(entry) = result else {
                return Ok(Value::Null);
            };
            if entry.book_id != id
                || entry.index >= 100_000
                || (previous && entry.index >= anchor)
                || (!previous && entry.index <= anchor)
                || (unread && entry.was_read)
                || (offline && !entry.available)
            {
                return Err(contract());
            }
            if entry.title.len() > MAX_HEADING_BYTES {
                return Err(CliError::new("limit"));
            }
            Ok(json!({
                "chapter":entry.index + 1, "index":entry.index,
                "wasRead":entry.was_read, "available":entry.available,
                "bookmarked":entry.bookmarked,
            }))
        }
        Read {
            id,
            chapter,
            offset,
            limit,
            images,
            image_sequence,
            trim_borders,
            if_images,
            output,
        } => {
            if id == 0 || !(4..=MAX_TEXT_BYTES).contains(&limit) {
                return Err(invalid());
            }
            let index = chapter_index(chapter)?;
            if images {
                return images_page(ctx, id, index, offset);
            }
            if let Some(sequence) = image_sequence {
                let revision = if_images
                    .as_deref()
                    .filter(|s| valid_images_revision(s))
                    .ok_or_else(invalid)?;
                return crate::transfer::chapter_image(
                    ctx,
                    id,
                    index,
                    sequence,
                    revision,
                    output.as_deref().ok_or_else(invalid)?,
                    trim_borders,
                );
            }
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
            review,
            revision,
            chapter_scope,
        } => {
            distinct(&chapters)?;
            if read.is_none() && bookmarked.is_none() {
                return Err(invalid());
            }
            let indices: Vec<_> = chapters.iter().map(|n| n - 1).collect();
            if review || revision.is_some() {
                let (bookmark, value) = match (read, bookmarked) {
                    (Some(v), None) => (false, v),
                    (None, Some(v)) => (true, v),
                    _ => return Err(invalid()),
                };
                return reviewed_flags(
                    ctx,
                    id,
                    &indices,
                    bookmark,
                    value,
                    revision.as_deref(),
                    chapter_scope,
                );
            }
            if chapter_scope {
                return Err(invalid());
            }
            if bookmarked == Some(false) {
                ctx.confirm()?;
            }
            let book = book_summary(ctx, id)?;
            if chapters.iter().any(|n| *n > book.chapter_count) {
                return Err(invalid());
            }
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
