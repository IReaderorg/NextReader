use super::{Reply, operations::Command};
use crate::author::{Result, read};
use nextreader_source_host::policy::{NetworkPolicy, validate_public_https_url};
use nextreader_source_host::protocol::SourceRequest;
use nextreader_source_host::repository::is_valid_source_id;
use nextreader_source_host::runtime::guest_code;
use serde_json::{Value, json};
use std::collections::{BTreeSet, VecDeque};
use std::path::Path;

const BAD: &str = "invalid offline cases. Use version 1, a source ID and 1–64 uniquely named cases";
const RESPONSE: &str = "invalid offline response. Supply an exact public HTTPS URL and synthetic body";

pub(super) struct Case {
    pub name: String,
    pub request: Command,
    pub grants: Vec<String>,
    pub replies: VecDeque<Reply>,
    pub expect: Option<Value>,
    pub error: Option<String>,
}

pub(super) fn fields(value: &Value, allowed: &[&str]) -> bool {
    value.as_object().is_some_and(|obj| obj.keys().all(|key| allowed.contains(&key.as_str())))
}

fn response(value: &Value) -> Result<Reply> {
    if !fields(value, &["method", "url", "status", "contentType", "body"]) {
        return Err(RESPONSE);
    }
    let raw = value["url"].as_str().ok_or(RESPONSE)?;
    let url = validate_public_https_url(raw).map_err(|_| RESPONSE)?;
    if url.as_str() != raw || url.query_pairs().any(|(key, _)| {
        matches!(key.to_ascii_lowercase().as_str(),
            "token" | "access_token" | "refresh_token" | "password" | "secret" | "api_key" |
            "apikey" | "authorization" | "session" | "cookie" | "signature" | "x-amz-signature")
    }) {
        return Err(RESPONSE);
    }
    let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| RESPONSE)?;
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
    if !matches!(method, "GET" | "POST" | "HEAD") || !(200..=599).contains(&status)
        || mime.is_empty() || mime.len() > 128 || !mime.is_ascii() || mime.chars().any(char::is_control)
    {
        return Err(RESPONSE);
    }
    Ok(Reply {
        method: method.to_owned(),
        url,
        origin,
        status: status as u16,
        content_type: mime.to_owned(),
        body: value["body"].as_str().ok_or(RESPONSE)?.as_bytes().to_vec(),
    })
}

pub(super) fn load(path: &str, test: bool) -> Result<(String, Vec<Case>)> {
    let bytes = read(Path::new(path), 4 * 1024 * 1024)?;
    let root: Value = serde_json::from_slice(&bytes).map_err(|_| BAD)?;
    let source = root["source"].as_str().filter(|id| is_valid_source_id(id)).ok_or(BAD)?;
    let cases = root["cases"].as_array().ok_or(BAD)?;
    if !fields(&root, &["version", "source", "cases"]) || root["version"] != 1
        || !(1..=64).contains(&cases.len())
    {
        return Err(BAD);
    }
    let mut names = BTreeSet::new();
    let mut parsed = Vec::with_capacity(cases.len());
    for row in cases {
        let name = row["name"].as_str().ok_or(BAD)?;
        if !fields(row, &["name", "request", "responses", "expect", "expectError", "grants"])
            || !(1..=64).contains(&name.len()) || !names.insert(name)
            || !name.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
        {
            return Err(BAD);
        }
        let request = Command::parse(&row["request"])?;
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
            if guest_code(code) != code && !matches!(code, "page.permission" | "source.invalid") {
                return Err("expectError must be a supported public error code");
            }
            Some(code.to_owned())
        } else {
            None
        };
        parsed.push(Case {
            name: name.to_owned(),
            grants,
            request,
            replies,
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
    ].into_iter().map(|(name, request)| Case {
        name: name.to_owned(),
        grants: Vec::new(),
        request: Command::Basic(request),
        replies: VecDeque::new(),
        expect: Some(json!({"kind":name})),
        error: None,
    }).collect()
}

// Object subsets and ordered array prefixes allow assertions on particular
// results without keeping entire books or chapters in regression cases.
pub(super) fn matches_value(expected: &Value, actual: &Value) -> bool {
    match (expected, actual) {
        (Value::Object(fields), Value::Object(data)) => fields.iter().all(|(key, value)| {
            data.get(key).is_some_and(|item| matches_value(value, item))
        }),
        (Value::Array(items), Value::Array(data)) => {
            if items.is_empty() {
                return data.is_empty();
            }
            items.len() <= data.len() && items.iter().zip(data).all(|(a, b)| matches_value(a, b))
        }
        (Value::Number(a), Value::Number(b)) if a.is_f64() != b.is_f64() => {
            a.as_f64().zip(b.as_f64()).is_some_and(|(x, y)| x.abs() < (1u64 << 53) as f64 && x == y)
        }
        _ => expected == actual,
    }
}
