use super::{Selection, choices, distinct, invalid, page, selection};
use crate::{CliResult, Context};
use clap::{Args, Subcommand};
use nextreader_engine::domain::shelf_query::{
    ShelfConstraint, ShelfFilter, ShelfOrder, ShelfQuery,
};
use serde_json::{Value, json};
use std::path::PathBuf;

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
    Export {
        #[arg(long, short = 'o', default_value = "backup.nrb")]
        output: PathBuf,
    },
    /// Show library counts without opening a writer.
    Stats,
    /// Mark every chapter of selected books as read.
    MarkRead(Selection),
    /// Mark every chapter of selected books as unread.
    MarkUnread(Selection),
    /// Clear favorites and memberships for selected books. Requires --yes.
    Unfile(Selection),
}

const SORT: &[(&str, ShelfOrder)] = &[
    ("title", ShelfOrder::Title),
    ("author", ShelfOrder::Author),
    ("last-read", ShelfOrder::LastRead),
    ("date-added", ShelfOrder::DateAdded),
    ("unread", ShelfOrder::Unread),
    ("total", ShelfOrder::Total),
    ("progress", ShelfOrder::Progress),
];
const FILTERS: &[(&str, ShelfFilter)] = &[
    ("unread", ShelfFilter::Unread),
    ("finished", ShelfFilter::Finished),
    ("downloaded", ShelfFilter::Downloaded),
    ("in-progress", ShelfFilter::InProgress),
    ("favorites", ShelfFilter::Favorites),
    ("started", ShelfFilter::Started),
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

fn change(ctx: &Context, selected: Selection, read: Option<bool>) -> CliResult<Value> {
    let ids = selected.ids;
    distinct(&ids)?;
    if read.is_none() {
        ctx.confirm()?;
    }
    let mut result = json!({"bookIds":ids,"dryRun":ctx.dry_run});
    if let Some(value) = read {
        result["read"] = json!(value);
    }
    if ctx.dry_run {
        selection(ctx, &ids)?;
    } else if let Some(value) = read {
        // The undo token belongs to the engine. Only report whether anything changed.
        let token = ctx.rpc("mark_shelf_read", json!({"bookIds":ids,"read":value}))?;
        result["changed"] = json!(!token.is_null());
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
        Export { output } => {
            crate::transfer::backup(ctx, crate::transfer::BackupCommand::Create { output })
        }
        Stats => Ok(serde_json::to_value(ctx.counts()?)?),
        MarkRead(selected) => change(ctx, selected, Some(true)),
        MarkUnread(selected) => change(ctx, selected, Some(false)),
        Unfile(selected) => change(ctx, selected, None),
    }
}
