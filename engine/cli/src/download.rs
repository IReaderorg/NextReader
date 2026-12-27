//! Terminal queue presentation. Admission, execution, retry and checkpoint
//! decisions are made in engine::data::downloads for both transports.
use crate::{CliError, CliResult, Context};
use nextreader_engine::{
    data::downloads::terminal,
    domain::downloads::{
        DownloadAction, DownloadFailure, DownloadQueue, DownloadSelection, DownloadState,
    },
};
use serde_json::{Value, json};
use std::{collections::HashSet, thread, time::Duration};

#[derive(clap::Subcommand)]
pub(crate) enum DownloadCommand {
    /// Fetch missing chapters. Local runs wait, a connected server keeps working.
    Add {
        #[arg(long)]
        book: u32,
        /// Select only unread chapters.
        #[arg(long)]
        unread: bool,
        /// Save the selection paused for a later explicit resume.
        #[arg(long, conflicts_with = "wait")]
        enqueue_only: bool,
        /// Also wait when delegating to an active server.
        #[arg(long)]
        wait: bool,
    },
    /// List jobs without source URLs, chapter contents or verification tokens.
    List {
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Page through the zero-based chapter indices waiting for this book.
    Pending {
        #[arg(long)]
        book: u32,
        #[arg(long, default_value_t = 0)]
        offset: u32,
    },
    /// Pause a book or the active queue, retaining every completed chapter.
    Pause {
        #[arg(long)]
        book: Option<u32>,
    },
    /// Resume the selected book or all pending jobs with explicit network consent.
    Resume {
        #[arg(long)]
        book: Option<u32>,
        #[arg(long)]
        wait: bool,
    },
    /// Retry failed jobs with explicit network consent.
    Retry {
        #[arg(long)]
        wait: bool,
    },
    /// Remove pending work. Downloaded chapters remain available. Requires --yes.
    Cancel {
        #[arg(long)]
        book: Option<u32>,
    },
    /// Show aggregate counts without starting a worker.
    Status,
}

fn summary(queue: &DownloadQueue) -> Value {
    let count = |state| queue.jobs.iter().filter(|j| j.state == state).count();
    let pending = queue
        .jobs
        .iter()
        .map(|j| j.total.saturating_sub(j.completed) as u64)
        .sum::<u64>();
    json!({"total":queue.jobs.len(),"pending":pending,
        "queued":count(DownloadState::Queued),"paused":count(DownloadState::Paused),
        "failed":count(DownloadState::Failed)})
}

fn listing(ctx: &Context, offset: Option<u32>) -> CliResult<Value> {
    let queue: DownloadQueue = serde_json::from_value(ctx.rpc("downloads_load", json!({}))?)?;
    let mut result = summary(&queue);
    if let Some(offset) = offset {
        let items: Vec<_> = queue
            .jobs
            .iter()
            .skip(offset as usize)
            .take(ctx.page_size as usize)
            .map(|job| {
                json!({"bookId":job.book_id,"total":job.total,"completed":job.completed,
                "state":job.state,"failure":job.failure})
            })
            .collect();
        let next = offset as usize + items.len();
        result["items"] = Value::Array(items);
        result["offset"] = offset.into();
        result["nextOffset"] = json!((next < queue.jobs.len()).then_some(next));
    }
    Ok(result)
}

struct Watch {
    ids: HashSet<u32>,
    pending: u64,
}

impl Watch {
    fn new(queue: &DownloadQueue, book: Option<u32>) -> Self {
        let mut watch = Self {
            ids: HashSet::new(),
            pending: 0,
        };
        for job in &queue.jobs {
            if job.state == DownloadState::Queued && book.is_none_or(|id| id == job.book_id) {
                watch.ids.insert(job.book_id);
                watch.pending += u64::from(job.total.saturating_sub(job.completed));
            }
        }
        watch
    }
    fn progress(&self, ctx: &Context, queue: &DownloadQueue) {
        let pending = queue
            .jobs
            .iter()
            .filter(|j| self.ids.contains(&j.book_id))
            .map(|j| u64::from(j.total.saturating_sub(j.completed)))
            .sum::<u64>();
        ctx.progress(
            "downloads",
            self.pending.saturating_sub(pending),
            self.pending,
        );
    }
    fn server(&self, ctx: &Context, mut queue: DownloadQueue) -> CliResult<DownloadQueue> {
        while queue
            .jobs
            .iter()
            .any(|j| self.ids.contains(&j.book_id) && j.state == DownloadState::Queued)
        {
            ctx.check()?;
            let delay = queue.wake_after_ms.unwrap_or(350).clamp(100, 1000);
            thread::sleep(Duration::from_millis(delay.into()));
            let reply = ctx.rpc("downloads_poll", json!({"revision":queue.revision}))?;
            if !reply.is_null() {
                queue = serde_json::from_value(reply)?;
                self.progress(ctx, &queue);
            }
        }
        Ok(queue)
    }
    fn local(&self, ctx: &Context) -> CliResult<DownloadQueue> {
        let db = ctx.db();
        let outcome = terminal::wait(&db, &ctx.sources_dir(), &|| ctx.cancelled(), &mut |q| {
            self.progress(ctx, q)
        });
        if outcome.as_ref().is_err_and(|e| e != "downloads.cancelled") {
            let _ = terminal::interrupt(&db);
        }
        ctx.check()?;
        outcome.map_err(CliError::engine)
    }
    fn check(&self, queue: &DownloadQueue, report: &Value) -> CliResult<()> {
        let mut failure = None;
        for job in queue.jobs.iter().filter(|j| self.ids.contains(&j.book_id)) {
            let message = match job.failure {
                Some(DownloadFailure::Verification) => "verification_required",
                Some(DownloadFailure::Storage) => "storage",
                Some(DownloadFailure::Changed) => "conflict",
                Some(_) => "unavailable",
                None if job.state == DownloadState::Paused => "interrupted",
                None => "unavailable",
            };
            failure = Some(message);
            if message == "verification_required" {
                break;
            }
        }
        if let Some(code) = failure {
            return Err(CliError::new(code).with_details(report.clone()));
        }
        Ok(())
    }
}

pub(crate) fn run(ctx: &Context, command: DownloadCommand) -> CliResult<Value> {
    use DownloadAction as Action;
    use DownloadCommand as Cmd;
    let (book, action, unread, enqueue, wait) = match command {
        Cmd::List { .. } | Cmd::Pending { .. } | Cmd::Status if ctx.dry_run => {
            ctx.read_only()?;
            return Ok(json!({"dryRun":true}));
        }
        Cmd::List { offset } => {
            ctx.library()?;
            return listing(ctx, Some(offset));
        }
        Cmd::Pending { book, offset } => {
            if book == 0 {
                return Err(CliError::new("invalid_input"));
            }
            ctx.library()?;
            let pending: Vec<u32> = serde_json::from_value(
                ctx.rpc("downloads_pending_chapters", json!({"bookId":book}))?,
            )?;
            let start = (offset as usize).min(pending.len());
            let end = (start + ctx.page_size as usize).min(pending.len());
            return Ok(json!({
                "bookId": book,
                "total": pending.len(),
                "offset": offset,
                "nextOffset": (end < pending.len()).then_some(end),
                "indices": &pending[start..end],
            }));
        }
        Cmd::Status => {
            ctx.library()?;
            return listing(ctx, None);
        }
        Cmd::Add {
            book,
            unread,
            enqueue_only,
            wait,
        } => (Some(book), None, unread, enqueue_only, wait),
        Cmd::Pause { book } => (book, Some(Action::Pause), false, false, false),
        Cmd::Cancel { book } => (book, Some(Action::Cancel), false, false, false),
        Cmd::Resume { book, wait } => (book, Some(Action::Resume), false, false, wait),
        Cmd::Retry { wait } => (None, Some(Action::RetryFailed), false, false, wait),
    };
    if book == Some(0) {
        return Err(CliError::new("invalid_input"));
    }
    let starts = !enqueue && !matches!(action, Some(Action::Pause | Action::Cancel));
    if ctx.dry_run {
        ctx.read_only()?;
        return Ok(
            json!({"dryRun":true,"bookId":book,"unreadOnly":unread,"enqueueOnly":enqueue,
            "requiresConsent":starts,"requiresConfirmation":action==Some(Action::Cancel)}),
        );
    }
    if starts {
        ctx.require_consent()?;
    }
    if action == Some(Action::Cancel) {
        ctx.confirm()?;
    }
    ctx.library()?;
    ctx.check()?;
    let (initial, selected) = if let Some(action) = action {
        (
            serde_json::from_value(ctx.rpc(
                "downloads_control",
                json!({"operation":action,"bookId":book,"consent":starts}),
            )?)?,
            None,
        )
    } else {
        let selection: DownloadSelection = serde_json::from_value(ctx.rpc(
            "downloads_add_books",
            json!({"bookIds":[book],"unreadOnly":unread,"enqueueOnly":enqueue,"consent":starts}),
        )?)?;
        if selection.failed > 0 {
            return Err(CliError::new("conflict")
                .with_details(json!({"selected":selection.selected,"failed":selection.failed})));
        }
        (selection.queue, Some(selection.selected))
    };
    let watch = Watch::new(&initial, book);
    let active = starts && selected != Some(0) && !watch.ids.is_empty();
    let waiting = active && (wait || !ctx.is_server());
    let queue = if waiting {
        watch.progress(ctx, &initial);
        if ctx.is_server() {
            watch.server(ctx, initial)?
        } else {
            watch.local(ctx)?
        }
    } else {
        initial
    };
    let mut report = summary(&queue);
    if let Some(count) = selected {
        report["selected"] = count.into();
    }
    report["delegated"] = Value::Bool(active && ctx.is_server());
    report["waited"] = Value::Bool(waiting);
    if waiting {
        watch.check(&queue, &report)?;
    }
    Ok(report)
}

#[test]
fn foreground_verification_reports_only_the_reason_and_progress() {
    use nextreader_engine::domain::downloads::{DownloadChallenge, DownloadJob};

    let mut queue = DownloadQueue {
        jobs: vec![DownloadJob {
            book_id: 7,
            title: "sensitive-example".into(),
            total: 2,
            completed: 1,
            state: DownloadState::Queued,
            failure: None,
            last_chapter_bytes_per_second: None,
        }],
        revision: 1,
        wake_after_ms: Some(350),
        challenge: None,
    };
    let watch = Watch::new(&queue, Some(7));
    queue.jobs[0].state = DownloadState::Failed;
    queue.jobs[0].failure = Some(DownloadFailure::Verification);
    queue.challenge = Some(DownloadChallenge {
        book_id: 7,
        source_id: "sensitive-example".into(),
        request: "sensitive-example".into(),
        token: "sensitive-example".into(),
    });
    let issue = watch.check(&queue, &summary(&queue)).expect_err("verify");
    assert_eq!(issue.code, "verification_required");
    assert!(!issue.body(false).to_string().contains("sensitive-example"));
}
