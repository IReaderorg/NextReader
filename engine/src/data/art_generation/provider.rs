//! IReader's three image protocols. Never pass a key to another provider
//! or retry a paid action on an ambiguous response.
use super::{IMAGE, INVALID, LIMIT, PROVIDER, TIMEOUT, raster};
use crate::data::{
    cover,
    service_http::{
        self,
        gradio::{Completion, file_url},
    },
};
use crate::domain::art_generation::{GOOGLE, POLLINATIONS, QWEN, supports};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;
use url::Url;
use zeroize::Zeroizing;

const JSON: (&str, &str) = ("Content-Type", "application/json");
const EVENT_LIMIT: usize = 128 * 1024;

fn seed() -> Result<u32, String> {
    let mut bytes = [0; 4];
    getrandom::fill(&mut bytes).map_err(|_| PROVIDER)?;
    Ok(u32::from_be_bytes(bytes) & 0x7fff_ffff)
}

struct Session<'a> {
    stop: &'a AtomicBool,
    end: Instant,
}

impl Session<'_> {
    fn send(
        &self,
        url: &str,
        headers: &[(&str, &str)],
        body: Option<Value>,
        limit: usize,
    ) -> Result<Vec<u8>, String> {
        if self.stop.load(Ordering::Acquire) {
            return Err(PROVIDER.into());
        }
        let method = if body.is_some() { "POST" } else { "GET" };
        let body = body
            .map(|v| serde_json::to_vec(&v))
            .transpose()
            .map_err(|_| INVALID)?;
        let (status, data) = service_http::provider_bytes(
            method,
            url,
            headers,
            body,
            limit,
            self.end.saturating_duration_since(Instant::now()),
            self.stop,
        )
        .map_err(|_| PROVIDER)?;
        if status != 200 {
            return Err(PROVIDER.into());
        }
        Ok(data)
    }

    fn qwen(&self, prompt: &str) -> Result<Vec<u8>, String> {
        let data = json!({"data": [prompt, seed()?, false, "1:1", 1, 4, true]});
        let job = self.send(QWEN, &[JSON], Some(data), EVENT_LIMIT)?;
        let job: Value = serde_json::from_slice(&job).map_err(|_| PROVIDER)?;
        let event_id = job["event_id"]
            .as_str()
            .filter(|id| {
                (1..=128).contains(&id.len())
                    && id
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
            })
            .ok_or(PROVIDER)?;
        let mut event = Completion::default();
        let data = service_http::provider_events(
            &format!("{QWEN}/{event_id}"),
            EVENT_LIMIT,
            self.end.saturating_duration_since(Instant::now()),
            self.stop,
            |bytes| event.consume(bytes),
        )
        .map_err(|_| PROVIDER)?;
        let body = event.finish(&data).map_err(|_| PROVIDER)?;
        let result: Value = serde_json::from_slice(&body).map_err(|_| PROVIDER)?;
        let files = result.pointer("/output/data").unwrap_or(&result);
        let file = files
            .pointer("/0/0")
            .or_else(|| files.pointer("/0"))
            .ok_or(IMAGE)?;
        let image = file_url(QWEN, false, file).map_err(|_| IMAGE)?;
        self.send(image.as_str(), &[], None, cover::MAX_RASTER_BYTES)
    }

    fn google(&self, model: &str, prompt: &str, key: &str) -> Result<Vec<u8>, String> {
        let predict = model.starts_with("imagen-");
        let (action, body) = if predict {
            (
                "predict",
                json!({
                    "instances": [{"prompt":prompt}],
                    "parameters": {"sampleCount":1, "aspectRatio":"1:1"}
                }),
            )
        } else {
            (
                "generateContent",
                json!({
                    "contents":[{"parts":[{"text":prompt}]}],
                    "generationConfig":{"responseModalities":["TEXT","IMAGE"]}
                }),
            )
        };
        let url = format!("{GOOGLE}/{model}:{action}");
        let bytes = self.send(&url, &[JSON, ("x-goog-api-key", key)], Some(body), LIMIT)?;
        let result: Value = serde_json::from_slice(&bytes).map_err(|_| PROVIDER)?;
        let encoded = if predict {
            result
                .pointer("/predictions/0/bytesBase64Encoded")
                .and_then(Value::as_str)
        } else {
            result
                .pointer("/candidates/0/content/parts")
                .and_then(Value::as_array)
                .and_then(|parts| {
                    parts
                        .iter()
                        .find_map(|part| part.pointer("/inlineData/data").and_then(Value::as_str))
                })
        }
        .ok_or(IMAGE)?;
        STANDARD.decode(encoded).map_err(|_| IMAGE.into())
    }

    fn pollinations(&self, model: &str, prompt: &str, key: &str) -> Result<Vec<u8>, String> {
        let mut url = Url::parse(POLLINATIONS).map_err(|_| INVALID)?;
        if matches!(prompt, "." | "..") {
            return Err(INVALID.into());
        }
        url.path_segments_mut().map_err(|_| INVALID)?.push(prompt);
        url.query_pairs_mut()
            .append_pair("model", model)
            .append_pair("width", "1024")
            .append_pair("height", "1024")
            .append_pair("seed", &seed()?.to_string())
            .append_pair("nologo", "true")
            .append_pair("enhance", "true");
        // Even when the upstream supports a query key, keep it out of URLs.
        let bearer = Zeroizing::new(format!("Bearer {key}"));
        self.send(
            url.as_str(),
            &[("Authorization", bearer.as_str())],
            None,
            cover::MAX_RASTER_BYTES,
        )
    }
}

pub(super) fn generate(
    endpoint: &str,
    model: &str,
    prompt: &str,
    secret: Option<&str>,
    stop: &AtomicBool,
) -> Result<Vec<u8>, String> {
    if !supports(endpoint, model) {
        return Err(INVALID.into());
    }
    let session = Session {
        stop,
        end: Instant::now() + TIMEOUT,
    };
    let bytes = match (endpoint, secret) {
        (QWEN, None) => session.qwen(prompt)?,
        (GOOGLE, Some(token)) => session.google(model, prompt, token)?,
        (POLLINATIONS, Some(token)) => session.pollinations(model, prompt, token)?,
        _ => return Err(INVALID.into()),
    };
    if stop.load(Ordering::Acquire) {
        return Err(PROVIDER.into());
    }
    raster(&bytes)
}
