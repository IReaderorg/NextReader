use super::{FilingSelection, book_summary, invalid, page};
use crate::{CliResult, Context};
use clap::Subcommand;
use nextreader_engine::domain::shelf::FilingPurpose;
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
        books: FilingSelection,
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
    /// Inspect assignment counts and return a revision for a guarded apply.
    Review,
    /// Add new memberships. Use --dry-run to count matches without writing.
    Apply {
        /// Only add the exact assignments returned by rules review.
        #[arg(long)]
        preview_id: Option<String>,
    },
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
            books.validate(ctx)?;
            if remove {
                ctx.confirm()?;
            }
            let ids = &books.selection.ids;
            let mut result =
                json!({"categoryId":id,"bookIds":ids,"remove":remove,"dryRun":ctx.dry_run});
            if ctx.dry_run {
                let reviewed = books.review(ctx, FilingPurpose::Change)?;
                if !reviewed.categories.iter().any(|entry| entry.id == id) {
                    return Err(invalid());
                }
                result["filingRevision"] = json!(reviewed.revision);
            } else {
                let (added, removed) = if remove {
                    (vec![], vec![id])
                } else {
                    (vec![id], vec![])
                };
                let mut params = json!({"bookIds":ids,"added":added,"removed":removed});
                if let Some(revision) = books.filing_revision {
                    params["revision"] = json!(revision);
                    ctx.rpc("change_shelf_categories_checked", params)?;
                } else {
                    ctx.rpc("change_shelf_categories", params)?;
                }
            }
            Ok(result)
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
        Rules(RulesCommand::Review) => ctx.rpc("terminal_category_review", json!({})),
        Rules(RulesCommand::Apply {
            preview_id: Some(id),
        }) => {
            if id.len() != 64
                || !id
                    .bytes()
                    .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
            {
                return Err(invalid());
            }
            if ctx.dry_run {
                let mut plan = ctx.rpc("terminal_category_review", json!({}))?;
                plan["matchesPreview"] = json!(plan["previewId"].as_str() == Some(id.as_str()));
                plan["dryRun"] = json!(true);
                return Ok(plan);
            }
            let mut result = ctx.rpc("apply_category_rules_reviewed", json!({"previewId":id}))?;
            result["dryRun"] = json!(false);
            Ok(result)
        }
        Rules(RulesCommand::Apply { preview_id: None }) => {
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
