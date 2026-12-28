//! Resolve one page and sanitize its pixels. The caller cannot supply a URL,
//! headers, credentials, a different asset handle or an extractor identity.
use super::{
    DENIED, EXPIRED, Extraction, Grant, INVALID, LIMIT, NetworkPolicy, Page, Request, STALE,
    Session, Track, UNSUPPORTED, WasmSourceSelection, cache, chosen, origin, supported,
};
use crate::data::{
    cover,
    wasm_sources::{jobs::Job, transport},
};
use nextreader_source_host::{
    cookies::CookieJar,
    http::{
        ControlledRequest, DEFAULT_MAX_COVER_BYTES, HttpBroker, HttpTransport, RawHttpResponse,
    },
};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use url::Url;

const NETWORK: &str = "source.network";
const CANCELLED: &str = "source.cancelled";
const MAX_TIME: Duration = Duration::from_secs(10);

pub(super) fn now() -> Result<u64, String> {
    Ok(SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| EXPIRED)?
        .as_secs())
}

fn current(session: &Session, grant: &Grant, expires: Option<u64>) -> Result<(), String> {
    if session.cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    if let Some(time) = expires
        && time <= now()?
    {
        return Err(EXPIRED.into());
    }
    session.grant.current()?;
    if grant.source_id != session.grant.source_id {
        grant.current()?;
    }
    Ok(())
}

fn resolve(
    session: &Session,
    dir: &str,
    selection: &WasmSourceSelection,
    page: &Page,
    grant: &Grant,
    cancelled: &Arc<AtomicBool>,
    saving: bool,
) -> Result<Track, String> {
    let descriptor = &page.track;
    if descriptor.url.is_some() {
        return Ok(descriptor.clone());
    }
    if page.extractor.is_some() {
        let extractor =
            Extraction::from_reference(dir, &session.grant, descriptor.deferred_key.as_deref())?
                .ok_or(STALE)?;
        if extractor.grant.revision != grant.revision
            || extractor.grant.source_id != grant.source_id
        {
            return Err(STALE.into());
        }
        let response = extractor.selected_page(None, Arc::clone(cancelled))?;
        // An extractor handle represents one page. Multiple independent
        // images (or another cursor) cannot safely identify which to show.
        if response.next_cursor.is_some() {
            return Err(INVALID.into());
        }
        if saving
            && (response.work.parts.len() != 1
                || response.work.parts[0].kind == "programme"
                || response.work.parts[0].segments.len() != 1)
        {
            return Err(UNSUPPORTED.into());
        }
        let mut images = response
            .work
            .parts
            .iter()
            .flat_map(|part| &part.segments)
            .filter(|s| s.kind == "image");
        let segment = images.next().ok_or(UNSUPPORTED)?;
        if images.next().is_some() {
            return Err(INVALID.into());
        }
        if saving && (!segment.markers.is_empty() || !segment.transcript.is_empty()) {
            return Err(UNSUPPORTED.into());
        }
        let selected = chosen(segment, false).ok_or(UNSUPPORTED)?;
        if saving
            && (descriptor
                .edition
                .as_ref()
                .is_some_and(|edition| selected.edition.as_ref() != Some(edition))
                || descriptor.language.as_ref().is_some_and(|language| {
                    selected
                        .language
                        .as_ref()
                        .or(response.work.parts[0].language.as_ref())
                        != Some(language)
                }))
        {
            return Err(STALE.into());
        }
        return Ok(selected.clone());
    }

    let (fresh, wasm) = Grant::snapshot(dir, selection)?;
    if fresh.revision != grant.revision {
        return Err(STALE.into());
    }
    let response = fresh.selected_page(
        &wasm,
        &Request {
            work_key: session.work.clone(),
            part_key: Some(session.part.clone()),
            asset_key: Some(descriptor.key.clone()),
            cursor: None,
        },
        Arc::clone(cancelled),
    )?;
    if saving {
        let [resolved] = response.work.parts.as_slice() else {
            return Err(STALE.into());
        };
        if response.next_cursor.is_some()
            || !session
                .download
                .as_ref()
                .is_some_and(|copy| copy.matches(resolved))
        {
            return Err(STALE.into());
        }
    }
    let segment = response
        .work
        .parts
        .first()
        .and_then(|part| {
            part.segments
                .iter()
                .find(|s| s.key == page.segment && s.kind == "image")
        })
        .ok_or(STALE)?;
    let track = segment
        .tracks
        .iter()
        .find(|t| {
            t.key == descriptor.key
                && t.kind == descriptor.kind
                && t.label == descriptor.label
                && t.edition == descriptor.edition
                && t.language == descriptor.language
                && t.server == descriptor.server
                && t.url.is_some()
                && t.deferred_key.is_none()
        })
        .ok_or(STALE)?;
    if !supported(track) {
        return Err(UNSUPPORTED.into());
    }
    Ok(track.clone())
}

pub(super) fn page(
    session: &Session,
    dir: &str,
    selection: &WasmSourceSelection,
    page_id: &str,
    page: &Page,
    cancelled: &Arc<AtomicBool>,
) -> Result<Vec<u8>, String> {
    if cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    let _slot = cache::Slot::page()?;
    let grant = match &page.extractor {
        Some(id) => session.extractors.get(id).ok_or(STALE)?,
        None => &session.grant,
    };
    current(session, grant, page.track.expires_at)?;
    if let Some(bytes) = session.images.get(page_id, now()?) {
        return Ok(bytes.to_vec());
    }
    if let Some(preview) = &session.preview {
        if let Some(bytes) = preview.read(dir, &page.key) {
            current(session, grant, page.track.expires_at)?;
            if cancelled.load(Ordering::Acquire) {
                return Err(CANCELLED.into());
            }
            session.images.put(page_id, &bytes, None);
            return Ok(bytes);
        }
        // A local handle carries no network rights, even if an installed
        // source could produce another plan for this same chapter.
        if preview.offline {
            return Err("source.unavailable".into());
        }
    }
    let (bytes, expires, ttl) = load(session, dir, selection, page, grant, cancelled, None)?;
    if cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    let png =
        cover::reader_preview(&bytes, DEFAULT_MAX_COVER_BYTES).map_err(
            |failure| match failure {
                cover::ImageFailure::Limit => LIMIT,
                cover::ImageFailure::Unavailable => "source.unavailable",
                cover::ImageFailure::Invalid | cover::ImageFailure::Input => INVALID,
            },
        )?;
    if cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    current(session, grant, expires)?;
    if let Some(preview) = &session.preview {
        preview.save(dir, &page.key, &png, ttl as u64, cancelled);
        current(session, grant, expires)?;
    }
    session.images.put(page_id, &png, expires);
    Ok(png)
}

/// One independent transfer budget for a complete chapter. No viewer cache
/// entry proves a right to retain the bytes, even on the same origin.
pub(super) struct Batch<'a> {
    pub job: &'a Job,
    pub deadline: Instant,
    pub remaining: usize,
}

impl Batch<'_> {
    pub(super) fn page(
        &mut self,
        session: &Session,
        dir: &str,
        selection: &WasmSourceSelection,
        page: &Page,
    ) -> Result<(Vec<u8>, Option<u64>), String> {
        self.job.current()?;
        if !page.track.download {
            return Err(DENIED.into());
        }
        let remaining = self.deadline.saturating_duration_since(Instant::now());
        if self.remaining == 0
            || remaining.is_zero()
            || page.track.url.is_none() && remaining < Duration::from_secs(12)
        {
            return Err(LIMIT.into());
        }
        let grant = match &page.extractor {
            Some(id) => session.extractors.get(id).ok_or(STALE)?,
            None => &session.grant,
        };
        current(session, grant, page.track.expires_at)?;
        let cancelled = Arc::clone(&self.job.0);
        load(session, dir, selection, page, grant, &cancelled, Some(self))
            .map(|(bytes, expires, _)| (bytes, expires))
    }
}

fn load(
    session: &Session,
    dir: &str,
    selection: &WasmSourceSelection,
    page: &Page,
    grant: &Grant,
    cancelled: &Arc<AtomicBool>,
    batch: Option<&mut Batch<'_>>,
) -> Result<(Vec<u8>, Option<u64>, usize), String> {
    let resolved = resolve(
        session,
        dir,
        selection,
        page,
        grant,
        cancelled,
        batch.is_some(),
    )?;
    if cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    if let Some(batch) = batch.as_ref() {
        batch.job.current()?;
        if !resolved.download {
            return Err(DENIED.into());
        }
        if resolved.deferred_key.is_some() || !supported(&resolved) {
            return Err(UNSUPPORTED.into());
        }
        if resolved
            .size
            .is_some_and(|size| size > batch.remaining as u64)
        {
            return Err(LIMIT.into());
        }
    }
    let raw = resolved.url.as_deref().ok_or(INVALID)?;
    let destination = if let Some(reviewed) = &page.review_origin {
        // Only the exact, directly reviewed page may use this destination.
        // A later deferred lookup or an extractor cannot inherit its approval.
        if page.extractor.is_some() || page.track.url.as_deref() != Some(raw) {
            return Err(DENIED.into());
        }
        let url = super::validate_public_https_url(raw).map_err(|_| DENIED)?;
        if NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED)? != *reviewed {
            return Err(DENIED.into());
        }
        reviewed.clone()
    } else {
        origin(raw, grant)?
    };
    if !session.origins.contains(&destination) {
        return Err(DENIED.into());
    }
    let expires = page
        .track
        .expires_at
        .into_iter()
        .chain(resolved.expires_at)
        .min();
    // A deferred guest can take time. Direct descriptors are already checked
    // above. Both paths recheck after DNS, on redirects and before release.
    if page.track.url.is_none() {
        current(session, grant, expires)?;
    }
    let mut limit = DEFAULT_MAX_COVER_BYTES;
    let mut deadline = Instant::now() + MAX_TIME;
    if let Some(batch) = batch.as_ref() {
        limit = limit.min(batch.remaining);
        deadline = deadline.min(batch.deadline);
    }
    let timeout = deadline.saturating_duration_since(Instant::now());
    if timeout.is_zero() {
        return Err(LIMIT.into());
    }
    let wire = Wire {
        session,
        grant,
        expires,
        deadline,
        cancelled,
        saving: batch.is_some(),
        remaining: AtomicUsize::new(limit),
        ttl: AtomicUsize::new(MAX_TTL),
    };
    // Empty jar, no cover grants, and strictly same-origin redirects. Even a
    // different approved image host may not receive this asset's signed path.
    let policy = NetworkPolicy::strict(vec![destination]);
    let bytes = HttpBroker::new(&wire, &policy, &mut CookieJar::default())
        .with_limits(timeout, limit, 2)
        .fetch_cover(raw)
        .map_err(|code| match code.as_str() {
            "source.permission"
            | "source.limit"
            | "source.stale"
            | "source.expired"
            | "source.cancelled"
            | "source.rate_limited"
            | "source.removed"
            | "source.unsupported"
            | "source.invalid_response"
            | "source.authentication"
            | "source.unavailable" => code,
            _ => NETWORK.to_owned(),
        })?;
    if session.cancelled.load(Ordering::Acquire) || cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    if let Some(batch) = batch {
        if Instant::now() >= deadline {
            return Err(LIMIT.into());
        }
        if page
            .track
            .size
            .into_iter()
            .chain(resolved.size)
            .any(|n| n != bytes.len() as u64)
        {
            return Err(INVALID.into());
        }
        // Charge every response, including the body of each permitted redirect.
        let spent = limit
            .checked_sub(wire.remaining.load(Ordering::Relaxed))
            .ok_or(LIMIT)?;
        batch.remaining = batch.remaining.checked_sub(spent).ok_or(LIMIT)?;
        current(session, grant, expires)?;
    }
    Ok((bytes, expires, wire.ttl.load(Ordering::Relaxed)))
}

const MAX_TTL: usize = 7 * 24 * 60 * 60;

// This is an additional restriction on an already retainable page. Neither
// HTTP caching headers nor a redirected response can confer download rights.
fn preview_lifetime(headers: &[(String, String)]) -> usize {
    let mut age = 0;
    let mut ttl = MAX_TTL;
    let mut expires = false;
    let mut explicit = false;
    for (key, value) in headers {
        if key.eq_ignore_ascii_case("cache-control") {
            for part in value.split(',') {
                let (name, field) = part.trim().split_once('=').unwrap_or((part.trim(), ""));
                match name.trim().to_ascii_lowercase().as_str() {
                    "no-store" | "no-cache" | "private" => return 0,
                    "max-age" => {
                        ttl = ttl.min(field.trim().trim_matches('"').parse().unwrap_or(0));
                        explicit = true;
                    }
                    _ => {}
                }
            }
        } else if key.eq_ignore_ascii_case("age") {
            age = age.max(value.trim().parse().unwrap_or(MAX_TTL));
        } else if key.eq_ignore_ascii_case("expires") {
            expires = true;
        } else if key.eq_ignore_ascii_case("set-cookie")
            || (key.eq_ignore_ascii_case("pragma") && value.eq_ignore_ascii_case("no-cache"))
            || (key.eq_ignore_ascii_case("vary")
                && value.split(',').any(|name| {
                    matches!(
                        name.trim().to_ascii_lowercase().as_str(),
                        "*" | "authorization" | "cookie"
                    )
                }))
        {
            return 0;
        }
    }
    if expires && !explicit {
        0
    } else {
        ttl.saturating_sub(age)
    }
}

struct Wire<'a> {
    session: &'a Session,
    grant: &'a Grant,
    expires: Option<u64>,
    deadline: Instant,
    cancelled: &'a AtomicBool,
    saving: bool,
    remaining: AtomicUsize,
    ttl: AtomicUsize,
}

impl HttpTransport for Wire<'_> {
    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        if self.cancelled.load(Ordering::Acquire) {
            return Err(CANCELLED.into());
        }
        current(self.session, self.grant, self.expires)?;
        let remaining = self.deadline.saturating_duration_since(Instant::now());
        let cap = max_bytes.min(self.remaining.load(Ordering::Relaxed));
        if cap == 0 || remaining.is_zero() {
            return Err(LIMIT.into());
        }
        let response = transport()
            .send_controlled(&ControlledRequest {
                url,
                method,
                headers,
                body,
                timeout: timeout.min(remaining),
                max_bytes: cap,
                cancelled: self.cancelled,
            })
            .map_err(|error| match error.as_str() {
                "source.cancelled" => CANCELLED,
                "source.limit" => LIMIT,
                "source.unsupported" => UNSUPPORTED,
                _ => NETWORK,
            })?;
        if !self.saving && self.session.preview.is_some() {
            self.ttl
                .fetch_min(preview_lifetime(&response.headers), Ordering::Relaxed);
        }
        self.remaining
            .fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| {
                n.checked_sub(response.body.len())
            })
            .map_err(|_| LIMIT)?;
        if response
            .headers
            .iter()
            .any(|(name, _)| name.eq_ignore_ascii_case("content-range"))
        {
            return Err(INVALID.into());
        }
        if self.saving && response.status == 200 {
            let mut lengths = response
                .headers
                .iter()
                .filter(|(key, _)| key.eq_ignore_ascii_case("content-length"));
            if lengths
                .next()
                .is_some_and(|(_, value)| value.parse::<usize>().ok() != Some(response.body.len()))
                || lengths.next().is_some()
            {
                return Err(INVALID.into());
            }
        }
        match response.status {
            200 | 301 | 302 | 303 | 307 | 308 => Ok(response),
            401 | 403 => Err("source.authentication".into()),
            404 | 410 => Err("source.removed".into()),
            429 => Err("source.rate_limited".into()),
            206 => Err(INVALID.into()),
            _ => Err(NETWORK.into()),
        }
    }
}
