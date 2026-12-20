use super::{FilingSelection, Selection, choices, distinct, invalid, page, selection};
use crate::{CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::shelf_query::{
    ShelfConstraint, ShelfFilter, ShelfOrder, ShelfQuery,
};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum LibraryCommand {
    /// Refresh every linked book. Preview with --dry-run or authorize with --consent.
    Update,
    /// Page through the shelf. Filter by category or smart category ID.
    List {
        /// Use 0 for all books or -1 through -6 for smart categories.
        #[arg(long, default_value_t = 0, allow_negative_numbers = true)]
        category: i64,
        #[command(flatten)]
        view: ShelfArgs,
    },
    /// Search all book titles and authors by literal, case-insensitive text.
    Search {
        query: String,
        #[command(flatten)]
        view: ShelfArgs,
    },
    /// Save a portable library snapshot to a new file.
    Export(crate::transfer::BackupCreate),
    /// Show library counts without opening a writer.
    Stats,
    /// Mark every chapter of selected books as read.
    MarkRead(Selection),
    /// Mark every chapter of selected books as unread.
    MarkUnread(Selection),
    /// Clear favorites and memberships for selected books. Requires --yes.
    Unfile(FilingSelection),
}

const SORT: &[(&str, ShelfOrder)] = &[
    ("title", ShelfOrder::Title),
    ("author", ShelfOrder::Author),
    ("last-read", ShelfOrder::LastRead),
    ("date-added", ShelfOrder::DateAdded),
    ("unread", ShelfOrder::Unread),
    ("total", ShelfOrder::Total),
    ("progress", ShelfOrder::Progress),
    ("source", ShelfOrder::Source),
    ("date-fetched", ShelfOrder::DateFetched),
    ("last-updated", ShelfOrder::LastUpdated),
];
const FILTERS: &[(&str, ShelfFilter)] = &[
    ("unread", ShelfFilter::Unread),
    ("finished", ShelfFilter::Finished),
    ("downloaded", ShelfFilter::Downloaded),
    ("in-progress", ShelfFilter::InProgress),
    ("favorites", ShelfFilter::Favorites),
    ("started", ShelfFilter::Started),
    ("completed", ShelfFilter::Completed),
];

#[derive(Args)]
pub(crate) struct ShelfArgs {
    /// Number of matching books to skip.
    #[arg(long, default_value_t = 0)]
    offset: u32,
    #[arg(long,value_parser=choices(SORT),default_value="title")]
    sort: ShelfOrder,
    #[arg(long)]
    descending: bool,
    #[arg(long,value_parser=choices(FILTERS),value_delimiter=',')]
    include: Vec<ShelfFilter>,
    #[arg(long,value_parser=choices(FILTERS),value_delimiter=',')]
    exclude: Vec<ShelfFilter>,
}

fn list(ctx: &Context, view: ShelfArgs, category: i64, search: Option<String>) -> CliResult<Value> {
    if search.as_deref().is_some_and(|s| s.trim().is_empty()) {
        return Err(invalid());
    }
    let filters = view
        .include
        .into_iter()
        .map(|filter| ShelfConstraint {
            filter,
            include: true,
        })
        .chain(view.exclude.into_iter().map(|filter| ShelfConstraint {
            filter,
            include: false,
        }))
        .collect();
    let query = ShelfQuery {
        order: view.sort,
        ascending: !view.descending,
        filters,
        category,
        search,
        show_all: true,
        show_smart: true,
        hide_categorized: false,
        limit: ctx.page_size,
    };
    page(
        ctx,
        view.offset,
        ctx.rpc("shelf_window", json!({"query":query,"offset":view.offset}))?,
    )
}

fn mark(ctx: &Context, selected: Selection, read: bool) -> CliResult<Value> {
    let ids = selected.ids;
    distinct(&ids)?;
    let mut result = json!({"bookIds":ids,"dryRun":ctx.dry_run,"read":read});
    if ctx.dry_run {
        selection(ctx, &ids)?;
    } else {
        // The undo token belongs to the engine. Only report whether anything changed.
        let token = ctx.rpc("mark_shelf_read", json!({"bookIds":ids,"read":read}))?;
        result["changed"] = json!(!token.is_null());
    }
    Ok(result)
}

fn unfile(ctx: &Context, selected: FilingSelection) -> CliResult<Value> {
    selected.validate(ctx)?;
    ctx.confirm()?;
    let ids = &selected.selection.ids;
    let mut result = json!({"bookIds":ids,"dryRun":ctx.dry_run});
    if ctx.dry_run {
        let reviewed =
            selected.review(ctx, nextreader_engine::domain::shelf::FilingPurpose::Unfile)?;
        result["filingRevision"] = json!(reviewed.revision);
    } else if let Some(revision) = selected.filing_revision {
        ctx.rpc(
            "unfile_shelf_checked",
            json!({"bookIds":ids,"revision":revision}),
        )?;
    } else {
        ctx.rpc("unfile_shelf", json!({"bookIds":ids}))?;
    }
    Ok(result)
}

pub(super) fn run(ctx: &Context, command: LibraryCommand) -> CliResult<Value> {
    use LibraryCommand::*;
    match command {
        Update => super::update::run(ctx),
        List { category, view } => list(ctx, view, category, None),
        Search { query, view } => list(ctx, view, 0, Some(query)),
        Export(args) => crate::transfer::backup(ctx, crate::transfer::BackupCommand::Create(args)),
        Stats => Ok(serde_json::to_value(ctx.counts()?)?),
        MarkRead(selected) => mark(ctx, selected, true),
        MarkUnread(selected) => mark(ctx, selected, false),
        Unfile(selected) => unfile(ctx, selected),
    }
}
