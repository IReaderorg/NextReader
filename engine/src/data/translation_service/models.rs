//! A single user-approved model lookup. No translation session, text, history
//! or stored credentials are sent to the catalog.
use super::{Issue, provider, secret};
use crate::data::{reading_rules::validate_server, service_http};
use crate::domain::{
    reading_preferences::ReadingServer,
    translation_service::{TranslationConnectionStatus, TranslationModel},
};
use serde::Deserialize;
use serde_json::{Value, json, value::RawValue};
use std::{
    collections::HashSet,
    sync::{Mutex, atomic::AtomicBool},
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const MAX_BYTES: usize = 4 * 1024 * 1024;
const MAX_MODELS: usize = 2048;
static LOOKUP: Mutex<()> = Mutex::new(());

pub fn available(
    db: &str,
    provider: String,
    endpoint: String,
    api_key: String,
) -> Result<Vec<TranslationModel>, String> {
    let key = secret(api_key).map_err(Issue::public)?;
    let url = destination(&provider, &endpoint, &key).map_err(Issue::public)?;
    let _guard = LOOKUP.try_lock().map_err(|_| Issue::Busy.public())?;
    // Apply the same library access policy, releasing SQLite before I/O.
    drop(super::SqliteLibrary::open(db).map_err(|_| Issue::Storage.public())?);
    let response = fetch(&provider, &url, &key).map_err(Issue::public)?;
    decode(&provider, &response, &key).map_err(Issue::public)
}

/// Sends a minimal probe to verify server reachability, base path,
/// authentication, and (when a model is supplied) completion access on the real
/// chat endpoint so public `/v1/models` listings never mask auth/model errors.
/// Returns structured HTTP status codes and sanitized JSON error summaries
/// without leaking credentials or raw HTML/unstructured bodies.
pub fn test_connection(
    db: &str,
    provider: String,
    endpoint: String,
    api_key: String,
    model: Option<String>,
) -> Result<TranslationConnectionStatus, String> {
    let key = match secret(api_key) {
        Ok(value) => value,
        Err(issue) => {
            return Ok(TranslationConnectionStatus {
                ok: false,
                status_code: None,
                latency_ms: 0,
                issue: Some(issue),
                detail: None,
            });
        }
    };
    let trimmed_key = key.trim();
    let trimmed_model = model
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty());
    let plan = match build_ping_plan(&provider, &endpoint, trimmed_key, trimmed_model) {
        Ok(value) => value,
        Err(issue) => {
            return Ok(TranslationConnectionStatus {
                ok: false,
                status_code: None,
                latency_ms: 0,
                issue: Some(issue),
                detail: None,
            });
        }
    };
    let _guard = LOOKUP.try_lock().map_err(|_| Issue::Busy.public())?;
    drop(super::SqliteLibrary::open(db).map_err(|_| Issue::Storage.public())?);
    let started = Instant::now();
    let result = match plan {
        PingPlan::Get(url) => send_probe(&provider, &url, trimmed_key, Duration::from_secs(12)),
        PingPlan::Completion { url, body } => {
            send_completion_probe(&provider, &url, trimmed_key, body, Duration::from_secs(15))
        }
    };
    let latency_ms = u32::try_from(started.elapsed().as_millis()).unwrap_or(u32::MAX);
    Ok(classify_probe(result, latency_ms, trimmed_key))
}

#[derive(Debug, PartialEq, Eq)]
enum PingPlan {
    Get(String),
    Completion { url: String, body: Vec<u8> },
}

fn build_ping_plan(
    provider: &str,
    endpoint: &str,
    key: &str,
    model: Option<&str>,
) -> Result<PingPlan, Issue> {
    if let Some(model_id) = model
        && matches!(
            provider,
            "openAiCompatible"
                | "openAi"
                | "openRouter"
                | "deepSeek"
                | "nvidia"
                | "claude"
                | "gemini"
                | "ollama"
        )
    {
        if !key.bytes().all(|c| c.is_ascii_graphic())
            || (provider == "ollama"
                && !key.is_empty()
                && service_http::lan_ollama(endpoint.trim(), "/api/chat").is_some())
            || (matches!(provider, "gemini" | "claude" | "openAi" | "deepSeek") && key.is_empty())
        {
            return Err(Issue::Credentials);
        }
        let server = validate_server(ReadingServer {
            provider: provider.into(),
            endpoint: endpoint.trim().into(),
            model: model_id.into(),
            source: "auto".into(),
            target: "en".into(),
            prompt: String::new(),
            tuning: None,
        })
        .map_err(|_| Issue::Rejected)?;
        let payload = match provider {
            "claude" => json!({
                "model": server.model,
                "messages": [{"role": "user", "content": "OK"}],
                "max_tokens": 1
            }),
            "gemini" => json!({
                "contents": [{"role": "user", "parts": [{"text": "OK"}]}],
                "generationConfig": {"maxOutputTokens": 1}
            }),
            "ollama" => json!({
                "model": server.model,
                "messages": [{"role": "user", "content": "OK"}],
                "stream": false,
                "options": {"num_predict": 1}
            }),
            _ => json!({
                "model": server.model,
                "messages": [{"role": "user", "content": "OK"}],
                "max_tokens": 1
            }),
        };
        let body = serde_json::to_vec(&payload).map_err(|_| Issue::Rejected)?;
        return Ok(PingPlan::Completion {
            url: server.endpoint,
            body,
        });
    }
    Ok(PingPlan::Get(ping_destination(provider, endpoint, key)?))
}

fn classify_probe(
    result: Result<(u16, Vec<u8>), Issue>,
    latency_ms: u32,
    api_key: &str,
) -> TranslationConnectionStatus {
    match result {
        Ok((status, body)) => match status {
            200..=299 => TranslationConnectionStatus {
                ok: true,
                status_code: Some(status),
                latency_ms,
                issue: None,
                detail: None,
            },
            _ => {
                let issue = match status {
                    401 | 403 => Issue::Credentials,
                    400 | 402 | 404 | 422 => Issue::Rejected,
                    429 => Issue::Busy,
                    _ => Issue::Unavailable,
                };
                TranslationConnectionStatus {
                    ok: false,
                    status_code: Some(status),
                    latency_ms,
                    issue: Some(issue),
                    detail: provider::extract_error_detail(&body, api_key),
                }
            }
        },
        Err(issue) => TranslationConnectionStatus {
            ok: false,
            status_code: None,
            latency_ms,
            issue: Some(issue),
            detail: None,
        },
    }
}

fn ping_destination(provider: &str, endpoint: &str, key: &str) -> Result<String, Issue> {
    let url = destination(provider, endpoint, key)?;
    Ok(match provider {
        "gemini" => url.replace("pageSize=1000", "pageSize=1"),
        "claude" => url.replace("limit=1000", "limit=1"),
        _ => url,
    })
}

/// Only the fixed Google endpoint and a caller-selected generation method
/// are shared with art discovery. No translation session or library is opened.
pub(crate) fn google_models(
    key: &str,
    method: fn(&str) -> Option<&'static str>,
) -> Result<Vec<TranslationModel>, Issue> {
    let url = destination("gemini", "https://generativelanguage.googleapis.com", key)?;
    let _guard = LOOKUP.try_lock().map_err(|_| Issue::Busy)?;
    let response = fetch("gemini", &url, key)?;
    catalog("gemini", &response, key, method)
}

fn destination(provider: &str, endpoint: &str, key: &str) -> Result<String, Issue> {
    let endpoint = endpoint.trim();
    if provider.len() > 32 || endpoint.len() > 1536 {
        return Err(Issue::Rejected);
    }
    let (path, list) = match provider {
        "gemini" => ("/v1beta/models/", "/v1beta/models?pageSize=1000"),
        "claude" => ("/v1/messages", "/v1/models?limit=1000"),
        "ollama" => ("/api/chat", "/api/tags"),
        "openRouter" => ("/api/v1/chat/completions", "/api/v1/models"),
        "nvidia" | "openAi" | "openAiCompatible" | "deepSeek" => {
            ("/v1/chat/completions", "/v1/models")
        }
        _ => return Err(Issue::Rejected),
    };
    if !key.bytes().all(|c| c.is_ascii_graphic())
        || (provider == "ollama" && !key.is_empty())
        || (matches!(provider, "gemini" | "claude" | "openAi" | "deepSeek") && key.is_empty())
    {
        return Err(Issue::Credentials);
    }
    // Reuse translation's fixed origins, paths and exact Gemini ID rules.
    let model = if provider == "gemini" {
        endpoint
            .split_once(path)
            .and_then(|(_, tail)| tail.strip_suffix(":generateContent"))
            .unwrap_or("gemini")
    } else {
        "catalog"
    };
    let server = validate_server(ReadingServer {
        provider: provider.into(),
        endpoint: endpoint.into(),
        model: model.into(),
        source: "auto".into(),
        target: "en".into(),
        prompt: String::new(),
        tuning: None,
    })
    .map_err(|_| Issue::Rejected)?;
    if provider == "openAiCompatible" {
        let base = server
            .endpoint
            .strip_suffix("/chat/completions")
            .ok_or(Issue::Rejected)?;
        return Ok(format!("{base}/models"));
    }
    let (origin, _) = server.endpoint.split_once(path).ok_or(Issue::Rejected)?;
    Ok(format!("{origin}{list}"))
}

fn send_probe(
    provider: &str,
    url: &str,
    key: &str,
    timeout: Duration,
) -> Result<(u16, Vec<u8>), Issue> {
    let mut headers = vec![("Accept", "application/json")];
    if provider != "ollama" {
        headers.push(("User-Agent", concat!("Omnira/", env!("CARGO_PKG_VERSION"))));
    }
    let bearer;
    match provider {
        "gemini" => headers.push(("x-goog-api-key", key)),
        "claude" => {
            headers.push(("anthropic-version", "2023-06-01"));
            headers.push(("x-api-key", key));
        }
        _ if !key.is_empty() => {
            bearer = Zeroizing::new(format!("Bearer {key}"));
            headers.push(("Authorization", bearer.as_str()));
        }
        _ => {}
    }
    let send = if provider == "ollama" {
        service_http::ollama_bytes
    } else {
        service_http::provider_bytes
    };
    send(
        "GET",
        url,
        &headers,
        None,
        MAX_BYTES,
        timeout,
        &AtomicBool::new(false),
    )
    .map_err(|error| match error.as_str() {
        "service.timeout" => Issue::Timeout,
        "service.limit" => Issue::TooLarge,
        "service.invalid" => Issue::Rejected,
        _ => Issue::Unavailable,
    })
}

fn send_completion_probe(
    provider: &str,
    url: &str,
    key: &str,
    body: Vec<u8>,
    timeout: Duration,
) -> Result<(u16, Vec<u8>), Issue> {
    let mut headers = vec![
        ("Content-Type", "application/json"),
        ("Accept", "application/json"),
    ];
    if provider != "ollama" {
        headers.push(("User-Agent", concat!("Omnira/", env!("CARGO_PKG_VERSION"))));
    }
    let bearer;
    match provider {
        "gemini" => headers.push(("x-goog-api-key", key)),
        "claude" => {
            headers.push(("anthropic-version", "2023-06-01"));
            headers.push(("x-api-key", key));
        }
        _ if !key.is_empty() => {
            bearer = Zeroizing::new(format!("Bearer {key}"));
            headers.push(("Authorization", bearer.as_str()));
        }
        _ => {}
    }
    let send = if provider == "ollama" {
        service_http::ollama_bytes
    } else {
        service_http::provider_bytes
    };
    send(
        "POST",
        url,
        &headers,
        Some(body),
        64 * 1024,
        timeout,
        &AtomicBool::new(false),
    )
    .map_err(|error| match error.as_str() {
        "service.timeout" => Issue::Timeout,
        "service.limit" => Issue::TooLarge,
        "service.invalid" => Issue::Rejected,
        _ => Issue::Unavailable,
    })
}

fn fetch(provider: &str, url: &str, key: &str) -> Result<Zeroizing<Vec<u8>>, Issue> {
    let (status, body) = send_probe(provider, url, key, Duration::from_secs(20))?;
    match status {
        200 => Ok(Zeroizing::new(body)),
        401 | 403 => Err(Issue::Credentials),
        429 => Err(Issue::Busy),
        400 | 422 => Err(Issue::Rejected),
        _ => Err(Issue::Unavailable),
    }
}

#[derive(Deserialize)]
struct Catalog<'a> {
    #[serde(borrow)]
    data: Option<Vec<&'a RawValue>>,
    #[serde(borrow)]
    models: Option<Vec<&'a RawValue>>,
}

fn decode(provider: &str, body: &[u8], key: &str) -> Result<Vec<TranslationModel>, Issue> {
    let mut list = catalog(provider, body, key, |id| {
        id.starts_with("gemini-").then_some("generateContent")
    })?;
    list.sort_unstable_by(|a, b| a.id.cmp(&b.id));
    Ok(list)
}

fn catalog(
    provider: &str,
    body: &[u8],
    key: &str,
    method: fn(&str) -> Option<&'static str>,
) -> Result<Vec<TranslationModel>, Issue> {
    if body.len() > MAX_BYTES {
        return Err(Issue::TooLarge);
    }
    let rows = if provider == "openAiCompatible"
        && body.iter().find(|b| !b.is_ascii_whitespace()) == Some(&b'[')
    {
        serde_json::from_slice::<Vec<&RawValue>>(body).map_err(|_| Issue::BadResponse)?
    } else {
        let catalog: Catalog<'_> = serde_json::from_slice(body).map_err(|_| Issue::BadResponse)?;
        match provider {
            "gemini" | "ollama" => catalog.models,
            "openAiCompatible" => catalog.data.or(catalog.models),
            _ => catalog.data,
        }
        .ok_or(Issue::BadResponse)?
    };
    if rows.len() > MAX_MODELS {
        return Err(Issue::TooLarge);
    }
    let mut result = Vec::new();
    let mut seen = HashSet::new();
    for raw in rows {
        if raw.get().len() > 128 * 1024 {
            return Err(Issue::TooLarge);
        }
        let row: Value = serde_json::from_str(raw.get()).map_err(|_| Issue::BadResponse)?;
        let Some((id, name)) = model(provider, &row, method) else {
            continue;
        };
        if !key.is_empty() && (id.contains(key) || name.contains(key)) {
            continue;
        }
        if seen.insert(id.to_owned()) {
            result.push(TranslationModel {
                id: id.into(),
                name: name.into(),
            });
        }
    }
    if result.is_empty() {
        return Err(Issue::Empty);
    }
    Ok(result)
}

fn model<'a>(
    provider: &str,
    row: &'a Value,
    method: fn(&str) -> Option<&'static str>,
) -> Option<(&'a str, &'a str)> {
    let (id, name) = match provider {
        "gemini" => {
            let id = row["name"].as_str()?.strip_prefix("models/")?;
            let required = method(id)?;
            if id.contains(['/', ':'])
                || !row["supportedGenerationMethods"]
                    .as_array()?
                    .iter()
                    .any(|v| v == required)
            {
                return None;
            }
            (id, row["displayName"].as_str())
        }
        "ollama" => (
            row["name"].as_str().or_else(|| row["model"].as_str())?,
            None,
        ),
        "claude" => (row["id"].as_str()?, row["display_name"].as_str()),
        _ => {
            if provider == "openAiCompatible"
                && let Some(id) = row.as_str()
            {
                (id, None)
            } else {
                for kind in ["input_modalities", "output_modalities"] {
                    if let Some(modalities) = row["architecture"][kind].as_array()
                        && !modalities.iter().any(|v| v == "text")
                    {
                        return None;
                    }
                }
                let id = row["id"].as_str().or_else(|| {
                    (provider == "openAiCompatible")
                        .then(|| row["name"].as_str())
                        .flatten()
                })?;
                let name = row["name"]
                    .as_str()
                    .or_else(|| row["display_name"].as_str());
                (id, name)
            }
        }
    };
    if id.is_empty()
        || id.len() > 128
        || id.contains("..")
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-:/@+".contains(&b))
    {
        return None;
    }
    let name = name
        .map(str::trim)
        .filter(|s| {
            !s.is_empty()
                && s.len() <= 384
                && !s.chars().any(|c| {
                    c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
                })
        })
        .unwrap_or(id);
    Some((id, name))
}

#[cfg(test)]
mod tests;
