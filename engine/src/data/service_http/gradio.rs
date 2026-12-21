//! Gradio uploads are never trusted redirects. Speech and image requests
//! use the same event parser and same-origin download rules.
use serde_json::Value;
use url::Url;
const BAD_RESPONSE: &str = "service.invalid";

pub(crate) fn root(legacy: bool) -> &'static str {
    if legacy { "" } else { "/gradio_api" }
}

pub(crate) fn file_url(endpoint: &str, legacy: bool, file: &Value) -> Result<Url, String> {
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
pub(crate) struct Completion {
    scanned: usize,
    start: usize,
    complete: bool,
    done: bool,
    data: Vec<u8>,
}

impl Completion {
    pub(crate) fn consume(&mut self, bytes: &[u8]) -> Result<bool, String> {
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

    pub(crate) fn finish(mut self, bytes: &[u8]) -> Result<Vec<u8>, String> {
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
