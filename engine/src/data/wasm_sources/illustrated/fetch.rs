//! Resolve one page and sanitize its pixels. The caller cannot supply a URL,
//! headers, credentials, a different asset handle or an extractor identity.
use super::{
    DENIED, EXPIRED, Extraction, Grant, INVALID, LIMIT, NetworkPolicy, Page, Request,
    STALE, Session, SourceContext, Track, UNSUPPORTED, WasmSourceSelection, cache, chosen, host,
    origin, supported,
};
use crate::data::{cover, wasm_sources::transport};
use nextreader_source_host::{
    cookies::CookieJar,
    http::{ControlledRequest, DEFAULT_MAX_COVER_BYTES, HttpBroker, HttpTransport, RawHttpResponse},
};
use std::{
    sync::atomic::{AtomicUsize, Ordering},
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use url::Url;

const NETWORK: &str = "source.network";
const CANCELLED: &str = "source.cancelled";
const MAX_TIME: Duration = Duration::from_secs(10);

fn now() -> Result<u64, String> {
    Ok(SystemTime::now().duration_since(UNIX_EPOCH).map_err(|_| EXPIRED)?.as_secs())
}

fn current(session: &Session, grant: &Grant, expires: Option<u64>) -> Result<(), String> {
    if session.cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    if let Some(time) = expires && time <= now()? {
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
) -> Result<Track, String> {
    let descriptor = &page.track;
    if descriptor.url.is_some() {
        return Ok(descriptor.clone());
    }
    if page.extractor.is_some() {
        let extractor = Extraction::from_reference(
            dir, &session.grant, descriptor.deferred_key.as_deref(),
        )?.ok_or(STALE)?;
        if extractor.grant.revision != grant.revision || extractor.grant.source_id != grant.source_id {
            return Err(STALE.into());
        }
        let response = extractor.page(None)?;
        // An extractor handle represents one page. Multiple independent
        // images (or another cursor) cannot safely identify which to show.
        if response.next_cursor.is_some() {
            return Err(INVALID.into());
        }
        let mut images = response.work.parts.iter().flat_map(|part| &part.segments)
            .filter(|s| s.kind == "image");
        let segment = images.next().ok_or(UNSUPPORTED)?;
        if images.next().is_some() {
            return Err(INVALID.into());
        }
        return chosen(segment, false).cloned().ok_or_else(|| UNSUPPORTED.into());
    }

    let (fresh, wasm) = Grant::snapshot(dir, selection)?;
    if fresh.revision != grant.revision {
        return Err(STALE.into());
    }
    let response = host().for_source(&grant.source_id)?.content(&wasm, &Request {
        work_key: session.work.clone(),
        part_key: Some(session.part.clone()),
        asset_key: Some(descriptor.key.clone()),
        cursor: None,
    }, &SourceContext::new(grant.policy.clone()))?;
    let segment = response.work.parts.first()
        .and_then(|part| part.segments.iter().find(|s| s.key == page.segment && s.kind == "image"))
        .ok_or(STALE)?;
    let track = segment.tracks.iter().find(|t| {
        t.key == descriptor.key && t.kind == descriptor.kind && t.label == descriptor.label
            && t.edition == descriptor.edition && t.language == descriptor.language
            && t.server == descriptor.server && t.url.is_some() && t.deferred_key.is_none()
    }).ok_or(STALE)?;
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
) -> Result<Vec<u8>, String> {
    let _slot = cache::Slot::page()?;
    let grant = match &page.extractor {
        Some(id) => session.extractors.get(id).ok_or(STALE)?,
        None => &session.grant,
    };
    current(session, grant, page.track.expires_at)?;
    if let Some(bytes) = session.images.get(page_id, now()?) {
        return Ok(bytes.to_vec());
    }
    let resolved = resolve(session, dir, selection, page, grant)?;
    let raw = resolved.url.as_deref().ok_or(INVALID)?;
    let destination = origin(raw, grant)?;
    if !session.origins.contains(&destination) {
        return Err(DENIED.into());
    }
    let expires = page.track.expires_at.into_iter().chain(resolved.expires_at).min();
    // A deferred guest can take time. Direct descriptors are already checked
    // above. Both paths recheck after DNS, on redirects and before release.
    if page.track.url.is_none() {
        current(session, grant, expires)?;
    }
    let wire = Wire {
        session,
        grant,
        expires,
        started: Instant::now(),
        remaining: AtomicUsize::new(DEFAULT_MAX_COVER_BYTES),
    };
    // Empty jar, no cover grants, and strictly same-origin redirects. Even a
    // different approved image host may not receive this asset's signed path.
    let policy = NetworkPolicy::strict(vec![destination]);
    let bytes = HttpBroker::new(&wire, &policy, &mut CookieJar::default())
        .with_limits(MAX_TIME, DEFAULT_MAX_COVER_BYTES, 2)
        .fetch_cover(raw)
        .map_err(|code| match code.as_str() {
            "source.permission" | "source.limit" | "source.stale" | "source.expired" | "source.cancelled"
            | "source.rate_limited" | "source.removed" | "source.unsupported"
            | "source.invalid_response" | "source.authentication" | "source.unavailable" => code,
            _ => NETWORK.to_owned(),
        })?;
    if session.cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    let png = cover::with_artwork(&bytes, |image| {
        cover::bounded_png(image.into_rgba8(), DEFAULT_MAX_COVER_BYTES)
    }).map_err(|failure| match failure {
        cover::ImageFailure::Limit => LIMIT,
        cover::ImageFailure::Unavailable => "source.unavailable",
        cover::ImageFailure::Invalid | cover::ImageFailure::Input => INVALID,
    })?;
    current(session, grant, expires)?;
    session.images.put(page_id, &png, expires);
    Ok(png)
}

struct Wire<'a> {
    session: &'a Session,
    grant: &'a Grant,
    expires: Option<u64>,
    started: Instant,
    remaining: AtomicUsize,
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
        current(self.session, self.grant, self.expires)?;
        let remaining = MAX_TIME.checked_sub(self.started.elapsed()).ok_or(NETWORK)?;
        let cap = max_bytes.min(self.remaining.load(Ordering::Relaxed));
        if cap == 0 || remaining.is_zero() {
            return Err(LIMIT.into());
        }
        let response = transport().send_controlled(&ControlledRequest {
            url, method, headers, body,
            timeout: timeout.min(remaining),
            max_bytes: cap,
            cancelled: &self.session.cancelled,
        }).map_err(|error| match error.as_str() {
            "source.cancelled" => CANCELLED,
            "source.limit" => LIMIT,
            "source.unsupported" => UNSUPPORTED,
            _ => NETWORK,
        })?;
        self.remaining.fetch_update(Ordering::Relaxed, Ordering::Relaxed, |n| {
            n.checked_sub(response.body.len())
        }).map_err(|_| LIMIT)?;
        if response.headers.iter().any(|(name, _)| name.eq_ignore_ascii_case("content-range")) {
            return Err(INVALID.into());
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
