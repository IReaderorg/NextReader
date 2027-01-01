//! One reviewed playback service, scoped to a single resolver invocation.
mod exchange;
mod session;
pub use session::PlaybackSession;

use crate::http::{
    ControlledRequest, DEFAULT_HEADERS, EventConsumer, HttpTransport, RawHttpResponse, Url,
};
use crate::policy::NetworkPolicy;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

const DENIED: &str = "source.permission";

struct Playback {
    inner: Arc<dyn HttpTransport>,
    prefix: String,
    resources: Resources,
    session: Option<PlaybackSession>,
    cancelled: Arc<AtomicBool>,
}

impl Drop for Playback {
    fn drop(&mut self) {
        // A resolver can exit between bootstrap and POST. Media tickets
        // may retain this session, but never a pending service token.
        if let Some(exchange) = self.session.as_ref().and_then(PlaybackSession::exchange) {
            exchange.finish();
        }
    }
}

enum Resources {
    Service {
        targets: Vec<String>,
        subtitles_only: bool,
    },
    // Only the currently selected anonymous sequence remembers visited
    // request URLs. Drop them with this invocation, never with a media ticket.
    Provider(Option<Mutex<Vec<String>>>),
}

/// Maximum distinct anonymous GETs in a negotiated playback sequence.
#[cfg(test)]
pub const STEP_LIMIT: u32 = 4;
#[cfg(not(test))]
pub const STEP_LIMIT: u32 = 24;

/// Requests in an anonymous provider lookup that is not a step sequence.
/// Search, article and one retry on a moved site's current address (old
/// root, address list, search, article) need more than the original two.
pub const LOOKUP_LIMIT: u32 = 8;

/// Identifies the step form of an already validated provider selection.
/// The caller must also negotiate host.playback_steps before using it.
pub fn step_handle(handle: &str) -> bool {
    // The caller already validated the provider key. Treat an old opaque
    // selection as opaque unless the guest opted into the feature.
    handle
        .strip_prefix("links.v1.builtin.")
        .and_then(|value| value.split_once('.'))
        .and_then(|(_, target)| target.strip_prefix("steps."))
        .is_some_and(|selection| !selection.is_empty())
}

pub(super) fn provider(
    transport: Arc<dyn HttpTransport>,
    policy: &NetworkPolicy,
    cancelled: Arc<AtomicBool>,
    session: Option<PlaybackSession>,
    steps: bool,
) -> Result<Arc<dyn HttpTransport>, String> {
    #[cfg(test)]
    if steps
        && session
            .as_ref()
            .is_some_and(|s| s.temporary_cookies() || s.has_exchange())
    {
        return Err(DENIED.into());
    }
    #[cfg(test)]
    let [origin] = policy.approved_origins.as_slice() else {
        return Err(DENIED.into());
    };
    #[cfg(not(test))]
    let origin = policy
        .approved_origins
        .first()
        .ok_or_else(|| DENIED.to_owned())?;
    #[cfg(test)]
    if policy.allow_loopback || !policy.cover_origins.is_empty() {
        return Err(DENIED.into());
    }
    let url = policy
        .validate_cached_url(origin, false)
        .map_err(|_| DENIED)?;
    if NetworkPolicy::reviewable_origin(&url).as_deref() != Ok(origin.as_str()) {
        return Err(DENIED.into());
    }
    Ok(Arc::new(Playback {
        inner: transport,
        prefix: format!("{origin}/"),
        resources: Resources::Provider(steps.then(Mutex::default)),
        session,
        cancelled,
    }))
}

const SUBTITLES: &str = "subtitles.";

/// Do not let a subtitle request fall through to the ordinary resolver
/// with broader network access, even if the guest omitted the capability.
pub(super) fn subtitle_request(
    request: &crate::content::Request,
    access: Option<&super::PlaybackAccess<'_>>,
    negotiated: bool,
) -> Result<bool, String> {
    let Some((slot, target)) = request
        .work_key
        .strip_prefix("links.v1.svc.")
        .and_then(|handle| handle.split_once('.'))
        .filter(|(_, target)| target.starts_with(SUBTITLES))
    else {
        return Ok(false);
    };
    let Some(super::PlaybackAccess::Selected { slot: selected, .. }) = access else {
        return Err(DENIED.into());
    };
    if !matches!((slot, *selected), ("1", 1) | ("2", 2))
        || target == SUBTITLES
        || request.cursor.is_some()
        || request.asset_key.is_some()
        || request.part_key.is_some()
    {
        return Err(DENIED.into());
    }
    if !negotiated {
        return Err("source.unsupported".into());
    }
    Ok(true)
}

pub(super) fn scoped(
    transport: Arc<dyn HttpTransport>,
    manifest: &str,
    target: &str,
    cancelled: Arc<AtomicBool>,
) -> Result<Arc<dyn HttpTransport>, String> {
    let url = Url::parse(manifest).map_err(|_| DENIED)?;
    let origin = NetworkPolicy::reviewable_origin(&url).map_err(|_| DENIED)?;
    let base = url.path().strip_suffix("/manifest.json").ok_or(DENIED)?;
    if manifest != url.as_str()
        || url.query().is_some()
        || base.split('/').skip(1).any(|segment| {
            segment.is_empty()
                || !segment
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
    {
        return Err(DENIED.into());
    }
    // Include the trailing slash so neither a sibling path nor another
    // authority can extend a reviewed prefix.
    let subtitle_target = target.strip_prefix(SUBTITLES);
    Ok(Arc::new(Playback {
        inner: transport,
        prefix: format!("{origin}{base}/"),
        resources: Resources::Service {
            targets: targets(subtitle_target.unwrap_or(target))?,
            subtitles_only: subtitle_target.is_some(),
        },
        session: None,
        cancelled,
    }))
}

// Public ID with an optional namespace, then zero to two episode coordinates.
fn coordinates(id: &str) -> Option<usize> {
    let digits = |s: &str| (1..=12).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_digit());
    let mut fields = id.split(':');
    let head = fields.next()?;
    let number = head.trim_start_matches(|c: char| c.is_ascii_lowercase());
    if head.is_empty() || head.len() - number.len() > 12 {
        return None;
    }
    let work = if number.is_empty() {
        fields.next()?
    } else {
        number
    };
    if !digits(work) {
        return None;
    }
    let mut count = 0;
    for value in fields {
        if count == 2 || !digits(value) {
            return None;
        }
        count += 1;
    }
    Some(count)
}

// The reviewed deferred handle pins the only public resource IDs allowed
// in both requests. A service cannot nominate a different title, episode or
// conversation with another service through its manifest or a subtitle URL.
fn targets(target: &str) -> Result<Vec<String>, String> {
    let (kind, raw) = target.split_once('.').ok_or(DENIED)?;
    let (native, alias) = raw
        .split_once(".alt.")
        .map_or((raw, None), |(a, b)| (a, Some(b)));
    let id = native.replace('.', ":");
    let count = coordinates(&id).ok_or(DENIED)?;
    let mut entries = vec![format!("{kind}/{id}.json")];
    match (kind, count) {
        ("movie", 0) | ("series", 2) if alias.is_none() => {}
        ("anime", 0 | 1) => {
            let category = if count == 0 { "movie" } else { "series" };
            entries.push(format!("{category}/{id}.json"));
            if let Some(raw) = alias {
                let other = raw.replace('.', ":");
                if coordinates(&other) != Some(count * 2) {
                    return Err(DENIED.into());
                }
                entries.push(format!("{category}/{other}.json"));
            }
        }
        _ => return Err(DENIED.into()),
    }
    Ok(entries)
}

// The same origin can have localized title slugs. Accept literal provider
// punctuation plus safe public path segments, never encoded delimiters,
// double encoding, invalid UTF-8 or invisible control characters.
fn provider_path(path: &str) -> bool {
    !path.contains("//")
        && path.split([':', '(', ')']).all(crate::content::share_path)
        && (!path.contains('%')
            || percent_encoding::percent_decode_str(path)
                .decode_utf8()
                .is_ok_and(|value| value.chars().all(|c| c.is_ascii() || c.is_alphanumeric())))
}

impl Playback {
    fn resource(&self, url: &Url) -> bool {
        let Some(path) = url.as_str().strip_prefix(&self.prefix) else {
            return false;
        };
        match &self.resources {
            Resources::Service {
                targets,
                subtitles_only,
            } => {
                path == "manifest.json"
                    || path.split_once('/').is_some_and(|(op, target)| {
                        (op == "subtitles" || !subtitles_only && op == "stream")
                            && targets.iter().any(|key| key == target)
                    })
            }
            Resources::Provider(_) => {
                // Validate only the path as API segments. An encoded query
                // may contain a localized title, punctuation or episode ID.
                url.as_str().len() <= 4096 && url.fragment().is_none() && provider_path(url.path())
            }
        }
    }
}

/// A cached response can shorten a viewing window. Reject duplicates before
/// they reach the guest's single-value map, and emit only normalized values.
fn public_clock(headers: &[(String, String)]) -> Option<(String, u64)> {
    use time::{OffsetDateTime, format_description::well_known::Rfc2822};
    let mut date = None;
    let mut age = None;
    for (key, raw) in headers {
        if key.eq_ignore_ascii_case("date") {
            if date.is_some() || raw.len() > 64 || raw.contains(char::is_control) {
                return None;
            }
            date = Some(
                OffsetDateTime::parse(raw.trim(), &Rfc2822)
                    .ok()?
                    .to_offset(time::UtcOffset::UTC),
            );
        } else if key.eq_ignore_ascii_case("age") {
            if age.is_some() || raw.len() > 20 || !raw.bytes().all(|v| v.is_ascii_digit()) {
                return None;
            }
            age = Some(raw.parse().ok()?);
        }
    }
    let when = date?;
    let stamp = format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z",
        when.year(),
        u8::from(when.month()),
        when.day(),
        when.hour(),
        when.minute(),
        when.second()
    );
    Some((stamp, age.unwrap_or(0)))
}

impl HttpTransport for Playback {
    fn offline_replay(&self) -> bool {
        self.inner.offline_replay()
    }

    fn send_once(
        &self,
        url: &Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        self.send_controlled(&ControlledRequest {
            url,
            method,
            headers,
            body,
            timeout,
            max_bytes,
            cancelled: &self.cancelled,
        })
    }

    fn send_controlled(&self, req: &ControlledRequest<'_>) -> Result<RawHttpResponse, String> {
        if self.cancelled.load(Ordering::Relaxed) || req.cancelled.load(Ordering::Relaxed) {
            return Err("source.cancelled".into());
        }
        #[cfg(test)]
        if !self.resource(req.url) {
            return Err(DENIED.into());
        }
        #[cfg(not(test))]
        if matches!(self.resources, Resources::Service { .. }) && !self.resource(req.url) {
            return Err(DENIED.into());
        }
        if let Some(session) = &self.session
            && let Some(exchange) = session.exchange()
        {
            return exchange.send(session, self.inner.as_ref(), req, &self.cancelled);
        }
        // Both HTTP versions supply defaults even for an anonymous GET.
        #[cfg(test)]
        {
            let anonymous = req.headers.is_empty()
                || req
                    .headers
                    .iter()
                    .map(|(name, value)| (name.as_str(), value.as_str()))
                    .eq(DEFAULT_HEADERS.iter().copied())
                || req
                    .headers
                    .iter()
                    .map(|(k, v)| (k.as_str(), v.as_str()))
                    .eq(crate::http::REQUEST_DEFAULTS.iter().copied());
            if req.method != "GET" || req.body.is_some() || !anonymous {
                return Err(DENIED.into());
            }
        }
        #[cfg(not(test))]
        if matches!(self.resources, Resources::Service { .. }) {
            let anonymous = req.headers.is_empty()
                || req
                    .headers
                    .iter()
                    .map(|(name, value)| (name.as_str(), value.as_str()))
                    .eq(DEFAULT_HEADERS.iter().copied())
                || req
                    .headers
                    .iter()
                    .map(|(k, v)| (k.as_str(), v.as_str()))
                    .eq(crate::http::REQUEST_DEFAULTS.iter().copied());
            if req.method != "GET" || req.body.is_some() || !anonymous {
                return Err(DENIED.into());
            }
        }
        if let Resources::Provider(Some(visited)) = &self.resources {
            let mut seen = visited.lock().map_err(|_| DENIED)?;
            if seen.len() >= STEP_LIMIT as usize {
                return Err("source.limit".into());
            }
            if seen.iter().any(|prev| prev == req.url.as_str()) {
                return Err("source.invalid_response".into());
            }
            seen.push(req.url.to_string());
        }
        // Keep the caller's single-hop client, DNS policy, cancellation and
        // limits. Never feed cookies or a redirect back into the broker.
        #[allow(unused_mut)]
        let mut current_url = req.url.clone();
        let mut reply = {
            #[cfg(not(test))]
            let mut hops = 0u8;
            #[cfg_attr(test, allow(clippy::never_loop))]
            loop {
                let headers;
                let hop_reply = if let Some(session) = &self.session {
                    headers = session.lookup_headers(&current_url, req.headers)?;
                    self.inner.send_controlled(&ControlledRequest {
                        url: &current_url,
                        headers: &headers,
                        ..*req
                    })?
                } else {
                    self.inner.send_controlled(&ControlledRequest {
                        url: &current_url,
                        ..*req
                    })?
                };
                if self.cancelled.load(Ordering::Acquire) || req.cancelled.load(Ordering::Acquire) {
                    return Err("source.cancelled".into());
                }
                if (300..400).contains(&hop_reply.status) {
                    #[cfg(test)]
                    {
                        return Err(DENIED.into());
                    }
                    #[cfg(not(test))]
                    {
                        if matches!(self.resources, Resources::Provider(_))
                            && hops < 5
                            && let Some((_, loc)) = hop_reply
                                .headers
                                .iter()
                                .find(|(k, _)| k.eq_ignore_ascii_case("location"))
                            && let Ok(mut next) = current_url.join(loc.trim())
                        {
                            if next.scheme() == "http" {
                                let _ = next.set_scheme("https");
                            }
                            if crate::policy::validate_public_https_url(next.as_str()).is_ok() {
                                current_url = next;
                                hops += 1;
                                continue;
                            }
                        }
                        return Err(DENIED.into());
                    }
                }
                break hop_reply;
            }
        };
        if reply.body.len() > req.max_bytes {
            return Err("source.limit".into());
        }
        // This explicit interstitial signal vanishes with the other private
        // response headers. Never infer a challenge from a denial or outage.
        if reply.headers.iter().any(|(name, value)| {
            name.eq_ignore_ascii_case("cf-mitigated")
                && value.trim().eq_ignore_ascii_case("challenge")
        }) {
            return Err("source.verification".into());
        }
        if (200..300).contains(&reply.status)
            && let Some(session) = &self.session
        {
            session.received(
                req.url,
                reply
                    .headers
                    .iter()
                    .filter(|(name, _)| name.eq_ignore_ascii_case("set-cookie"))
                    .map(|(_, value)| value.as_str()),
            )?;
        }
        let clock = if matches!(self.resources, Resources::Provider(_))
            && (200..300).contains(&reply.status)
        {
            public_clock(&reply.headers)
        } else {
            None
        };
        reply
            .headers
            .retain(|(name, _)| name.eq_ignore_ascii_case("content-type"));
        if let Some((date, age)) = clock {
            reply.headers.push(("date".into(), date));
            reply.headers.push(("age".into(), age.to_string()));
        }
        Ok(reply)
    }

    fn event_window(
        &self,
        _req: &ControlledRequest<'_>,
        _consume: &mut EventConsumer<'_>,
    ) -> Result<RawHttpResponse, String> {
        Err(DENIED.into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Reply(u16, Option<&'static str>);

    impl HttpTransport for Reply {
        fn send_once(
            &self,
            _url: &Url,
            _method: &str,
            _headers: &[(String, String)],
            _body: Option<&[u8]>,
            _timeout: Duration,
            _max_bytes: usize,
        ) -> Result<RawHttpResponse, String> {
            let mut headers = vec![("Set-Cookie".into(), "fixture=1".into())];
            if let Some(value) = self.1 {
                headers.push(("CF-Mitigated".into(), value.into()));
            }
            Ok(RawHttpResponse {
                status: self.0,
                headers,
                body: vec![],
            })
        }
    }

    #[test]
    fn public_playback_clock_drops_duplicate_dates_and_malformed_cache_ages() {
        let mut headers = vec![
            ("Date".into(), "Sun, 06 Nov 1994 08:49:37 GMT".into()),
            ("Age".into(), "17".into()),
            ("Set-Cookie".into(), "fixture=private".into()),
        ];
        assert_eq!(
            super::public_clock(&headers),
            Some(("1994-11-06T08:49:37Z".into(), 17))
        );
        headers.push(("date".into(), "Sun, 06 Nov 1994 09:49:37 GMT".into()));
        assert_eq!(super::public_clock(&headers), None);
        headers.pop();
        headers[1].1 = "-10".into();
        assert_eq!(super::public_clock(&headers), None);
        headers[1].1 = "17".into();
        headers.push(("age".into(), "0".into()));
        assert_eq!(super::public_clock(&headers), None);
    }

    #[test]
    fn provider_requires_just_one_canonical_public_origin_and_a_plain_title() {
        use crate::runtime::playback_provider_title;

        let allowed = |policy: NetworkPolicy| {
            provider(
                Arc::new(Reply(200, None)),
                &policy,
                Arc::new(AtomicBool::new(false)),
                None,
                false,
            )
            .is_ok()
        };
        let origin = "https://resolver.test";
        assert!(allowed(NetworkPolicy::strict(vec![origin.into()])));
        for other in [
            "http://resolver.test",
            "https://RESOLVER.test",
            "https://resolver.test/",
            "https://resolver.test:443",
            "https://resolver.test/path",
            "https://resolver.test?key=value",
            "https://user@resolver.test",
            "https://127.0.0.1",
            "https://host.local",
        ] {
            assert!(!allowed(NetworkPolicy::strict(vec![other.into()])));
        }
        assert!(!allowed(NetworkPolicy::strict(vec![])));
        assert!(!allowed(NetworkPolicy::strict(vec![
            origin.into(),
            origin.into()
        ])));
        assert!(!allowed(NetworkPolicy::for_local_test(vec![origin.into()])));
        let covers = NetworkPolicy::strict(vec![origin.into()])
            .with_cover_origins(vec!["https://images.test".into()]);
        assert!(!allowed(covers));
        assert!(playback_provider_title("یک فیلم · 2 & 3"));
        assert!(playback_provider_title(&"é".repeat(128)));
        assert!(!playback_provider_title(&"é".repeat(129)));
        for title in [
            "",
            " leading",
            "trailing ",
            "Title\npart",
            "Review HtTps://resolver.test",
            "Watch WWW.resolver.test",
            "//resolver.test",
            "path\\name",
        ] {
            assert!(!playback_provider_title(title));
        }
    }

    #[test]
    fn explicit_challenge_is_typed_without_exposing_provider_headers() {
        let origin = "https://resolver.test";
        let url = Url::parse("https://resolver.test/stream").expect("valid challenge URL");
        let send = |status, evidence| {
            let transport = provider(
                Arc::new(Reply(status, evidence)),
                &NetworkPolicy::strict(vec![origin.into()]),
                Arc::new(AtomicBool::new(false)),
                None,
                false,
            )?;
            transport.send_once(&url, "GET", &[], None, Duration::from_secs(2), 128)
        };
        for status in [200, 403, 503] {
            assert_eq!(
                send(status, Some(" Challenge ")).expect_err("challenge must stop lookup"),
                "source.verification"
            );
            for evidence in [None, Some("not-a-challenge")] {
                let reply = send(status, evidence).expect("ordinary status should pass");
                assert_eq!(reply.status, status);
                assert!(reply.headers.is_empty());
            }
        }
        assert_eq!(
            send(302, Some("challenge")).expect_err("redirect must be denied"),
            DENIED
        );
    }

    #[test]
    fn sequence_tracks_distinct_requests_and_never_allows_a_fifth_get() {
        assert!(step_handle("links.v1.builtin.search.steps.movie.tt123"));
        assert!(!step_handle("links.v1.builtin.search.movie.steps.tt123"));
        assert!(!step_handle("links.v1.builtin.search.steps."));
        let cancelled = Arc::new(AtomicBool::new(false));
        let transport = provider(
            Arc::new(Reply(200, None)),
            &NetworkPolicy::strict(vec!["https://resolver.test".into()]),
            Arc::clone(&cancelled),
            None,
            true,
        )
        .expect("single approved origin");
        let get = |path: &str| {
            let url = Url::parse(&format!("https://resolver.test/{path}")).expect("request");
            transport.send_once(&url, "GET", &[], None, Duration::from_secs(1), 128)
        };
        assert!(get("search?q=Example").is_ok());
        assert!(matches!(get("search?q=Example"), Err(e) if e == "source.invalid_response"));
        assert!(get("detail").is_ok());
        assert!(get("episode").is_ok());
        assert!(get("play").is_ok());
        assert!(matches!(get("extra"), Err(e) if e == "source.limit"));
        cancelled.store(true, Ordering::Release);
        assert!(matches!(get("after"), Err(e) if e == "source.cancelled"));
    }

    #[test]
    fn provider_accepts_encoded_queries_without_credentials_or_hops() {
        let origin = "https://resolver.test";
        let send =
            |status, raw: &str, method: &str, headers: &[(String, String)], body: Option<&[u8]>| {
                let transport = provider(
                    Arc::new(Reply(status, None)),
                    &NetworkPolicy::strict(vec![origin.into()]),
                    Arc::new(AtomicBool::new(false)),
                    None,
                    false,
                )?;
                let url = Url::parse(raw).expect("syntactically valid URL");
                transport.send_once(&url, method, headers, body, Duration::from_secs(2), 128)
            };
        let api = "https://resolver.test/api-v1/stream/ab:12.json?title=%C3%A9+%26+x%2Fy&part=3";
        assert!(
            send(200, api, "GET", &[], None)
                .expect("approved request")
                .headers
                .is_empty()
        );
        for path in [
            "shows/Example_(TV)/Episode_3",
            "films/Example_(Movie)",
            "anime/%E9%9B%AA%20Day_(TV)/Episode_2",
        ] {
            let address = format!("{origin}/{path}");
            assert!(send(200, &address, "GET", &[], None).is_ok());
        }
        for raw in [
            "https://resolver.test/(TV)%2fsecret",
            "https://resolver.test/%5cother",
            "https://resolver.test/season%252F1",
            "https://resolver.test/show%3Fsite",
            "https://resolver.test/%C0%AF",
            "https://resolver.test/%E2%80%AEhidden",
            "https://resolver.test/(Movie)//other.test/",
            "https://resolver.test.other.test/",
            "http://resolver.test/api",
            "https://user:secret@resolver.test/api",
            "https://resolver.test:444/api",
            "https://resolver.test//other.test/",
            "https://resolver.test/api%2Fmore",
            "https://resolver.test/api?query#fragment",
        ] {
            assert_eq!(
                send(200, raw, "GET", &[], None).expect_err("unsafe URL"),
                DENIED
            );
        }
        for name in ["Authorization", "Cookie", "Referer", "X-Custom"] {
            let headers = [(name.into(), "fixture".into())];
            assert_eq!(
                send(200, api, "GET", &headers, None).expect_err("unexpected request header"),
                DENIED
            );
        }
        assert_eq!(send(200, api, "POST", &[], None).expect_err("POST"), DENIED);
        assert_eq!(
            send(200, api, "GET", &[], Some(b"x")).expect_err("GET with a body"),
            DENIED
        );
        assert_eq!(
            send(302, api, "GET", &[], None).expect_err("redirect"),
            DENIED
        );
    }

    #[test]
    fn independent_subtitles_need_the_exact_negotiated_service_slot() {
        use crate::{content::Request, runtime::PlaybackAccess};

        let mut req = Request {
            work_key: "links.v1.svc.2.subtitles.movie.tt123".into(),
            ..Request::default()
        };
        let selected = |slot| PlaybackAccess::Selected {
            slot,
            manifest: "https://service.test/manifest.json",
        };
        assert_eq!(subtitle_request(&req, Some(&selected(2)), true), Ok(true));
        assert!(subtitle_request(&req, Some(&selected(1)), true).is_err());
        assert!(subtitle_request(&req, Some(&selected(2)), false).is_err());
        assert!(subtitle_request(&req, None, true).is_err());
        assert!(subtitle_request(&req, Some(&PlaybackAccess::Index(&[])), true).is_err());
        req.cursor = Some("next".into());
        assert!(subtitle_request(&req, Some(&selected(2)), true).is_err());
        req.work_key = "links.v1.svc.2.movie.tt123".into();
        assert_eq!(subtitle_request(&req, Some(&selected(2)), false), Ok(false));
    }

    #[test]
    fn independent_subtitles_cannot_request_a_stream_or_another_episode() {
        let manifest = "https://service.test/v1/manifest.json";
        let transport = scoped(
            Arc::new(Reply(200, None)),
            manifest,
            "subtitles.series.tt123.1.2",
            Arc::new(AtomicBool::new(false)),
        )
        .expect("subtitle service scope");
        let get = |path| {
            let url = Url::parse(manifest)
                .expect("manifest")
                .join(path)
                .expect("path");
            transport.send_once(&url, "GET", &[], None, Duration::from_secs(1), 128)
        };
        assert!(get("manifest.json").is_ok());
        assert!(get("subtitles/series/tt123:1:2.json").is_ok());
        for path in [
            "stream/series/tt123:1:2.json",
            "subtitles/series/tt123:1:3.json",
            "subtitles/movie/tt123.json",
            "subtitles/series/tt123:1:2.json?key=test",
            "//other.test/v1/subtitles/series/tt123:1:2.json",
        ] {
            assert_eq!(get(path).expect_err("outside approved lookup"), DENIED);
        }
    }

    #[test]
    fn only_anonymous_resources_under_the_reviewed_manifest_are_visible() {
        let manifest = "https://service.test/v1/manifest.json";
        let send = |status, path: &str, headers: &[(String, String)]| {
            let transport = scoped(
                Arc::new(Reply(status, None)),
                manifest,
                "anime.abc.123.2.alt.ab123.1.2",
                Arc::new(AtomicBool::new(false)),
            )?;
            let url = Url::parse(manifest)
                .expect("valid manifest")
                .join(path)
                .expect("valid relative reference");
            transport.send_once(&url, "GET", headers, None, Duration::from_secs(2), 128)
        };
        for path in [
            "manifest.json",
            "stream/anime/abc:123:2.json",
            "stream/series/ab123:1:2.json",
            "subtitles/anime/abc:123:2.json",
        ] {
            assert!(
                send(200, path, &[])
                    .expect("approved resource")
                    .headers
                    .is_empty()
            );
        }
        for path in [
            "//service.test.other.test/v1/manifest.json",
            "../v11/manifest.json",
            "stream/movie/ab123.json",
            "stream/series/ab123:1:3.json",
            "subtitles/anime/abc:123:3.json",
            "manifest.json?query",
            "stream/movie/ab123.json#fragment",
            "stream/movie/ab123%2F123.json",
            "stream/series/ab123::2.json",
            "stream/anime/abc:123:2/extra.json",
        ] {
            assert_eq!(
                send(200, path, &[]).expect_err("out-of-scope resource"),
                DENIED
            );
        }
        let custom = [("Authorization".into(), "fixture".into())];
        assert_eq!(
            send(200, manifest, &custom).expect_err("custom headers"),
            DENIED
        );
        assert_eq!(send(307, manifest, &[]).expect_err("redirect"), DENIED);
        assert!(targets("movie.ab123").is_ok());
        assert!(targets("series.ab123.2.1").is_ok());
        assert!(targets("series.ab123.2").is_err());
        assert!(targets("movie.ab123.alt.ab456").is_err());
        let stopped = scoped(
            Arc::new(Reply(200, None)),
            manifest,
            "movie.ab123",
            Arc::new(AtomicBool::new(true)),
        )
        .expect("valid service scope");
        let reply = stopped.send_once(
            &Url::parse(manifest).expect("valid manifest"),
            "GET",
            &[],
            None,
            Duration::from_secs(2),
            128,
        );
        assert_eq!(reply.expect_err("cancelled lookup"), "source.cancelled");
    }
}
