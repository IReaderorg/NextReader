//! A single short OS slice. JNI can interrupt it from another thread without
//! acquiring a database, installation or HTTP lock. Other clients keep using
//! their normal source host and connection pool.
use super::{Step, Stop};
use nextreader_source_host::http::{HttpTransport, RawHttpResponse};
use std::sync::{Arc, Mutex, atomic::Ordering};
use std::time::{Duration, Instant};
use url::Url;

static ACTIVE: Mutex<Option<(i64, Arc<Stop>)>> = Mutex::new(None);

// Only a completed checkpoint earns a fresh slice. A deadline reached while
// retrying the very first chapter must spend the scheduler's failure budget.
// Recheck the platform guard so a concurrent stop remains a normal deferral.
pub(super) fn download_batch(
    expired: impl Fn() -> bool,
    mut proceed: impl FnMut() -> Result<bool, String>,
    mut checkpoint: impl FnMut() -> Result<Step, String>,
) -> Result<Step, String> {
    for completed in 0..64 {
        if !proceed()? {
            return Ok(Step::Deferred);
        }
        if !expired() {
            match checkpoint()? {
                Step::More => continue,
                Step::Deferred if expired() && proceed()? => {}
                step => return Ok(step),
            }
        }
        return if completed == 0 {
            Err("downloads.limit".into())
        } else {
            Ok(Step::More)
        };
    }
    Ok(Step::More)
}

pub(super) struct Slice {
    id: i64,
}

impl Slice {
    pub(super) fn acquire(id: i64) -> Option<Self> {
        let mut slot = ACTIVE.lock().ok()?;
        if id <= 0 || slot.is_some() {
            return None;
        }
        *slot = Some((id, Arc::default()));
        Some(Self { id })
    }

    pub(super) fn begin(&self) -> Option<Arc<Stop>> {
        let mut slot = ACTIVE.lock().ok()?;
        let (id, previous) = slot.as_mut()?;
        if *id != self.id || previous.deferred.load(Ordering::Acquire) {
            return None;
        }
        // A revoked task's token must not cancel the next book.
        *previous = Arc::default();
        Some(Arc::clone(previous))
    }

    pub(super) fn interrupt(id: i64) {
        if let Ok(slot) = ACTIVE.lock()
            && let Some((active, stop)) = slot.as_ref()
            && *active == id
        {
            stop.defer();
        }
    }

    pub(super) fn guard<T: HttpTransport>(
        &self,
        transport: T,
        deadline: Instant,
    ) -> impl HttpTransport + use<T> {
        Guarded {
            transport,
            deadline,
            id: self.id,
            refresh_session: None,
        }
    }

    #[cfg(any(test, target_os = "android"))]
    pub(super) fn guard_anonymous<T: HttpTransport>(
        &self,
        transport: T,
        deadline: Instant,
        session: i64,
    ) -> impl HttpTransport + use<T> {
        Guarded {
            transport,
            deadline,
            id: self.id,
            refresh_session: Some(session),
        }
    }
}

impl Drop for Slice {
    fn drop(&mut self) {
        if let Ok(mut slot) = ACTIVE.lock()
            && slot.as_ref().is_some_and(|(active, _)| *active == self.id)
        {
            *slot = None;
        }
    }
}

struct Guarded<T> {
    transport: T,
    deadline: Instant,
    id: i64,
    refresh_session: Option<i64>,
}

impl<T: HttpTransport> HttpTransport for Guarded<T> {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        if self.refresh_session.is_some()
            && headers.iter().any(|(name, _)| {
                name.eq_ignore_ascii_case("cookie")
                    || name.eq_ignore_ascii_case("authorization")
                    || name.eq_ignore_ascii_case("proxy-authorization")
            })
        {
            return Err("downloads.stale".into());
        }
        let stop = ACTIVE
            .lock()
            .ok()
            .and_then(|slot| {
                slot.as_ref()
                    .filter(|(id, _)| *id == self.id)
                    .map(|(_, stop)| Arc::clone(stop))
            })
            .ok_or("downloads.stale")?;
        let remaining = self.deadline.saturating_duration_since(Instant::now());
        #[cfg(any(test, target_os = "android"))]
        if self
            .refresh_session
            .is_some_and(|epoch| !crate::data::kv::worker::current(epoch))
        {
            stop.defer();
        }
        if remaining.is_zero() {
            stop.defer();
        }
        if stop.cancelled.load(Ordering::Acquire) {
            return Err("downloads.stale".into());
        }
        let result = self.transport.send_once(
            url,
            method,
            headers,
            body,
            timeout.min(remaining),
            max_bytes,
        );
        if Instant::now() >= self.deadline {
            stop.defer();
        }
        if stop.cancelled.load(Ordering::Acquire) {
            return Err("downloads.stale".into());
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;
    use std::sync::atomic::AtomicU32;

    #[test]
    fn a_stalled_chapter_spends_retry_budget_but_a_stop_or_progress_does_not() {
        for (progress, interrupted, expected) in [
            (false, false, Err("downloads.limit".to_owned())),
            (true, false, Ok(Step::More)),
            (false, true, Ok(Step::Deferred)),
            (true, true, Ok(Step::Deferred)),
        ] {
            let expired = Cell::new(false);
            let mut steps = 0;
            let result = download_batch(
                || expired.get(),
                || Ok(!interrupted || !expired.get()),
                || {
                    steps += 1;
                    if progress && steps == 1 {
                        return Ok(Step::More);
                    }
                    expired.set(true);
                    Ok(Step::Deferred)
                },
            );
            assert_eq!(result, expected);
            assert_eq!(steps, if progress { 2 } else { 1 });
        }
    }

    struct Hop(Arc<AtomicU32>);
    impl HttpTransport for Hop {
        fn send_once(
            &self,
            _: &Url,
            _: &str,
            _: &[(String, String)],
            _: Option<&[u8]>,
            _: Duration,
            _: usize,
        ) -> Result<RawHttpResponse, String> {
            self.0.fetch_add(1, Ordering::Relaxed);
            Err("fake".into())
        }
    }

    #[test]
    fn stopped_and_expired_slices_deny_redirects_and_ignore_stale_controls() {
        let called = Arc::new(AtomicU32::new(0));
        let url = Url::parse("https://books.example/").expect("synthetic url");
        let slice = Slice::acquire(10).expect("slice");
        let step = slice.begin().expect("step");
        assert!(Slice::acquire(11).is_none());
        let client = slice.guard(
            Hop(called.clone()),
            Instant::now() + Duration::from_secs(60),
        );
        let send = || client.send_once(&url, "GET", &[], None, Duration::from_secs(1), 512);
        Slice::interrupt(11);
        assert!(send().is_err());
        assert_eq!(called.load(Ordering::Relaxed), 1);
        step.cancelled.store(true, Ordering::Release);
        assert!(send().is_err());
        assert_eq!(called.load(Ordering::Relaxed), 1);
        let next = slice.begin().expect("other book");
        assert!(!next.cancelled.load(Ordering::Acquire));
        Slice::interrupt(10);
        assert!(send().is_err());
        assert!(slice.begin().is_none());
        drop(slice);
        let replacement = Slice::acquire(11).expect("reclaim");
        assert!(send().is_err());
        let expired = replacement.guard(Hop(called.clone()), Instant::now());
        assert!(
            expired
                .send_once(&url, "GET", &[], None, Duration::from_secs(5), 512)
                .is_err()
        );
        assert!(replacement.begin().is_none());
        drop(replacement);

        let refresh = Slice::acquire(12).expect("refresh");
        let retired = refresh.guard_anonymous(
            Hop(called.clone()),
            Instant::now() + Duration::from_secs(30),
            0,
        );
        assert!(
            retired
                .send_once(&url, "GET", &[], None, Duration::from_secs(3), 512)
                .is_err()
        );
        assert!(refresh.begin().is_none());
        assert_eq!(called.load(Ordering::Relaxed), 1);
    }
}
