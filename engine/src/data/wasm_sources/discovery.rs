//! Selection-bound, explicitly interactive source discovery. Reading a
//! schema never runs a search or gives a guest cookies, settings or network.
mod pending;
mod projection;

use super::jobs::{self, Job};
use super::{
    NetworkPolicy, SourceContext, SourceInstaller, WasmSourceSelection, access, health, host,
    is_valid_source_id, resolution::book, sha256_hex, source_guard, source_write_guard,
    verified_marker,
};
use crate::{
    data::{telemetry::Layer, trace_scope},
    domain::discovery::{DiscoveryPage, DiscoveryRequest, DiscoverySchema},
};
use nextreader_source_host::{
    discovery::{Query, Request, Response, Schema},
    webview::WEBVIEW_REQUIRED_MARKER,
};
use pending::Continuation;
use std::{
    sync::{Arc, atomic::AtomicBool},
    time::{Duration, Instant},
};

const INVALID: &str = "source.invalid";
const STALE: &str = "source.stale";
const INVALID_REPLY: &str = "source.invalid_response";
const OPERATION: &str = "source_discovery";

fn check(dir: &str, selection: &WasmSourceSelection) -> Result<(), String> {
    if dir.is_empty()
        || dir.len() > 32768
        || !is_valid_source_id(&selection.source_id)
        || selection.expected_sha256.len() != 64
        || !selection
            .expected_sha256
            .bytes()
            .all(|c| c.is_ascii_hexdigit())
        || selection.expected_origins.is_empty()
        || selection.expected_origins.len() > 128
        || selection.expected_cover_origins.len() > 128
        || selection
            .expected_origins
            .iter()
            .chain(&selection.expected_cover_origins)
            .any(|o| o.len() > 4096)
    {
        return Err(INVALID.into());
    }
    Ok(())
}

fn failure(error: String) -> String {
    match error.as_str() {
        "catalog.stale" | "source.disabled" => STALE,
        "catalog.limit" => "source.limit",
        "catalog.storage" => "source.unavailable",
        "source.invalid"
        | "source.network"
        | "source.permission"
        | "source.verification"
        | "source.authentication"
        | "source.rate_limited"
        | "source.removed"
        | "source.unavailable"
        | "source.subscription"
        | "source.region"
        | "source.stale"
        | "source.expired"
        | "source.unsupported"
        | "source.incompatible"
        | "source.capabilities"
        | "source.limit"
        | "source.cancelled"
        | "source.timeout" => return error,
        _ => INVALID_REPLY,
    }
    .to_owned()
}

fn offline(
    source: &str,
    wasm: &[u8],
    cancelled: Arc<AtomicBool>,
) -> Result<Option<Schema>, String> {
    let mut context = SourceContext::new(NetworkPolicy::strict(Vec::new()));
    context.cancelled = cancelled;
    context.limits.max_requests = 0;
    context.limits.deadline = Duration::from_secs(3);
    match host()
        .for_source(source)?
        .discovery(wasm, &Request::schema(), &mut context)
    {
        Ok(Response::Schema(result)) => Ok(Some(result)),
        Ok(Response::Page(_)) => Err(INVALID_REPLY.into()),
        Err(error) if error == "source.unsupported" => Ok(None),
        Err(error) => Err(failure(error)),
    }
}

pub fn schema(dir: &str, selection: &WasmSourceSelection) -> Result<DiscoverySchema, String> {
    check(dir, selection)?;
    let Some(book::Snapshot {
        grant, wasm: bytes, ..
    }) = book::inspect(dir, selection, book::Area::Discovery)?
    else {
        return Ok(DiscoverySchema::default());
    };
    let result = offline(&grant.source_id, &bytes, Arc::new(AtomicBool::new(false)))?;
    grant.current()?;
    Ok(result.map(DiscoverySchema::from).unwrap_or_default())
}

pub fn cancel(
    dir: &str,
    selection: &WasmSourceSelection,
    operation_id: &str,
) -> Result<(), String> {
    check(dir, selection)?;
    jobs::cancel(dir, selection, operation_id)
}

pub fn query(
    dir: &str,
    selection: &WasmSourceSelection,
    request: DiscoveryRequest,
    operation_id: &str,
    consent: bool,
) -> Result<DiscoveryPage, String> {
    if !consent {
        return Err("source.permission".into());
    }
    check(dir, selection)?;
    let job = Job::start(dir, selection, operation_id)?;
    let source = &selection.source_id;
    let installer = SourceInstaller::new(dir);
    let (mut session, bytes, mut context) = {
        let _guard = source_guard();
        job.current()?;
        installer
            .catalog_session(source, Some(&selection.expected_sha256), false)
            .map_err(failure)?
    };
    if context.policy.approved_origins != selection.expected_origins
        || context.policy.cover_origins != selection.expected_cover_origins
    {
        return Err(STALE.into());
    }
    context.cancelled = Arc::clone(&job.0);
    let schema = offline(source, &bytes, Arc::clone(&job.0))?.ok_or("source.unsupported")?;
    job.current()?;

    let mut query = Query::from(request);
    query.validate(&schema, &context.policy)?;
    let prioritized = query.sort.is_none()
        && schema.sections.iter().any(|entry| {
            entry.key == query.section
                && !matches!(
                    entry.kind.as_str(),
                    "order" | "calendar" | "ranking" | "schedule"
                )
        });
    let preferred = if prioritized {
        query.preferred_edition.clone()
    } else {
        None
    };
    let revision = || {
        installer
            .webview_revision(source, &selection.expected_origins[0])
            .map_err(|_| STALE.to_owned())
    };
    let continuation = {
        let _guard = source_guard();
        session.verify(&installer, false).map_err(failure)?;
        Continuation::begin(dir, selection, &mut query, &revision)?
    };
    let command = Request::query(schema, query, &context.policy)?;
    let quick = command.is_suggestion();
    let deadline = Duration::from_secs(if quick { 4 } else { 20 });
    context.limits.deadline = context.limits.deadline.min(deadline);
    context.limits.max_requests = context.limits.max_requests.min(if quick { 2 } else { 16 });
    if quick {
        context.limits.max_response_bytes = context.limits.max_response_bytes.min(512 * 1024);
    }
    let runtime = access::foreground(dir)
        .for_source(source)
        .map_err(failure)?;
    job.current()?;
    let started = Instant::now();
    let result = trace_scope::measure(dir, Layer::Source, OPERATION, || {
        runtime
            .discovery(&bytes, &command, &mut context)
            .map_err(|error| {
                verified_marker(&error, session.origins().iter().map(String::as_str))
                    .unwrap_or_else(|| failure(error))
            })
            .and_then(|reply| match reply {
                Response::Page(page) => Ok(page),
                Response::Schema(_) => Err(INVALID_REPLY.into()),
            })
    });
    let elapsed = started.elapsed();
    let _guard = source_write_guard();
    job.current()?;
    let result = if elapsed > deadline {
        Err("source.timeout".into())
    } else {
        result
    };
    if result.is_ok()
        || result
            .as_ref()
            .is_err_and(|e| e.starts_with(WEBVIEW_REQUIRED_MARKER))
    {
        session.finish(&installer, &context).map_err(failure)?;
    } else {
        session.verify(&installer, true).map_err(failure)?;
    }
    let result = result.and_then(|mut response| {
        if let Some(cursor) = response.next_cursor.take() {
            response.next_cursor = Some(continuation.issue(cursor, revision()?)?);
        }
        let mut page = DiscoveryPage::from(response);
        if let Some(key) = preferred
            && page.items.iter().all(|item| item.position.is_none())
        {
            // Stable: retain source order within each edition preference group.
            page.items
                .sort_by_key(|item| item.edition.as_ref() != Some(&key));
        }
        Ok(page)
    });
    job.current()?;
    health::record(
        dir,
        source,
        &selection.expected_sha256,
        OPERATION,
        result.as_ref().err().map(String::as_str),
        elapsed,
    );
    result
}
