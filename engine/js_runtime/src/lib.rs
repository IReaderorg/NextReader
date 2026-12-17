//! Synchronous, transport-independent LNReader and IReader worker core.
//! Run only inside an externally supervised, isolated helper for third-party code.

mod contract;
mod network;
mod operation;
pub use contract::*;
use network::Network;

use rquickjs::{Context, Ctx, Function, Object, Promise, Runtime};
use serde_json::json;
use std::time::{Duration, Instant};

type Error = RuntimeError;
type Result<T> = std::result::Result<T, Error>;

/// Run one operation in a fresh VM. The caller owns the worker lifecycle.
pub fn execute(
    plugin: &Plugin<'_>,
    operation: Operation<'_>,
    limits: &Limits,
    cancellation: &Cancellation,
    broker: &mut impl Broker,
) -> Result<Output> {
    run(plugin, None, operation, limits, cancellation, broker)
}

/// Select exactly one reviewed initializer from an IReader Kotlin/JS bundle.
/// Keep 64-bit source identifiers as canonical decimal strings across the VM boundary.
pub fn execute_ireader(
    plugin: &Plugin<'_>,
    init_function: &str,
    operation: Operation<'_>,
    limits: &Limits,
    cancellation: &Cancellation,
    broker: &mut impl Broker,
) -> Result<Output> {
    let Some(name) = init_function.strip_prefix("init") else {
        return Err(Error::InvalidInput);
    };
    if name.is_empty()
        || name.len() > 124
        || name.as_bytes()[0].is_ascii_digit()
        || !name.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_')
        || plugin.id.len() > 19
        || plugin.id.starts_with('0')
        || !plugin.id.bytes().all(|c| c.is_ascii_digit())
        || plugin.id.parse::<i64>().is_err()
    {
        return Err(Error::InvalidInput);
    }
    run(
        plugin,
        Some(init_function),
        operation,
        limits,
        cancellation,
        broker,
    )
}

fn run(
    plugin: &Plugin<'_>,
    initializer: Option<&str>,
    operation: Operation<'_>,
    limits: &Limits,
    cancellation: &Cancellation,
    broker: &mut impl Broker,
) -> Result<Output> {
    if !(1 << 20..=64 << 20).contains(&limits.heap_bytes)
        || !(64 << 10..=512 << 10).contains(&limits.stack_bytes)
        || limits.timeout > Duration::from_secs(60)
        || limits.script_bytes > 4 << 20
        || limits.output_bytes > 4 << 20
        || limits.jobs > 16384
        || limits.requests > 32
        || limits.request_bytes > 128 << 10
        || limits.response_bytes > 4 << 20
        || limits.transfer_bytes > 16 << 20
    {
        return Err(Error::InvalidLimits);
    }
    let deadline = Instant::now() + limits.timeout;
    check(deadline, cancellation)?;
    if plugin.script.len() > limits.script_bytes {
        return Err(Error::ScriptTooLarge);
    }
    if plugin.id.is_empty() || plugin.id.len() > 180 || plugin.script.contains('\0') {
        return Err(Error::InvalidInput);
    }
    let (method, args) = operation.arguments()?;

    let mut network = Network::new(
        plugin.approved_origins,
        broker,
        deadline,
        cancellation,
        limits,
    )?;
    let runtime = Runtime::new().map_err(|_| Error::Script)?;
    runtime.set_memory_limit(limits.heap_bytes);
    runtime.set_max_stack_size(limits.stack_bytes);
    let stop = cancellation.clone();
    runtime.set_interrupt_handler(Some(Box::new(move || check(deadline, &stop).is_err())));
    let context = Context::full(&runtime).map_err(|_| Error::Script)?;
    let execution = context.with(|ctx| {
        let initialize: Function = ctx
            .eval(include_str!("host.js"))
            .map_err(|_| Error::Script)?;
        let url = Function::new(ctx.clone(), resolve_url).map_err(|_| Error::Script)?;
        let host: Object = initialize.call((url,)).map_err(|_| Error::Script)?;
        let (invoke, timers): (Function, Option<Function>) = if let Some(name) = initializer {
            ctx.eval::<(), _>(include_str!("ktor.js"))
                .map_err(|_| Error::Script)?;
            let timer = ctx
                .eval(include_str!("timers.js"))
                .map_err(|_| Error::Script)?;
            let install: Function = ctx
                .eval(include_str!("ireader.js"))
                .map_err(|_| Error::Script)?;
            (
                install.call((name,)).map_err(|_| Error::Script)?,
                Some(timer),
            )
        } else {
            (host.get("invoke").map_err(|_| Error::Script)?, None)
        };
        ctx.eval::<(), _>(plugin.script)
            .map_err(|_| Error::Script)?;
        let args = ctx.json_parse(args).map_err(|_| Error::InvalidInput)?;
        let promise: Promise = invoke
            .call((plugin.id, method, args, limits.output_bytes))
            .map_err(|_| Error::Script)?;
        drive(&ctx, promise, host, timers, &mut network)
    });
    check(deadline, cancellation)?;
    let output = operation.parse(&execution?)?;
    check(deadline, cancellation)?;
    Ok(output)
}

// URL resolution is a pure helper and never opens a socket.
fn resolve_url(input: rquickjs::String<'_>, base: rquickjs::String<'_>) -> Option<String> {
    let input = input.to_cstring().ok()?;
    let base = base.to_cstring().ok()?;
    if input.len() > 4096 || base.len() > 4096 {
        return None;
    }
    let resolved = if base.is_empty() {
        url::Url::parse(input.as_str()).ok()?
    } else {
        url::Url::parse(base.as_str())
            .ok()?
            .join(input.as_str())
            .ok()?
    };
    Some(
        json!({
            "href": resolved.as_str(), "origin": resolved.origin().ascii_serialization(),
            "protocol": format!("{}:",resolved.scheme()), "pathname": resolved.path(),
            "hostname": resolved.host_str().unwrap_or(""),
            "host": &resolved[url::Position::BeforeHost..url::Position::AfterPort],
            "search": resolved.query().map(|s|format!("?{s}")).unwrap_or_default(),
            "hash": resolved.fragment().map(|s|format!("#{s}")).unwrap_or_default(),
        })
        .to_string(),
    )
}

fn check(deadline: Instant, token: &Cancellation) -> Result<()> {
    if token.is_cancelled() {
        Err(Error::Cancelled)
    } else if Instant::now() >= deadline {
        Err(Error::Deadline)
    } else {
        Ok(())
    }
}

fn drive<'js>(
    ctx: &Ctx<'js>,
    promise: Promise<'js>,
    host: Object<'js>,
    timers: Option<Function<'js>>,
    network: &mut Network<'_, impl Broker>,
) -> Result<String> {
    let poll: Function = host.get("poll").map_err(|_| Error::Script)?;
    let resume: Function = host.get("resume").map_err(|_| Error::Script)?;
    let mut jobs = network.limits.jobs;
    loop {
        check(network.deadline, network.cancellation)?;
        if let Some(result) = promise.result::<rquickjs::String>() {
            let raw = result
                .map_err(|_| Error::Script)?
                .to_cstring()
                .map_err(|_| Error::Script)?;
            if raw.len() > network.limits.output_bytes {
                return Err(Error::OutputTooLarge);
            }
            return Ok(raw.as_str().to_owned());
        }
        let wire: Option<rquickjs::String> = poll.call(()).map_err(|_| Error::Script)?;
        if let Some(request) = wire {
            let raw = request.to_cstring().map_err(|_| Error::Script)?;
            if raw.len() > network.limits.request_bytes {
                return Err(Error::RequestTooLarge);
            }
            let (url, response) = network.fetch(raw.as_str())?;
            let headers =
                serde_json::to_string(&response.headers).map_err(|_| Error::InvalidResponse)?;
            let headers = ctx
                .json_parse(headers)
                .map_err(|_| Error::InvalidResponse)?;
            resume
                .call::<_, ()>((url, response.status, headers, response.body))
                .map_err(|_| Error::Script)?;
            continue;
        }
        if jobs == 0 {
            return Err(Error::JobLimit);
        }
        if ctx.execute_pending_job() {
            jobs -= 1;
            if ctx.has_exception() {
                return Err(Error::Script);
            }
            continue;
        }
        let timer = timers.as_ref().ok_or(Error::Stalled)?;
        match timer.call::<_, i32>(()).map_err(|_| Error::Script)? {
            delay if delay < 0 => return Err(Error::Stalled),
            0 => jobs -= 1,
            // Wake frequently so cancellation and the monotonic deadline win.
            delay => std::thread::sleep(Duration::from_millis(delay.min(5) as u64)),
        }
    }
}
