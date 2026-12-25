//! A single reviewed prompt, one provider and one bounded raster. Provider
//! files are restricted to the approved Gradio origin. Nothing here publishes art.
mod provider;
use super::{cover, service_http, translation_service::models};
use crate::domain::{
    art_generation::{ArtModel, GOOGLE, POLLINATIONS, QWEN, google_choices, google_method},
    translation_service::TranslationIssue,
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::Deserialize;
use std::{
    collections::HashMap,
    sync::{
        Arc, LazyLock, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const INVALID: &str = "art.invalid";
const CANCELLED: &str = "art.cancelled";
const BUSY: &str = "art.busy";
const PROVIDER: &str = "art.provider";
const IMAGE: &str = "art.image";
const LIMIT: usize = 6 * 1024 * 1024;
const TIMEOUT: Duration = Duration::from_secs(90);

struct Ticket {
    stopped: Arc<AtomicBool>,
    settled: Option<Instant>,
}

static REQUESTS: LazyLock<Mutex<HashMap<String, Ticket>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

fn register(id: &str, cancel: bool) -> Result<Arc<AtomicBool>, String> {
    if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(INVALID.into());
    }
    let mut tickets = REQUESTS.lock().map_err(|_| BUSY)?;
    tickets.retain(|_, t| t.settled.is_none_or(|at| at.elapsed() < TIMEOUT));
    if let Some(ticket) = tickets.get(id) {
        if !cancel {
            return Err(CANCELLED.into());
        }
        ticket.stopped.store(true, Ordering::Release);
        return Ok(ticket.stopped.clone());
    }
    if tickets.len() >= 128 || (!cancel && tickets.values().any(|t| t.settled.is_none())) {
        return Err(BUSY.into());
    }
    let stopped = Arc::new(AtomicBool::new(cancel));
    tickets.insert(
        id.to_owned(),
        Ticket {
            stopped: stopped.clone(),
            // A cancellation can reach the worker before the submitted command.
            settled: cancel.then(Instant::now),
        },
    );
    Ok(stopped)
}

pub fn cancel(request_id: &str) -> Result<(), String> {
    register(request_id, true).map(drop)
}

fn valid_key(key: &str) -> bool {
    (1..=4096).contains(&key.len()) && key.bytes().all(|c| c.is_ascii_graphic())
}

pub fn available_models(secret: String, approved: bool) -> Result<Vec<ArtModel>, String> {
    let key = Zeroizing::new(secret);
    if !approved || !valid_key(&key) {
        return Err(INVALID.into());
    }
    let rows = models::google_models(&key, google_method).map_err(|issue| match issue {
        TranslationIssue::Busy => BUSY,
        _ => PROVIDER,
    })?;
    Ok(google_choices(
        rows.into_iter().map(|row| (row.id, row.name)),
    ))
}

#[derive(Deserialize)]
struct Generated {
    data: [Raster; 1],
}

#[derive(Deserialize)]
struct Raster {
    b64_json: String,
}

pub fn generate(
    address: &str,
    model: &str,
    prompt: &str,
    approved: bool,
    request_id: &str,
    secret: Option<String>,
) -> Result<Vec<u8>, String> {
    let key = secret.map(Zeroizing::new);
    if !approved
        || prompt.trim().is_empty()
        || prompt.contains('\0')
        || prompt.len() > 12_000
        || prompt.encode_utf16().count() > 3000
        || !(1..=128).contains(&model.len())
        || !model
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-_./:".contains(&c))
    {
        return Err(INVALID.into());
    }
    if key.as_ref().is_some_and(|s| !valid_key(s)) {
        return Err(INVALID.into());
    }
    let stopped = register(request_id, false)?;
    let token = key.as_ref().map(|s| s.as_str());
    let output = if matches!(address, QWEN | GOOGLE | POLLINATIONS) {
        provider::generate(address, model, prompt, token, &stopped)
    } else {
        custom(address, model, prompt, token, &stopped)
    };
    if let Some(ticket) = REQUESTS.lock().map_err(|_| BUSY)?.get_mut(request_id) {
        ticket.settled = Some(Instant::now());
    }
    if stopped.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    output
}

fn custom(
    address: &str,
    model: &str,
    prompt: &str,
    secret: Option<&str>,
    stopped: &AtomicBool,
) -> Result<Vec<u8>, String> {
    let path = if address.ends_with("/v1/images/generations") {
        "/v1/images/generations"
    } else if address.ends_with("/images/generations") {
        "/images/generations"
    } else {
        return Err(INVALID.into());
    };
    let target = service_http::trusted_endpoint(address, path).map_err(|_| INVALID)?;
    if target != address {
        return Err(INVALID.into());
    }
    let mut headers = vec![("Content-Type", "application/json; charset=utf-8")];
    let bearer;
    if let Some(token) = secret {
        if !target.starts_with("https://") || !valid_key(token) {
            return Err(INVALID.into());
        }
        bearer = Zeroizing::new(format!("Bearer {}", token));
        headers.push(("Authorization", bearer.as_str()));
    }
    let body = serde_json::to_vec(&serde_json::json!({
        "model": model, "prompt": prompt, "n": 1, "response_format": "b64_json"
    }))
    .map_err(|_| INVALID)?;
    let response = service_http::provider_bytes(
        "POST",
        &target,
        &headers,
        Some(body),
        LIMIT,
        TIMEOUT,
        stopped,
    );
    match response {
        Ok((200, raw)) if !stopped.load(Ordering::Acquire) => normalize(&raw),
        _ => Err(PROVIDER.into()),
    }
}

fn normalize(body: &[u8]) -> Result<Vec<u8>, String> {
    let generated: Generated = serde_json::from_slice(body).map_err(|_| IMAGE)?;
    let bytes = STANDARD
        .decode(&generated.data[0].b64_json)
        .map_err(|_| IMAGE)?;
    raster(&bytes)
}

fn raster(bytes: &[u8]) -> Result<Vec<u8>, String> {
    cover::with_artwork(bytes, |image| {
        let image = if image.width() > 1024 || image.height() > 1024 {
            image.thumbnail(1024, 1024)
        } else {
            image
        };
        cover::bounded_png(image.into_rgba8(), cover::MAX_RASTER_BYTES)
    })
    .map_err(|_| IMAGE.into())
}
