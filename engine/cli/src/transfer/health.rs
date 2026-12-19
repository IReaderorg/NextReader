//! Page through the engine's offline chapter scan. A terminal report contains
//! counts and a bounded sample of finding IDs, never titles or chapter text.
use crate::{CliError, CliResult, Context};
use nextreader_engine::domain::{
    health::{ChapterHealthPage, ChapterHealthReason},
    shelf_query::{ShelfOrder, ShelfQuery, ShelfSnapshot},
};
use serde::Serialize;
use serde_json::{Value, json};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Finding {
    book_id: u32,
    index: u32,
    reason: ChapterHealthReason,
    can_repair: bool,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Scan {
    books: u64,
    chapters: u64,
    missing_offline: u64,
    scanned: u64,
    issues: u64,
    repairable: u64,
    findings: Vec<Finding>,
    truncated: bool,
}

pub(super) fn page(ctx: &Context, id: u32, start: u32) -> CliResult<ChapterHealthPage> {
    Ok(serde_json::from_value(
        ctx.rpc("chapter_health", json!({"id":id,"start":start}))?,
    )?)
}

fn ids(ctx: &Context) -> CliResult<Vec<u32>> {
    let query = ShelfQuery {
        order: ShelfOrder::DateAdded,
        ascending: true,
        filters: Vec::new(),
        category: 0,
        search: Some(String::new()),
        show_all: true,
        show_smart: false,
        hide_categorized: false,
        limit: 1,
    };
    let snapshot: ShelfSnapshot =
        serde_json::from_value(ctx.rpc("shelf_query", json!({"query":query}))?)?;
    Ok(snapshot.ids)
}

pub(super) fn scan(ctx: &Context, book: Option<u32>, all: bool) -> CliResult<Value> {
    if book == Some(0) || all == book.is_some() {
        return Err(CliError::new("invalid_input"));
    }
    ctx.read_only()?;
    let targets = match book {
        Some(id) => vec![id],
        None => ids(ctx)?,
    };
    let mut report = Scan::default();
    let total = targets.len() as u64;
    let limit = ctx.page_size as usize;
    for id in targets {
        ctx.progress("health", report.books, total);
        let mut start = 0;
        let mut expected = None;
        let mut scanned = 0u64;
        loop {
            ctx.check()?;
            let result = page(ctx, id, start)?;
            let counts = (result.total_chapters, result.missing_offline);
            if let Some(previous) = expected {
                if counts != previous {
                    return Err(CliError::new("conflict"));
                }
            } else {
                expected = Some(counts);
                report.chapters += u64::from(counts.0);
                report.missing_offline += u64::from(counts.1);
            }
            scanned += u64::from(result.scanned_chapters);
            for issue in result.issues {
                report.issues += 1;
                report.repairable += u64::from(issue.can_repair);
                if report.findings.len() < limit {
                    report.findings.push(Finding {
                        book_id: id,
                        index: issue.index,
                        reason: issue.reason,
                        can_repair: issue.can_repair,
                    });
                } else {
                    report.truncated = true;
                }
            }
            let Some(next) = result.next_index else {
                if scanned + u64::from(counts.1) != u64::from(counts.0) {
                    return Err(CliError::new("conflict"));
                }
                break;
            };
            if next <= start || next >= counts.0 {
                return Err(CliError::new("contract"));
            }
            start = next;
        }
        report.scanned += scanned;
        report.books += 1;
    }
    ctx.progress("health", report.books, total);
    Ok(serde_json::to_value(report)?)
}
