//! Independent, ordered HTTP and rendered-page responses. Both read only
//! synthetic fixture bytes. Neither has a client, browser or live fallback.
mod access;
mod difference;
mod fixtures;
mod operations;
mod playback;

use super::{Options, Result, manifest};
use omnira_source_host::capabilities::{Negotiation, PLAYBACK_PROVIDERS, PLAYBACK_STEPS};
use omnira_source_host::http::{HttpTransport, RawHttpResponse, Url};
use omnira_source_host::policy::NetworkPolicy;
use omnira_source_host::protocol::{HostHttpResponse, HostWebViewRequest};
use omnira_source_host::runtime::{
    CompiledSource, SourceContext, WasmSourceHost, guest_code, sha256_hex,
};
use omnira_source_host::webview::{
    UnavailableWebView, WEBVIEW_REQUIRED_MARKER, WebViewFetcher, WebViewResult,
};
use serde_json::{Value, json};
use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[derive(Clone)]
struct Reply {
    url: Url,
    origin: String,
    method: String,
    status: u16,
    headers: Vec<(String, String)>,
    expected: fixtures::ExpectedRequest,
    body: Vec<u8>,
}

#[derive(Default)]
struct State {
    replies: VecDeque<Reply>,
    webview: Option<VecDeque<fixtures::Rendered>>,
    mismatch: bool,
    trace: Vec<Value>,
    request_ids: Option<Vec<String>>,
}

impl State {
    fn unused(&self) -> usize {
        self.replies.len() + self.webview.as_ref().map_or(0, VecDeque::len)
    }
}

#[derive(Default)]
struct Offline(Mutex<State>);

/// Keep each side's compiled modules between contract review and replay.
/// A separate transport prevents one module from consuming the other's replies.
pub(super) struct Sandbox {
    pub(super) host: WasmSourceHost,
    transport: Arc<Offline>,
}

impl Default for Sandbox {
    fn default() -> Self {
        let transport = Arc::new(Offline::default());
        let host = WasmSourceHost::new(transport.clone(), transport.clone());
        Self { host, transport }
    }
}

impl WebViewFetcher for Offline {
    fn fetch(&self, request: &HostWebViewRequest) -> std::result::Result<WebViewResult, String> {
        let mut state = self.0.lock().map_err(|_| "source.unavailable")?;
        if state.webview.is_none() {
            return UnavailableWebView.fetch(request);
        }
        let page = state
            .webview
            .as_mut()
            .and_then(VecDeque::pop_front)
            .filter(|page| page.matches(request));
        // The role is part of the private comparison identity. Never display
        // URL, wait selector, response body or the request fingerprint.
        if let Some(keys) = state.request_ids.as_mut().filter(|v| v.len() < 32) {
            if page.is_some() {
                let identity = ("webview", request);
                keys.push(sha256_hex(
                    &serde_json::to_vec(&identity).map_err(|_| "source.invalid")?,
                ));
            } else {
                // A rejected selector is unbounded. Never serialize it again.
                keys.push("unexpectedWebView".into());
            }
        }
        if state.trace.len() < 32 {
            state
                .trace
                .push(json!({"role":"webview", "status":page.as_ref().map(|_| 200)}));
        }
        let Some(page) = page else {
            state.mismatch = true;
            return Err("source.invalid_response".into());
        };
        Ok(WebViewResult {
            response: HostHttpResponse {
                status: 200,
                final_url: page.url,
                headers: BTreeMap::from([("content-type".into(), "text/html".into())]),
                body: page.html,
            },
            cookies: Vec::new(),
        })
    }
}

impl HttpTransport for Offline {
    fn offline_replay(&self) -> bool {
        true
    }

    fn websocket_window(
        &self,
        request: &omnira_source_host::http::ControlledRequest<'_>,
        max_messages: u8,
        authorized: &dyn Fn() -> bool,
    ) -> std::result::Result<Vec<String>, String> {
        if !authorized() {
            return Err("source.permission".into());
        }
        // WSS replies encode only a bounded array of synthetic text frames.
        let reply = self.send_once(request.url, "WSS", &[], None, request.timeout, 512 * 1024)?;
        let mut messages: Vec<String> =
            serde_json::from_slice(&reply.body).map_err(|_| "source.invalid_response")?;
        messages.truncate(usize::from(max_messages));
        Ok(messages)
    }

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
            reply.url == *url
                && reply.method == method
                && reply.body.len() <= max_bytes
                && reply.expected.matches(headers, body)
        });
        let safe_method = match method {
            "GET" | "POST" | "HEAD" | "PUT" | "PATCH" | "DELETE" | "WSS" => method,
            _ => "other",
        };
        // Compare private headers and request bodies only in memory. Never
        // print the resulting fingerprints, even in a redacted trace.
        if let Some(keys) = state.request_ids.as_mut().filter(|v| v.len() < 32) {
            let mut fields: Vec<_> = headers
                .iter()
                .map(|(key, value)| (key.to_ascii_lowercase(), value))
                .collect();
            fields.sort_by(|a, b| a.0.cmp(&b.0));
            let identity = (method, url.as_str(), fields, body.map(sha256_hex));
            keys.push(sha256_hex(
                &serde_json::to_vec(&identity).map_err(|_| "source.invalid")?,
            ));
        }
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
            headers: reply.headers,
            body: reply.body,
        })
    }
}

pub(super) fn public_error(error: &str) -> &'static str {
    if error.contains(WEBVIEW_REQUIRED_MARKER) {
        return "source.verification";
    }
    match error {
        "catalog.limit" => "catalog.limit",
        "catalog.invalid" => "catalog.invalid",
        "source.invalid" => "source.invalid",
        "page.permission" => "page.permission",
        _ => {
            let code = guest_code(error);
            // A runtime trap must never satisfy a case expecting a guest
            // validation error. The host already sanitizes guest errors.
            if code == error {
                code
            } else {
                "source.execution"
            }
        }
    }
}

fn selected_cases(
    options: &Options<'_>,
    path: &str,
    test: bool,
) -> Result<(String, Vec<fixtures::Case>)> {
    let (source, mut cases) = fixtures::load(path, test)?;
    if options.get("--source").is_some_and(|id| id != source) {
        return Err("fixture source does not match --source");
    }
    if let Some(name) = options.get("--case") {
        cases.retain(|case| case.name == name);
        if cases.is_empty() {
            return Err("no matching case in the selected fixture file");
        }
    }
    Ok((source, cases))
}

struct Session<'a> {
    bytes: &'a [u8],
    id: String,
    origins: Vec<String>,
    features: Negotiation,
    digest: String,
    preferences: Option<Arc<omnira_source_host::preferences::Schema>>,
    host: WasmSourceHost,
    compiled: CompiledSource,
    offline: Arc<Offline>,
    remaining_catalog_calls: usize,
}

struct Outcome {
    result: Result<Value>,
    issue: Option<&'static str>,
    settings: BTreeMap<String, String>,
    state: State,
}

impl Sandbox {
    fn session<'a>(
        &self,
        bytes: &'a [u8],
        source: Option<&str>,
        cases: &[fixtures::Case],
    ) -> Result<Session<'a>> {
        let host = match source {
            Some(id) => self
                .host
                .for_source(id)
                .map_err(|_| "invalid source selection")?,
            None => self.host.clone(),
        };
        let contract = manifest::inspect(&host, bytes)?;
        let id = contract.review.manifest.id;
        if source.is_some_and(|expected| id != expected) {
            return Err("selected source does not match the module identity");
        }
        let host = host
            .for_source(&id)
            .map_err(|_| "invalid source selection")?;
        let compiled = host
            .prepare(bytes)
            .map_err(|_| "cannot prepare this WASM module")?;
        let origins = contract.origins;
        if cases.iter().any(|case| case.request.provider())
            && !contract
                .features
                .enabled
                .iter()
                .any(|c| c.id == PLAYBACK_PROVIDERS && c.version == 1)
        {
            return Err("playbackProvider requires a negotiated source.playback_providers v1");
        }
        if cases
            .iter()
            .any(|case| case.request.provider() && case.replies.len() > 2)
            && !contract
                .features
                .enabled
                .iter()
                .any(|c| c.id == PLAYBACK_STEPS && c.version == 1)
        {
            return Err("multi-step provider replay requires negotiated host.playback_steps v1");
        }
        if cases.iter().any(|case| {
            // The separately reviewed provider fixture has one public origin
            // and no catalog access. It cannot add origins to ordinary cases.
            let allowed = if case.request.scoped_grants() {
                &case.grants
            } else {
                &origins
            };
            // A trusted built-in provider may also answer from other public
            // origins, as in the app. Its fixture shape is checked separately.
            case.replies
                .iter()
                .any(|reply| !case.request.provider() && !allowed.contains(&reply.origin))
                || case
                    .webview
                    .iter()
                    .flatten()
                    .any(|page| !origins.contains(&page.origin))
                || (!case.request.scoped_grants()
                    && case.grants.iter().any(|grant| !origins.contains(grant)))
                || case
                    .access
                    .origins
                    .keys()
                    .any(|origin| !origins.contains(origin))
        }) {
            return Err(
                "offline response or synthetic grant origin is absent from the selected manifest",
            );
        }
        Ok(Session {
            bytes,
            id,
            origins,
            features: contract.features,
            host,
            compiled,
            offline: self.transport.clone(),
            preferences: contract.settings,
            digest: sha256_hex(bytes),
            remaining_catalog_calls: 256,
        })
    }
}

impl Session<'_> {
    fn play(&mut self, case: &fixtures::Case, compare: bool) -> Result<Outcome> {
        const LOCK: &str = "offline replay interrupted";
        // A resolver may return assets on a different provider origin. Limit
        // those descriptors to this case, even if the manifest declares more.
        let resolver = matches!(&case.request, operations::Command::Resolve(_));
        let approved = if case.request.scoped_grants() {
            case.grants.clone()
        } else if resolver {
            self.origins
                .iter()
                .filter(|origin| {
                    case.grants.contains(origin)
                        || case.replies.iter().any(|r| &r.origin == *origin)
                })
                .cloned()
                .collect()
        } else {
            self.origins.clone()
        };
        *self.offline.0.lock().map_err(|_| LOCK)? = State {
            replies: case.replies.clone(),
            webview: case.webview.clone(),
            request_ids: compare.then(Vec::new),
            ..State::default()
        };
        // No DNS for the in-memory transport. Provider cases get only their
        // reviewed site. All other cases remain limited to manifest origins.
        let policy = if case.request.scoped_grants() {
            // Same as the app: a built-in provider is trusted to reach any
            // public HTTPS origin, for example a moved site's new address.
            // The in-memory transport still answers only fixtures.
            NetworkPolicy::strict(approved).with_allow_public_https(case.request.provider())
        } else {
            NetworkPolicy::for_local_test(approved)
        };
        let mut ctx = SourceContext::new(policy);
        ctx.limits.max_requests = ctx.limits.max_requests.min(32);
        if !resolver {
            if let Some(primary) = ctx.policy.approved_origins.first() {
                ctx.settings.insert("base_url".into(), primary.clone());
            }
            case.preferences
                .apply(self.preferences.as_deref(), &mut ctx.settings)?;
        } else if matches!(
            &case.request,
            operations::Command::Resolve(operations::Resolution::PlaybackIndex(..))
        ) {
            let supported = self.features.enabled.iter().any(|c| {
                c.id == omnira_source_host::capabilities::PLAYBACK_SWITCHES && c.version == 1
            });
            case.preferences.apply_index(
                supported,
                self.preferences.as_deref(),
                &mut ctx.settings,
            )?;
        }
        let host = if matches!(&case.request, operations::Command::ReaderFilters(_)) {
            self.host.clone()
        } else {
            let reader = case.access.session(&self.id, &self.digest);
            self.host
                .replay_session(reader)
                .map_err(|_| "offline session unavailable")?
        };
        let result = case.request.execute(
            &host,
            &self.compiled,
            &self.id,
            self.bytes,
            &mut ctx,
            &mut self.remaining_catalog_calls,
        );
        let state = std::mem::take(&mut *self.offline.0.lock().map_err(|_| LOCK)?);
        // A suite budget is never an expected guest failure.
        if result
            .as_ref()
            .is_err_and(|error| error == operations::CATALOG_BUDGET)
        {
            return Err(operations::CATALOG_BUDGET);
        }
        let result = result.map_err(|error| public_error(&error));
        let issue = if state.mismatch {
            Some("unexpectedRequest")
        } else if state.unused() != 0 {
            Some("unusedResponses")
        } else {
            match &result {
                Ok(value) if value["kind"] != case.request.response_kind() => {
                    Some("unexpectedResponseKind")
                }
                Ok(_) if case.error.is_some() => Some("missingExpectedError"),
                Ok(value)
                    if case
                        .expect
                        .as_ref()
                        .is_some_and(|v| !fixtures::matches_value(v, value)) =>
                {
                    Some("expectationMismatch")
                }
                Err(code) if case.error.as_deref() != Some(*code) => Some("unexpectedError"),
                _ => None,
            }
        };
        Ok(Outcome {
            result,
            issue,
            settings: ctx.settings,
            state,
        })
    }
}

pub(super) fn compare(
    previous: (&Sandbox, &[u8]),
    proposed: (&Sandbox, &[u8]),
    options: &Options<'_>,
    path: &str,
) -> Result<(Value, bool)> {
    let (source, cases) = selected_cases(options, path, true)?;
    let from = options.get("--previous-source").unwrap_or(&source);
    let mut old = previous.0.session(previous.1, Some(from), &cases)?;
    let mut new = proposed.0.session(proposed.1, Some(&source), &cases)?;
    // Drop both raw results at the end of each iteration. Only sanitized
    // counters and flags survive into the report.
    let mut reports = Vec::with_capacity(cases.len());
    let mut changed = 0usize;
    let mut failed = 0usize;
    for case in &cases {
        let mut a = old.play(case, true)?;
        let mut b = new.play(case, true)?;
        let changes = difference::changes(&mut a, &mut b);
        let status = if !changes.is_empty() {
            changed += 1;
            "changed"
        } else if a.issue.is_some() || b.issue.is_some() {
            "invalid"
        } else {
            "unchanged"
        };
        if status != "unchanged" {
            failed += 1;
        }
        reports.push(json!({
            "name":case.name, "operation":case.request.name(), "status":status,
            "changes":changes, "previous":difference::summary(&a), "proposed":difference::summary(&b),
        }));
    }
    Ok((
        json!({
            "previousSource":old.id, "proposedSource":new.id, "total":reports.len(),
            "passed":reports.len() - failed, "failed":failed, "changed":changed,
            "cases":reports,
        }),
        failed != 0,
    ))
}

pub(super) fn run(bytes: &[u8], options: &Options<'_>, test: bool) -> Result<()> {
    let (source, cases, scope) = if let Some(path) = options.get("--cases") {
        let (source, cases) = selected_cases(options, path, test)?;
        (Some(source), cases, "offlineCases")
    } else {
        (
            options.get("--source").map(str::to_owned),
            fixtures::smoke(),
            "manifestListingsFiltersOnly",
        )
    };
    let mut session = Sandbox::default().session(bytes, source.as_deref(), &cases)?;
    let mut results = Vec::new();
    let mut failures = 0usize;
    for case in cases {
        let Outcome {
            result,
            state,
            issue,
            ..
        } = session.play(&case, false)?;
        let mut out = json!({"name":case.name, "operation":case.request.name()});
        if options.get("--trace").is_some()
            && let Some(detail) =
                playback::summary(&case.request, &session.features, &result, &state.trace)
        {
            out["playback"] = detail;
        }
        match result {
            Ok(value) => {
                let encoded = serde_json::to_vec(&value).map_err(|_| "invalid guest result")?;
                out["kind"] = json!(case.request.response_kind());
                out["resultBytes"] = encoded.len().into();
                out["resultSha256"] = sha256_hex(&encoded).into();
            }
            Err(code) => out["error"] = code.into(),
        }
        if issue == Some("unusedResponses") {
            out["unused"] = state.unused().into();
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
    println!(
        "{}",
        json!({
            "source":session.id,"sha256":session.compiled.sha256(),"bytes":bytes.len(),"scope":scope,
            "passed":results.len() - failures, "failed":failures, "cases":results,
        })
    );
    if failures > 0 {
        return Err(
            "offline replay failed. Review each failure and use --trace for redacted request details",
        );
    }
    Ok(())
}
