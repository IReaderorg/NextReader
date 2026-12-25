//! A single reviewed catalog request, independent of synthesis and playback.
use super::{
    BAD_RESPONSE, Kind, REJECTED, Request, SpeechServer, TOO_LARGE, Zeroizing, protected_endpoint,
    service_http, settings, validate,
};
use serde_json::Value;
use std::collections::BTreeSet;

pub fn discover(
    server: SpeechServer,
    kind: &str,
    approved: bool,
    request_id: String,
) -> Result<Vec<String>, String> {
    fetch(server, kind, approved, request_id, None)
}

pub fn discover_authenticated(
    server: SpeechServer,
    kind: &str,
    approved: bool,
    request_id: String,
    secret: String,
) -> Result<Vec<String>, String> {
    let key = Zeroizing::new(secret);
    protected_endpoint(&server, &key)?;
    let bearer = Zeroizing::new(format!("Bearer {}", key.as_str()));
    fetch(server, kind, approved, request_id, Some(bearer.as_str()))
}

fn fetch(
    server: SpeechServer,
    kind: &str,
    approved: bool,
    request_id: String,
    bearer: Option<&str>,
) -> Result<Vec<String>, String> {
    if !approved {
        return Err(REJECTED.into());
    }
    let path = match (server.kind, kind) {
        (Kind::Coqui | Kind::Piper | Kind::Openai, "voices") => "/api/voices",
        (Kind::Openai, "kokoro") => "/v1/audio/voices",
        (Kind::Openai, "models") => "/v1/models",
        _ => return Err(REJECTED.into()),
    };
    let canonical = validate(server)?;
    let origin = url::Url::parse(&canonical.address)
        .map_err(|_| REJECTED)?
        .origin();
    let url = service_http::trusted_endpoint(&origin.ascii_serialization(), path)
        .map_err(|_| REJECTED)?;
    let request = Request::begin(request_id)?;
    let bytes = request.catalog(&url, bearer)?;
    let response: Value = serde_json::from_slice(&bytes).map_err(|_| BAD_RESPONSE)?;
    let items = match kind {
        "models" => response["data"].as_array(),
        "kokoro" => response["voices"].as_array(),
        _ => response.as_array(),
    }
    .ok_or(BAD_RESPONSE)?;
    if items.len() > 2048 {
        return Err(TOO_LARGE.into());
    }
    let mut ids = BTreeSet::new();
    for item in items {
        let Some(id) = item.as_str().or_else(|| item["id"].as_str()) else {
            continue;
        };
        // Never project an untrusted label or a modified ID into a profile.
        if id.trim() == id && !id.is_empty() && settings::identifier(id, "", BAD_RESPONSE).is_ok() {
            ids.insert(id.to_owned());
        }
    }
    request.remaining()?;
    if !items.is_empty() && ids.is_empty() {
        return Err(BAD_RESPONSE.into());
    }
    Ok(ids.into_iter().collect())
}
