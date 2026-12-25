//! Controlled, ordered HTTP responses. The only transport in this module
//! reads synthetic fixture bytes. It has neither a client nor a live fallback.
mod fixtures;
mod operations;

use super::{Options, Result, manifest};
use nextreader_source_host::http::{HttpTransport, RawHttpResponse, Url};
use nextreader_source_host::policy::NetworkPolicy;
use nextreader_source_host::runtime::{SourceContext, WasmSourceHost, guest_code, sha256_hex};
use nextreader_source_host::webview::{UnavailableWebView, WEBVIEW_REQUIRED_MARKER};
use serde_json::{Value, json};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
use std::time::Duration;

struct Reply {
    url: Url,
    origin: String,
    method: String,
    status: u16,
    content_type: String,
    body: Vec<u8>,
}

#[derive(Default)]
struct State {
    replies: VecDeque<Reply>,
    mismatch: bool,
    trace: Vec<Value>,
}

#[derive(Default)]
struct Offline(Mutex<State>);

impl HttpTransport for Offline {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        _timeout: Duration,
        max_bytes: usize,
    ) -> std::result::Result<RawHttpResponse, String> {
        let mut state = self.0.lock().map_err(|_| "source.unavailable")?;
        let reply = state.replies.pop_front().filter(|reply| {
            reply.url == *url && reply.method == method && reply.body.len() <= max_bytes
        });
        let safe_method = match method {
            "GET" | "POST" | "HEAD" => method,
            _ => "other",
        };
        if state.trace.len() < 32 {
            state.trace.push(json!({
                "method":safe_method, "headerCount":headers.len(),
                "requestBytes":body.map_or(0, <[u8]>::len),
                "status":reply.as_ref().map(|r| r.status),
                "responseBytes":reply.as_ref().map(|r| r.body.len()),
            }));
        }
        let Some(reply) = reply else {
            state.mismatch = true;
            return Err("source.network".into());
        };
        Ok(RawHttpResponse {
            status: reply.status,
            headers: vec![("content-type".into(), reply.content_type)],
            body: reply.body,
        })
    }
}

fn public_error(error: &str) -> &'static str {
    if error.contains(WEBVIEW_REQUIRED_MARKER) {
        return "source.verification";
    }
    match error {
        "source.invalid" => "source.invalid",
        "page.permission" => "page.permission",
        _ => {
            let code = guest_code(error);
            // A runtime trap must never satisfy a case expecting a guest
            // validation error. The host already sanitizes guest errors.
            if code == error { code } else { "source.execution" }
        }
    }
}

pub(super) fn run(bytes: &[u8], options: &Options<'_>, test: bool) -> Result<()> {
    let (source, mut cases, scope) = if let Some(path) = options.get("--cases") {
        let (source, cases) = fixtures::load(path, test)?;
        if options.get("--source").is_some_and(|id| id != source) {
            return Err("fixture source does not match --source");
        }
        (Some(source), cases, "offlineCases")
    } else {
        (options.get("--source").map(str::to_owned), fixtures::smoke(), "manifestListingsFiltersOnly")
    };
    if let Some(name) = options.get("--case") {
        cases.retain(|case| case.name == name);
        if cases.is_empty() {
            return Err("no matching case in the selected fixture file");
        }
    }

    let offline = Arc::new(Offline::default());
    let host = WasmSourceHost::new(offline.clone(), Arc::new(UnavailableWebView));
    let host = match source.as_deref() {
        Some(id) => host.for_source(id).map_err(|_| "invalid source selection")?,
        None => host,
    };
    let contract = manifest::inspect(&host, bytes)?;
    let id = &contract.review.manifest.id;
    let host = host.for_source(id).map_err(|_| "invalid source selection")?;
    let compiled = host.prepare(bytes).map_err(|_| "cannot prepare this WASM module")?;
    let origins = contract.origins;
    if cases.iter().any(|case| {
        case.replies.iter().any(|reply| !origins.contains(&reply.origin))
            || case.grants.iter().any(|grant| !origins.contains(grant))
    }) {
        return Err("offline response or synthetic grant origin is absent from the selected manifest");
    }
    let mut results = Vec::new();
    let mut failures = 0usize;
    for case in cases {
        const LOCK: &str = "offline replay interrupted";
        // A resolver may return assets on a different provider origin. Limit
        // those descriptors to this case, even if the manifest declares more.
        let approved = if matches!(&case.request, operations::Command::Resolve(_)) {
            origins.iter().filter(|origin| {
                case.grants.contains(origin) || case.replies.iter().any(|r| &r.origin == *origin)
            }).cloned().collect()
        } else {
            origins.clone()
        };
        *offline.0.lock().map_err(|_| LOCK)? = State {
            replies: case.replies,
            ..State::default()
        };
        // Bypass DNS solely for this in-memory transport. The manifest limits
        // the synthetic response set and cannot grant a real network origin.
        let mut ctx = SourceContext::new(NetworkPolicy::for_local_test(approved));
        ctx.limits.max_requests = ctx.limits.max_requests.min(32);
        if let Some(primary) = ctx.policy.approved_origins.first() {
            ctx.settings.insert("base_url".into(), primary.clone());
        }
        let result = case.request.execute(&host, &compiled, bytes, &mut ctx);
        let mut out = json!({"name":case.name, "operation":case.request.name()});
        let state = std::mem::take(&mut *offline.0.lock().map_err(|_| LOCK)?);
        let mut issue = match result {
            Ok(value) => {
                let encoded = serde_json::to_vec(&value).map_err(|_| "invalid guest result")?;
                out["kind"] = json!(case.request.response_kind());
                out["resultBytes"] = encoded.len().into();
                out["resultSha256"] = sha256_hex(&encoded).into();
                if value["kind"] != case.request.response_kind() {
                    Some("unexpectedResponseKind")
                } else if case.error.is_some() {
                    Some("missingExpectedError")
                } else if case.expect.as_ref().is_some_and(|v| !fixtures::matches_value(v, &value)) {
                    Some("expectationMismatch")
                } else {
                    None
                }
            }
            Err(error) => {
                let code = public_error(&error);
                out["error"] = code.into();
                (case.error.as_deref() != Some(code)).then_some("unexpectedError")
            }
        };
        if state.mismatch {
            issue = Some("unexpectedRequest");
        } else if !state.replies.is_empty() {
            issue = Some("unusedResponses");
            out["unused"] = state.replies.len().into();
        }
        out["requests"] = state.trace.len().into();
        if options.get("--trace").is_some() {
            out["trace"] = Value::Array(state.trace);
        }
        if let Some(reason) = issue {
            out["failure"] = reason.into();
            failures += 1;
        }
        out["passed"] = issue.is_none().into();
        results.push(out);
    }
    println!("{}", json!({
        "source":id,"sha256":compiled.sha256(),"bytes":bytes.len(),"scope":scope,
        "passed":results.len() - failures, "failed":failures, "cases":results,
    }));
    if failures > 0 {
        return Err("offline replay failed. Review each failure and use --trace for redacted request details");
    }
    Ok(())
}
