//! Per-profile ownership for a visible, user-initiated desktop site visit.
//! This path has no access to the legacy rendered-page cache.
use super::ChallengeCookie;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

#[derive(Clone, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SiteLabels {
    pub back: String,
    pub reload: String,
    pub close: String,
    pub confirm: String,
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
        .iter()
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
    pub(crate) cancelled: Arc<AtomicBool>,
}

impl SiteRequest {
    pub fn cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }
}

pub enum SiteOutcome {
    Closed,
    Continued,
    SignedIn {
        final_url: String,
        cookies: Vec<ChallengeCookie>,
    },
}

#[derive(Default)]
pub(crate) struct SiteVisits {
    active: Mutex<Vec<Visit>>,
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
        let mut entries = self.active.lock().map_err(|_| "source.conflict")?;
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
        if let Ok(guard) = self.active.lock() {
            for active in guard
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
        if let Ok(mut current) = self.visits.active.lock() {
            current.retain(|v| !Arc::ptr_eq(&v.cancelled, &self.cancelled));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
