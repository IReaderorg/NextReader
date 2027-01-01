//! Cancellable client for endpoints explicitly selected by the user.
//! The caller is a bounded engine worker, never an async runtime thread.
use super::{
    Arc, Duration, INVALID, LIMIT, NETWORK, OnceLock, PublicResolver, TIMEOUT, Url, destination,
    request_headers,
};
use std::sync::atomic::{AtomicBool, Ordering};
use tokio::runtime::{Builder, Runtime};

const CANCELLED: &str = "service.cancelled";

struct ProviderClient {
    runtime: Runtime,
    http: reqwest::Client,
}

fn provider_client() -> Result<&'static ProviderClient, String> {
    static CLIENT: OnceLock<ProviderClient> = OnceLock::new();
    if let Some(client) = CLIENT.get() {
        return Ok(client);
    }
    let runtime = Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(8)
        .enable_all()
        .build()
        .map_err(|_| NETWORK)?;
    let http = service_client!(reqwest::Client::builder())?;
    Ok(CLIENT.get_or_init(|| ProviderClient { runtime, http }))
}

// Local providers are opt-in. Accept only the literal loopback forms, never a
// private DNS result, an alias such as 127.1, or an embedded credential.
fn provider_url(raw: &str) -> Result<Url, String> {
    let url = Url::parse(raw).map_err(|_| INVALID)?;
    let authority = raw
        .split_once("://")
        .map(|(_, rest)| rest.split(['/', '?', '#']).next().unwrap_or_default())
        .unwrap_or_default();
    if matches!(url.scheme(), "http" | "https")
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
        && url.port() != Some(0)
        && matches!(url.host_str(), Some("127.0.0.1" | "[::1]"))
        && ["127.0.0.1", "[::1]"].iter().any(|host| {
            authority == *host
                || authority
                    .strip_prefix(host)
                    .and_then(|part| part.strip_prefix(':'))
                    .is_some_and(|port| port.parse::<u16>().is_ok())
        })
    {
        return Ok(url);
    }
    destination(raw)
}

fn network_error(error: reqwest::Error) -> &'static str {
    if error.is_timeout() { TIMEOUT } else { NETWORK }
}

pub(crate) struct ProviderResponse {
    pub status: u16,
    pub bytes: Vec<u8>,
    pub retry_after: Option<String>,
}

pub(crate) fn post_provider_json_response(
    raw: &str,
    headers: &[(&str, &str)],
    body: Vec<u8>,
    max_bytes: usize,
    cancelled: &AtomicBool,
) -> Result<ProviderResponse, String> {
    provider_response(
        "POST",
        raw,
        headers,
        Some(body),
        max_bytes,
        Duration::from_secs(90),
        cancelled,
    )
}

/// IReader lets a phone use the Ollama daemon on a trusted LAN computer.
/// Keep this exception specific to literal private IPv4 addresses on the
/// daemon's default port. Other model clients retain the public/loopback rule.
pub(crate) fn lan_ollama(address: &str, path: &str) -> Option<String> {
    if !matches!(path, "/api/chat" | "/api/tags") {
        return None;
    }
    let rest = address.strip_prefix("http://")?;
    let (host, suffix) = rest.split_once(":11434")?;
    let ip = host.parse::<std::net::Ipv4Addr>().ok()?;
    if !ip.is_private() || ip.to_string() != host || !["", "/", path].contains(&suffix) {
        return None;
    }
    Some(format!("http://{ip}:11434{path}"))
}

/// Accept only the two Ollama requests the reader presents for approval.
/// The HTTP client never follows redirects and sends no credentials on LAN.
pub(crate) fn ollama_bytes(
    method: &str,
    raw: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
) -> Result<(u16, Vec<u8>), String> {
    let response = ollama_response(method, raw, headers, body, max_bytes, timeout, cancelled)?;
    Ok((response.status, response.bytes))
}

pub(crate) fn ollama_response(
    method: &str,
    raw: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
) -> Result<ProviderResponse, String> {
    let path = match (method, body.is_some()) {
        ("GET", false) => "/api/tags",
        ("POST", true) => "/api/chat",
        _ => return Err(INVALID.into()),
    };
    let Some(canonical) = lan_ollama(raw, path) else {
        return provider_response(method, raw, headers, body, max_bytes, timeout, cancelled);
    };
    if canonical != raw
        || headers
            .iter()
            .any(|(key, _)| !matches!(*key, "Accept" | "Content-Type"))
    {
        return Err(INVALID.into());
    }
    let url = Url::parse(&canonical).map_err(|_| INVALID)?;
    request_response(method, url, headers, body, max_bytes, timeout, cancelled)
}

pub(crate) fn provider_bytes(
    method: &str,
    raw: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
) -> Result<(u16, Vec<u8>), String> {
    let response = provider_response(method, raw, headers, body, max_bytes, timeout, cancelled)?;
    Ok((response.status, response.bytes))
}

pub(crate) fn provider_response(
    method: &str,
    raw: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
) -> Result<ProviderResponse, String> {
    request_response(
        method,
        provider_url(raw)?,
        headers,
        body,
        max_bytes,
        timeout,
        cancelled,
    )
}

fn request_response(
    method: &str,
    url: Url,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
) -> Result<ProviderResponse, String> {
    let http = &provider_client()?.http;
    let mut request = match method {
        "GET" if body.is_none() => http.get(url),
        "POST" => http.post(url),
        _ => return Err(INVALID.into()),
    }
    .headers(request_headers(headers)?);
    if let Some(body) = body {
        request = request.body(body);
    }
    receive(request, max_bytes, timeout, cancelled, |_| Ok(false))
}

/// End a server-sent event feed at a provider-defined terminal event even
/// when the server keeps its connection open. No automatic reconnect.
pub(crate) fn provider_events(
    raw: &str,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
    complete: impl FnMut(&[u8]) -> Result<bool, String>,
) -> Result<Vec<u8>, String> {
    let url = provider_url(raw)?;
    let request = provider_client()?
        .http
        .get(url)
        .header("Accept", "text/event-stream");
    let response = receive(request, max_bytes, timeout, cancelled, complete)?;
    if response.status != 200 {
        return Err(NETWORK.into());
    }
    Ok(response.bytes)
}

fn receive(
    request: reqwest::RequestBuilder,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
    mut complete: impl FnMut(&[u8]) -> Result<bool, String>,
) -> Result<ProviderResponse, String> {
    let mut bytes = Vec::new();
    let report = transfer(
        request,
        max_bytes,
        timeout,
        cancelled,
        false,
        |status, chunk| {
            bytes.extend_from_slice(chunk);
            if status == 200 {
                complete(&bytes)
            } else {
                Ok(false)
            }
        },
    )?;
    Ok(ProviderResponse {
        status: report.status,
        bytes,
        retry_after: report.retry_after,
    })
}

pub(crate) struct StreamReport {
    pub status: u16,
    pub location: Option<String>,
    pub retry_after: Option<String>,
    pub content_length: Option<u64>,
    pub written: usize,
}

/// One anonymous, public GET. The adapter decides whether a redirect is
/// allowed. Never copy a redirect or error body into the document.
pub(crate) fn public_get_into(
    raw: &str,
    accept: &str,
    max_bytes: usize,
    cancelled: &AtomicBool,
    output: &mut dyn std::io::Write,
) -> Result<StreamReport, String> {
    // Keep public document requests outside the optional local provider policy.
    let url = destination(raw)?;
    let request = provider_client()?
        .http
        .get(url)
        .headers(request_headers(&[("Accept", accept)])?);
    transfer(
        request,
        max_bytes,
        super::transfer_timeout(max_bytes, 0),
        cancelled,
        true,
        |_, chunk| {
            output.write_all(chunk).map_err(super::stream_error)?;
            Ok(false)
        },
    )
}

fn transfer(
    request: reqwest::RequestBuilder,
    max_bytes: usize,
    timeout: Duration,
    cancelled: &AtomicBool,
    success_only: bool,
    mut write: impl FnMut(u16, &[u8]) -> Result<bool, String>,
) -> Result<StreamReport, String> {
    if timeout.is_zero() {
        return Err(TIMEOUT.into());
    }
    let request = request.timeout(timeout);
    let client = provider_client()?;
    client.runtime.block_on(async {
        let mut response = Box::pin(async {
            let mut response = request.send().await.map_err(network_error)?;
            let content_length = response.content_length();
            if content_length.is_some_and(|n| n > max_bytes as u64) {
                return Err(LIMIT.into());
            }
            let status = response.status().as_u16();
            let retry_after = if matches!(status, 429 | 503) {
                response
                    .headers()
                    .get(reqwest::header::RETRY_AFTER)
                    .and_then(|value| value.to_str().ok())
                    .map(str::trim)
                    .filter(|value| !value.is_empty() && value.len() <= 64)
                    .map(str::to_owned)
            } else {
                None
            };
            let mut report = StreamReport {
                status,
                content_length,
                location: None,
                retry_after,
                written: 0,
            };
            if success_only && report.status != 200 {
                report.location = response
                    .headers()
                    .get(super::LOCATION)
                    .and_then(|value| value.to_str().ok())
                    .map(str::to_owned);
                return Ok(report);
            }
            while let Some(chunk) = response.chunk().await.map_err(network_error)? {
                if chunk.len() > max_bytes - report.written {
                    return Err(LIMIT.into());
                }
                if cancelled.load(Ordering::Acquire) {
                    return Err(CANCELLED.into());
                }
                report.written += chunk.len();
                if write(report.status, &chunk)? {
                    break;
                }
            }
            Ok(report)
        });
        // Keep polling the same request. Dropping it interrupts a pending
        // connect or read without sending a second request.
        loop {
            if cancelled.load(Ordering::Acquire) {
                return Err(CANCELLED.into());
            }
            if let Ok(result) =
                tokio::time::timeout(Duration::from_millis(50), response.as_mut()).await
            {
                return result;
            }
        }
    })
}

fn validate_origin(address: &str) -> Result<(Url, String), String> {
    let raw = address.trim();
    if raw.encode_utf16().count() > 512
        || raw.contains(['@', '\\', '%', '?', '#'])
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(INVALID.into());
    }
    let (_, rest) = raw.split_once("://").ok_or(INVALID)?;
    let (authority, given_path) = rest.split_at(rest.find('/').unwrap_or(rest.len()));
    if authority.is_empty() {
        return Err(INVALID.into());
    }
    let mut endpoint = Url::parse(raw).map_err(|_| INVALID)?;
    if endpoint.host().is_none() || endpoint.port_or_known_default().is_none_or(|p| p == 0) {
        return Err(INVALID.into());
    }
    match endpoint.scheme() {
        "https" => {}
        "http" => {
            let host = if endpoint.port().is_some() || authority.ends_with(":80") {
                authority.rsplit_once(':').ok_or(INVALID)?.0
            } else {
                authority
            };
            if host.eq_ignore_ascii_case("localhost") {
                endpoint.set_host(Some("127.0.0.1")).map_err(|_| INVALID)?;
            } else if !matches!(host, "127.0.0.1" | "[::1]") {
                return Err(INVALID.into());
            }
        }
        _ => return Err(INVALID.into()),
    }
    Ok((endpoint, given_path.to_owned()))
}

/// Accept only the provider root or the exact provider path. Credentials
/// and arbitrary query parameters are never part of a stored service URL.
pub(crate) fn trusted_endpoint(address: &str, path: &str) -> Result<String, String> {
    let (mut endpoint, given_path) = validate_origin(address)?;
    let trimmed = given_path.strip_suffix('/').unwrap_or(&given_path);
    if !trimmed.is_empty() && trimmed != path {
        return Err(INVALID.into());
    }
    endpoint.set_path(path);
    if endpoint.as_str().len() > 512 {
        return Err(INVALID.into());
    }
    Ok(endpoint.into())
}

/// Accept OpenAI-compatible origins, base paths (e.g. `/v1`, `/api/v1`,
/// `/openai/v1`, `/v1beta/openai`), or full `.../chat/completions` endpoints
/// while blocking embedded credentials, queries, fragments, and dot segments.
pub(crate) fn trusted_openai_endpoint(address: &str) -> Result<String, String> {
    let (mut endpoint, given_path) = validate_origin(address)?;
    let clean = given_path.strip_suffix('/').unwrap_or(&given_path);
    let resolved = if clean.is_empty() {
        "/v1/chat/completions".to_owned()
    } else {
        let rest = clean.strip_prefix('/').ok_or(INVALID)?;
        let segments: Vec<&str> = rest.split('/').collect();
        if segments.is_empty()
            || segments.len() > 8
            || segments.iter().any(|seg| {
                seg.is_empty()
                    || *seg == "."
                    || *seg == ".."
                    || seg.len() > 64
                    || !seg
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"._-~".contains(&b))
            })
        {
            return Err(INVALID.into());
        }
        if clean.ends_with("/models") {
            return Err(INVALID.into());
        }
        if clean.ends_with("/chat/completions") {
            clean.to_owned()
        } else {
            format!("{clean}/chat/completions")
        }
    };
    endpoint.set_path(&resolved);
    if endpoint.as_str().len() > 512 {
        return Err(INVALID.into());
    }
    Ok(endpoint.into())
}

#[cfg(test)]
mod local_model_tests {
    use super::*;

    #[test]
    fn only_a_literal_private_ollama_daemon_is_accepted() {
        for host in ["192.168.10.5", "10.1.1.5", "172.20.1.1"] {
            let origin = format!("http://{host}:11434");
            let chat = format!("{origin}/api/chat");
            assert_eq!(lan_ollama(&origin, "/api/chat"), Some(chat.clone()));
            assert_eq!(lan_ollama(&chat, "/api/chat"), Some(chat));
            assert!(provider_url(&origin).is_err());
        }
        for address in [
            "http://127.0.0.1:11434",
            "http://169.254.1.2:11434",
            "http://10.1:11434",
            "http://10.0.0.1:114340",
            "http://10.0.0.1:11434/api/tags",
            "http://10.0.0.1:11434/api/chat?extra=1",
            "http://user@192.168.1.1:11434",
            "http://192.168.1.1:11434@other.test",
            "http://private.example:11434",
            "https://192.168.1.5:11434",
        ] {
            assert!(lan_ollama(address, "/api/chat").is_none());
        }
        assert!(lan_ollama("http://10.0.0.1:11434", "/anything").is_none());
    }
}
