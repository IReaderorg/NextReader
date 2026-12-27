//! A real upstream redirect can nominate a media server. Approval lasts only
//! for this selected asset. Never return a signed path or query to the UI,
//! change source permissions or allow a playlist to nominate arbitrary hosts.
use super::{super::NetworkPolicy, DENIED, LIMIT, STALE, VideoAsset, validate_public_https_url};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use url::Url;

const MAX_DECISIONS: usize = nextreader_source_host::http::DEFAULT_MAX_REDIRECTS;
const REVIEW_TIME: Duration = Duration::from_secs(90);

// Reject ambiguous authority syntax before URL normalization can discard it.
// Relative references (including ../ and query-only links) remain valid.
pub(super) fn destination(base: &Url, reference: &str) -> Result<Url, String> {
    if reference.is_empty()
        || reference.len() > 4096
        || reference.contains(['\\', '#'])
        || reference
            .chars()
            .any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(DENIED.into());
    }
    let first = reference.split(['/', '?']).next().unwrap_or_default();
    let authority = if let Some((scheme, _)) = first.split_once(':') {
        if !scheme.eq_ignore_ascii_case("https") {
            return Err(DENIED.into());
        }
        Some(
            reference[scheme.len()..]
                .strip_prefix("://")
                .ok_or(DENIED)?,
        )
    } else {
        reference.strip_prefix("//")
    };
    if let Some(authority) = authority {
        let host = authority.split(['/', '?']).next().unwrap_or_default();
        if host.is_empty() || host.contains('@') {
            return Err(DENIED.into());
        }
    }
    let target = base.join(reference).map_err(|_| DENIED)?;
    validate_public_https_url(target.as_str()).map_err(|_| DENIED.into())
}

#[cfg(test)]
mod tests;

#[derive(Default)]
struct Review {
    decisions: Vec<(String, bool)>,
    pending: Option<(String, Instant)>,
}

impl Review {
    fn pending(&mut self) -> Option<&str> {
        if self
            .pending
            .as_ref()
            .is_some_and(|(_, at)| at.elapsed() >= REVIEW_TIME)
        {
            self.pending = None;
        }
        self.pending.as_ref().map(|(origin, _)| origin.as_str())
    }

    fn allow(&mut self, origin: String, offer: bool) -> Result<(), String> {
        if let Some((_, granted)) = self.decisions.iter().find(|(key, _)| *key == origin) {
            return if *granted { Ok(()) } else { Err(DENIED.into()) };
        }
        if offer && self.pending().is_none() {
            if self.decisions.len() >= MAX_DECISIONS {
                return Err(LIMIT.into());
            }
            self.pending = Some((origin, Instant::now()));
        }
        Err(DENIED.into())
    }

    fn decide(&mut self, expected: &str, approved: bool) -> Result<(), String> {
        if self.pending() != Some(expected) {
            return Err(STALE.into());
        }
        let (origin, _) = self.pending.take().ok_or(STALE)?;
        self.decisions.push((origin, approved));
        Ok(())
    }
}

#[derive(Default)]
pub(super) struct Approvals(Mutex<Review>);

impl VideoAsset {
    pub(in crate::data) fn pending_redirect(&self) -> Result<Option<String>, String> {
        self.check()?;
        Ok(self
            .redirects
            .0
            .lock()
            .map_err(|_| STALE)?
            .pending()
            .map(str::to_owned))
    }

    pub(in crate::data) fn decide_redirect(
        &self,
        origin: &str,
        approved: bool,
    ) -> Result<(), String> {
        self.check()?;
        self.redirects
            .0
            .lock()
            .map_err(|_| STALE)?
            .decide(origin, approved)
    }

    pub(super) fn redirect(&self, target: &Url, active: &dyn Fn() -> bool) -> Result<(), String> {
        if !active() {
            return Err(STALE.into());
        }
        self.check()?;
        self.media_origin(target, true)
    }

    pub(super) fn media_origin(&self, target: &Url, offer: bool) -> Result<(), String> {
        let original = validate_public_https_url(&self.choice.url).map_err(|_| DENIED)?;
        if original.origin() == target.origin() {
            return self
                .policy()
                .validate_cached_response(target.as_str(), "")
                .map_err(|_| DENIED.into());
        }
        // The playback review names one exact host. Even a different catalog
        // origin on the same installation needs a media decision.
        let origin = NetworkPolicy::reviewable_origin(target).map_err(|_| DENIED)?;
        self.redirects
            .0
            .lock()
            .map_err(|_| STALE)?
            .allow(origin, offer)
    }
}
