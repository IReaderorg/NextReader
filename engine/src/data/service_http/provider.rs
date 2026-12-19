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

pub(crate) fn post_provider_json(
    raw: &str,
    headers: &[(&str, &str)],
    body: Vec<u8>,
    max_bytes: usize,
    cancelled: &AtomicBool,
) -> Result<(u16, Vec<u8>), String> {
    let url = provider_url(raw)?;
    let client = provider_client()?;
    let request = client
        .http
        .post(url)
        .headers(request_headers(headers)?)
        .timeout(Duration::from_secs(40))
        .body(body);
    client.runtime.block_on(async {
        let mut response = Box::pin(async {
            let mut response = request.send().await.map_err(network_error)?;
            if response
                .content_length()
                .is_some_and(|n| n > max_bytes as u64)
            {
                return Err(LIMIT.into());
            }
            let mut bytes = Vec::new();
            while let Some(chunk) = response.chunk().await.map_err(network_error)? {
                if chunk.len() > max_bytes - bytes.len() {
                    return Err(LIMIT.into());
                }
                bytes.extend_from_slice(&chunk);
            }
            Ok((response.status().as_u16(), bytes))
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
