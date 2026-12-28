//! A public, single-use service credential. The guest receives a success
//! acknowledgement for bootstrap and issues a separate, reviewed JSON POST.
//! This scope has no account, ambient jar, redirects or credential renewal.
use super::{ControlledRequest, DENIED, HttpTransport, PlaybackSession, RawHttpResponse};
use omnira_source_sdk::content::PlaybackExchange;
use serde_json::Value;
use std::{
    sync::{Mutex, atomic::Ordering},
    time::{Duration, Instant},
};
use zeroize::{Zeroize, Zeroizing};

#[cfg(test)]
mod tests;

const INVALID: &str = "source.invalid_response";
const EXPIRED: &str = "source.expired";

pub(super) struct Exchange {
    paths: PlaybackExchange,
    phase: Mutex<Phase>,
}

enum Phase {
    Fresh,
    Ready(Pending),
    Spent,
}

struct Pending {
    token: Zeroizing<String>,
    issued: Instant,
}

impl Pending {
    fn authorization(&self) -> Result<String, String> {
        if self.issued.elapsed() >= Duration::from_secs(60) {
            return Err(EXPIRED.into());
        }
        Ok(format!("Bearer {}", self.token.as_str()))
    }
}

impl Exchange {
    pub(super) fn new(paths: PlaybackExchange) -> Self {
        Self {
            paths,
            phase: Mutex::new(Phase::Fresh),
        }
    }

    pub(super) fn finish(&self) {
        *self.phase.lock().unwrap_or_else(|e| e.into_inner()) = Phase::Spent;
    }

    fn begin(&self, path: &str, req: &ControlledRequest<'_>) -> Result<Option<Pending>, String> {
        // HTTP v2 supplies exactly these two defaults, then a body type. No
        // arbitrary guest header, cookie, range or account bearer is allowed.
        let mut values = req.headers.iter().map(|(k, v)| (k.as_str(), v.as_str()));
        if !values
            .by_ref()
            .take(crate::http::REQUEST_DEFAULTS.len())
            .eq(crate::http::REQUEST_DEFAULTS.iter().copied())
        {
            return Err(DENIED.into());
        }
        let mut state = self.phase.lock().map_err(|_| DENIED)?;
        match (&*state, req.method, req.body) {
            (Phase::Fresh, "GET", None)
                if path == self.paths.bootstrap && values.next().is_none() =>
            {
                *state = Phase::Spent;
                Ok(None)
            }
            (Phase::Ready(_), "POST", Some(body))
                if path == self.paths.submit
                    && values.eq([("content-type", "application/json")])
                    && body.len() <= 8192
                    && serde_json::from_slice::<Value>(body).is_ok_and(|v| v.is_object()) =>
            {
                match std::mem::replace(&mut *state, Phase::Spent) {
                    Phase::Ready(pending) => Ok(Some(pending)),
                    _ => Err(DENIED.into()),
                }
            }
            _ => Err(DENIED.into()),
        }
    }

    fn prepare(&self, body: &[u8]) -> Result<(), String> {
        let mut root: Value = serde_json::from_slice(body).map_err(|_| INVALID)?;
        let mut value = &mut root;
        for name in self.paths.field.split('.') {
            value = value.get_mut(name).ok_or(INVALID)?;
        }
        let Value::String(token) = value.take() else {
            return Err(INVALID.into());
        };
        let token = Zeroizing::new(token);
        let bare = token.trim_end_matches('=');
        if !(8..=4096).contains(&token.len())
            || bare.is_empty()
            || !bare
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"-._~+/".contains(&b))
        {
            return Err(INVALID.into());
        }
        *self.phase.lock().map_err(|_| DENIED)? = Phase::Ready(Pending {
            token,
            issued: Instant::now(),
        });
        Ok(())
    }

    pub(super) fn send(
        &self,
        session: &PlaybackSession,
        transport: &dyn HttpTransport,
        req: &ControlledRequest<'_>,
        cancelled: &std::sync::atomic::AtomicBool,
    ) -> Result<RawHttpResponse, String> {
        let active = || -> Result<(), String> {
            if cancelled.load(Ordering::Acquire) || req.cancelled.load(Ordering::Acquire) {
                return Err("source.cancelled".into());
            }
            if !session.active() {
                return Err(EXPIRED.into());
            }
            Ok(())
        };
        active()?;
        let mut headers = session.lookup_headers(req.url, req.headers)?;
        let pending = self.begin(&req.url[url::Position::BeforePath..], req)?;
        let cap = req.max_bytes.min(if pending.is_some() {
            1024 * 1024
        } else {
            65536
        });
        if let Some(pending) = pending.as_ref() {
            headers.push(("Authorization".into(), pending.authorization()?));
        }
        let headers = Zeroizing::new(headers);
        let result = transport.send_controlled(&ControlledRequest {
            headers: &headers,
            max_bytes: cap,
            ..*req
        });
        let mut response = result?;
        // Erase even unsuccessful bootstrap replies and all upstream headers.
        let body = Zeroizing::new(std::mem::take(&mut response.body));
        let challenge = response.headers.iter().any(|(name, value)| {
            name.eq_ignore_ascii_case("cf-mitigated")
                && value.trim().eq_ignore_ascii_case("challenge")
        });
        response.headers.zeroize();
        active()?;
        if challenge {
            return Err("source.verification".into());
        }
        if !(200..=599).contains(&response.status) || (300..400).contains(&response.status) {
            return Err(DENIED.into());
        }
        if body.len() > cap {
            return Err("source.limit".into());
        }
        response
            .headers
            .push(("content-type".into(), "application/json".into()));
        response.body = b"{}".to_vec();
        if (200..300).contains(&response.status) {
            if let Some(pending) = pending {
                // Re-encode to remove duplicate fields and detect JSON-escaped
                // reflections of the service credential before crossing WASM.
                let result: Value = serde_json::from_slice(&body).map_err(|_| INVALID)?;
                if !result.is_object() || reflects(&result, &pending.token) {
                    return Err(INVALID.into());
                }
                response.body = serde_json::to_vec(&result).map_err(|_| INVALID)?;
                if response.body.len() > cap {
                    return Err("source.limit".into());
                }
            } else {
                self.prepare(&body)?;
            }
            session.received(req.url, std::iter::empty())?;
        }
        Ok(response)
    }
}

fn reflects(node: &Value, token: &str) -> bool {
    match node {
        Value::Object(fields) => fields
            .iter()
            .any(|(key, value)| key.contains(token) || reflects(value, token)),
        Value::Array(items) => items.iter().any(|value| reflects(value, token)),
        Value::String(value) => value.contains(token),
        _ => false,
    }
}
