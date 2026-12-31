//! Retry the failed GET hop, never the guest command, a cookie exchange or a write.
use super::extended::{LIMIT, TIMEOUT, header};
use super::schedule::{Schedule, pause, remaining};
use super::{ControlledRequest, HttpBroker, RawHttpResponse, Url};
use crate::policy::NetworkPolicy;
use std::hash::{BuildHasher, RandomState};
use std::sync::atomic::AtomicBool;
use std::time::{Duration, Instant};
use time::OffsetDateTime;

pub(crate) const READ_RETRIES: u8 = 2;

pub(crate) struct ReadRetry<'a> {
    pub schedule: &'a Schedule,
    pub deadline: Instant,
    pub cancelled: &'a AtomicBool,
    pub requests: &'a mut u32,
    pub max_requests: u32,
    pub budget: &'a mut u8,
    pub min_interval: Duration,
}

impl ReadRetry<'_> {
    pub(super) fn send(
        &mut self,
        broker: &HttpBroker<'_>,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
    ) -> Result<RawHttpResponse, String> {
        let origin = NetworkPolicy::canonical_origin(url)?;
        let mut attempts = 0;
        #[cfg(not(test))]
        let mut rate_limit_attempts = 0u8;
        loop {
            let permit = self.schedule.acquire_paced(
                &origin,
                true,
                self.min_interval,
                self.deadline,
                self.cancelled,
            )?;
            if attempts != 0 {
                if !broker.transport.offline_replay() {
                    broker
                        .policy
                        .validate_request_url(url.as_str(), false)
                        .map_err(|_| super::extended::PERMISSION)?;
                }
                *self.requests += 1;
            }
            let result = broker.transport.send_controlled(&ControlledRequest {
                url,
                method,
                headers,
                body: None,
                timeout: remaining(self.deadline, self.cancelled)?,
                max_bytes: broker.max_bytes,
                cancelled: self.cancelled,
            });
            remaining(self.deadline, self.cancelled)?;
            if result
                .as_ref()
                .is_ok_and(|reply| reply.body.len() > broker.max_bytes)
            {
                return Err(LIMIT.into());
            }
            match failure(&result)? {
                Failure::Limited(seconds) => {
                    #[cfg(test)]
                    {
                        permit.cooldown(seconds);
                        return result;
                    }
                    #[cfg(not(test))]
                    {
                        drop(permit);
                        if rate_limit_attempts < 3 && *self.requests < self.max_requests {
                            let jitter = RandomState::new().hash_one(Instant::now()) % 350;
                            let backoff_secs = if seconds >= 60 {
                                1u64 << rate_limit_attempts
                            } else {
                                seconds.clamp(1, 6)
                            };
                            let delay =
                                Duration::from_secs(backoff_secs) + Duration::from_millis(jitter);
                            if remaining(self.deadline, self.cancelled)? > delay {
                                pause(delay, self.deadline, self.cancelled)?;
                                rate_limit_attempts += 1;
                                attempts += 1;
                                continue;
                            }
                        }
                        return result;
                    }
                }
                Failure::Transient if *self.requests < self.max_requests => {}
                _ => return result,
            }
            drop(permit);
            if !wait(&mut attempts, 0, self.budget, self.deadline, self.cancelled)? {
                return result;
            }
        }
    }
}

pub(super) enum Failure {
    Transient,
    Limited(u64),
    Other,
}

pub(super) fn failure(response: &Result<RawHttpResponse, String>) -> Result<Failure, String> {
    let reply = match response {
        Err(error) if matches!(error.as_str(), "source.network" | TIMEOUT) => {
            return Ok(Failure::Transient);
        }
        Ok(reply) if matches!(reply.status, 408 | 429 | 500 | 502..=504) => reply,
        _ => return Ok(Failure::Other),
    };
    let delay = header(reply, "retry-after")?;
    if reply.status == 429 || delay.is_some() {
        return Ok(Failure::Limited(retry_after(
            delay,
            OffsetDateTime::now_utc(),
        )));
    }
    // Let the guest see a challenge or an authentication decision exactly once.
    let Ok(body) = std::str::from_utf8(&reply.body) else {
        return Ok(Failure::Other);
    };
    if reply.headers.iter().any(|(key, _)| {
        key.eq_ignore_ascii_case("set-cookie") || key.eq_ignore_ascii_case("www-authenticate")
    }) || crate::cache::challenge(
        reply.status,
        reply.headers.iter().map(|(k, v)| (k, v)),
        body,
    ) {
        return Ok(Failure::Other);
    }
    Ok(Failure::Transient)
}

fn retry_after(value: Option<&str>, now: OffsetDateTime) -> u64 {
    let Some(value) = value.map(str::trim) else {
        return 60;
    };
    if let Ok(seconds) = value.parse::<u64>() {
        return seconds;
    }
    super::http_timestamp(value)
        .map(|stamp| (stamp - now.unix_timestamp()).max(1) as u64)
        .unwrap_or(60)
}

/// An explicit v2 limit replaces (never adds to) the foreground budget.
/// The latter is shared across the entire guest call, redirects included.
pub(super) fn wait(
    attempts: &mut u8,
    explicit: u8,
    automatic: &mut u8,
    deadline: Instant,
    cancelled: &AtomicBool,
) -> Result<bool, String> {
    if explicit == 0 {
        if *automatic == 0 {
            return Ok(false);
        }
    } else if *attempts >= explicit {
        return Ok(false);
    }
    // Small independent jitter keeps simultaneous reads off the same retry slot.
    let jitter = RandomState::new().hash_one(Instant::now()) % 100;
    let delay = Duration::from_millis((if *attempts == 0 { 150 } else { 450 }) + jitter);
    if remaining(deadline, cancelled)? <= delay {
        return Ok(false);
    }
    pause(delay, deadline, cancelled)?;
    *attempts += 1;
    if explicit == 0 {
        *automatic -= 1;
    }
    Ok(true)
}

#[cfg(test)]
mod tests;
