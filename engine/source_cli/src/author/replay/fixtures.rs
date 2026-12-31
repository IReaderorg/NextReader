use super::{
    Reply,
    operations::{Command, Resolution},
};
use crate::author::{Result, read};
use omnira_source_host::http::{Url, http_timestamp, redirect_target};
use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
use omnira_source_host::protocol::{HostWebViewRequest, SourceRequest};
use omnira_source_host::repository::is_valid_source_id;
use omnira_source_host::runtime::{
    PLAYBACK_LOOKUP_LIMIT, PLAYBACK_STEP_LIMIT, guest_code, playback_provider_title,
    playback_step_handle,
};
use serde_json::{Value, json};
use std::collections::{BTreeSet, VecDeque};
use std::path::Path;

#[cfg(test)]
mod tests;

const BAD: &str = "invalid offline cases. Use version 1, a source ID and 1–64 uniquely named cases";
const RESPONSE: &str =
    "invalid offline response. Supply an exact public HTTPS URL and synthetic body";

pub(super) struct Case {
    pub name: String,
    pub request: Command,
    pub grants: Vec<String>,
    pub access: super::access::Grants,
    pub preferences: super::access::Preferences,
    pub replies: VecDeque<Reply>,
    pub webview: Option<VecDeque<Rendered>>,
    pub expect: Option<Value>,
    pub error: Option<String>,
}

#[derive(Clone)]
pub(super) struct Rendered {
    pub origin: String,
    pub url: String,
    pub html: String,
    selector: Option<String>,
}

impl Rendered {
    fn parse(value: &Value) -> Result<Self> {
        const BAD_PAGE: &str = "use a canonical public HTTPS URL and synthetic HTML for webview";
        if !fields(value, &["url", "html", "waitSelector"]) {
            return Err(BAD_PAGE);
        }
        let raw = value["url"].as_str().ok_or(BAD_PAGE)?;
        let url = validate_public_https_url(raw).map_err(|_| BAD_PAGE)?;
        if url.as_str() != raw || url.query().is_some() {
            return Err(BAD_PAGE);
        }
        let html = value["html"]
            .as_str()
            .filter(|s| {
                s.len() <= omnira_source_host::page::MAX_BYTES
                    && !s.trim().is_empty()
                    && !s.contains('\0')
            })
            .ok_or(BAD_PAGE)?;
        let selector = value
            .get("waitSelector")
            .map(|v| {
                v.as_str()
                    .filter(|s| !s.trim().is_empty() && Self::valid_selector(s))
                    .map(str::to_owned)
                    .ok_or(BAD_PAGE)
            })
            .transpose()?;
        Ok(Self {
            origin: NetworkPolicy::canonical_origin(&url).map_err(|_| BAD_PAGE)?,
            url: raw.to_owned(),
            html: html.to_owned(),
            selector,
        })
    }

    fn valid_selector(value: &str) -> bool {
        value.len() <= 512 && !value.chars().any(char::is_control)
    }

    pub fn matches(&self, request: &HostWebViewRequest) -> bool {
        request.url == self.url
            && request
                .wait_selector
                .as_deref()
                .is_none_or(Self::valid_selector)
            && self
                .selector
                .as_ref()
                .is_none_or(|s| request.wait_selector.as_ref() == Some(s))
    }
}

pub(super) fn fields(value: &Value, allowed: &[&str]) -> bool {
    value
        .as_object()
        .is_some_and(|obj| obj.keys().all(|key| allowed.contains(&key.as_str())))
}

fn reply_url(raw: &str) -> Result<Url> {
    let url = validate_public_https_url(raw).map_err(|_| RESPONSE)?;
    if url.as_str() != raw
        || url.query_pairs().any(|(key, _)| {
            matches!(
                key.to_ascii_lowercase().as_str(),
                "token"
                    | "csrf"
                    | "csrf_token"
                    | "csrfmiddlewaretoken"
                    | "access_token"
                    | "refresh_token"
                    | "password"
                    | "secret"
                    | "client_secret"
                    | "session_id"
                    | "api_key"
                    | "apikey"
                    | "authorization"
                    | "session"
                    | "cookie"
                    | "signature"
                    | "x-amz-signature"
            )
        })
    {
        return Err(RESPONSE);
    }
    Ok(url)
}

const TEMPORARY_COOKIE: &str = "fixture=1; Path=/; Secure; HttpOnly";

fn header_map(value: Option<&Value>, response_url: Option<&Url>) -> Result<Vec<(String, String)>> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    let entries = value
        .as_object()
        .filter(|v| v.len() <= 16)
        .ok_or(RESPONSE)?;
    let mut result = Vec::new();
    for (name, value) in entries {
        let allowed = if response_url.is_some() {
            matches!(
                name.as_str(),
                "etag"
                    | "date"
                    | "last-modified"
                    | "content-length"
                    | "content-range"
                    | "accept-ranges"
                    | "cache-control"
                    | "retry-after"
                    | "x-wp-totalpages"
                    | "cf-mitigated"
                    | "location"
            )
        } else {
            matches!(
                name.as_str(),
                "accept"
                    | "accept-language"
                    | "if-range"
                    | "if-match"
                    | "if-none-match"
                    | "if-modified-since"
                    | "if-unmodified-since"
                    | "range"
                    | "content-type"
            )
        };
        let text = value.as_str().ok_or(RESPONSE)?;
        if !allowed
            || text.is_empty()
            || text.len() > 1024
            || !text.bytes().all(|v| (32..=126).contains(&v))
        {
            return Err(RESPONSE);
        }
        // Only a canonical server Date may set the synthetic publication clock.
        if name == "date"
            && (text.len() != 29 || !text.ends_with(" GMT") || http_timestamp(text).is_none())
        {
            return Err(RESPONSE);
        }
        // ABI 1 page numbers are u32. Keep zero for an empty catalog and
        // bound the wire representation too, including any leading zeroes.
        if name == "x-wp-totalpages"
            && (text.len() > 10
                || !text.bytes().all(|byte| byte.is_ascii_digit())
                || text.parse::<u32>().is_err())
        {
            return Err(RESPONSE);
        }
        if name == "cf-mitigated" && text != "challenge" {
            return Err(RESPONSE);
        }
        if name == "location" {
            // Validate the destination without rewriting the header. A guest
            // resolving a form result needs the original relative reference.
            // The broker still checks grants on every subsequent request.
            let base = response_url.ok_or(RESPONSE)?;
            let target = redirect_target(base, text).map_err(|_| RESPONSE)?;
            let url = reply_url(target.as_str())?;
            if url.query().is_some() && url.origin() != base.origin() {
                return Err(RESPONSE);
            }
        }
        result.push((name.clone(), text.to_owned()));
    }
    Ok(result)
}

#[derive(Clone, Default)]
pub(super) struct ExpectedRequest {
    headers: Vec<(String, String)>,
    body: Option<String>,
    credential: Option<String>,
    cookie: Option<bool>,
}

impl ExpectedRequest {
    fn parse(value: Option<&Value>) -> Result<Self> {
        let Some(value) = value else {
            return Ok(Self::default());
        };
        if !fields(value, &["headers", "body", "credential", "cookie"]) {
            return Err(RESPONSE);
        }
        let body = value
            .get("body")
            .map(|v| {
                v.as_str()
                    .filter(|text| text.len() <= 128 * 1024)
                    .map(str::to_owned)
                    .ok_or(RESPONSE)
            })
            .transpose()?;
        let credential = value
            .get("credential")
            .map(|v| {
                v.as_str()
                    .filter(|s| matches!(*s, "none" | "original" | "replacement"))
                    .map(str::to_owned)
                    .ok_or(RESPONSE)
            })
            .transpose()?;
        let cookie = value
            .get("cookie")
            .map(|v| v.as_bool().ok_or(RESPONSE))
            .transpose()?;
        Ok(Self {
            headers: header_map(value.get("headers"), None)?,
            body,
            credential,
            cookie,
        })
    }

    pub fn matches(&self, headers: &[(String, String)], body: Option<&[u8]>) -> bool {
        let get = |name: &str| {
            headers
                .iter()
                .find(|(k, _)| k.eq_ignore_ascii_case(name))
                .map(|(_, v)| v.as_str())
        };
        self.headers.iter().all(|(k, v)| get(k) == Some(v.as_str()))
            && self
                .body
                .as_ref()
                .is_none_or(|v| Some(v.as_bytes()) == body)
            && self.credential.as_deref().is_none_or(|v| match v {
                "original" => get("authorization") == Some("Bearer offline-original"),
                "replacement" => get("authorization") == Some("Bearer offline-replacement"),
                _ => get("authorization").is_none(),
            })
            && self
                .cookie
                .is_none_or(|want| get("cookie").is_some() == want)
    }
}

fn response(value: &Value) -> Result<Reply> {
    let raw = value["url"].as_str().ok_or(RESPONSE)?;
    let websocket = value.get("messages").is_some();
    let value_url = if websocket {
        if !fields(value, &["url", "messages"]) || raw.contains(['@', '?', '#']) {
            return Err(RESPONSE);
        }
        format!("https://{}", raw.strip_prefix("wss://").ok_or(RESPONSE)?)
    } else {
        if !fields(
            value,
            &[
                "method",
                "url",
                "status",
                "contentType",
                "body",
                "bytes",
                "expectRequest",
                "headers",
                "setSession",
                "setCsrf",
                "csrfQuery",
            ],
        ) {
            return Err(RESPONSE);
        }
        raw.to_owned()
    };
    let mut url = reply_url(&value_url)?;
    let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| RESPONSE)?;
    if websocket {
        let messages = value["messages"]
            .as_array()
            .filter(|v| v.len() <= 16)
            .ok_or(RESPONSE)?;
        let messages = messages
            .iter()
            .map(|message| {
                message
                    .as_str()
                    .filter(|s| s.len() <= 16 * 1024)
                    .map(str::to_owned)
                    .ok_or(RESPONSE)
            })
            .collect::<Result<Vec<_>>>()?;
        if messages.iter().map(String::len).sum::<usize>() > 64 * 1024 {
            return Err(RESPONSE);
        }
        url.set_scheme("wss").map_err(|_| RESPONSE)?;
        return Ok(Reply {
            url,
            origin,
            method: "WSS".into(),
            status: 101,
            headers: Vec::new(),
            expected: ExpectedRequest::default(),
            body: serde_json::to_vec(&messages).map_err(|_| RESPONSE)?,
        });
    }
    let method = match value.get("method") {
        None => "GET",
        Some(field) => field.as_str().ok_or(RESPONSE)?,
    };
    let status = match value.get("status") {
        None => 200,
        Some(field) => field.as_u64().ok_or(RESPONSE)?,
    };
    let mime = match value.get("contentType") {
        None => "text/html",
        Some(field) => field.as_str().ok_or(RESPONSE)?,
    };
    if !matches!(method, "GET" | "POST" | "HEAD" | "PUT" | "PATCH" | "DELETE")
        || !(200..=599).contains(&status)
        || mime.is_empty()
        || mime.len() > 128
        || !mime.is_ascii()
        || mime.chars().any(char::is_control)
    {
        return Err(RESPONSE);
    }
    let mut body = match (value.get("body"), value.get("bytes")) {
        (Some(text), None) => text.as_str().ok_or(RESPONSE)?.as_bytes().to_vec(),
        (None, Some(binary)) => {
            let bytes = binary
                .as_array()
                .filter(|v| v.len() <= 256 * 1024)
                .ok_or(RESPONSE)?;
            bytes
                .iter()
                .map(|v| {
                    v.as_u64()
                        .and_then(|n| u8::try_from(n).ok())
                        .ok_or(RESPONSE)
                })
                .collect::<Result<Vec<_>>>()?
        }
        _ => return Err(RESPONSE),
    };
    let mut headers = header_map(value.get("headers"), Some(&url))?;
    headers.push(("content-type".into(), mime.to_owned()));
    if value
        .get("setSession")
        .map(|v| v.as_bool().ok_or(RESPONSE))
        .transpose()?
        .unwrap_or(false)
    {
        headers.push(("set-cookie".into(), TEMPORARY_COOKIE.into()));
    }
    // Offline-only values generated here. Never put session data in the case file.
    let flag = |name: &str| -> Result<bool> {
        Ok(value
            .get(name)
            .map(|v| v.as_bool().ok_or(RESPONSE))
            .transpose()?
            .unwrap_or(false))
    };
    let bootstrap = flag("setCsrf")?;
    let query = flag("csrfQuery")?;
    if (bootstrap || query) && method != "GET" {
        return Err(RESPONSE);
    }
    const CSRF: &str = "offline_synthetic_form_v1";
    if bootstrap {
        if query
            || url.query().is_some()
            || !value["body"].is_string()
            || mime.split(';').next().map(str::trim) != Some("text/html")
            || status != 200
        {
            return Err(RESPONSE);
        }
        headers.push((
            "set-cookie".into(),
            "csrftoken=offline-synthetic-session; Path=/; Secure; HttpOnly".into(),
        ));
        let mut html = format!(r#"<script>window.CSRF_TOKEN = "{CSRF}";</script>"#).into_bytes();
        html.append(&mut body);
        body = html;
    } else if query {
        url.query_pairs_mut()
            .append_pair("csrfmiddlewaretoken", CSRF);
    }
    Ok(Reply {
        method: method.to_owned(),
        url,
        origin,
        status: status as u16,
        headers,
        body,
        expected: ExpectedRequest::parse(value.get("expectRequest"))?,
    })
}

/// An offline provider review replaces the catalog grant. Only the exact
/// selected handle can cause the host to supply a provider and public title.
fn provider(
    row: &Value,
    request: Command,
    grants: &[String],
    replies: &VecDeque<Reply>,
) -> Result<Command> {
    const SELECTION: &str = "playbackProvider needs a matching builtin resolve handle, optional public playbackTitle and one explicit HTTPS grant";
    if row.get("playbackProvider").is_none()
        && row.get("playbackTitle").is_none()
        && row.get("playbackContext").is_none()
        && row.get("playbackExchange").is_none()
        && row.get("approveWrite").is_none()
        && row.get("approveCookies").is_none()
    {
        return Ok(request);
    }
    let Command::Resolve(Resolution::Automatic(request)) = request else {
        return Err(SELECTION);
    };
    let [origin] = grants else {
        return Err(SELECTION);
    };
    let key =
        omnira_source_host::content::playback_provider_key(&request.work_key).ok_or(SELECTION)?;
    let url = validate_public_https_url(origin).map_err(|_| SELECTION)?;
    if row["playbackProvider"].as_str() != Some(key)
        || !fields(&row["request"], &["op", "version", "work_key"])
        || row.get("access").is_some()
        || NetworkPolicy::reviewable_origin(&url).as_deref() != Ok(origin.as_str())
    {
        return Err(SELECTION);
    }
    let title = row
        .get("playbackTitle")
        .map(|value| {
            value
                .as_str()
                .filter(|s| playback_provider_title(s))
                .map(str::to_owned)
                .ok_or(SELECTION)
        })
        .transpose()?;
    let exchange = match (row.get("playbackExchange"), row.get("approveWrite")) {
        (None, None) => None,
        (Some(raw), Some(approval)) => {
            let fields = serde_json::from_value(raw.clone()).map_err(|_| SELECTION)?;
            let exchange = omnira_source_host::runtime::PlaybackExchange::parse(&fields)
                .map_err(|_| SELECTION)?;
            Some((Box::new(exchange), approval.as_bool().ok_or(SELECTION)?))
        }
        _ => return Err(SELECTION),
    };
    let context = row
        .get("playbackContext")
        .map(|value| {
            let fields = serde_json::from_value(value.clone()).map_err(|_| SELECTION)?;
            omnira_source_host::runtime::PlaybackContext::parse(&fields).map_err(|_| SELECTION)
        })
        .transpose()?;
    let temporary = context
        .as_ref()
        .is_some_and(|options| options.temporary_cookies);
    let approve_cookies = match (temporary, row.get("approveCookies")) {
        (false, None) => false,
        (true, Some(flag)) if exchange.is_none() => flag.as_bool().ok_or(SELECTION)?,
        _ => {
            return Err(
                "a temporary playback jar requires a separate approveCookies decision and no exchange",
            );
        }
    };
    // Installed providers are trusted like the app treats them: an anonymous
    // lookup may use several distinct GETs and other public HTTPS origins,
    // for example to read a moved site's current address. Session and
    // exchange fixtures stay on the single reviewed origin.
    let extended = replies.len() > 2;
    let scoped = temporary || exchange.is_some();
    // Same budgets as the host runtime for this handle.
    let limit = if playback_step_handle(&request.work_key) {
        PLAYBACK_STEP_LIMIT
    } else {
        PLAYBACK_LOOKUP_LIMIT
    };
    let mut visited = BTreeSet::new();
    if extended && (scoped || replies.len() > limit as usize)
        || replies.iter().enumerate().any(|(i, reply)| {
            let post = exchange.is_some() && i == 1;
            let target_mismatch = exchange.as_ref().is_some_and(|(paths, allowed)| {
                !allowed
                    || reply.url.as_str().strip_prefix(origin)
                        != Some(if post {
                            paths.submit.as_str()
                        } else {
                            paths.bootstrap.as_str()
                        })
            });
            scoped && &reply.origin != origin
                || extended && !visited.insert(reply.url.as_str())
                || target_mismatch
                || reply.method != if post { "POST" } else { "GET" }
                || temporary && !approve_cookies
                || reply.headers.iter().any(|(name, value)| {
                    name == "set-cookie" && (!approve_cookies || value != TEMPORARY_COOKIE)
                })
                || reply
                    .url
                    .query_pairs()
                    .any(|(name, _)| name == "csrfmiddlewaretoken")
                || !post && reply.expected.body.is_some()
                || reply.expected.cookie == Some(true) && (!approve_cookies || i == 0)
                || if post {
                    reply.expected.credential.as_deref() != Some("original")
                } else {
                    reply
                        .expected
                        .credential
                        .as_deref()
                        .is_some_and(|v| v != "none")
                }
        })
    {
        return Err(if exchange.is_some() {
            "exchange fixtures require a reviewed bootstrap then POST on one origin with a synthetic original credential"
        } else {
            "use distinct anonymous GETs within the playback step limit. A temporary jar stays on the reviewed origin, and only a separately approved jar can use setSession"
        });
    }
    Ok(Command::Resolve(Resolution::Provider {
        request,
        title,
        context: context.or_else(|| exchange.as_ref().map(|_| Default::default())),
        approve_cookies,
        exchange,
    }))
}

pub(super) fn load(path: &str, test: bool) -> Result<(String, Vec<Case>)> {
    let bytes = read(Path::new(path), 4 * 1024 * 1024)?;
    let root: Value = serde_json::from_slice(&bytes).map_err(|_| BAD)?;
    let source = root["source"]
        .as_str()
        .filter(|id| is_valid_source_id(id))
        .ok_or(BAD)?;
    let cases = root["cases"].as_array().ok_or(BAD)?;
    if !fields(&root, &["version", "source", "cases"])
        || root["version"] != 1
        || !(1..=64).contains(&cases.len())
    {
        return Err(BAD);
    }
    let mut names = BTreeSet::new();
    let mut parsed = Vec::with_capacity(cases.len());
    for row in cases {
        let name = row["name"].as_str().ok_or(BAD)?;
        if !fields(
            row,
            &[
                "name",
                "request",
                "responses",
                "webview",
                "expect",
                "expectError",
                "grants",
                "playbackProvider",
                "playbackSwitches",
                "playbackTitle",
                "playbackContext",
                "playbackExchange",
                "approveWrite",
                "approveCookies",
                "access",
                "preferences",
            ],
        ) || !(1..=64).contains(&name.len())
            || !names.insert(name)
            || !name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
        {
            return Err(BAD);
        }
        let request = Command::parse(&row["request"])?;
        let access = super::access::Grants::parse(row.get("access"))?;
        let preferences = match row.get("playbackSwitches") {
            Some(value) if matches!(&request, Command::Resolve(Resolution::PlaybackIndex(..))) => {
                super::access::Preferences::index(value)?
            }
            Some(_) => return Err("playbackSwitches needs resolve v1 with role playback_index"),
            None => super::access::Preferences::parse(row.get("preferences"))?,
        };
        if matches!(&request, Command::Resolve(_))
            && (!access.origins.is_empty()
                || row.get("preferences").is_some()
                || row.get("webview").is_some())
        {
            return Err(
                "resolver fixtures must remain anonymous. Omit access, preferences and webview",
            );
        }
        if matches!(&request, Command::ReaderFilters(_))
            && (!access.origins.is_empty() || row.get("preferences").is_some())
        {
            return Err("reader_filters inspects anonymous metadata. Omit access and preferences");
        }
        let mut grants = Vec::new();
        if let Some(value) = row.get("grants") {
            let list = value.as_array().ok_or(BAD)?;
            if list.len() > 32 || !matches!(&request, Command::Resolve(_)) {
                return Err("only a resolve case may include up to 32 synthetic grants");
            }
            for entry in list {
                let raw = entry.as_str().ok_or(BAD)?;
                let url = validate_public_https_url(raw).map_err(|_| BAD)?;
                let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| BAD)?;
                if origin != raw || grants.contains(&origin) {
                    return Err("provide distinct canonical HTTPS origins for synthetic grants");
                }
                grants.push(origin);
            }
        }
        let mut replies = VecDeque::new();
        if let Some(responses) = row.get("responses") {
            let array = responses.as_array().ok_or(RESPONSE)?;
            if array.len() > 32 {
                return Err("at most 32 synthetic responses are allowed per case");
            }
            for item in array {
                replies.push_back(response(item)?);
            }
        }
        let request = provider(row, request, &grants, &replies)?;
        let webview = row
            .get("webview")
            .map(|value| {
                let pages = value
                    .as_array()
                    .ok_or("webview must be an array of synthetic pages")?;
                if replies.len() + pages.len() > 32 {
                    return Err("at most 32 synthetic responses are allowed per case");
                }
                pages
                    .iter()
                    .map(Rendered::parse)
                    .collect::<Result<VecDeque<_>>>()
            })
            .transpose()?;
        let expect = row.get("expect");
        let error = row.get("expectError");
        if expect.is_some_and(|v| !v.as_object().is_some_and(|obj| !obj.is_empty()))
            || (expect.is_some() && error.is_some())
            || (test && expect.is_none() && error.is_none())
        {
            return Err("use a nonempty expect object or an expectError code for each test");
        }
        let error = if let Some(value) = error {
            let code = value.as_str().ok_or(BAD)?;
            let catalog_error = matches!(
                &request,
                Command::ReaderCatalog(_) | Command::ReaderFilters(_)
            ) && matches!(code, "catalog.limit" | "catalog.invalid");
            if guest_code(code) != code
                && !matches!(code, "page.permission" | "source.invalid")
                && !catalog_error
            {
                return Err("expectError must be a supported public error code");
            }
            Some(code.to_owned())
        } else {
            None
        };
        parsed.push(Case {
            name: name.to_owned(),
            grants,
            access,
            preferences,
            request,
            replies,
            webview,
            expect: expect.cloned(),
            error,
        });
    }
    Ok((source.to_owned(), parsed))
}

pub(super) fn smoke() -> Vec<Case> {
    [
        ("manifest", SourceRequest::Manifest),
        ("listings", SourceRequest::Listings),
        ("filters", SourceRequest::Filters),
    ]
    .into_iter()
    .map(|(name, request)| Case {
        name: name.to_owned(),
        grants: Vec::new(),
        access: Default::default(),
        preferences: Default::default(),
        request: Command::Basic(request),
        replies: VecDeque::new(),
        webview: None,
        expect: Some(json!({"kind":name})),
        error: None,
    })
    .collect()
}

// Object subsets and ordered array prefixes allow assertions on particular
// results without keeping entire books or chapters in regression cases.
pub(super) fn matches_value(expected: &Value, actual: &Value) -> bool {
    match (expected, actual) {
        (Value::Object(fields), Value::Object(data)) => fields
            .iter()
            .all(|(key, value)| data.get(key).is_some_and(|item| matches_value(value, item))),
        (Value::Array(items), Value::Array(data)) => {
            if items.is_empty() {
                return data.is_empty();
            }
            items.len() <= data.len() && items.iter().zip(data).all(|(a, b)| matches_value(a, b))
        }
        (Value::Number(a), Value::Number(b)) if a.is_f64() != b.is_f64() => a
            .as_f64()
            .zip(b.as_f64())
            .is_some_and(|(x, y)| x.abs() < (1u64 << 53) as f64 && x == y),
        _ => expected == actual,
    }
}
