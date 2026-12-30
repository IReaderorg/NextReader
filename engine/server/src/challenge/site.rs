//! Per-profile ownership for a visible, user-initiated desktop site visit.
//! This path has no access to the legacy rendered-page cache.
use super::{ChallengeCookie, ChallengeRequest};
use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

#[derive(Clone, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SiteLabels {
    pub back: String,
    pub reload: String,
    pub close: String,
    pub confirm: String,
    #[serde(default)]
    pub fetch: Option<String>,
    pub consent: String,
}

impl SiteLabels {
    pub(crate) fn valid(&self) -> bool {
        [
            &self.back,
            &self.reload,
            &self.close,
            &self.confirm,
            &self.consent,
        ]
        .into_iter()
        .chain(self.fetch.as_ref())
        .all(|text| {
            !text.trim().is_empty() && text.len() <= 1024 && !text.chars().any(char::is_control)
        })
    }
}

pub struct SiteRequest {
    pub origin: String,
    /// Validated navigation target. The toolbar always displays the origin only.
    pub url: String,
    pub labels: SiteLabels,
    pub sign_in: bool,
    pub capture: Option<ChallengeRequest>,
    pub(crate) cancelled: Arc<AtomicBool>,
}

impl SiteRequest {
    /// An interrupted read must use the isolated site browser. The caller
    /// has already matched the host-issued receipt to this command.
    #[cfg(any(test, all(target_os = "windows", feature = "desktop")))]
    pub(crate) fn fetch(
        solver: &dyn super::ChallengeSolver,
        request: ChallengeRequest,
        cancelled: Arc<AtomicBool>,
        mut labels: SiteLabels,
    ) -> Result<Option<super::SolvedChallenge>, String> {
        use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
        if cancelled.load(Ordering::Acquire) {
            return Ok(None);
        }
        if !labels.valid() {
            return Err("source.invalid".into());
        }
        let url = validate_public_https_url(&request.url).map_err(|_| "source.permission")?;
        let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| "source.permission")?;
        if let Some(fetch) = labels.fetch.take() {
            labels.confirm = fetch;
        }
        // Browsers materialize a slash for a bare HTTPS origin. Use the
        // approved normalized URL for navigation and compare the full query.
        let expected = url.to_string();
        let result = solver.visit(Self {
            origin,
            url: expected.clone(),
            labels,
            sign_in: false,
            capture: Some(ChallengeRequest {
                url: expected.clone(),
                ..request
            }),
            cancelled: cancelled.clone(),
        })?;
        if cancelled.load(Ordering::Acquire) {
            return Ok(None);
        }
        match result {
            SiteOutcome::Closed => Ok(None),
            SiteOutcome::Captured { final_url, html }
                if final_url == expected
                    && !html.trim().is_empty()
                    && html.len() <= omnira_source_host::cache::MAX_CACHED_ENTRY_BYTES =>
            {
                Ok(Some(super::SolvedChallenge {
                    final_url,
                    html,
                    cookies: Vec::new(),
                }))
            }
            _ => Err("source.permission".into()),
        }
    }

    pub fn cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }
}

pub enum SiteOutcome {
    Closed,
    Continued,
    Captured {
        final_url: String,
        html: String,
    },
    SignedIn {
        final_url: String,
        cookies: Vec<ChallengeCookie>,
    },
}

#[derive(Default)]
pub(crate) struct SiteVisits {
    state: Mutex<VisitState>,
}

#[derive(Default)]
struct VisitState {
    active: Vec<Visit>,
    // Close and open travel on independent RPCs. Remember recent cancellations
    // even when the operation has not acquired a lease yet. A new gesture
    // always has its own random ID.
    cancelled: VecDeque<String>,
}

struct Visit {
    key: String,
    manual: bool,
    cancelled: Arc<AtomicBool>,
}

pub(crate) struct Lease<'a> {
    visits: &'a SiteVisits,
    pub cancelled: Arc<AtomicBool>,
}

impl SiteVisits {
    pub fn begin(&self, key: String) -> Result<Lease<'_>, String> {
        self.register(key, true)
    }

    pub fn reading(&self, key: &str) -> Result<Lease<'_>, String> {
        if key.len() != 32 || !key.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err("source.invalid".into());
        }
        self.register(key.to_owned(), false)
    }

    // Searches can run concurrently. Only a user-initiated manual visit
    // reserves the visible window before a challenge is actually requested.
    fn register(&self, key: String, manual: bool) -> Result<Lease<'_>, String> {
        let mut state = self.state.lock().map_err(|_| "source.conflict")?;
        if state.cancelled.contains(&key) {
            return Err("source.cancelled".into());
        }
        let entries = &mut state.active;
        if entries.len() >= 64 || entries.iter().any(|v| v.key == key || (manual && v.manual)) {
            return Err("source.conflict".into());
        }
        let cancelled = Arc::new(AtomicBool::new(false));
        entries.push(Visit {
            key,
            manual,
            cancelled: cancelled.clone(),
        });
        Ok(Lease {
            visits: self,
            cancelled,
        })
    }

    pub fn revoke(&self, key: Option<&str>) {
        if let Ok(mut state) = self.state.lock() {
            if let Some(key) = key
                && !state.cancelled.iter().any(|old| old == key)
            {
                if state.cancelled.len() >= 128 {
                    state.cancelled.pop_front();
                }
                state.cancelled.push_back(key.to_owned());
            }
            for active in state
                .active
                .iter()
                .filter(|v| key.is_none_or(|value| v.key == value))
            {
                active.cancelled.store(true, Ordering::Release);
            }
        }
    }
}

impl Drop for Lease<'_> {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Release);
        if let Ok(mut state) = self.visits.state.lock() {
            state
                .active
                .retain(|v| !Arc::ptr_eq(&v.cancelled, &self.cancelled));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn close_can_arrive_before_the_visit_or_interrupted_read() {
        let visits = SiteVisits::default();
        let key = "a".repeat(32);
        visits.revoke(Some(&key));
        visits.revoke(Some(&key));
        assert!(matches!(visits.begin(key.clone()), Err(e) if e == "source.cancelled"));
        assert!(matches!(visits.reading(&key), Err(e) if e == "source.cancelled"));
        let fresh = visits.begin("b".repeat(32)).expect("new gesture");
        assert!(!fresh.cancelled.load(Ordering::Acquire));
    }

    #[test]
    fn a_cancelled_read_cannot_restart_when_its_lease_drops() {
        let visits = SiteVisits::default();
        let key = "a".repeat(32);
        let read = visits.reading(&key).expect("started");
        visits.revoke(Some(&key));
        drop(read);
        assert!(matches!(visits.reading(&key), Err(e) if e == "source.cancelled"));
    }

    #[test]
    fn cancellation_is_local_to_the_interrupted_operation() {
        let visits = SiteVisits::default();
        let first = visits.reading(&"a".repeat(32)).expect("first read");
        let second = visits.reading(&"b".repeat(32)).expect("second read");
        assert!(visits.reading(&"b".repeat(32)).is_err());
        assert!(visits.reading("").is_err());
        visits.revoke(Some(&"a".repeat(32)));
        assert!(first.cancelled.load(Ordering::Acquire));
        assert!(!second.cancelled.load(Ordering::Acquire));
        drop(first);
        visits.revoke(None);
        assert!(second.cancelled.load(Ordering::Acquire));
    }

    #[test]
    fn close_never_targets_a_different_visit() {
        let visits = SiteVisits::default();
        let first = visits.begin("old".into()).expect("manual visit");
        assert!(visits.begin("second".into()).is_err());
        visits.revoke(Some("other"));
        assert!(!first.cancelled.load(Ordering::Acquire));
        visits.revoke(Some("old"));
        assert!(first.cancelled.load(Ordering::Acquire));
        drop(first);
        let next = visits.begin("new".into()).expect("successor visit");
        visits.revoke(Some("old"));
        assert!(!next.cancelled.load(Ordering::Acquire));
        visits.revoke(None);
        assert!(next.cancelled.load(Ordering::Acquire));
    }
}
