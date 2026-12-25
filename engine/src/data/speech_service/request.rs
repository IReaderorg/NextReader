//! Request IDs are unique per utterance. Remember both cancellations and
//! recent completions briefly so reordered bridge calls cannot submit stale
//! text or replay a request. Never retain the server, passage or response.
use super::{CANCELLED, REJECTED, TIMEOUT, UNAVAILABLE, service_http, settings};
use serde_json::Value;
use std::{
    collections::HashMap,
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

const MAX_ACTIVE: usize = 8;
const MAX_IDS: usize = 1024;
const RETENTION: Duration = Duration::from_secs(60);
const DEADLINE: Duration = Duration::from_secs(45);
const BUSY: &str = "speech.busy";

struct Ticket {
    cancelled: Arc<AtomicBool>,
    settled: Option<Instant>,
}

fn registry() -> &'static Mutex<HashMap<String, Ticket>> {
    static REGISTRY: OnceLock<Mutex<HashMap<String, Ticket>>> = OnceLock::new();
    REGISTRY.get_or_init(Default::default)
}

fn update(id: &str, cancel: bool) -> Result<Arc<AtomicBool>, String> {
    if !settings::token(id) {
        return Err(REJECTED.into());
    }
    let mut tickets = registry().lock().map_err(|_| UNAVAILABLE)?;
    let now = Instant::now();
    tickets.retain(|_, t| {
        t.settled
            .is_none_or(|at| now.saturating_duration_since(at) < RETENTION)
    });
    if let Some(ticket) = tickets.get_mut(id) {
        if cancel {
            ticket.cancelled.store(true, Ordering::Release);
            if ticket.settled.is_some() {
                ticket.settled = Some(now);
            }
            return Ok(ticket.cancelled.clone());
        }
        return Err(if ticket.cancelled.load(Ordering::Acquire) {
            CANCELLED
        } else {
            BUSY
        }
        .into());
    }
    if tickets.len() >= MAX_IDS
        || (!cancel && tickets.values().filter(|t| t.settled.is_none()).count() >= MAX_ACTIVE)
    {
        return Err(BUSY.into());
    }
    let cancelled = Arc::new(AtomicBool::new(cancel));
    tickets.insert(
        id.to_owned(),
        Ticket {
            cancelled: cancelled.clone(),
            settled: cancel.then(Instant::now),
        },
    );
    Ok(cancelled)
}

pub(super) fn cancel(id: &str) -> Result<(), String> {
    update(id, true).map(drop)
}

pub(super) struct Request {
    id: String,
    started: Instant,
    cancelled: Arc<AtomicBool>,
}

impl Drop for Request {
    fn drop(&mut self) {
        if let Ok(mut tickets) = registry().lock()
            && let Some(ticket) = tickets.get_mut(&self.id)
        {
            ticket.settled = Some(Instant::now());
        }
    }
}

impl Request {
    pub fn begin(id: String) -> Result<Self, String> {
        let cancelled = update(&id, false)?;
        Ok(Self {
            id,
            started: Instant::now(),
            cancelled,
        })
    }

    pub fn remaining(&self) -> Result<Duration, String> {
        self.remaining_at(Instant::now())
    }

    fn remaining_at(&self, now: Instant) -> Result<Duration, String> {
        if self.cancelled.load(Ordering::Acquire) {
            return Err(CANCELLED.into());
        }
        DEADLINE
            .checked_sub(now.saturating_duration_since(self.started))
            .filter(|d| !d.is_zero())
            .ok_or_else(|| TIMEOUT.into())
    }

    pub fn post_json(&self, url: &str, payload: Value, limit: usize) -> Result<Vec<u8>, String> {
        let bytes = serde_json::to_vec(&payload).map_err(|_| REJECTED)?;
        self.send(url, Some(("application/json; charset=utf-8", bytes)), limit)
    }

    pub(super) fn catalog(&self, url: &str, bearer: Option<&str>) -> Result<Vec<u8>, String> {
        let mut headers = vec![("Accept", "application/json")];
        if let Some(value) = bearer {
            headers.push(("Authorization", value));
        }
        let (status, bytes) = service_http::provider_bytes(
            "GET",
            url,
            &headers,
            None,
            256 * 1024,
            self.remaining()?.min(Duration::from_secs(10)),
            &self.cancelled,
        )
        .map_err(public_error)?;
        self.remaining()?;
        if status != 200 {
            return Err(UNAVAILABLE.into());
        }
        Ok(bytes)
    }

    pub(super) fn post_private(
        &self,
        url: &str,
        payload: Value,
        bearer: &str,
        limit: usize,
    ) -> Result<Vec<u8>, String> {
        let body = serde_json::to_vec(&payload).map_err(|_| REJECTED)?;
        let (status, bytes) = service_http::provider_bytes(
            "POST",
            url,
            &[
                ("Content-Type", "application/json; charset=utf-8"),
                ("Authorization", bearer),
            ],
            Some(body),
            limit,
            self.remaining()?,
            &self.cancelled,
        )
        .map_err(public_error)?;
        self.remaining()?;
        if status != 200 {
            return Err(UNAVAILABLE.into());
        }
        Ok(bytes)
    }

    pub fn send(
        &self,
        url: &str,
        body: Option<(&str, Vec<u8>)>,
        limit: usize,
    ) -> Result<Vec<u8>, String> {
        let mut headers = Vec::new();
        let method = if body.is_some() { "POST" } else { "GET" };
        let body = body.map(|(mime, bytes)| {
            headers.push(("Content-Type", mime));
            bytes
        });
        let (status, bytes) = service_http::provider_bytes(
            method,
            url,
            &headers,
            body,
            limit,
            self.remaining()?,
            &self.cancelled,
        )
        .map_err(public_error)?;
        self.remaining()?;
        if status != 200 {
            return Err(UNAVAILABLE.into());
        }
        Ok(bytes)
    }

    pub fn events(
        &self,
        url: &str,
        limit: usize,
        complete: impl FnMut(&[u8]) -> Result<bool, String>,
    ) -> Result<Vec<u8>, String> {
        let bytes =
            service_http::provider_events(url, limit, self.remaining()?, &self.cancelled, complete)
                .map_err(public_error)?;
        self.remaining()?;
        Ok(bytes)
    }
}

fn public_error(error: String) -> String {
    match error.as_str() {
        "service.cancelled" => CANCELLED,
        "service.timeout" => TIMEOUT,
        "service.invalid" => "speech.endpoint",
        "service.limit" => super::TOO_LARGE,
        super::BAD_RESPONSE => super::BAD_RESPONSE,
        _ => UNAVAILABLE,
    }
    .into()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn one_deadline_and_cancellation_cover_all_network_phases() {
        let request = Request::begin("speech-unit".into()).expect("lease");
        assert!(Request::begin("speech-unit".into()).is_err());
        assert_eq!(public_error("service.timeout".into()), TIMEOUT);
        assert_eq!(public_error("private message".into()), UNAVAILABLE);
        assert_eq!(
            request.remaining_at(request.started + DEADLINE),
            Err(TIMEOUT.into())
        );
        assert_eq!(
            request.remaining_at(request.started + Duration::from_secs(30)),
            Ok(Duration::from_secs(15))
        );
        cancel("speech-unit").expect("cancel");
        assert_eq!(request.remaining(), Err(CANCELLED.into()));
    }
}
