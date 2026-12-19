//! Anonymous, explicitly approved synthesis. The device keeps its playback
//! cursor. A render submits only the selected short passage to one provider.
mod gradio;
mod request;
mod settings;

use super::service_http;
use crate::domain::{
    speech_service::{MAX_PASSAGE_UTF16, SpeechMetadata, SpeechProvider as Kind, SpeechServer},
    waveform::{MAX_WAVE, validate_payload},
};
use request::Request;
use serde_json::json;

const CANCELLED: &str = "speech.cancelled";
const TIMEOUT: &str = "speech.timeout";
const REJECTED: &str = "speech.rejected";
const UNAVAILABLE: &str = "speech.unavailable";
const TOO_LARGE: &str = "speech.tooLarge";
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
    if !approved {
        return Err(REJECTED.into());
    }
    if passage.len() > 3 * MAX_PASSAGE_UTF16 || passage.encode_utf16().count() > MAX_PASSAGE_UTF16 {
        return Err(TOO_LARGE.into());
    }
    if passage
        .trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
        .is_empty()
        || passage.contains('\0')
    {
        return Err(REJECTED.into());
    }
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
            request.post_json(target, payload, MAX_WAVE)?
        }
        Kind::Gradio => gradio::render(&request, &server, template, passage)?,
    };
    let metadata = validate_payload(&bytes).map_err(|_| BAD_RESPONSE)?;
    request.remaining()?;
    Ok((bytes, metadata))
}
