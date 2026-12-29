//! A real upstream redirect can nominate a media server. Approval lasts only
//! for this selected asset. Never return a signed path or query to the UI,
//! change source permissions or allow a playlist to nominate arbitrary hosts.
use super::{
    super::NetworkPolicy, DENIED, EXPIRED, LIMIT, STALE, VideoAsset, validate_public_https_url,
};
use std::cell::Cell;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use url::Url;

const MAX_DECISIONS: usize = omnira_source_host::http::DEFAULT_MAX_REDIRECTS;
const REVIEW_TIME: Duration = Duration::from_secs(90);

// Share Location parsing with HTTP and cover requests. Media additionally
// requires a public HTTPS destination and an asset-scoped decision below.
pub(super) fn destination(base: &Url, reference: &str) -> Result<Url, String> {
    let target = omnira_source_host::http::redirect_target(base, reference).map_err(|_| DENIED)?;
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

// An Archive guest or an explicitly selected, anonymous playback rendition
// can supply a public /download/ file on archive.org.
// Only the real redirect chain for that exact file may use a storage replica.
// A new range, another caption or an unrelated hop cannot reuse this decision.
pub(super) struct FileRoute<'a> {
    asset: &'a VideoAsset,
    active: &'a dyn Fn() -> bool,
    subtitle: Option<usize>,
    archive_file: Cell<Option<&'a str>>,
}

impl<'a> FileRoute<'a> {
    pub(super) fn new(
        asset: &'a VideoAsset,
        original: &'a Url,
        subtitle: Option<usize>,
        active: &'a dyn Fn() -> bool,
    ) -> Self {
        // open_while validated the exact selection. Only a grant narrowed
        // to this media host can opt in through a built-in resolver. A
        // catalog, extractor, service or authenticated lookup cannot do so.
        let eligible = match &asset.extractor {
            None => matches!(
                asset.grant.source_id.as_str(),
                "org.omnira.en.internetarchive.movies" | "org.nextreader.en.internetarchive.movies"
            ),
            Some(grant) => grant.anonymous_media_for(&asset.grant, "https://archive.org"),
        };
        let archive_file = if eligible
            && !asset.quality.live
            && !asset.quality.adaptive
            && !asset.quality.audio_only
            && !asset.quality.deferred
        {
            archive_download(original, subtitle.is_some())
        } else {
            None
        };
        Self {
            asset,
            active,
            subtitle,
            archive_file: Cell::new(archive_file),
        }
    }

    pub(super) fn playback_session(&self) -> Option<&omnira_source_host::runtime::PlaybackSession> {
        self.asset.playback_session()
    }

    pub(super) fn follows_original_file(&self) -> bool {
        self.archive_file.get().is_some()
    }

    pub(super) fn follow(&self, target: &Url) -> Result<(), String> {
        if self
            .subtitle
            .is_some_and(|i| !self.asset.caption_current(i))
        {
            return Err(EXPIRED.into());
        }
        if !self
            .archive_file
            .get()
            .is_some_and(|file| archive_replica(target, file))
        {
            self.archive_file.set(None);
            return self.asset.redirect(target, self.active);
        }
        if !(self.active)() {
            return Err(STALE.into());
        }
        self.asset.check()?;
        let origin = NetworkPolicy::reviewable_origin(target).map_err(|_| DENIED)?;
        let mut review = self.asset.redirects.0.lock().map_err(|_| STALE)?;
        // Never override an explicit refusal or a pending decision. In
        // particular, do not add the replica to the asset's approved origins.
        if review.pending() == Some(origin.as_str())
            || review
                .decisions
                .iter()
                .any(|(key, allowed)| key == &origin && !*allowed)
        {
            return Err(DENIED.into());
        }
        Ok(())
    }
}

fn archive_download(url: &Url, subtitle: bool) -> Option<&str> {
    let file = url.as_str().strip_prefix("https://archive.org/download/")?;
    let (item, path) = file.split_once('/')?;
    if url.query().is_some()
        || url.fragment().is_some()
        || !(1..=160).contains(&item.len())
        || item.starts_with('.')
        || item.contains("..")
        || !item
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
        || path.split('/').any(str::is_empty)
        || path
            .as_bytes()
            .windows(3)
            .any(|part| part.eq_ignore_ascii_case(b"%2f") || part.eq_ignore_ascii_case(b"%5c"))
    {
        return None;
    }
    match (subtitle, super::extension(url).as_str()) {
        (false, "mp4" | "m4v" | "webm") | (true, "srt" | "vtt") => Some(file),
        _ => None,
    }
}

fn archive_replica(url: &Url, file: &str) -> bool {
    let Some((node, region)) = url.domain().and_then(|host| host.split_once('.')) else {
        return false;
    };
    let server = match region {
        "us.archive.org" => node.strip_prefix("ia").or_else(|| node.strip_prefix("dn")),
        "ca.archive.org" => node.strip_prefix("dn"),
        _ => None,
    };
    let Some(server) = server else { return false };
    let Some((volume, stored)) = url
        .path()
        .strip_prefix('/')
        .and_then(|path| path.split_once("/items/"))
    else {
        return false;
    };
    url.scheme() == "https"
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
        && url.fragment().is_none()
        && server.len() == 6
        && server.bytes().all(|b| b.is_ascii_digit())
        && (1..=2).contains(&volume.len())
        && volume.bytes().all(|b| b.is_ascii_digit())
        && url.query().is_none()
        && stored == file
}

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
        // A selected service can have separately reviewed CDN and caption
        // sites. Catalog origins and other services never belong to this set.
        if self
            .extractor
            .as_ref()
            .is_some_and(|grant| grant.is_playback_service())
            && self
                .policy()
                .validate_cached_response(target.as_str(), "")
                .is_ok()
        {
            return Ok(());
        }
        // Check the destination before deciding whether a prompt is needed.
        let origin = NetworkPolicy::reviewable_origin(target).map_err(|_| DENIED)?;
        // A user-selected anonymous stream can span several public CDNs.
        // This does not grant the resolver access to any of those hosts.
        if self
            .extractor
            .as_ref()
            .is_some_and(|grant| grant.can_propose_media() && grant.playback_session().is_none())
        {
            return Ok(());
        }
        self.redirects
            .0
            .lock()
            .map_err(|_| STALE)?
            .allow(origin, offer)
    }
}
