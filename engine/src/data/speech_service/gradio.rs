//! Gradio's three requests use one approved origin, deadline, and cancellation
//! token. Treat both the event ID and returned file location as untrusted.
use super::{BAD_RESPONSE, MAX_WAVE, Request, SpeechServer, settings::token};
pub(super) use crate::data::service_http::gradio::root;
use crate::data::service_http::gradio::{Completion, file_url};
use serde::Deserialize;
use serde_json::{Value, json};

const MAX_EVENT: usize = 128 * 1024;
const TEMPLATE: &str = "speech.parameters";

pub(super) fn template(raw: &str) -> Result<Vec<Value>, String> {
    if raw.len() > 3 * 2048 || raw.encode_utf16().count() > 2048 {
        return Err(TEMPLATE.into());
    }
    let entries: Vec<Value> = serde_json::from_str(raw).map_err(|_| TEMPLATE)?;
    if entries.len() > 32
        || entries.iter().filter(|item| **item == "{text}").count() != 1
        || entries.iter().any(|v| v.is_array() || v.is_object())
    {
        return Err(TEMPLATE.into());
    }
    Ok(entries)
}

#[derive(Deserialize)]
struct Job {
    event_id: String,
}

pub(super) fn render(
    request: &Request,
    server: &SpeechServer,
    mut inputs: Vec<Value>,
    passage: &str,
) -> Result<Vec<u8>, String> {
    let slot = inputs
        .iter_mut()
        .find(|item| **item == "{text}")
        .ok_or(TEMPLATE)?;
    *slot = Value::String(passage.to_owned());
    let bytes = request.post_json(&server.address, json!({"data":inputs}), MAX_EVENT)?;
    let job: Job = serde_json::from_slice(&bytes).map_err(|_| BAD_RESPONSE)?;
    if !token(&job.event_id) {
        return Err(BAD_RESPONSE.into());
    }
    let url = format!("{}/{}", server.address, job.event_id);
    let mut event = Completion::default();
    let stream = request.events(&url, MAX_EVENT, |bytes| {
        event.consume(bytes).map_err(|_| BAD_RESPONSE.to_owned())
    })?;
    let payload = event.finish(&stream).map_err(|_| BAD_RESPONSE)?;
    let target = audio_file(
        &server.address,
        server.legacy,
        server.output_index as usize,
        &payload,
    )?;
    request.send(target.as_str(), None, MAX_WAVE)
}

fn audio_file(
    endpoint: &str,
    legacy: bool,
    index: usize,
    payload: &[u8],
) -> Result<url::Url, String> {
    let files: Vec<Value> = serde_json::from_slice(payload).map_err(|_| BAD_RESPONSE)?;
    let file = files.get(index).ok_or(BAD_RESPONSE)?;
    file_url(endpoint, legacy, file).map_err(|_| BAD_RESPONSE.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_file_on_the_selected_origin_and_path_can_be_downloaded() {
        let base = "https://example.org/gradio_api/call/speak";
        let payload =
            |url: &str| serde_json::to_vec(&json!([null, {"url": url}])).expect("audio response");
        for url in [
            "https://different.example/gradio_api/file=x",
            "https://example.org:8080/gradio_api/file=x",
            "http://example.org/gradio_api/file=x",
            "https://example.org/private",
            "https://evil@example.org/gradio_api/file=/tmp/test.wav",
            "/gradio_api/file=abc?token=private",
            "/gradio_api/file=/tmp/../danger.wav",
            "/gradio_api/file=/tmp/%2e%2e/danger.wav",
            "/file=/tmp/audio.wav",
            "/gradio_api/file=",
            "/gradio_api/file=https://other.example/audio.wav",
            "/gradio_api/file=//other.example/share.wav",
        ] {
            assert_eq!(
                audio_file(base, false, 1, &payload(url)).expect_err("blocked"),
                BAD_RESPONSE
            );
        }
        let absolute = "https://example.org/gradio_api/file=/tmp/test.wav";
        assert_eq!(
            audio_file(base, false, 2, &payload(absolute)).expect_err("missing output"),
            BAD_RESPONSE
        );
        assert_eq!(
            audio_file(base, false, 1, &payload(absolute))
                .expect("same server")
                .as_str(),
            absolute
        );
    }

    #[test]
    fn fragmented_unicode_and_unterminated_final_events_are_supported() {
        for suffix in ["", "\r", "\n", "\r\n\r\n"] {
            let stream =
                format!("event: heartbeat\ndata: null\n\nevent: complete\ndata: [\"雪\"]{suffix}");
            let mut parser = Completion::default();
            for len in 1..=stream.len() {
                parser.consume(&stream.as_bytes()[..len]).expect("read");
            }
            let bytes = parser.finish(stream.as_bytes()).expect("complete");
            assert_eq!(
                serde_json::from_slice::<Value>(&bytes).expect("json"),
                json!(["雪"])
            );
        }
    }

    #[test]
    fn input_template_has_only_scalars_and_exactly_one_text_slot() {
        let too_many = format!(r#"["{{text}}"{}]"#, ",false".repeat(32));
        assert!(template(&too_many).is_err());
        assert!(template(&" ".repeat(2049)).is_err());
        assert!(template(r#"["{text}","hi",null,1.5,true]"#).is_ok());
    }
}
