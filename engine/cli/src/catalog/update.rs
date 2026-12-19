//! Both update spellings use the same local or verified terminal operations.
//! Never forward the selection, source data or a server error to the console.
use super::contract;
use crate::{CliError, CliResult, Context, messages};
use nextreader_engine::data::migration::update::{
    UpdateIssue, UpdateItem, UpdatePage, UpdateState,
};
use serde_json::{Value, json};

fn issue_code(issue: UpdateIssue) -> &'static str {
    match issue {
        UpdateIssue::NotFound => "not_found",
        UpdateIssue::Permission => "permission",
        UpdateIssue::Incompatible => "incompatible",
        UpdateIssue::Conflict => "conflict",
        UpdateIssue::VerificationRequired => "verification_required",
        UpdateIssue::Limit => "limit",
        UpdateIssue::Timeout => "timeout",
        UpdateIssue::Unavailable => "unavailable",
        UpdateIssue::InvalidInput => "invalid_input",
    }
}

#[derive(Default)]
struct Report {
    total: u32,
    checked: u32,
    eligible: u32,
    refreshed: u32,
    added: u64,
    failed: u32,
    failures: Vec<Value>,
    first_issue: Option<&'static str>,
    unconfirmed: Option<u32>,
}

impl Report {
    fn body(&self, dry_run: bool) -> Value {
        let mut summary = json!({
            "dryRun":dry_run,
            "total":self.total,
            "checked":self.checked,
            "remaining":self.total.saturating_sub(self.checked),
            "eligible":self.eligible,
            "refreshed":self.refreshed,
            "added":self.added,
            "failed":self.failed,
            "failures":self.failures,
            "omittedFailures":self.failed-self.failures.len() as u32,
        });
        if let Some(id) = self.unconfirmed {
            summary["unconfirmedBookId"] = json!(id);
        }
        summary
    }

    fn failure(&mut self, book_id: u32, issue: UpdateIssue, limit: u32) {
        let code = issue_code(issue);
        self.first_issue.get_or_insert(code);
        self.failed += 1;
        if self.failures.len() < limit as usize {
            self.failures.push(json!({"bookId":book_id,"code":code}));
        }
    }

    fn apply(&mut self, ctx: &Context, book_id: u32, selection: String) -> CliResult<()> {
        self.eligible += 1;
        if ctx.dry_run {
            return Ok(());
        }
        ctx.require_consent()?;
        let params = json!({"bookId":book_id,"selection":selection,"consent":true});
        let response = ctx.rpc("terminal_update_book", params);
        let value = match response {
            Ok(value) => value,
            Err(error) => {
                // A failed transport cannot tell us whether commit began.
                if ctx.is_server()
                    && matches!(
                        error.code,
                        "timeout" | "interrupted" | "unavailable" | "contract"
                    )
                {
                    self.unconfirmed = Some(book_id);
                }
                return Err(error);
            }
        };
        self.receipt(book_id, value, ctx.page_size)
    }

    fn receipt(&mut self, book_id: u32, value: Value, limit: u32) -> CliResult<()> {
        // Count only a final, typed receipt from the requested book.
        self.unconfirmed = Some(book_id);
        let item: UpdateItem = serde_json::from_value(value)?;
        if item.book_id != book_id {
            return Err(contract());
        }
        match item.state {
            UpdateState::Failed { issue } => self.failure(book_id, issue, limit),
            UpdateState::Refreshed { added } => {
                self.refreshed += 1;
                self.added += u64::from(added);
            }
            UpdateState::Ready { .. } => return Err(contract()),
        }
        self.unconfirmed = None;
        Ok(())
    }
}

fn validate(
    page: &UpdatePage,
    after: u32,
    through: Option<u32>,
    limit: u32,
    remaining: u32,
) -> CliResult<()> {
    if page.items.len() > limit as usize
        || through.is_some_and(|end| end != page.through)
        || page.total.is_some() != through.is_none()
    {
        return Err(contract());
    }
    let mut previous = after;
    for item in &page.items {
        if item.book_id <= previous || item.book_id > page.through {
            return Err(contract());
        }
        match &item.state {
            UpdateState::Failed { .. } => {}
            UpdateState::Ready { selection }
                if selection.len() == 64 && selection.bytes().all(|b| b.is_ascii_hexdigit()) => {}
            _ => return Err(contract()),
        }
        previous = item.book_id;
    }
    // A concurrent deletion or relink can shorten a later page. Do not
    // silently report success for a changed selection or loop on an empty page.
    if page.items.len() != limit.min(remaining) as usize
        || (previous == page.through) != (remaining <= limit)
    {
        return Err(CliError::new("conflict"));
    }
    Ok(())
}

fn execute(ctx: &Context, report: &mut Report) -> CliResult<()> {
    let mut after = 0;
    let mut through = None;
    let label = messages::label("update", ctx.spanish);
    loop {
        ctx.check()?;
        let params = json!({"after":after,"through":through,"limit":ctx.page_size});
        let page: UpdatePage = serde_json::from_value(ctx.rpc("terminal_update_plan", params)?)?;
        if through.is_none() {
            report.total = page.total.ok_or_else(contract)?;
            ctx.progress(&label, 0, u64::from(report.total));
        }
        validate(
            &page,
            after,
            through,
            ctx.page_size,
            report.total - report.checked,
        )?;
        through = Some(page.through);
        for item in page.items {
            ctx.check()?;
            after = item.book_id;
            match item.state {
                UpdateState::Ready { selection } => report.apply(ctx, item.book_id, selection)?,
                UpdateState::Failed { issue } => report.failure(item.book_id, issue, ctx.page_size),
                UpdateState::Refreshed { .. } => return Err(contract()),
            }
            report.checked += 1;
            ctx.progress(&label, u64::from(report.checked), u64::from(report.total));
        }
        ctx.check()?;
        if report.checked == report.total {
            break;
        }
    }
    match report.first_issue {
        Some(code) => Err(CliError::new(code)),
        None => Ok(()),
    }
}

pub(super) fn run(ctx: &Context) -> CliResult<Value> {
    let mut report = Report::default();
    match execute(ctx, &mut report) {
        Ok(()) => Ok(report.body(ctx.dry_run)),
        Err(error) => Err(error.with_details(report.body(ctx.dry_run))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lost_receipt_does_not_undo_prior_success_or_count_the_unconfirmed_book() {
        let mut report = Report {
            total: 3,
            ..Default::default()
        };
        report
            .receipt(18, json!({"bookId":18,"status":"refreshed","added":5}), 2)
            .expect("first");
        report.checked = 1;
        let err = report
            .receipt(21, json!({"bookId":18,"status":"refreshed","added":5}), 2)
            .expect_err("wrong identity");
        assert_eq!(err.code, "contract");
        let body = report.body(false);
        assert_eq!(body["unconfirmedBookId"], 21);
        assert_eq!(body["refreshed"], 1);
        assert_eq!(body["added"], 5);
        assert_eq!(body["remaining"], 2);
        assert_eq!(body["failed"], 0);
    }

    #[test]
    fn malformed_or_short_pages_stop_before_the_first_dispatch() {
        let mut page = UpdatePage {
            total: None,
            through: 9,
            items: vec![],
        };
        assert_eq!(
            validate(&page, 1, Some(9), 2, 1).expect_err("deleted").code,
            "conflict"
        );
        page.items.push(UpdateItem {
            book_id: 9,
            state: UpdateState::Ready {
                selection: "url".into(),
            },
        });
        assert_eq!(
            validate(&page, 1, Some(9), 2, 1)
                .expect_err("invalid token")
                .code,
            "contract"
        );
        page.items[0].state = UpdateState::Ready {
            selection: "a".repeat(64),
        };
        validate(&page, 1, Some(9), 2, 1).expect("valid final page");
        page.items[0].book_id = 1;
        assert_eq!(
            validate(&page, 1, Some(9), 2, 1)
                .expect_err("repeated page")
                .code,
            "contract"
        );
    }
}
