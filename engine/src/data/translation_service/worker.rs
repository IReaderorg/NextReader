//! One drain per lane. All task transitions share the session lock with
//! start/control. Preparation and HTTP run outside that lock and outside SQL
//! transactions. Each attempt holds its own cancellation token.
use super::{
    Issue, Permit, Session, Shared, Status, TaskDiagnostic, provider,
    queue::{self, Inputs, Job},
};
use crate::{
    data::{
        reading_rules,
        sqlite::SqliteLibrary,
        telemetry::{Layer, Metrics},
        trace_scope, translations,
    },
    domain::{
        reading_rules::apply,
        translation_service::Plan,
        translations::{MAX_TEXT_BYTES, TranslationRecord, source_hash},
    },
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use std::sync::{Arc, MutexGuard, atomic::Ordering};

pub(super) fn launch(
    db: &str,
    shared: &Shared,
    local: &mut Session,
    foreground: bool,
) -> Result<(), Issue> {
    let active = &mut local.active[usize::from(foreground)];
    if *active {
        return Ok(());
    }
    let db = db.to_owned();
    let shared = shared.clone();
    std::thread::Builder::new()
        .name("translation".into())
        .spawn(move || drain(&db, &shared, foreground))
        .map_err(|_| Issue::Unavailable)?;
    *active = true;
    Ok(())
}

fn claim(
    conn: &mut Connection,
    local: &Session,
    foreground: bool,
) -> Result<Option<(String, Arc<Permit>)>, Issue> {
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if !foreground && queue::paused(&tx)? {
        return Ok(None);
    }
    loop {
        let id: Option<String> = tx
            .query_row(
                "SELECT id FROM translation_jobs WHERE foreground=?1 AND owner=?2 AND status='queued'
             ORDER BY sequence LIMIT 1",
                params![foreground, local.owner],
                |r| r.get(0),
            )
            .optional()?;
        let Some(id) = id else {
            tx.commit()?;
            return Ok(None);
        };
        let Some(permit) = local.permits.get(&id) else {
            tx.execute(
                "UPDATE translation_jobs SET status='failed',issue='interrupted' WHERE id=?1",
                [&id],
            )?;
            continue;
        };
        tx.execute(
            "UPDATE translation_jobs SET status='running',touched_at=unixepoch() WHERE id=?1",
            [&id],
        )?;
        tx.commit()?;
        return Ok(Some((id, permit.clone())));
    }
}

fn drain(db: &str, shared: &Shared, foreground: bool) {
    let lane = usize::from(foreground);
    let Ok(mut library) = SqliteLibrary::open(db) else {
        if let Ok(mut local) = shared.lock() {
            local.active[lane] = false;
            local.failed[lane] = true;
        }
        return;
    };
    let conn = library.connection();
    loop {
        let (id, permit) = {
            let Ok(mut local) = shared.lock() else { return };
            let next = claim(conn, &local, foreground);
            let Ok(Some(task)) = next else {
                local.active[lane] = false;
                local.failed[lane] = next.is_err();
                return;
            };
            task
        };
        let trace = permit
            .trace
            .as_ref()
            .map(|pending| pending.scope.child(Layer::Worker, "translation"));
        let queue_us = permit.trace.as_ref().and_then(|pending| {
            pending.dispatched.set(()).ok()?;
            Some(u64::try_from(pending.queued.elapsed().as_micros()).unwrap_or(u64::MAX))
        });
        let outcome = trace_scope::during(trace.as_ref(), || execute(conn, shared, &id, &permit));
        if let Some(trace) = trace {
            trace.finish(
                outcome.as_ref().err().map(|err| trace_error(&err.issue)),
                Metrics {
                    queue_us,
                    ..Metrics::default()
                },
            );
        }
        let Ok(mut local) = shared.lock() else { return };
        // A cancelled attempt cannot alter a subsequent retry of the same ID.
        if permit.cancelled.load(Ordering::Acquire) {
            continue;
        }
        match outcome {
            Ok(Outcome::Paused) => continue,
            Ok(Outcome::Completed) => {
                local.diagnostics.remove(&id);
            }
            Err(error) => {
                if conn.execute(
                    "UPDATE translation_jobs SET status='failed',issue=?1 WHERE id=?2 AND owner=?3 AND status='running'",
                    params![error.issue.key(), id, local.owner],
                ).is_err() {
                    local.active[lane] = false;
                    local.failed[lane] = true;
                    return;
                }
                if error.http_status.is_some() || error.detail.is_some() {
                    local.diagnostics.insert(
                        id.clone(),
                        TaskDiagnostic {
                            http_status: error.http_status,
                            detail: error.detail,
                        },
                    );
                } else {
                    local.diagnostics.remove(&id);
                }
            }
        }
        if let Some(view) = local.views.get_mut(&id) {
            view.settled = Some(std::time::Instant::now());
        }
        local.permits.remove(&id);
    }
}

enum Outcome {
    Completed,
    Paused,
}

fn trace_error(issue: &Issue) -> &'static str {
    match issue {
        Issue::Cancelled | Issue::Interrupted => "interrupted",
        Issue::Credentials => "permission",
        Issue::TooLarge => "limit",
        Issue::Rejected | Issue::BadResponse | Issue::Empty => "provider",
        Issue::Stale => "conflict",
        Issue::Timeout | Issue::Busy | Issue::Unavailable | Issue::Storage => issue.key(),
    }
}

fn live<'a>(shared: &'a Shared, permit: &Permit) -> Result<MutexGuard<'a, Session>, Issue> {
    let local = shared.lock().map_err(|_| Issue::Storage)?;
    if permit.cancelled.load(Ordering::Acquire) {
        return Err(Issue::Cancelled);
    }
    Ok(local)
}

fn sleep_cancellable(permit: &Permit, duration: std::time::Duration) -> Result<(), Issue> {
    let deadline = std::time::Instant::now() + duration;
    loop {
        if permit.cancelled.load(Ordering::Acquire) {
            return Err(Issue::Cancelled);
        }
        let now = std::time::Instant::now();
        if now >= deadline {
            return Ok(());
        }
        let step = (deadline - now).min(std::time::Duration::from_millis(100));
        std::thread::sleep(step);
    }
}

fn wait_for_slot(
    conn: &mut Connection,
    shared: &Shared,
    job: &Job,
    inputs: &Inputs,
    permit: &Permit,
    device: bool,
    delay: std::time::Duration,
) -> Result<Option<Outcome>, Issue> {
    let id = &job.task.id;
    loop {
        let mut local = live(shared, permit)?;
        let remaining = local
            .last_request
            .map_or(std::time::Duration::ZERO, |last| {
                delay.saturating_sub(last.elapsed())
            });
        if !device && !remaining.is_zero() {
            drop(local);
            sleep_cancellable(permit, remaining.min(std::time::Duration::from_millis(100)))?;
            continue;
        }
        let tx = conn.transaction()?;
        if !job.task.foreground && queue::paused(&tx)? {
            tx.execute(
                "UPDATE translation_jobs SET status='queued' WHERE id=?1 AND owner=?2 AND status='running'",
                params![id, job.owner],
            )?;
            tx.commit()?;
            return Ok(Some(Outcome::Paused));
        }
        job.current(&tx, inputs)?;
        tx.commit()?;
        if !device {
            local.last_request = Some(std::time::Instant::now());
        }
        return Ok(None);
    }
}

const MAX_RETRY_AFTER: std::time::Duration = std::time::Duration::from_secs(60);

fn invoke_provider(
    inputs: &Inputs,
    texts: &[&str],
    permit: &Permit,
    device: bool,
) -> Result<Vec<String>, provider::ProviderError> {
    let trace = permit
        .trace
        .as_ref()
        .filter(|_| !device)
        .map(|pending| pending.scope.child(Layer::Http, "translation"));
    let response = provider::translate(&inputs.server, texts, permit.key.trim(), &permit.cancelled);
    if let Some(trace) = trace {
        // UTF-8 text bytes only. Provider envelopes can contain credentials.
        trace.finish(
            response.as_ref().err().map(|err| trace_error(&err.issue)),
            Metrics {
                request_bytes: Some(texts.iter().map(|text| text.len() as u64).sum()),
                response_bytes: response
                    .as_ref()
                    .ok()
                    .map(|parts| parts.iter().map(|part| part.len() as u64).sum()),
                ..Metrics::default()
            },
        );
    }
    response
}

fn retry_backoff(
    error: &provider::ProviderError,
    attempt: u8,
    min_delay: std::time::Duration,
) -> Option<std::time::Duration> {
    if error.issue == Issue::Busy
        && attempt < 3
        && let Some(retry_after) = error.retry_after
    {
        return Some(retry_after.min(MAX_RETRY_AFTER).max(min_delay));
    }
    let base_ms = match (error.issue, attempt) {
        (Issue::Busy, 0) => 2_000,
        (Issue::Busy, 1) => 5_000,
        (Issue::Busy, 2) => 10_000,
        (Issue::Timeout | Issue::Unavailable, 0) => 1_500,
        (Issue::Timeout | Issue::Unavailable, 1) => 4_000,
        (Issue::BadResponse, 0) => 1_000,
        _ => return None,
    };
    Some(std::time::Duration::from_millis(base_ms).max(min_delay))
}

fn sleep_for_retry(
    conn: &mut Connection,
    shared: &Shared,
    job: &Job,
    permit: &Permit,
    duration: std::time::Duration,
) -> Result<Option<Outcome>, Issue> {
    if job.task.foreground || duration <= std::time::Duration::from_millis(500) {
        sleep_cancellable(permit, duration)?;
        return Ok(None);
    }
    let deadline = std::time::Instant::now() + duration;
    loop {
        let now = std::time::Instant::now();
        if now >= deadline {
            return Ok(None);
        }
        let chunk = (deadline - now).min(std::time::Duration::from_millis(500));
        sleep_cancellable(permit, chunk)?;
        let _local = live(shared, permit)?;
        let tx = conn.transaction()?;
        if queue::paused(&tx)? {
            tx.execute(
                "UPDATE translation_jobs SET status='queued' WHERE id=?1 AND owner=?2 AND status='running'",
                params![job.task.id, job.owner],
            )?;
            tx.commit()?;
            return Ok(Some(Outcome::Paused));
        }
        tx.commit()?;
    }
}

struct ModelSliceContext<'a> {
    shared: &'a Shared,
    job: &'a Job,
    inputs: &'a Inputs,
    permit: &'a Permit,
    delay: std::time::Duration,
}

fn translate_model_slice(
    conn: &mut Connection,
    ctx: &ModelSliceContext<'_>,
    texts: &[&str],
    depth: u8,
) -> Result<Result<Vec<String>, Outcome>, provider::ProviderError> {
    let mut attempt: u8 = 0;
    loop {
        if let Some(paused) = wait_for_slot(
            conn, ctx.shared, ctx.job, ctx.inputs, ctx.permit, false, ctx.delay,
        )? {
            return Ok(Err(paused));
        }
        match invoke_provider(ctx.inputs, texts, ctx.permit, false) {
            Ok(values) => return Ok(Ok(values)),
            Err(error) => {
                // Adaptive batch halving: if a multi-paragraph AI batch fails
                // with a count/format mismatch or payload limit, split in half
                // and translate each half independently so the chapter succeeds.
                if matches!(error.issue, Issue::BadResponse | Issue::TooLarge)
                    && texts.len() > 1
                    && depth < 5
                {
                    let mid = texts.len() / 2;
                    let mut combined = Vec::with_capacity(texts.len());
                    for part in [&texts[..mid], &texts[mid..]] {
                        match translate_model_slice(conn, ctx, part, depth + 1)? {
                            Ok(values) => combined.extend(values),
                            Err(paused) => return Ok(Err(paused)),
                        }
                    }
                    return Ok(Ok(combined));
                }
                if let Some(wait) = retry_backoff(&error, attempt, ctx.delay) {
                    attempt += 1;
                    if let Some(paused) =
                        sleep_for_retry(conn, ctx.shared, ctx.job, ctx.permit, wait)?
                    {
                        return Ok(Err(paused));
                    }
                    continue;
                }
                return Err(error);
            }
        }
    }
}

fn execute(
    conn: &mut Connection,
    shared: &Shared,
    id: &str,
    permit: &Permit,
) -> Result<Outcome, provider::ProviderError> {
    let (job, inputs, rules) = {
        let local = live(shared, permit)?;
        let tx = conn.transaction()?;
        let job = queue::job(&tx, id)?;
        if job.task.status != Status::Running || job.owner != local.owner {
            return Err(Issue::Cancelled.into());
        }
        let speech = local.views.get(id).and_then(|view| view.speech.as_deref());
        let inputs = job.load(&tx, speech)?;
        let rules =
            reading_rules::rules_in(&tx, Some(job.task.book_id)).map_err(|_| Issue::Storage)?;
        tx.commit()?;
        (job, inputs, rules)
    };
    let prepared = apply(
        &rules,
        job.task.book_id,
        &inputs.original,
        job.task.use_glossary,
    )
    .map_err(|code| match code.as_str() {
        "rules.tooLong" | "rules.expansion" | "rules.complexity" | "rules.limit" => Issue::TooLarge,
        _ => Issue::Unavailable,
    })?;
    let hash = source_hash(&prepared);
    let mut plan = Plan::for_server(prepared, &inputs.server)?;
    let device = inputs.server.on_device();
    let smart_model = !device && inputs.server.uses_model();
    let delay = std::time::Duration::from_millis(
        inputs
            .server
            .tuning
            .as_ref()
            .map_or(0, |t| u64::from(t.delay_ms)),
    );
    {
        let local = live(shared, permit)?;
        resume(conn, &local, &job, &mut plan, &hash)?;
    }
    let slice_ctx = ModelSliceContext {
        shared,
        job: &job,
        inputs: &inputs,
        permit,
        delay,
    };
    while let Some(texts) = plan.next() {
        let response = if smart_model {
            match translate_model_slice(conn, &slice_ctx, &texts, 0)? {
                Ok(values) => values,
                Err(paused) => return Ok(paused),
            }
        } else {
            if let Some(paused) = wait_for_slot(conn, shared, &job, &inputs, permit, device, delay)?
            {
                return Ok(paused);
            }
            invoke_provider(&inputs, &texts, permit, device)?
        };
        let index = plan.done();
        let fragment = plan.accept(response)?;
        let mut local = live(shared, permit)?;
        checkpoint(conn, &mut local, &job, index, fragment)?;
    }
    let output = plan.finish()?;
    let mut local = live(shared, permit)?;
    publish(conn, &mut local, job, inputs, output)?;
    Ok(Outcome::Completed)
}

fn resume(
    conn: &mut Connection,
    local: &Session,
    job: &Job,
    plan: &mut Plan,
    hash: &str,
) -> Result<(), Issue> {
    let task = &job.task;
    if job
        .plan_hash
        .as_deref()
        .is_some_and(|prior| prior != hash || task.total != plan.total())
    {
        return Err(Issue::Stale);
    }
    if task.done > 0 && job.plan_hash.is_none() {
        return Err(Issue::Storage);
    }
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if task.foreground {
        for fragment in &local
            .views
            .get(&task.id)
            .ok_or(Issue::Interrupted)?
            .fragments
        {
            plan.resume(fragment)?;
        }
    } else {
        let mut stmt = tx.prepare(
            "SELECT part,body FROM translation_fragments WHERE job_id=?1 ORDER BY part LIMIT 257",
        )?;
        let mut rows = stmt.query([&task.id])?;
        while let Some(row) = rows.next()? {
            if row.get::<_, u32>(0)? != plan.done() {
                return Err(Issue::Storage);
            }
            plan.resume(row.get_ref(1)?.as_str().map_err(|_| Issue::Storage)?)?;
        }
    }
    if plan.done() != task.done {
        return Err(Issue::Storage);
    }
    if tx.execute(
        "UPDATE translation_jobs SET total=?1,plan_hash=?2 WHERE id=?3 AND owner=?4 AND status='running'",
        params![plan.total(), hash, task.id,job.owner],
    )? != 1
    {
        return Err(Issue::Cancelled);
    }
    tx.commit()?;
    Ok(())
}

fn checkpoint(
    conn: &mut Connection,
    local: &mut Session,
    job: &Job,
    index: u32,
    fragment: &str,
) -> Result<(), Issue> {
    let id = &job.task.id;
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if tx.execute(
        "UPDATE translation_jobs SET done=done+1,touched_at=unixepoch()
         WHERE id=?1 AND owner=?3 AND status='running' AND done=?2",
        params![id, index, job.owner],
    )? != 1
    {
        return Err(Issue::Cancelled);
    }
    if !job.task.foreground {
        tx.execute(
            "INSERT INTO translation_fragments(job_id,part,body) VALUES(?1,?2,?3)",
            params![id, index, fragment],
        )?;
    }
    tx.commit()?;
    if job.task.foreground {
        local
            .views
            .get_mut(id)
            .ok_or(Issue::Interrupted)?
            .fragments
            .push(fragment.to_owned());
    }
    Ok(())
}

fn publish(
    conn: &mut Connection,
    local: &mut Session,
    job: Job,
    inputs: Inputs,
    output: String,
) -> Result<(), Issue> {
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    job.current(&tx, &inputs)?;
    let task = job.task;
    let mut saved = false;
    let mut issue = None;
    let output = if let Some(chapter_index) = task.chapter_index {
        let entry = TranslationRecord {
            book_id: task.book_id,
            chapter_index,
            title: task.title,
            source_lang: inputs.server.source,
            target_lang: inputs.server.target,
            source_hash: job.source_hash,
            text: output,
            updated_at_ms: tx.query_row(
                "SELECT CAST(unixepoch('subsec')*1000 AS INTEGER)",
                [],
                |r| r.get(0),
            )?,
        };
        match save(&tx, &entry) {
            Ok(()) => {
                if tx.execute(
                    "INSERT INTO translation_attribution(book_id,ordinal,engine_id,job_id,foreground)
                     VALUES(?1,?2,?3,?4,?5)",
                    params![
                        entry.book_id,
                        chapter_index,
                        engine_id(&inputs.server.provider),
                        task.id,
                        task.foreground,
                    ],
                )? != 1
                {
                    return Err(Issue::Storage);
                }
                saved = true;
            }
            Err(error @ (Issue::Storage | Issue::TooLarge))
                if task.foreground && !tx.is_autocommit() =>
            {
                issue = Some(error.key());
            }
            Err(error) => return Err(error),
        }
        entry.text
    } else {
        output
    };
    if tx.execute(
        "UPDATE translation_jobs SET status='completed',saved=?1,issue=?2
         WHERE id=?3 AND status='running' AND done=total",
        params![saved, issue, task.id],
    )? != 1
    {
        return Err(Issue::Cancelled);
    }
    tx.execute(
        "DELETE FROM translation_fragments WHERE job_id=?1",
        [&task.id],
    )?;
    tx.commit()?;
    if task.foreground {
        let view = local.views.get_mut(&task.id).ok_or(Issue::Interrupted)?;
        view.speech = None;
        view.fragments.clear();
        view.result = Some(output);
    }
    Ok(())
}

fn save(conn: &Connection, entry: &TranslationRecord) -> Result<(), Issue> {
    if entry.text.len() > MAX_TEXT_BYTES {
        return Err(Issue::TooLarge);
    }
    entry.validate().map_err(|_| Issue::Storage)?;
    if !translations::store(conn, entry, true).map_err(|_| Issue::Storage)? {
        return Err(Issue::Stale);
    }
    Ok(())
}

// IReader's AutoShareTranslationUseCase uses TranslateEngine.valueOf(id).lowercase().
// Never persist the endpoint, custom model or provider-supplied display name here.
fn engine_id(provider: &str) -> &'static str {
    match provider {
        "mlKit" => "google ml kit (offline)",
        "googleTranslate" => "google translate (free)",
        "geminiNano" => "gemini nano (offline)",
        "claude" => "claude ai (anthropic)",
        "gemini" => "google gemini",
        "openAi" => "openai (chatgpt)",
        "deepSeek" => "deepseek ai",
        "openRouter" => "openrouter ai",
        "nvidia" => "nvidia nim",
        "ollama" => "ollama (local llm)",
        "libreTranslate" => "libretranslate",
        "huggingFace" => "ai translation (no api key)",
        "deepL" => "omnira deepl",
        "openAiCompatible" => "omnira openai compatible",
        _ => "omnira unknown",
    }
}

#[cfg(test)]
mod attribution_tests;

#[cfg(test)]
mod retry_tests {
    use super::{MAX_RETRY_AFTER, provider::ProviderError, retry_backoff};
    use crate::domain::translation_service::TranslationIssue as Issue;
    use std::time::Duration;

    #[test]
    fn retry_backoff_honors_retry_after_within_safe_bounds() {
        let busy = |retry_after| ProviderError {
            issue: Issue::Busy,
            retry_after,
            http_status: Some(429),
            detail: None,
        };
        assert_eq!(
            retry_backoff(&busy(Some(Duration::from_secs(7))), 0, Duration::ZERO),
            Some(Duration::from_secs(7))
        );
        assert_eq!(
            retry_backoff(&busy(Some(Duration::from_millis(300))), 1, Duration::ZERO),
            Some(Duration::from_millis(300))
        );
        assert_eq!(
            retry_backoff(&busy(Some(Duration::from_secs(900))), 0, Duration::ZERO),
            Some(MAX_RETRY_AFTER)
        );
        assert_eq!(
            retry_backoff(&busy(Some(Duration::ZERO)), 0, Duration::from_millis(250)),
            Some(Duration::from_millis(250))
        );
        // Attempt limit still applies even with Retry-After.
        assert_eq!(
            retry_backoff(&busy(Some(Duration::from_secs(1))), 3, Duration::ZERO),
            None
        );
        // Missing Retry-After falls back to fixed exponential steps.
        assert_eq!(
            retry_backoff(&busy(None), 0, Duration::ZERO),
            Some(Duration::from_secs(2))
        );
        assert_eq!(
            retry_backoff(&busy(None), 1, Duration::ZERO),
            Some(Duration::from_secs(5))
        );
        assert_eq!(
            retry_backoff(&busy(None), 2, Duration::ZERO),
            Some(Duration::from_secs(10))
        );
        // Auth errors never retry.
        assert_eq!(
            retry_backoff(&ProviderError::from(Issue::Credentials), 0, Duration::ZERO),
            None
        );
    }
}
