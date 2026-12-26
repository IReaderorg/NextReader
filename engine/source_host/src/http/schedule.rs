//! Shared by all profile handles on a host. Never hold the scheduling lock
//! during network operations, provider callbacks or sleeps.
use super::extended::{CANCELLED, RATE_LIMITED, TIMEOUT, UNAVAILABLE};
use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

pub(super) fn remaining(deadline: Instant, cancelled: &AtomicBool) -> Result<Duration, String> {
    if cancelled.load(Ordering::Relaxed) {
        return Err(CANCELLED.into());
    }
    let remaining = deadline.saturating_duration_since(Instant::now());
    if remaining.is_zero() {
        return Err(TIMEOUT.into());
    }
    Ok(remaining)
}

pub(super) fn pause(
    delay: Duration,
    deadline: Instant,
    cancelled: &AtomicBool,
) -> Result<(), String> {
    let end = Instant::now() + delay;
    loop {
        let budget = remaining(deadline, cancelled)?;
        let wait = end.saturating_duration_since(Instant::now());
        if wait.is_zero() {
            return Ok(());
        }
        std::thread::sleep(wait.min(budget).min(Duration::from_millis(25)));
    }
}

#[derive(Default)]
pub(crate) struct Schedule {
    origins: Mutex<HashMap<String, Origin>>,
}

struct Origin {
    next: Instant,
    cooldown: Instant,
    in_flight: u8,
}

pub(super) struct Permit<'a> {
    schedule: &'a Schedule,
    origin: &'a str,
}

impl Schedule {
    pub(super) fn acquire<'a>(
        &'a self,
        origin: &'a str,
        foreground: bool,
        deadline: Instant,
        cancelled: &AtomicBool,
    ) -> Result<Permit<'a>, String> {
        loop {
            remaining(deadline, cancelled)?;
            let wait = {
                let mut origins = self.origins.lock().map_err(|_| UNAVAILABLE)?;
                let now = Instant::now();
                if origins.len() >= 128 && !origins.contains_key(origin) {
                    origins.retain(|_, o| o.in_flight > 0 || o.next > now || o.cooldown > now);
                    if origins.len() >= 128 {
                        return Err(RATE_LIMITED.into());
                    }
                }
                let entry = origins.entry(origin.to_owned()).or_insert(Origin {
                    next: now,
                    cooldown: now,
                    in_flight: 0,
                });
                if entry.cooldown > now {
                    return Err(RATE_LIMITED.into());
                }
                // Reserve the third connection and the first 75 ms of each
                // slot for foreground work. Neither lane can skip a cooldown.
                let max = if foreground { 3 } else { 2 };
                let ready = if foreground || entry.next == now {
                    entry.next
                } else {
                    entry.next + Duration::from_millis(75)
                };
                if now >= ready && entry.in_flight < max {
                    entry.in_flight += 1;
                    entry.next = now + Duration::from_millis(125);
                    return Ok(Permit {
                        schedule: self,
                        origin,
                    });
                }
                ready
                    .saturating_duration_since(now)
                    .max(Duration::from_millis(10))
            };
            pause(wait, deadline, cancelled)?;
        }
    }
}

impl Permit<'_> {
    pub(super) fn cooldown(&self, seconds: u64) {
        if let Ok(mut origins) = self.schedule.origins.lock()
            && let Some(entry) = origins.get_mut(self.origin)
        {
            let until = Instant::now() + Duration::from_secs(seconds.clamp(1, 3600));
            entry.cooldown = entry.cooldown.max(until);
        }
    }
}

impl Drop for Permit<'_> {
    fn drop(&mut self) {
        if let Ok(mut origins) = self.schedule.origins.lock()
            && let Some(entry) = origins.get_mut(self.origin)
        {
            entry.in_flight = entry.in_flight.saturating_sub(1);
        }
    }
}
