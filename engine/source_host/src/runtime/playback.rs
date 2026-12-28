//! One reviewed playback service, scoped to a single resolver invocation.
use crate::http::{
    ControlledRequest, DEFAULT_HEADERS, EventConsumer, HttpTransport, RawHttpResponse, Url,
};
use crate::policy::NetworkPolicy;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const DENIED: &str = "source.permission";

struct Playback {
    inner: Arc<dyn HttpTransport>,
    prefix: String,
    resources: Resources,
    cancelled: Arc<AtomicBool>,
}

enum Resources {
    Service(Vec<String>),
    Provider,
}

pub(super) fn provider(
    transport: Arc<dyn HttpTransport>,
    policy: &NetworkPolicy,
    cancelled: Arc<AtomicBool>,
) -> Result<Arc<dyn HttpTransport>, String> {
    let [origin] = policy.approved_origins.as_slice() else {
        return Err(DENIED.into());
    };
    if policy.allow_loopback || !policy.cover_origins.is_empty() {
        return Err(DENIED.into());
    }
    let url = policy.validate_cached_url(origin, false).map_err(|_| DENIED)?;
    if NetworkPolicy::reviewable_origin(&url).as_deref() != Ok(origin.as_str()) {
        return Err(DENIED.into());
    }
    Ok(Arc::new(Playback {
        inner: transport,
        prefix: format!("{origin}/"),
        resources: Resources::Provider,
        cancelled,
    }))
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
            segment.is_empty() || !segment.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        })
    {
        return Err(DENIED.into());
    }
    // Include the trailing slash so neither a sibling path nor another
    // authority can extend a reviewed prefix.
    Ok(Arc::new(Playback {
        inner: transport,
        prefix: format!("{origin}{base}/"),
        resources: Resources::Service(targets(target)?),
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
    let work = if number.is_empty() { fields.next()? } else { number };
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
    let (native, alias) = raw.split_once(".alt.").map_or((raw, None), |(a, b)| (a, Some(b)));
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

impl Playback {
    fn resource(&self, url: &Url) -> bool {
        let Some(path) = url.as_str().strip_prefix(&self.prefix) else {
            return false;
        };
        match &self.resources {
            Resources::Service(targets) => {
                path == "manifest.json"
                    || path.split_once('/').is_some_and(|(op, target)| {
                        matches!(op, "stream" | "subtitles")
                            && targets.iter().any(|key| key == target)
                    })
            }
            Resources::Provider => {
                // Validate only the path as API segments. An encoded query
                // may contain a localized title, punctuation or episode ID.
                url.as_str().len() <= 4096
                    && url.fragment().is_none()
                    && !url.path().contains("//")
                    && url.path().bytes().all(|b| {
                        b.is_ascii_alphanumeric()
                            || matches!(b, b'/' | b'-' | b'_' | b'.' | b'~' | b':')
                    })
            }
        }
    }
}

impl HttpTransport for Playback {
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
        // The legacy broker adds these defaults even to an anonymous GET.
        let anonymous = req.headers.is_empty()
            || req
                .headers
                .iter()
                .map(|(name, value)| (name.as_str(), value.as_str()))
                .eq(DEFAULT_HEADERS.iter().copied());
        if req.method != "GET"
            || req.body.is_some()
            || !anonymous
            || !self.resource(req.url)
        {
            return Err(DENIED.into());
        }
        // Keep the caller's single-hop client, DNS policy, cancellation and
        // limits. Never feed cookies or a redirect back into the broker.
        let mut reply = self.inner.send_controlled(req)?;
        if (300..400).contains(&reply.status) {
            return Err(DENIED.into());
        }
        if reply.body.len() > req.max_bytes {
            return Err("source.limit".into());
        }
        reply
            .headers
            .retain(|(name, _)| name.eq_ignore_ascii_case("content-type"));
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

    struct Reply(u16);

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
            Ok(RawHttpResponse {
                status: self.0,
                headers: vec![("Set-Cookie".into(), "fixture=1".into())],
                body: vec![],
            })
        }
    }

    #[test]
    fn provider_requires_just_one_canonical_public_origin_and_a_plain_title() {
        use crate::runtime::playback_provider_title;

        let allowed = |policy: NetworkPolicy| {
            provider(Arc::new(Reply(200)), &policy, Arc::new(AtomicBool::new(false))).is_ok()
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
        assert!(!allowed(NetworkPolicy::strict(vec![origin.into(), origin.into()])));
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
    fn provider_accepts_encoded_queries_without_credentials_or_hops() {
        let origin = "https://resolver.test";
        let send = |status, raw, method, headers: &[(String, String)], body: Option<&[u8]>| {
            let transport = provider(
                Arc::new(Reply(status)),
                &NetworkPolicy::strict(vec![origin.into()]),
                Arc::new(AtomicBool::new(false)),
            )?;
            let url = Url::parse(raw).unwrap();
            transport.send_once(&url, method, headers, body, Duration::from_secs(2), 128)
        };
        let api = "https://resolver.test/api-v1/stream/ab:12.json?title=%C3%A9+%26+x%2Fy&part=3";
        assert!(send(200, api, "GET", &[], None).unwrap().headers.is_empty());
        for raw in [
            "https://resolver.test.other.test/",
            "http://resolver.test/api",
            "https://user:secret@resolver.test/api",
            "https://resolver.test:444/api",
            "https://resolver.test//other.test/",
            "https://resolver.test/api%2Fmore",
            "https://resolver.test/api?query#fragment",
        ] {
            assert_eq!(send(200, raw, "GET", &[], None).unwrap_err(), DENIED);
        }
        for name in ["Authorization", "Cookie", "Referer", "X-Custom"] {
            let headers = [(name.into(), "fixture".into())];
            assert_eq!(send(200, api, "GET", &headers, None).unwrap_err(), DENIED);
        }
        assert_eq!(send(200, api, "POST", &[], None).unwrap_err(), DENIED);
        assert_eq!(send(200, api, "GET", &[], Some(b"x")).unwrap_err(), DENIED);
        assert_eq!(send(302, api, "GET", &[], None).unwrap_err(), DENIED);
    }

    #[test]
    fn only_anonymous_resources_under_the_reviewed_manifest_are_visible() {
        let manifest = "https://service.test/v1/manifest.json";
        let send = |status, path: &str, headers: &[(String, String)]| {
            let transport = scoped(
                Arc::new(Reply(status)),
                manifest,
                "anime.abc.123.2.alt.ab123.1.2",
                Arc::new(AtomicBool::new(false)),
            )?;
            let url = Url::parse(manifest).unwrap().join(path).unwrap();
            transport.send_once(&url, "GET", headers, None, Duration::from_secs(2), 128)
        };
        for path in [
            "manifest.json",
            "stream/anime/abc:123:2.json",
            "stream/series/ab123:1:2.json",
            "subtitles/anime/abc:123:2.json",
        ] {
            assert!(send(200, path, &[]).unwrap().headers.is_empty());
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
            assert_eq!(send(200, path, &[]).unwrap_err(), DENIED);
        }
        let custom = [("Authorization".into(), "fixture".into())];
        assert_eq!(send(200, manifest, &custom).unwrap_err(), DENIED);
        assert_eq!(send(307, manifest, &[]).unwrap_err(), DENIED);
        assert!(targets("movie.ab123").is_ok());
        assert!(targets("series.ab123.2.1").is_ok());
        assert!(targets("series.ab123.2").is_err());
        assert!(targets("movie.ab123.alt.ab456").is_err());
        let stopped = scoped(
            Arc::new(Reply(200)),
            manifest,
            "movie.ab123",
            Arc::new(AtomicBool::new(true)),
        ).unwrap();
        let reply = stopped.send_once(
            &Url::parse(manifest).unwrap(), "GET", &[], None, Duration::from_secs(2), 128,
        );
        assert_eq!(reply.unwrap_err(), "source.cancelled");
    }
}
