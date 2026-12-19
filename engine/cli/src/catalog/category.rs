use super::{Selection, book_summary, distinct, invalid, page, selection};
use crate::{CliResult, Context};
use clap::Subcommand;
use nextreader_engine::domain::shelf_query::{ShelfOrder, ShelfQuery};
use serde_json::{Value, json};

#[derive(Subcommand)]
pub(crate) enum CategoryCommand {
    /// List named categories. With --book, checked indicates membership.
    List {
        #[arg(long)]
        book: Option<u32>,
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Create a category and optionally file one book in the same transaction.
    Create {
        name: String,
        #[arg(long)]
        book: Option<u32>,
    },
    /// File selected books together. --remove reverses membership with --yes.
    Assign {
        id: u32,
        #[command(flatten)]
        books: Selection,
        #[arg(long)]
        remove: bool,
    },
    /// Inspect or evaluate automatic filing rules.
    #[command(subcommand)]
    Rules(RulesCommand),
}

#[derive(Subcommand)]
pub(crate) enum RulesCommand {
    /// Show saved rules in their evaluation order.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Add new memberships. Use --dry-run to count matches without writing.
    Apply,
}

pub(super) fn run(ctx: &Context, command: CategoryCommand) -> CliResult<Value> {
    use CategoryCommand::*;
    match command {
        List { book, offset } => page(
            ctx,
            offset,
            ctx.rpc(
                "category_page",
                json!({
                    "bookId":book,"offset":offset,"limit":ctx.page_size,
                }),
            )?,
        ),
        Create { name, book } => {
            let name = name.trim();
            if name.is_empty() || name.chars().count() > 80 || book == Some(0) {
                return Err(invalid());
            }
            if ctx.dry_run {
                if let Some(id) = book {
                    book_summary(ctx, id)?;
                }
                return Ok(json!({"dryRun":true,"bookId":book}));
            }
            let id = ctx.rpc("create_category", json!({"name":name,"bookId":book}))?;
            Ok(json!({"id":id,"bookId":book,"dryRun":false}))
        }
        Assign { id, books, remove } => {
            if id == 0 {
                return Err(invalid());
            }
            distinct(&books.ids)?;
            if remove {
                ctx.confirm()?;
            }
            if ctx.dry_run {
                selection(ctx, &books.ids)?;
                // Validate the requested category, without requesting a full
                // list of all memberships for all selected books.
                let query = ShelfQuery {
                    category: i64::from(id),
                    order: ShelfOrder::DateAdded,
                    ascending: true,
                    filters: Vec::new(),
                    search: None,
                    show_all: true,
                    show_smart: false,
                    hide_categorized: false,
                    limit: 1,
                };
                ctx.rpc("shelf_window", json!({"query":query,"offset":0}))?;
            } else {
                let (added, removed) = if remove {
                    (vec![], vec![id])
                } else {
                    (vec![id], vec![])
                };
                ctx.rpc(
                    "change_shelf_categories",
                    json!({
                        "bookIds":books.ids,"added":added,"removed":removed,
                    }),
                )?;
            }
            Ok(json!({"categoryId":id,"bookIds":books.ids,"remove":remove,"dryRun":ctx.dry_run}))
        }
        Rules(RulesCommand::List { offset }) => page(
            ctx,
            offset,
            ctx.rpc(
                "category_rule_page",
                json!({
                    "offset":offset,"limit":ctx.page_size,
                }),
            )?,
        ),
        Rules(RulesCommand::Apply) => {
            let method = if ctx.dry_run {
                "preview_category_rules"
            } else {
                "apply_category_rules"
            };
            let mut result = ctx.rpc(method, json!({}))?;
            result["dryRun"] = json!(ctx.dry_run);
            Ok(result)
        }
    }
}
