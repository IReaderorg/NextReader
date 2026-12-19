use super::{State, Status, opaque};
use crate::{CliError, CliResult, Context};
use nextreader_engine::data::translation_service::Invocation;
use nextreader_engine::domain::translation_service::{
    TranslationAction as Action, TranslationTaskRecord as Task,
};
use serde_json::{Value, json};
use std::time::Duration;

pub(super) fn find<'a>(state: &'a State, id: &str) -> CliResult<&'a Task> {
    state
        .tasks
        .iter()
        .find(|job| !job.foreground && job.id == id)
        .ok_or_else(|| CliError::new("not_found"))
}

pub(super) fn summary(job: &Task) -> Value {
    json!({
        "id":opaque(&job.id).then_some(&job.id),"bookId":job.book_id,
        "chapter":job.chapter_index.map(|index|u64::from(index)+1),
        "status":job.status,"done":job.done,"total":job.total,"saved":job.saved,
        "issue":job.issue,"glossary":job.use_glossary,"revision":job.revision
    })
}

/// Generate the cancellation handle before dispatch. A remote start can
/// commit while the CLI is still waiting for its durable task ID.
pub(super) fn run(
    ctx: &Context,
    submit: impl FnOnce(Invocation<'_>) -> CliResult<State>,
) -> CliResult<Value> {
    ctx.check()?;
    let request = ctx.request_id()?;
    let cancel = |error: CliError, id: Option<&str>| {
        let stopped = ctx
            .cleanup(
                "translation_control",
                json!({"action":Action::Cancel,"requestId":request}),
            )
            .is_ok_and(|value| value == true);
        error.with_details(json!({"id":id,"cancelRequested":stopped}))
    };
    let mut current = match submit(Invocation {
        request_id: &request,
        replace_existing: ctx.yes,
        cancelled: &|| ctx.cancelled(),
    }) {
        Ok(state) => state,
        Err(error)
            if ctx.is_server()
                && matches!(
                    error.code,
                    "timeout" | "interrupted" | "contract" | "unavailable" | "storage" | "limit"
                ) =>
        {
            return Err(cancel(error, None));
        }
        Err(error) => return Err(error),
    };
    let [id] = current.submitted.as_slice() else {
        return Err(cancel(CliError::new("contract"), None));
    };
    if !opaque(id) {
        return Err(cancel(CliError::new("contract"), None));
    }
    let id = id.clone();
    let mut last = None;
    loop {
        let job = find(&current, &id).map_err(|error| cancel(error, Some(&id)))?;
        if last != Some((job.done, job.total)) {
            ctx.progress("translation", u64::from(job.done), u64::from(job.total));
            last = Some((job.done, job.total));
        }
        match job.status {
            Status::Completed if job.saved => return Ok(summary(job)),
            Status::Completed | Status::Cancelled | Status::Failed => {
                let error = job.issue.map_or_else(
                    || CliError::new("conflict"),
                    |issue| CliError::engine(issue.public()),
                );
                return Err(error.with_details(summary(job)));
            }
            Status::Running | Status::Queued => (),
        }
        let next = if current.paused {
            Err(CliError::new("busy"))
        } else {
            std::thread::sleep(Duration::from_millis(100));
            ctx.rpc("translation_state", json!({"requestId":request}))
                .and_then(|state| serde_json::from_value(state).map_err(CliError::from))
        };
        match next {
            Ok(snapshot) => current = snapshot,
            Err(error) => return Err(cancel(error, Some(&id))),
        }
    }
}
