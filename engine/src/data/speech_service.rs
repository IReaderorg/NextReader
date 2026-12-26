//! Explicitly approved synthesis. The device keeps its playback
//! cursor. A render submits only the selected short passage to one provider.
mod audio_cache;
mod discovery;
pub use audio_cache::{
    aged_inventory, cache, cache_chapter, cache_download_plan, cache_inventory, cache_plan,
    cache_reviewed_plan, cache_size, clear_aged_inventory, clear_inventory,
};
pub use discovery::{discover, discover_authenticated};
mod gradio;
mod request;
mod settings;

use super::service_http;
use crate::domain::{
    speech_service::{
        REJECTED, SpeechMetadata, SpeechProvider as Kind, SpeechServer, TOO_LARGE, validate_passage,
    },
    waveform::{MAX_WAVE, validate_payload},
};
use request::Request;
use serde_json::json;
use zeroize::Zeroizing;

const CANCELLED: &str = "speech.cancelled";
const TIMEOUT: &str = "speech.timeout";
const UNAVAILABLE: &str = "speech.unavailable";
const BAD_RESPONSE: &str = "speech.badResponse";

pub fn validate(server: SpeechServer) -> Result<SpeechServer, String> {
    settings::check(server).map(|checked| checked.server)
}

pub fn cancel(request_id: &str) -> Result<(), String> {
    request::cancel(request_id)
}

pub fn render(
    server: SpeechServer,
    passage: String,
    approved: bool,
    request_id: String,
) -> Result<Vec<u8>, String> {
    synthesize(server, &passage, approved, request_id).map(|(bytes, _)| bytes)
}

pub fn probe(
    server: SpeechServer,
    passage: String,
    approved: bool,
    request_id: String,
) -> Result<SpeechMetadata, String> {
    synthesize(server, &passage, approved, request_id).map(|(_, metadata)| metadata)
}

fn synthesize(
    server: SpeechServer,
    passage: &str,
    approved: bool,
    request_id: String,
) -> Result<(Vec<u8>, SpeechMetadata), String> {
    synthesize_with_key(server, passage, approved, request_id, None)
}

fn protected_endpoint(server: &SpeechServer, secret: &str) -> Result<(), String> {
    if server.kind != Kind::Openai
        || !server.address.starts_with("https://")
        || !(1..=4096).contains(&secret.len())
        || !secret.bytes().all(|c| c.is_ascii_graphic())
        || validate(server.clone())?.address != server.address
    {
        return Err(REJECTED.into());
    }
    Ok(())
}

pub fn authenticated(
    db: &str,
    server: SpeechServer,
    passage: String,
    action: &str,
    approved: bool,
    request_id: String,
    secret: String,
) -> Result<Vec<u8>, String> {
    let key = Zeroizing::new(secret);
    protected_endpoint(&server, &key)?;
    match action {
        "render" => synthesize_with_key(server, &passage, approved, request_id, Some(&key))
            .map(|(audio, _)| audio),
        "download" if approved => {
            audio_cache::cached(db, server, passage, true, request_id, Some(&key))
        }
        _ => Err(REJECTED.into()),
    }
}

pub fn probe_authenticated(
    server: SpeechServer,
    passage: String,
    approved: bool,
    request_id: String,
    secret: String,
) -> Result<SpeechMetadata, String> {
    let key = Zeroizing::new(secret);
    protected_endpoint(&server, &key)?;
    synthesize_with_key(server, &passage, approved, request_id, Some(&key))
        .map(|(_, metadata)| metadata)
}

fn synthesize_with_key(
    server: SpeechServer,
    passage: &str,
    approved: bool,
    request_id: String,
    key: Option<&str>,
) -> Result<(Vec<u8>, SpeechMetadata), String> {
    if !approved {
        return Err(REJECTED.into());
    }
    validate_passage(passage)?;
    let request = Request::begin(request_id)?;
    let settings::Checked { server, template } = settings::check(server)?;
    let target = &server.address;
    let bytes = match server.kind {
        Kind::Coqui => {
            let mut fields = url::form_urlencoded::Serializer::new(String::new());
            fields.append_pair("text", passage);
            if !server.speaker.is_empty() {
                fields.append_pair("speaker_id", &server.speaker);
            }
            if !server.language.is_empty() {
                fields.append_pair("language_id", &server.language);
            }
            request.send(
                target,
                Some((
                    "application/x-www-form-urlencoded; charset=utf-8",
                    fields.finish().into_bytes(),
                )),
                MAX_WAVE,
            )?
        }
        Kind::Piper => {
            let mut payload = json!({"text":passage});
            if !server.speaker.is_empty() {
                payload["voice"] = server.speaker.into();
            }
            request.post_json(target, payload, MAX_WAVE)?
        }
        Kind::Openai => {
            let payload = json!({"model":server.model,"input":passage,"voice":server.speaker,
                "response_format":"wav","speed":server.speed});
            if let Some(secret) = key {
                let bearer = Zeroizing::new(format!("Bearer {secret}"));
                request.post_private(target, payload, &bearer, MAX_WAVE)?
            } else {
                request.post_json(target, payload, MAX_WAVE)?
            }
        }
        Kind::Gradio => gradio::render(&request, &server, template, passage)?,
    };
    let metadata = validate_payload(&bytes).map_err(|_| BAD_RESPONSE)?;
    request.remaining()?;
    Ok((bytes, metadata))
}
