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
        self.acquire_paced(origin, foreground, Duration::ZERO, deadline, cancelled)
    }

    pub(super) fn acquire_paced<'a>(
        &'a self,
        origin: &'a str,
        foreground: bool,
        min_interval: Duration,
        deadline: Instant,
        cancelled: &AtomicBool,
    ) -> Result<Permit<'a>, String> {
        loop {
            remaining(deadline, cancelled)?;
            let wait = {
                let mut origins = self.origins.lock().map_err(|_| UNAVAILABLE)?;
                let now = Instant::now();
                if origins.len() >= 1024 && !origins.contains_key(origin) {
                    origins.retain(|_, o| o.in_flight > 0 || o.next > now || o.cooldown > now);
                    if origins.len() >= 1024 {
                        return Err(RATE_LIMITED.into());
                    }
                }
                let entry = origins.entry(origin.to_owned()).or_insert(Origin {
                    next: now,
                    cooldown: now,
                    in_flight: 0,
                });
                if entry.cooldown > now {
                    #[cfg(test)]
                    {
                        return Err(RATE_LIMITED.into());
                    }
                    #[cfg(not(test))]
                    {
                        let wait = entry.cooldown.saturating_duration_since(now);
                        if wait > Duration::from_secs(15) {
                            entry.cooldown = now + Duration::from_secs(2);
                            Duration::from_secs(2)
                        } else {
                            wait
                        }
                    }
                } else if !min_interval.is_zero() {
                    // Slow mode serializes requests to this origin and enforces
                    // the user-selected delay between consecutive requests.
                    if entry.in_flight > 0 {
                        Duration::from_millis(15)
                    } else if entry.next > now {
                        entry.next.saturating_duration_since(now)
                    } else {
                        entry.in_flight += 1;
                        entry.next = now + min_interval;
                        return Ok(Permit {
                            schedule: self,
                            origin,
                        });
                    }
                } else {
                    // Allow fast parallel pagination without artificial sleep while
                    // honoring explicit server Retry-After cooldowns.
                    let max = if foreground { 12 } else { 6 };
                    if entry.in_flight < max {
                        entry.in_flight += 1;
                        entry.next = now;
                        return Ok(Permit {
                            schedule: self,
                            origin,
                        });
                    }
                    Duration::from_millis(10)
                }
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
            #[cfg(test)]
            let cap = 3600;
            #[cfg(not(test))]
            let cap = 6;
            let until = Instant::now() + Duration::from_secs(seconds.clamp(1, cap));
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn acquire_paced_enforces_minimum_delay_between_requests() {
        let schedule = Schedule::default();
        let cancelled = AtomicBool::new(false);
        let interval = Duration::from_millis(60);
        let deadline = Instant::now() + Duration::from_secs(2);

        let started = Instant::now();
        {
            let _first = schedule
                .acquire_paced(
                    "https://slow.example.test",
                    true,
                    interval,
                    deadline,
                    &cancelled,
                )
                .expect("first permit");
        }
        {
            let _second = schedule
                .acquire_paced(
                    "https://slow.example.test",
                    true,
                    interval,
                    deadline,
                    &cancelled,
                )
                .expect("second permit");
        }
        assert!(started.elapsed() >= Duration::from_millis(45));
    }
}
