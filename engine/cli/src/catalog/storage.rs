//! Terminal commands select a scope. Eligibility, stale checks and the
//! transactional write are owned by the shared downloads engine.
use super::{Args, CliError, CliResult, Context, Subcommand, Value, contract, invalid, json};
use nextreader_engine::domain::storage::{StoragePage, StoragePreview};

#[derive(Subcommand)]
pub(crate) enum StorageCommand {
    /// Summarize offline chapters and list one bounded page.
    List {
        /// Resume with nextCursor from the preceding response.
        #[arg(long)]
        cursor: Option<String>,
    },
    /// Review the selected downloads and get a preview ID.
    Preview(Scope),
    /// Confirm the same scope with --preview-id and --yes, or preview with --dry-run.
    Cleanup {
        #[command(flatten)]
        scope: Scope,
        #[arg(long)]
        preview_id: Option<String>,
    },
}

#[derive(Args)]
pub(crate) struct Scope {
    /// Limit cleanup to one linked book.
    #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
    book: Option<u32>,
    /// Include unread downloads of this book.
    #[arg(long, requires = "book")]
    all: bool,
}

impl Scope {
    fn params(&self) -> Value {
        json!({"bookId":self.book,"onlyReadChapters":!self.all})
    }

    fn preview(&self, ctx: &Context, expected: Option<String>) -> CliResult<Value> {
        let preview: StoragePreview =
            serde_json::from_value(ctx.rpc("storage_preview", self.params())?)?;
        if expected.is_some_and(|id| id != preview.preview_id) {
            return Err(CliError::new("conflict"));
        }
        let mut result = self.params();
        result["dryRun"] = json!(ctx.dry_run);
        result["bookTitle"] = json!(preview.book_title);
        result["books"] = json!(preview.books);
        result["chapters"] = json!(preview.chapters);
        result["previewId"] = json!(preview.preview_id);
        Ok(result)
    }
}

pub(super) fn run(ctx: &Context, command: StorageCommand) -> CliResult<Value> {
    match command {
        StorageCommand::List { cursor } => {
            let page: StoragePage = serde_json::from_value(ctx.rpc(
                "storage_list",
                json!({
                    "cursor":cursor,"limit":ctx.page_size
                }),
            )?)?;
            if page.items.len() > ctx.page_size as usize {
                return Err(contract());
            }
            let items = page
                .items
                .into_iter()
                .map(|item| {
                    json!({
                        "id": item.book.id, "title": item.book.title, "linked": item.linked,
                        "chapters": item.book.chapter_count,"offline": item.book.downloaded,
                        "removable": item.removable, "readRemovable": item.read_removable
                    })
                })
                .collect::<Vec<_>>();
            Ok(json!({
                "books":page.books, "chapters":page.chapters, "linked":page.linked,
                "offline":page.offline, "reclaimable":page.reclaimable,
                "protectedChapters":page.protected_chapters,
                "items":items, "nextCursor":page.next_cursor
            }))
        }
        StorageCommand::Preview(scope) => scope.preview(ctx, None),
        StorageCommand::Cleanup { scope, preview_id } => {
            if ctx.dry_run {
                return scope.preview(ctx, preview_id);
            }
            ctx.confirm()?;
            let mut params = scope.params();
            params["previewId"] = json!(preview_id.ok_or_else(invalid)?);
            let removed: u32 = serde_json::from_value(ctx.rpc("storage_cleanup", params)?)?;
            Ok(json!({"removed":removed}))
        }
    }
}
