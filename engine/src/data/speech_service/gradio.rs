//! Gradio's three requests use one approved origin, deadline, and cancellation
//! token. Treat both the event ID and returned file location as untrusted.
use super::{BAD_RESPONSE, MAX_WAVE, Request, SpeechServer, settings::token};
use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;

const MAX_EVENT: usize = 128 * 1024;
const TEMPLATE: &str = "speech.parameters";

pub(super) fn root(legacy: bool) -> &'static str {
    if legacy { "" } else { "/gradio_api" }
}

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
    let stream = request.events(&url, MAX_EVENT, |bytes| event.consume(bytes))?;
    let payload = event.finish(&stream)?;
    let files: Vec<Value> = serde_json::from_slice(&payload).map_err(|_| BAD_RESPONSE)?;
    let file = files
        .get(server.output_index as usize)
        .ok_or(BAD_RESPONSE)?;
    let target = file_url(&server.address, server.legacy, file)?;
    request.send(target.as_str(), None, MAX_WAVE)
}

fn file_url(endpoint: &str, legacy: bool, file: &Value) -> Result<Url, String> {
    let prefix = format!("{}/file=", root(legacy));
    let raw = match file.get("url") {
        None | Some(Value::Null) => {
            let path = file
                .get("path")
                .and_then(Value::as_str)
                .filter(|s| s.starts_with('/') && s.len() <= 3 * 2048)
                .ok_or(BAD_RESPONSE)?;
            format!("{prefix}{path}")
        }
        Some(Value::String(s)) if s.len() <= 3 * 2048 => s.clone(),
        _ => return Err(BAD_RESPONSE.into()),
    };
    if raw.encode_utf16().count() > 2048
        || raw.contains("..")
        || raw.contains(['@', '%', '\\', '?', '#'])
        || raw.chars().any(|c| c.is_whitespace() || c.is_control())
    {
        return Err(BAD_RESPONSE.into());
    }
    let base = Url::parse(endpoint).map_err(|_| BAD_RESPONSE)?;
    let target = base.join(&raw).map_err(|_| BAD_RESPONSE)?;
    let file = target.path().strip_prefix(&prefix).ok_or(BAD_RESPONSE)?;
    if base.origin() != target.origin()
        || !target.username().is_empty()
        || target.password().is_some()
        || file.is_empty()
        || file.starts_with("//")
        || file.contains("://")
    {
        return Err(BAD_RESPONSE.into());
    }
    Ok(target)
}

/// The transport supplies the cumulative byte buffer. Scan each byte once,
/// accepting LF, CRLF and CR across arbitrary boundaries, including UTF-8
/// split between reads. An empty line completes an event without waiting for
/// a long-lived event stream to close.
#[derive(Default)]
struct Completion {
    scanned: usize,
    start: usize,
    complete: bool,
    done: bool,
    data: Vec<u8>,
}

impl Completion {
    fn consume(&mut self, bytes: &[u8]) -> Result<bool, String> {
        while !self.done && self.scanned < bytes.len() {
            let at = self.scanned;
            self.scanned += 1;
            match bytes[at] {
                b'\n' if at > 0 && bytes[at - 1] == b'\r' => self.start = self.scanned,
                b'\n' | b'\r' => {
                    self.line(&bytes[self.start..at])?;
                    self.start = self.scanned;
                }
                _ => {}
            }
        }
        Ok(self.done)
    }

    fn line(&mut self, bytes: &[u8]) -> Result<(), String> {
        let line = std::str::from_utf8(bytes).map_err(|_| BAD_RESPONSE)?;
        if line.is_empty() {
            self.done = self.complete && !self.data.is_empty();
            self.complete = false;
            return Ok(());
        }
        if let Some(name) = line.strip_prefix("event:") {
            self.complete = match name.trim() {
                "complete" => true,
                "error" => return Err(BAD_RESPONSE.into()),
                _ => false,
            };
            self.data.clear();
        } else if self.complete
            && let Some(data) = line.strip_prefix("data:")
        {
            self.data.extend_from_slice(data.as_bytes());
            self.data.push(b'\n');
        }
        Ok(())
    }

    fn finish(mut self, bytes: &[u8]) -> Result<Vec<u8>, String> {
        // Some compatible servers close immediately after the final data line.
        if !self.consume(bytes)? {
            if self.start < bytes.len() {
                self.line(&bytes[self.start..])?;
            }
            self.line(b"")?;
        }
        if !self.done {
            return Err(BAD_RESPONSE.into());
        }
        Ok(self.data)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_file_on_the_selected_origin_and_path_can_be_downloaded() {
        let base = "https://example.org/gradio_api/call/speak";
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
                file_url(base, false, &json!({"url":url})).expect_err("blocked"),
                BAD_RESPONSE
            );
        }
        let absolute = "https://example.org/gradio_api/file=/tmp/test.wav";
        assert_eq!(
            file_url(base, false, &json!({"url":absolute}))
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
