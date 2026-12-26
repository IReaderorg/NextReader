//! The engine owns document parsing and validation. Large archives use
//! guarded handoff tokens. Destination paths always stay with the terminal.
mod handoff;
mod health;

use crate::{CliError, CliResult, Context};
use clap::{Args, Subcommand, ValueEnum};
pub(crate) use handoff::output_path;
use handoff::{Input, download};
use nextreader_engine::{
    data::{
        backup as portable, epub, legacy, local,
        restore::{self, RestoreReport},
    },
    domain::{EpubSelection, EpubTypography, diagnostics::LibraryHealth, valid_position_revision},
};
use nextreader_server::rpc::transfer::archive_error;
use serde_json::{Value, json};
use std::path::{Path, PathBuf};

#[derive(Args)]
pub(crate) struct ImportArgs {
    /// EPUB, CBZ, PDF, TXT or Markdown file to add to the library.
    file: PathBuf,
}

#[derive(Clone, Copy, ValueEnum)]
pub(crate) enum ExportFormat {
    Epub,
}

#[derive(Args)]
pub(crate) struct ExportArgs {
    /// Omit the stored cover image.
    #[arg(long)]
    no_cover: bool,
    /// Omit the optional linked contents page. Preserve EPUB navigation.
    #[arg(long)]
    no_toc: bool,
    /// Prefix each heading and navigation entry with its one-based number.
    #[arg(long)]
    numbered_chapters: bool,
    /// Use more spacing between paragraphs.
    #[arg(long, conflicts_with_all = ["font_family", "font_size", "heading_percent", "paragraph_spacing"])]
    relaxed_spacing: bool,
    /// EPUB font family (serif, sans-serif or monospace).
    #[arg(long)]
    font_family: Option<String>,
    /// EPUB body text size in pixels (10 to 32).
    #[arg(long)]
    font_size: Option<u32>,
    /// Heading size as a percentage of the body size (100 to 250).
    #[arg(long)]
    heading_percent: Option<u32>,
    /// Paragraph spacing in hundredths of an em (0 to 250).
    #[arg(long)]
    paragraph_spacing: Option<u32>,
    /// Local book ID. All chapters included in the export must be offline.
    #[arg(long)]
    book: u32,
    /// One-based chapter numbers. Repeat or separate with commas. Preview first with --dry-run.
    #[arg(long = "chapter", value_delimiter = ',', value_parser = clap::value_parser!(u32).range(1..))]
    chapters: Option<Vec<u32>>,
    /// Use saved translations for every selected chapter. Implies --text-only.
    #[arg(long, requires = "chapters")]
    translated: bool,
    /// Omit chapter illustrations. Use --no-cover separately to omit the cover.
    #[arg(long, requires = "chapters")]
    text_only: bool,
    /// Review ID from --dry-run. Required to write a chapter selection.
    #[arg(long, requires = "chapters")]
    preview_id: Option<String>,
    #[arg(long, value_enum, default_value = "epub")]
    format: ExportFormat,
    /// New destination file. Defaults to book-ID.epub.
    #[arg(long, short = 'o')]
    output: Option<PathBuf>,
}

#[derive(Args)]
pub(crate) struct BackupCreate {
    #[arg(long, short = 'o', default_value = "backup.nrb")]
    output: PathBuf,
    /// Omit saved images from this backup only. Keep source cover links.
    #[arg(long)]
    no_covers: bool,
}

const RECOVERY_SLOTS: usize = 10_000;

#[derive(Args)]
pub(crate) struct RecoverySelection {
    /// Recover only missing illustrated chapters from an Omnira .nrb backup.
    #[arg(long)]
    illustrated: bool,
    /// With --dry-run, list eligible book slots and counts for a selective preview.
    #[arg(long, conflicts_with = "slot")]
    choices: bool,
    /// Show private titles and authors with --choices in local mode only.
    #[arg(long, requires = "choices")]
    include_names: bool,
    /// Start at this row of the choices list. Use nextOffset with the same preview ID.
    #[arg(long, requires = "choices", value_parser = clap::value_parser!(u32).range(0..=9999))]
    offset: Option<u32>,
    /// Select a slot from --choices. Repeat for more books. Writes require that preview ID.
    #[arg(long, value_parser = clap::value_parser!(u32).range(0..=9999))]
    slot: Vec<u32>,
}

#[derive(Subcommand)]
pub(crate) enum BackupCommand {
    /// Save a portable snapshot to a new file.
    Create(BackupCreate),
    /// Validate an archive independently of the selected library.
    Inspect { file: PathBuf },
    /// Plan an additive merge against the current library.
    Preview { file: PathBuf },
    /// Recover missing chapter text, or use --illustrated for Omnira (.nrb) backups.
    ///
    /// Start with --dry-run --choices. For .nrb, select at least one --slot.
    /// Apply with the returned --preview-id and --yes.
    RecoverMissing {
        file: PathBuf,
        /// Apply only this reviewed selection. Requires --yes.
        #[arg(long)]
        preview_id: Option<String>,
        #[command(flatten)]
        selection: RecoverySelection,
    },
    /// Merge an Omnira (.nrb) or legacy IReader archive. Requires --yes.
    Restore {
        file: PathBuf,
        /// Apply only if this archive and the library still match backup preview.
        #[arg(long)]
        preview_id: Option<String>,
    },
}

#[derive(Subcommand)]
pub(crate) enum HealthCommand {
    /// Review one flagged chapter with --dry-run. Confirm to queue it paused.
    Repair {
        #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
        book: u32,
        /// One-based chapter number.
        #[arg(long, value_parser = clap::value_parser!(u32).range(1..))]
        chapter: u32,
        /// ID returned by --dry-run for this exact offline copy. Requires --yes.
        #[arg(long)]
        preview_id: Option<String>,
    },
    /// Scan available chapter text and count missing offline chapters.
    Scan {
        #[arg(long, required_unless_present = "all", conflicts_with = "all")]
        book: Option<u32>,
        #[arg(long)]
        all: bool,
    },
}

#[derive(Subcommand)]
pub(crate) enum RecoveryCommand {
    /// Inspect SQLite integrity and list safe next steps without modifying storage.
    Inspect,
}

pub(crate) fn import(ctx: &Context, args: ImportArgs) -> CliResult<Value> {
    let name = handoff::name(&args.file)?.to_owned();
    let format = extension(&args.file);
    let limit = local::import_limit(&format).map_err(|_| CliError::new("invalid_input"))?;
    let input = Input::open(&args.file, limit)?;
    let bytes = input.bytes;
    ctx.initialize()?;
    let (book_id, chapters) = if ctx.dry_run {
        let book = local::load_import_file(input.file, Path::new(&name))
            .map_err(|_| CliError::new("invalid_input"))?;
        ctx.check()?;
        (None, u64::from(book.chapter_count()))
    } else {
        let result = input.upload(ctx, "terminal_import_book", json!({"name":name}))?;
        let id = result["bookId"]
            .as_u64()
            .filter(|n| *n > 0)
            .ok_or_else(|| CliError::new("contract"))?;
        let count = result["chapters"]
            .as_u64()
            .ok_or_else(|| CliError::new("contract"))?;
        (Some(id), count)
    };
    Ok(
        json!({"dryRun":ctx.dry_run,"bookId":book_id,"format":format,"chapters":chapters,"sourceBytes":bytes}),
    )
}

fn extension(path: &Path) -> String {
    path.extension()
        .and_then(|value| value.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase()
}

pub(crate) fn chapter_image(
    ctx: &Context,
    id: u32,
    index: u32,
    sequence: u32,
    revision: &str,
    path: &Path,
    trim_borders: bool,
) -> CliResult<Value> {
    use nextreader_source_host::http::DEFAULT_MAX_COVER_BYTES as MAX_PNG;

    output_path(path, "png")?;
    let params = json!({"id":id,"index":index,"sequence":sequence,"revision":revision});
    let result = if trim_borders {
        ctx.rpc("read_trimmed_chapter_image", params)?
    } else {
        ctx.rpc("read_chapter_image", params)?
    };
    let encoded = result.as_str().ok_or_else(|| CliError::new("contract"))?;
    if encoded.len() > MAX_PNG.div_ceil(3) * 4 {
        return Err(CliError::new("limit"));
    }
    let png = crate::files::decode(encoded)?;
    if png.len() > MAX_PNG || !png.starts_with(b"\x89PNG\r\n\x1a\n") {
        return Err(CliError::new("contract"));
    }
    ctx.check()?;
    if !ctx.dry_run {
        crate::files::save(path, &png)?;
    }
    Ok(json!({
        "bookId":id,"chapter":index+1,"index":index,"sequence":sequence,
        "format":"png","sizeBytes":png.len(),"dryRun":ctx.dry_run,
    }))
}

pub(crate) fn export(ctx: &Context, args: ExportArgs) -> CliResult<Value> {
    let id = args.book;
    if id == 0
        || args
            .preview_id
            .as_deref()
            .is_some_and(|id| !valid_position_revision(id))
    {
        return Err(CliError::new("invalid_input"));
    }
    let typography = if args.font_family.is_some()
        || args.font_size.is_some()
        || args.heading_percent.is_some()
        || args.paragraph_spacing.is_some()
    {
        let defaults = EpubTypography::default();
        let style = EpubTypography {
            family: args.font_family.unwrap_or(defaults.family),
            font_size: args.font_size.unwrap_or(defaults.font_size),
            heading_percent: args.heading_percent.unwrap_or(defaults.heading_percent),
            paragraph_spacing: args.paragraph_spacing.unwrap_or(defaults.paragraph_spacing),
        };
        style.validate().map_err(CliError::engine)?;
        Some(style)
    } else {
        None
    };
    let selection = match args.chapters {
        Some(mut indices) => {
            if indices.len() > 10_000 {
                return Err(CliError::new("limit"));
            }
            indices.sort_unstable();
            if indices.is_empty() || indices[0] == 0 || indices.windows(2).any(|p| p[0] == p[1]) {
                return Err(CliError::new("invalid_input"));
            }
            for index in &mut indices {
                *index -= 1;
            }
            Some(EpubSelection {
                indices,
                translated: args.translated,
                include_images: !args.translated && !args.text_only,
            })
        }
        None if args.translated || args.text_only || args.preview_id.is_some() => {
            return Err(CliError::new("invalid_input"));
        }
        None => None,
    };
    let format = match args.format {
        ExportFormat::Epub => "epub",
    };
    let options = nextreader_engine::domain::EpubOptions {
        include_cover: !args.no_cover,
        include_toc: !args.no_toc,
        numbered_chapters: args.numbered_chapters,
        relaxed_spacing: args.relaxed_spacing,
    };
    let path = args
        .output
        .unwrap_or_else(|| PathBuf::from(format!("book-{id}.{format}")));
    output_path(&path, format)?;
    ctx.read_only()?;
    let bytes = if ctx.dry_run {
        if let Some(selection) = selection {
            let review = local::preview_selected_epub(&ctx.db(), id, &selection)
                .map_err(CliError::engine)?;
            ctx.check()?;
            if args
                .preview_id
                .is_some_and(|expected| expected != review.revision)
            {
                return Err(CliError::new("conflict"));
            }
            return Ok(json!({
                "chapters":review.chapters,"images":review.images,
                "language":review.language,"previewId":review.revision,
            }));
        }
        local::preview_export(&ctx.db(), id).map_err(CliError::engine)?;
        ctx.check()?;
        None
    } else {
        let whole_book = selection.is_none();
        let mut params = json!({"bookId":id,"options":options});
        if let Some(selection) = selection {
            let revision = args
                .preview_id
                .ok_or_else(|| CliError::new("invalid_input"))?;
            params["selection"] = json!(selection);
            params["previewId"] = revision.into();
        }
        // Older hosts must reject options they cannot honor.
        let method = if let Some(style) = &typography {
            params["typography"] = json!(style);
            params["wholeBook"] = whole_book.into();
            "terminal_export_styled_epub"
        } else if whole_book {
            "terminal_export_book"
        } else {
            "terminal_export_selected_epub"
        };
        Some(download(
            ctx,
            &path,
            method,
            params,
            epub::MAX_ARCHIVE as u64,
        )?)
    };
    let mut result =
        json!({"dryRun":ctx.dry_run,"bookId":id,"format":format,"bytes":bytes,"options":options});
    if let Some(style) = typography {
        result["typography"] = json!(style);
    }
    Ok(result)
}

pub(crate) fn backup(ctx: &Context, command: BackupCommand) -> CliResult<Value> {
    match command {
        BackupCommand::Create(BackupCreate { output, no_covers }) => {
            output_path(&output, "nrb")?;
            let bytes = if ctx.dry_run {
                ctx.read_only()?;
                None
            } else {
                ctx.library()?;
                Some(download(
                    ctx,
                    &output,
                    // An older server must reject the request instead of
                    // silently ignoring an unknown exclusion parameter.
                    if no_covers {
                        "terminal_backup_create_without_covers"
                    } else {
                        "terminal_backup_create"
                    },
                    json!({}),
                    portable::MAX_FILE as u64,
                )?)
            };
            Ok(json!({"dryRun":ctx.dry_run,"format":"nrb","bytes":bytes}))
        }
        BackupCommand::Inspect { file } => archive(ctx, &file, true, false, None),
        BackupCommand::Preview { file } => archive(ctx, &file, false, false, None),
        BackupCommand::RecoverMissing {
            file,
            preview_id,
            selection,
        } => recover_missing(ctx, &file, preview_id.as_deref(), selection),
        BackupCommand::Restore { file, preview_id } => {
            ctx.confirm()?;
            archive(ctx, &file, false, !ctx.dry_run, preview_id.as_deref())
        }
    }
}

// A preview may inspect an empty destination. It must not create one.
fn preview_access(ctx: &Context) -> CliResult<()> {
    match ctx.read_only() {
        Err(error) if error.code == "not_found" => Ok(()),
        result => result,
    }
}

fn recovery_options(
    ctx: &Context,
    archive: restore::PreparedRestore,
    selection: &RecoverySelection,
    old: bool,
) -> CliResult<(restore::LegacyRecoveryReview, Option<Value>)> {
    let options = if old {
        archive.missing_options(&ctx.db())
    } else if selection.illustrated {
        archive.portable_illustrated_options(&ctx.db())
    } else {
        archive.portable_missing_options(&ctx.db())
    }
    .map_err(|error| CliError::engine(restore::checked_error(error)))?;
    let rows = options
        .choices
        .ok_or_else(|| CliError::new("unavailable"))?;
    let mut review = restore::LegacyRecoveryReview {
        books: options.books,
        chapters: options.chapters,
        preview_id: options.preview_id,
    };
    if selection.choices {
        let page = crate::output::page(ctx, &rows, selection.offset.unwrap_or(0), |book| {
            let mut item = json!({"slot":book.slot,"chapters":book.chapters});
            if selection.include_names {
                item["title"] = book.title.as_str().into();
                item["author"] = book.author.as_str().into();
            }
            item
        });
        return Ok((review, Some(page)));
    }
    // Eligibility and the archive-specific slot numbers come from the engine.
    // Sum only matching rows, including when a requested slot has gone stale.
    review.books = 0;
    review.chapters = 0;
    for book in rows {
        if selection.slot.binary_search(&book.slot).is_ok() {
            review.books += 1;
            review.chapters += book.chapters;
        }
    }
    Ok((review, None))
}

fn recover_missing(
    ctx: &Context,
    path: &Path,
    preview_id: Option<&str>,
    mut selection: RecoverySelection,
) -> CliResult<Value> {
    let old = restore::legacy_path(path);
    if selection.illustrated && old {
        return Err(CliError::new("invalid_input"));
    }
    ctx.confirm()?;
    let selected = !selection.slot.is_empty();
    if (!old && !selected && !selection.choices)
        || (!ctx.dry_run && (preview_id.is_none() || selection.choices))
        || selection.slot.len() > RECOVERY_SLOTS
    {
        return Err(CliError::new("invalid_input"));
    }
    if selection.include_names && ctx.is_server() {
        return Err(CliError::new("unavailable"));
    }
    selection.slot.sort_unstable();
    if selection
        .slot
        .last()
        .is_some_and(|&s| s as usize >= RECOVERY_SLOTS)
        || selection.slot.windows(2).any(|pair| pair[0] == pair[1])
    {
        return Err(CliError::new("invalid_input"));
    }
    if let Some(id) = preview_id {
        restore::validate_preview_id(id).map_err(CliError::engine)?;
    }
    let limit = if old {
        legacy::MAX_FILE_BYTES
    } else {
        portable::MAX_FILE
    };
    let input = Input::open(path, limit as u64)?;
    let bytes = input.bytes;
    let mut page = None;
    let review: restore::LegacyRecoveryReview = if ctx.dry_run {
        preview_access(ctx)?;
        let archive = restore::PreparedRestore::read(input.file, old)
            .map_err(|error| CliError::engine(restore::checked_error(error)))?;
        let review = if selected || selection.choices {
            let (review, choices) = recovery_options(ctx, archive, &selection, old)?;
            page = choices;
            review
        } else {
            archive
                .preview_missing(&ctx.db())
                .map_err(|error| CliError::engine(restore::checked_error(error)))?
        };
        ctx.check()?;
        review
    } else {
        ctx.library()?;
        let mut params = json!({"confirmed":true, "previewId":preview_id});
        let method = if old && !selected {
            "terminal_recover_legacy_checked"
        } else {
            // Use the existing framed restore bitmap and a distinct operation
            // so an older host cannot silently ignore the selection.
            let mut slots = [0u8; RECOVERY_SLOTS / 8];
            for &slot in &selection.slot {
                slots[slot as usize / 8] |= 1 << (slot % 8);
            }
            params["slots"] = crate::files::encode(&slots).into();
            if old {
                "terminal_recover_legacy_selected"
            } else if selection.illustrated {
                "terminal_recover_portable_illustrated_selected"
            } else {
                "terminal_recover_portable_selected"
            }
        };
        serde_json::from_value(input.upload(ctx, method, params)?)?
    };
    if preview_id.is_some_and(|id| id != review.preview_id) {
        return Err(CliError::new(if ctx.dry_run {
            "conflict"
        } else {
            "contract"
        }));
    }
    if selected && selection.slot.len() != review.books as usize {
        return Err(CliError::new(if ctx.dry_run {
            "invalid_input"
        } else {
            "contract"
        }));
    }
    let mut result = json!({
        "dryRun":ctx.dry_run, "applied":!ctx.dry_run && review.chapters > 0,
        "format":if old {"legacy"} else {"nrb"},
        "bytes":bytes, "books":review.books, "chapters":review.chapters
    });
    if selection.illustrated {
        result["illustrated"] = true.into();
    }
    if ctx.dry_run && preview_id.is_none() {
        result["previewId"] = review.preview_id.into();
    }
    if let Some(mut page) = page {
        result["choices"] = page["items"].take();
        result["offset"] = page["offset"].take();
        result["nextOffset"] = page["nextOffset"].take();
    }
    Ok(result)
}

fn archive(
    ctx: &Context,
    path: &Path,
    inspect: bool,
    apply: bool,
    preview_id: Option<&str>,
) -> CliResult<Value> {
    if let Some(id) = preview_id {
        restore::validate_preview_id(id).map_err(CliError::engine)?;
    }
    let old = restore::legacy_path(path);
    let limit = if old {
        legacy::MAX_FILE_BYTES
    } else {
        portable::MAX_FILE
    };
    let input = Input::open(path, limit as u64)?;
    let mut output = json!({"dryRun":ctx.dry_run,"applied":apply,"format":if old{"legacy"}else{"nrb"},"bytes":input.bytes});
    let report: RestoreReport = if apply {
        ctx.initialize()?;
        // Never send a guard as an optional field on the old method. An
        // older server must reject a checked restore instead of ignoring it.
        let mut params = json!({"legacy":old,"confirmed":true});
        let method = if let Some(id) = preview_id {
            params["previewId"] = id.into();
            "terminal_backup_restore_checked"
        } else {
            "terminal_backup_restore"
        };
        serde_json::from_value(input.upload(ctx, method, params)?)?
    } else if inspect {
        if old {
            restore::inspect_file(input.file)
        } else {
            portable::inspect_file(input.file)
        }
        .map_err(|error| CliError::engine(archive_error(error)))?
    } else {
        // The selected local or verified server profile is the same read-only
        // snapshot source. No upload or database creation for preview.
        preview_access(ctx)?;
        let preview = restore::PreparedRestore::read(input.file, old)
            .and_then(|input| input.preview(&ctx.db()))
            .map_err(|error| CliError::engine(restore::checked_error(error)))?;
        if let Some(expected) = preview_id {
            if preview.preview_id != expected {
                return Err(CliError::new("conflict"));
            }
        } else {
            output["previewId"] = preview.preview_id.into();
        }
        preview.report
    };
    if !apply {
        ctx.check()?;
    }
    output["report"] = serde_json::to_value(report)?;
    Ok(output)
}

pub(crate) fn health(ctx: &Context, command: HealthCommand) -> CliResult<Value> {
    match command {
        HealthCommand::Scan { book, all } => health::scan(ctx, book, all),
        HealthCommand::Repair {
            book,
            chapter,
            preview_id,
        } => health::repair(ctx, book, chapter, preview_id),
    }
}

pub(crate) fn recovery(ctx: &Context, command: RecoveryCommand) -> CliResult<Value> {
    use LibraryHealth::*;
    let RecoveryCommand::Inspect = command;
    let database = ctx.diagnostics(true)?;
    let (eligible, actions) = match database.status {
        Healthy | Counted => (true, vec!["backupCreate", "backupPreview", "healthScan"]),
        Missing => (
            true,
            vec!["backupInspect", "backupPreview", "backupRestore"],
        ),
        Damaged | Inconsistent => (
            false,
            vec!["preserveProfile", "backupInspect", "restoreIntoNewProfile"],
        ),
        Busy | TimedOut | Unavailable => (false, vec!["retryWhenIdle"]),
        NeedsUpgrade => (false, vec!["preserveProfile", "upgradeApplication"]),
        NewerSchema => (false, vec!["preserveProfile", "useCompatibleVersion"]),
    };
    Ok(json!({"database":database,"canRestoreHere":eligible,"actions":actions}))
}
