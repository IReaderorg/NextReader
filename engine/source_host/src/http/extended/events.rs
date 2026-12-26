//! One finite, anonymous SSE read per guest operation. No automatic reconnect,
//! retry hint, cursor replay, background job, credential jar or response cache.
use super::{
    AUTH, Approved, CANCELLED, ControlledRequest, Execution, INVALID, LIMIT, NetworkPolicy,
    PERMISSION, RATE_LIMITED, TIMEOUT, UNAVAILABLE, UNSUPPORTED, header, remaining, reply,
};
use crate::http::{EVENT_HEADERS, is_event_stream};
use serde::{Deserialize, Serialize};
use std::time::{Duration, Instant};

const WINDOW_BYTES: usize = 64 * 1024;
const MAX_DATA: usize = 16 * 1024;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Command {
    op: String,
    version: u32,
    #[serde(deserialize_with = "crate::media::object")]
    request: Window,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Window {
    url: String,
    timeout_ms: u32,
    max_events: u8,
}

#[derive(Serialize)]
pub(crate) struct Event {
    event: String,
    data: String,
    id: Option<String>,
}

impl Execution<'_> {
    pub(super) fn events(&mut self, bytes: &[u8]) -> Result<Vec<Event>, String> {
        if !self.contract.enabled || !self.contract.sse {
            return Err(UNSUPPORTED.into());
        }
        if bytes.len() > 8192 || *self.requests >= self.limits.max_requests {
            return Err(LIMIT.into());
        }
        let command: Command = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        if command.op != "events" || command.version != 1 {
            return Err(UNSUPPORTED.into());
        }
        let window = command.request;
        if !(250..=5000).contains(&window.timeout_ms) || !(1..=16).contains(&window.max_events) {
            return Err(LIMIT.into());
        }
        let access = self.access.ok_or(PERMISSION)?;
        let digest = self.contract.digest.as_deref().ok_or(PERMISSION)?;
        let url = self.destination(&window.url)?;
        if url.scheme() != "https"
            || url.query_pairs().any(|(name, _)| {
                matches!(
                    name.to_ascii_lowercase().as_str(),
                    "access_token"
                        | "refresh_token"
                        | "id_token"
                        | "token"
                        | "authorization"
                        | "bearer"
                        | "cookie"
                        | "password"
                        | "api_key"
                        | "client_secret"
                )
            })
        {
            return Err(PERMISSION.into());
        }
        let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| PERMISSION)?;
        let allowed =
            || access.foreground() && access.allow_sse(&self.contract.source, digest, &origin);
        if !allowed() {
            return Err(PERMISSION.into());
        }
        let timeout = Duration::from_millis(u64::from(window.timeout_ms));
        let deadline = Instant::now()
            + timeout.min(self.limits.deadline.saturating_sub(self.started.elapsed()));
        let permit = self
            .schedule
            .acquire(&origin, true, deadline, self.cancelled)?;
        *self.requests += 1;
        self.policy
            .validate_request_url(url.as_str(), false)
            .map_err(|_| PERMISSION)?;
        if !allowed() {
            return Err(PERMISSION.into());
        }
        let max_bytes = WINDOW_BYTES.min(self.limits.max_response_bytes);
        if max_bytes == 0 {
            return Err(LIMIT.into());
        }
        let headers = EVENT_HEADERS.map(|(name, value)| (name.to_owned(), value.to_owned()));
        let request = ControlledRequest {
            url: &url,
            method: "GET",
            headers: &headers,
            body: None,
            timeout: remaining(deadline, self.cancelled)?,
            max_bytes,
            cancelled: self.cancelled,
        };
        let mut reader = Reader::default();
        let mut budget = max_bytes;
        let mut checked = Instant::now();
        let result = self.transport.event_window(&request, &mut |chunk| {
            remaining(deadline, self.cancelled)?;
            if !access.foreground() {
                return Err(PERMISSION.into());
            }
            if checked.elapsed() >= Duration::from_millis(250) {
                if !allowed() {
                    return Err(PERMISSION.into());
                }
                checked = Instant::now();
            }
            budget = budget.checked_sub(chunk.len()).ok_or(LIMIT)?;
            reader.push(chunk, usize::from(window.max_events))
        });
        remaining(deadline, self.cancelled)?;
        if !allowed() {
            return Err(PERMISSION.into());
        }
        let reply = match result {
            Ok(reply) => reply,
            Err(error)
                if matches!(
                    error.as_str(),
                    CANCELLED | TIMEOUT | INVALID | LIMIT | PERMISSION | UNSUPPORTED
                ) =>
            {
                return Err(error);
            }
            Err(_) => return Err(UNAVAILABLE.into()),
        };
        if reply.headers.len() > 96 || !reply.body.is_empty() {
            return Err(LIMIT.into());
        }
        let retry = header(&reply, "retry-after")?;
        if reply.status == 429 || (reply.status == 503 && retry.is_some()) {
            permit.cooldown(retry.and_then(|s| s.parse().ok()).unwrap_or(60));
            return Err(RATE_LIMITED.into());
        }
        match reply.status {
            200 => (),
            204 => return Ok(Vec::new()),
            401 | 407 => return Err(AUTH.into()),
            300..=399 | 403 => return Err(PERMISSION.into()),
            451 => return Err("source.region".into()),
            101 => return Err(UNSUPPORTED.into()),
            _ => return Err(UNAVAILABLE.into()),
        }
        let mime = header(&reply, "content-type")?.ok_or(UNSUPPORTED)?;
        if !is_event_stream(mime)
            || mime.split(';').skip(1).any(|s| {
                s.split_once('=').is_some_and(|(key, value)| {
                    key.trim().eq_ignore_ascii_case("charset")
                        && !value.trim().trim_matches('"').eq_ignore_ascii_case("utf-8")
                })
            })
            || header(&reply, "content-encoding")?
                .is_some_and(|s| !s.eq_ignore_ascii_case("identity"))
            || header(&reply, "content-range")?.is_some()
            || header(&reply, "upgrade")?.is_some()
        {
            return Err(UNSUPPORTED.into());
        }
        let cookies: Vec<_> = reply
            .headers
            .iter()
            .filter(|(k, _)| k.eq_ignore_ascii_case("set-cookie"))
            .map(|(_, v)| v.as_str())
            .collect();
        if cookies.len() > 16
            || cookies
                .iter()
                .any(|s| s.len() > 4096 || s.contains(char::is_control))
        {
            return Err(LIMIT.into());
        }
        let anonymous = Approved {
            headers: Vec::new(),
            jar: None,
        };
        for event in &reader.events {
            if [&event.data, &event.event]
                .into_iter()
                .chain(event.id.iter())
                .any(|value| reply::sensitive(value, &anonymous, &cookies))
            {
                return Err(AUTH.into());
            }
        }
        if serde_json::to_vec(&reader.events)
            .map_err(|_| INVALID)?
            .len()
            > max_bytes
        {
            return Err(LIMIT.into());
        }
        Ok(reader.events)
    }
}

#[derive(Default)]
struct Reader {
    line: Vec<u8>,
    first_seen: bool,
    after_cr: bool,
    data: String,
    event: String,
    last_id: Option<String>,
    events: Vec<Event>,
}

impl Reader {
    fn push(&mut self, chunk: &[u8], maximum: usize) -> Result<bool, String> {
        for &byte in chunk {
            if self.after_cr && byte == b'\n' {
                self.after_cr = false;
                continue;
            }
            self.after_cr = byte == b'\r';
            if matches!(byte, b'\r' | b'\n') {
                self.line_end()?;
                self.line.clear();
                if self.events.len() >= maximum {
                    return Ok(true);
                }
            } else if self.line.len() >= 8192 {
                return Err(LIMIT.into());
            } else {
                self.line.push(byte);
            }
        }
        Ok(false)
    }

    fn line_end(&mut self) -> Result<(), String> {
        let mut line = std::str::from_utf8(&self.line).map_err(|_| INVALID)?;
        if !self.first_seen {
            self.first_seen = true;
            line = line.strip_prefix('\u{feff}').unwrap_or(line);
        }
        if line.is_empty() {
            let event = std::mem::take(&mut self.event);
            // Only a blank line commits a frame. Drop unfinished data at EOF.
            if !self.data.is_empty() {
                self.data.pop();
                self.events.push(Event {
                    event: if event.is_empty() {
                        "message".into()
                    } else {
                        event
                    },
                    data: std::mem::take(&mut self.data),
                    id: self.last_id.clone(),
                });
            }
            return Ok(());
        }
        let (field, raw) = line.split_once(':').unwrap_or((line, ""));
        let value = raw.strip_prefix(' ').unwrap_or(raw);
        match field {
            "data" => {
                if self.data.len() + value.len() + 1 > MAX_DATA {
                    return Err(LIMIT.into());
                }
                self.data.push_str(value);
                self.data.push('\n');
            }
            "event" => {
                if value.len() > 96 || value.contains(char::is_control) {
                    return Err(INVALID.into());
                }
                self.event = value.into();
            }
            "id" if !value.contains('\0') => {
                if value.len() > 256 || value.contains(char::is_control) {
                    return Err(INVALID.into());
                }
                self.last_id = (!value.is_empty()).then(|| value.to_owned());
            }
            _ => (),
        }
        Ok(())
    }
}
