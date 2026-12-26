//! A finite anonymous read against the WSS counterpart of one approved origin.
use super::{
    CANCELLED, ControlledRequest, Execution, INVALID, LIMIT, NetworkPolicy, PERMISSION,
    RATE_LIMITED, TIMEOUT, UNAVAILABLE, UNSUPPORTED, remaining,
};
use crate::http::websocket::{MAX_MESSAGE, MAX_MESSAGES, MAX_WINDOW};
use std::time::{Duration, Instant};

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct Command {
    op: String,
    version: u32,
    #[serde(deserialize_with = "crate::media::object")]
    request: Window,
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct Window {
    url: String,
    timeout_ms: u32,
    max_messages: u8,
}

impl Execution<'_> {
    pub(super) fn messages(&mut self, bytes: &[u8]) -> Result<Vec<String>, String> {
        if !self.contract.enabled || !self.contract.websocket {
            return Err(UNSUPPORTED.into());
        }
        if bytes.len() > 8192 || *self.requests >= self.limits.max_requests {
            return Err(LIMIT.into());
        }
        let command: Command = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        if command.op != "websocket" || command.version != 1 {
            return Err(UNSUPPORTED.into());
        }
        let window = command.request;
        if !(250..=5000).contains(&window.timeout_ms)
            || !(1..=MAX_MESSAGES).contains(&window.max_messages)
            || self.limits.max_response_bytes == 0
        {
            return Err(LIMIT.into());
        }
        let access = self.access.ok_or(PERMISSION)?;
        let digest = self.contract.digest.as_deref().ok_or(PERMISSION)?;
        let target = window.url.strip_prefix("wss://").ok_or(PERMISSION)?;
        if target.starts_with('/')
            || target.contains(['?', '#', '@'])
            || (self.policy.allow_loopback && !self.transport.offline_replay())
        {
            return Err(PERMISSION.into());
        }
        // Check the normal HTTPS grant without an extra DNS lookup. The live
        // transport resolves once and connects directly to that public address.
        let raw = format!("https://{target}");
        let mut url = self.destination(&raw)?;
        if self.policy.allow_loopback {
            // Synthetic fixtures skip DNS only, never URL or origin rules.
            crate::policy::validate_public_https_url(&raw).map_err(|_| PERMISSION)?;
        }
        let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| PERMISSION)?;
        url.set_scheme("wss").map_err(|_| PERMISSION)?;
        let source = &self.contract.source;
        let allowed = || access.foreground() && access.allow_websocket(source, digest, &origin);
        if !allowed() {
            return Err(PERMISSION.into());
        }
        let window_time = Duration::from_millis(u64::from(window.timeout_ms));
        let budget = self.limits.deadline.saturating_sub(self.started.elapsed());
        let deadline = Instant::now() + window_time.min(budget);
        let permit = self
            .schedule
            .acquire(&origin, true, deadline, self.cancelled)?;
        if !allowed() {
            return Err(PERMISSION.into());
        }
        *self.requests += 1;
        let request = ControlledRequest {
            url: &url,
            method: "GET",
            headers: &[],
            body: None,
            timeout: remaining(deadline, self.cancelled)?,
            max_bytes: MAX_WINDOW.min(self.limits.max_response_bytes),
            cancelled: self.cancelled,
        };
        let result = self
            .transport
            .websocket_window(&request, window.max_messages, &allowed);
        if self.cancelled.load(std::sync::atomic::Ordering::Acquire) {
            return Err(CANCELLED.into());
        }
        if self.started.elapsed() >= self.limits.deadline {
            return Err(TIMEOUT.into());
        }
        if !allowed() {
            return Err(PERMISSION.into());
        }
        let messages = match result {
            Ok(messages) => messages,
            Err(error) if error == RATE_LIMITED => {
                permit.cooldown(60);
                return Err(error);
            }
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
        if messages.len() > usize::from(window.max_messages)
            || messages.iter().any(|message| message.len() > MAX_MESSAGE)
            || messages.iter().map(String::len).sum::<usize>() > request.max_bytes
        {
            return Err(LIMIT.into());
        }
        Ok(messages)
    }
}
