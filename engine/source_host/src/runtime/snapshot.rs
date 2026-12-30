//! One projected, anonymous metadata response for one reviewed index walk.
//! The shared runtime, ordinary cookies and persistent HTTP cache never own it.
use super::{
    PlaybackAccess, SourceContext, WasmSourceHost, content, projection::Fields, sha256_hex,
};
use crate::cache::is_cacheable_response;
use crate::http::{ControlledRequest, HttpTransport, RawHttpResponse, Url};
use omnira_source_sdk::protocol::{HostHttpRequest, HostHttpResponse};
use std::sync::{Arc, Mutex, OnceLock, Weak, atomic::AtomicBool};
use std::time::{Duration, Instant};
use time::{OffsetDateTime, format_description::well_known::Rfc2822};

const DENIED: &str = "source.permission";
const MAX_BYTES: usize = 2 * 1024 * 1024;

/// Create one of these per approved enumeration. A disconnected cursor,
/// cancellation, error or final page ends reuse even if the caller retains it.
#[derive(Default)]
pub struct PlaybackIndexSnapshot {
    entry: Arc<OnceLock<Entry>>,
    next: Option<String>,
    operation: Weak<AtomicBool>,
    hints: Arc<Mutex<IndexHints>>,
}

struct Entry {
    key: String,
    expires: Instant,
    response: HostHttpResponse,
}

#[derive(Clone)]
pub(super) struct Page {
    work: Arc<str>,
    entry: Arc<OnceLock<Entry>>,
    hints: Arc<Mutex<IndexHints>>,
}

#[derive(Default)]
struct IndexHints {
    scope: String,
    cursors: crate::cache::Continuations,
}

impl WasmSourceHost {
    /// Resolve a single reviewed page with a fresh guest and context. Only
    /// the temporary host used for this call sees the preceding page's read.
    pub fn resolve_index_page(
        &self,
        wasm: &[u8],
        request: &content::Request,
        ctx: &mut SourceContext,
        services: &[(u8, &str)],
        snapshot: &mut PlaybackIndexSnapshot,
    ) -> Result<content::Response, String> {
        let operation = Arc::downgrade(&ctx.cancelled);
        let mut walk = std::mem::take(snapshot);
        if request.cursor.is_none()
            || request.cursor != walk.next
            || !operation.ptr_eq(&walk.operation)
        {
            walk = PlaybackIndexSnapshot {
                operation,
                ..Default::default()
            };
        }
        let host = Self {
            index_page: Some(Page {
                work: Arc::from(request.work_key.as_str()),
                entry: Arc::clone(&walk.entry),
                hints: Arc::clone(&walk.hints),
            }),
            ..self.clone()
        };
        let response = if services.is_empty() {
            host.resolve_playback_index(wasm, request, ctx)?
        } else {
            host.resolve_playback_service(wasm, request, ctx, PlaybackAccess::Index(services))?
        };
        if ctx.cancelled.load(std::sync::atomic::Ordering::Acquire) {
            return Err("source.cancelled".into());
        }
        if response.next_cursor.is_some() {
            walk.next.clone_from(&response.next_cursor);
            *snapshot = walk;
        }
        Ok(response)
    }
}

impl Page {
    // The host already enforces the next cursor and cancellation identity
    // above. A different work, module, policy or set of catalog switches
    // also starts empty. Never move the HTTP cache or cookies across calls.
    pub(super) fn take_hints(&self, ctx: &mut SourceContext) -> Result<String, String> {
        let owner = ctx.http_cache.owner().ok_or(DENIED)?;
        let identity = serde_json::to_vec(&(
            owner,
            self.work.as_ref(),
            &ctx.policy.approved_origins,
            &ctx.policy.cover_origins,
            ctx.policy.allow_loopback,
            &ctx.settings,
        ))
        .map_err(|_| DENIED)?;
        let scope = sha256_hex(&identity);
        let previous = std::mem::take(&mut *self.hints.lock().map_err(|_| DENIED)?);
        if previous.scope == scope {
            ctx.http_cache.continuations = previous.cursors;
        }
        Ok(scope)
    }

    pub(super) fn keep_hints(&self, scope: String, ctx: &mut SourceContext) -> Result<(), String> {
        if !ctx.http_cache.continuations.is_empty() {
            *self.hints.lock().map_err(|_| DENIED)? = IndexHints {
                scope,
                cursors: std::mem::take(&mut ctx.http_cache.continuations),
            };
        }
        Ok(())
    }

    fn key(&self, ctx: &SourceContext, req: &HostHttpRequest, fields: &Fields) -> Option<String> {
        let (source, digest) = ctx.http_cache.owner()?;
        let policy = &ctx.policy;
        if policy.allow_loopback || !ctx.cookies.is_empty() || !public_json(&req.url) {
            return None;
        }
        // The negotiated mask requires an exact GET with no headers, body,
        // redirects or cookies. Do not keep settings values in the entry.
        let identity = serde_json::to_vec(&(
            source,
            digest,
            self.work.as_ref(),
            &req.url,
            fields,
            &policy.approved_origins,
            &policy.cover_origins,
            &ctx.settings,
            ctx.limits.max_response_bytes,
        ))
        .ok()?;
        Some(sha256_hex(&identity))
    }

    pub(super) fn read(
        &self,
        ctx: &mut SourceContext,
        started: Instant,
        transport: &dyn HttpTransport,
        req: &HostHttpRequest,
        fields: &Fields,
        retry: Option<crate::http::ReadRetry<'_>>,
    ) -> Result<HostHttpResponse, String> {
        ctx.check_alive(started)?;
        fields.validate_request(req)?;
        let key = self.key(ctx, req, fields);
        if let Some(entry) = self.entry.get()
            && key.as_ref() == Some(&entry.key)
            && Instant::now() < entry.expires
        {
            ctx.policy
                .validate_cached_response(&req.url, &entry.response.final_url)
                .map_err(|_| DENIED)?;
            return Ok(entry.response.clone());
        }
        let observed = Observed {
            transport,
            cancelled: Arc::clone(&ctx.cancelled),
            expires: OnceLock::new(),
        };
        let mut response = ctx.broker(&observed, started).execute_read(req, retry)?;
        ctx.check_alive(started)?;
        let eligible = observed.expires.get().is_some()
            && response.final_url == req.url
            && is_cacheable_response(&response);
        fields.apply(&mut response)?;
        ctx.check_alive(started)?;
        if eligible
            && self.entry.get().is_none()
            && let (Some(key), Some(expires)) = (key, observed.expires.into_inner())
            && Instant::now() < expires
            && response.body.len() <= MAX_BYTES.min(ctx.limits.max_response_bytes)
        {
            let _ = self.entry.set(Entry {
                key,
                expires,
                response: response.clone(),
            });
        }
        Ok(response)
    }
}

// Opt in only for simple public JSON paths. In particular, do not retain a
// query, a signed path, an opaque credential or a user-supplied header.
fn public_json(raw: &str) -> bool {
    let Ok(url) = crate::policy::validate_public_https_url(raw) else {
        return false;
    };
    if url.as_str() != raw || url.query().is_some() || !url.path().ends_with(".json") {
        return false;
    }
    let path = url.path().to_ascii_lowercase().replace("%3a", ":");
    path[1..].split('/').all(|part| {
        (1..=48).contains(&part.len())
            && part
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"_-.:".contains(&c))
            && ![
                "token",
                "auth",
                "login",
                "session",
                "account",
                "user",
                "secret",
                "password",
                "private",
                "profile",
                "signature",
                "signed",
                "credential",
                "apikey",
                "api-key",
            ]
            .iter()
            .any(|s| part.contains(s))
    })
}

// HttpBroker deliberately strips Set-Cookie and folds repeated headers before
// replying to a guest. Inspect the raw hop without exposing those values.
struct Observed<'a> {
    transport: &'a dyn HttpTransport,
    cancelled: Arc<AtomicBool>,
    expires: OnceLock<Instant>,
}

impl HttpTransport for Observed<'_> {
    fn offline_replay(&self) -> bool {
        self.transport.offline_replay()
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
        let reply = self.transport.send_controlled(&ControlledRequest {
            url,
            method,
            headers,
            body,
            timeout,
            max_bytes,
            cancelled: &self.cancelled,
        })?;
        if reply.status == 200
            && reply.body.len() <= MAX_BYTES.min(max_bytes)
            && let Some(ttl) = freshness(&reply.headers)
        {
            let _ = self.expires.set(Instant::now() + ttl);
        }
        Ok(reply)
    }
}

fn freshness(headers: &[(String, String)]) -> Option<Duration> {
    let now = OffsetDateTime::now_utc().unix_timestamp();
    let date = |s: &str| {
        OffsetDateTime::parse(s, &Rfc2822)
            .ok()
            .map(|d| d.unix_timestamp())
    };
    let mut age = 0;
    let mut ttl = 12;
    let mut lifetime = u64::MAX;
    for (name, value) in headers {
        let value = value.trim();
        match name.to_ascii_lowercase().as_str() {
            "set-cookie"
            | "set-cookie2"
            | "authorization"
            | "www-authenticate"
            | "authentication-info"
            | "proxy-authenticate"
            | "cf-mitigated"
            | "pragma" => return None,
            "vary"
                if value.split(',').any(|v| {
                    !matches!(
                        v.trim().to_ascii_lowercase().as_str(),
                        "accept-encoding" | "accept" | "origin"
                    )
                }) =>
            {
                return None;
            }
            "age" => age = age.max(value.parse::<u64>().ok()?),
            "date" => age = age.max(now.saturating_sub(date(value)?).max(0) as u64),
            "expires" => ttl = ttl.min(u64::try_from(date(value)?.checked_sub(now)?).ok()?),
            "cache-control" => {
                for part in value.split(',') {
                    let (directive, arg) = part.split_once('=').unwrap_or((part, ""));
                    match directive.trim().to_ascii_lowercase().as_str() {
                        "private" | "no-store" | "no-cache" => return None,
                        "max-age" | "s-maxage" => {
                            lifetime = lifetime.min(arg.trim().trim_matches('"').parse().ok()?);
                        }
                        _ => {}
                    }
                }
            }
            _ => {}
        }
    }
    ttl = ttl.min(lifetime.saturating_sub(age));
    (ttl > 0).then(|| Duration::from_secs(ttl))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::policy::NetworkPolicy;
    use serde_json::json;
    use std::sync::atomic::{AtomicUsize, Ordering};

    const ORIGIN: &str = "https://catalog.example.test";
    const URL: &str = "https://catalog.example.test/meta/series/item%3A12.json";

    struct Fixture {
        calls: AtomicUsize,
        reply: RawHttpResponse,
    }

    impl HttpTransport for Fixture {
        fn offline_replay(&self) -> bool {
            true
        }

        fn send_once(
            &self,
            _: &Url,
            _: &str,
            _: &[(String, String)],
            _: Option<&[u8]>,
            _: Duration,
            _: usize,
        ) -> Result<RawHttpResponse, String> {
            self.calls.fetch_add(1, Ordering::Relaxed);
            Ok(self.reply.clone())
        }
    }

    fn fixture() -> Fixture {
        Fixture {
            calls: AtomicUsize::new(0),
            reply: RawHttpResponse {
                status: 200,
                body: br#"{"meta":{"id":12,"name":"Series"}}"#.to_vec(),
                headers: vec![("cache-control".into(), "public, max-age=600".into())],
            },
        }
    }

    fn context(source: &str, digest: &str) -> SourceContext {
        let mut ctx = SourceContext::for_resolution(
            NetworkPolicy::strict(vec![ORIGIN.into()]),
            Arc::new(AtomicBool::new(false)),
            Default::default(),
        );
        ctx.http_cache.bind_owner(source, digest).expect("owner");
        ctx
    }

    fn page() -> Page {
        Page {
            work: "series-12".into(),
            entry: Arc::default(),
            hints: Arc::default(),
        }
    }

    fn load(
        page: &Page,
        ctx: &mut SourceContext,
        fixture: &Fixture,
        url: &str,
        path: &str,
    ) -> Result<HostHttpResponse, String> {
        let mut req = HostHttpRequest::get(url);
        req.use_cookies = false;
        req.allow_redirects = false;
        let input = json!({"input":{"paths":[path]}}).to_string();
        let fields = Fields::parse(input.as_bytes(), 2)?;
        page.read(ctx, Instant::now(), fixture, &req, &fields, None)
    }

    #[test]
    fn six_pages_reuse_one_projected_response_with_fresh_contexts() {
        let mut fixture = fixture();
        let videos: Vec<_> = (1..=1421)
            .map(|n| json!({"number":n,"overview":"x".repeat(540)}))
            .collect();
        fixture.reply.body = json!({"meta":{"videos":videos}}).to_string().into_bytes();
        let page = page();
        for _ in 0..6 {
            let mut ctx = context("owner", "digest");
            let response =
                load(&page, &mut ctx, &fixture, URL, "meta.videos.number").expect("projected page");
            assert!(response.body.contains(r#""number":1421"#));
            assert!(!response.body.contains("overview"));
            assert!(ctx.http_cache.is_empty() && ctx.cookies.is_empty());
        }
        assert_eq!(fixture.calls.load(Ordering::Relaxed), 1);
    }

    #[test]
    fn guest_cursors_stay_inside_the_selected_walk_and_authority() {
        let page = page();
        let save =
            br#"{"op":"pagination","version":1,"path":"catalog","page":2,"cursor":"episode-2"}"#;
        let fetch = br#"{"op":"pagination","version":1,"path":"catalog","page":2}"#;
        for variant in 0..5 {
            let mut first = context("owner", "digest");
            let key = page.take_hints(&mut first).expect("first page");
            first
                .http_cache
                .continuations
                .exchange("owner", "digest", save)
                .expect("hint");
            page.keep_hints(key, &mut first).expect("carry");
            let mut next = context("owner", if variant == 1 { "other" } else { "digest" });
            let mut cursor = page.clone();
            match variant {
                2 => cursor.work = "another-work".into(),
                3 => next.policy.approved_origins.clear(),
                4 => {
                    next.settings.insert("catalog.option".into(), "true".into());
                }
                _ => {}
            }
            cursor.take_hints(&mut next).expect("fresh page");
            let hint = next
                .http_cache
                .continuations
                .exchange("owner", "digest", fetch)
                .expect("read");
            assert_eq!(hint.as_deref(), (variant == 0).then_some("episode-2"));
            assert!(first.http_cache.continuations.is_empty());
            let mut other = context("owner", "digest");
            page.take_hints(&mut other).expect("one time");
            assert!(other.http_cache.continuations.is_empty());
        }
    }

    #[test]
    fn unrelated_reads_and_changed_authority_cannot_hit_the_selected_page() {
        let fixture = fixture();
        let page = page();
        let mut ctx = context("owner", "digest");
        load(&page, &mut ctx, &fixture, URL, "meta.id").expect("initial read");
        let changed = Page {
            work: "another-work".into(),
            ..page.clone()
        };
        load(&changed, &mut ctx, &fixture, URL, "meta.id").expect("other work");
        for mut other in [context("other", "digest"), context("owner", "updated")] {
            load(&page, &mut other, &fixture, URL, "meta.id").expect("other install");
        }
        let other = format!("{ORIGIN}/meta/series/another.json");
        load(&page, &mut ctx, &fixture, &other, "meta.id").expect("other URL");
        let name = load(&page, &mut ctx, &fixture, URL, "meta.name").expect("other mask");
        assert!(name.body.contains("Series"));
        ctx.settings.insert("language".into(), "fr".into());
        load(&page, &mut ctx, &fixture, URL, "meta.id").expect("other settings");
        ctx.settings.clear();
        ctx.policy.approved_origins.clear();
        assert_eq!(
            load(&page, &mut ctx, &fixture, URL, "meta.id").expect_err("revoked"),
            DENIED
        );
        ctx.policy.approved_origins.push(ORIGIN.into());
        ctx.cancelled.store(true, Ordering::Release);
        assert_eq!(
            load(&page, &mut ctx, &fixture, URL, "meta.id").expect_err("cancelled"),
            "source.cancelled"
        );
        assert_eq!(fixture.calls.load(Ordering::Relaxed), 7);
    }

    #[test]
    fn private_stale_challenge_and_cookie_replies_never_enter_the_snapshot() {
        for (name, value) in [
            ("Set-Cookie", "fixture=one"),
            ("Cache-Control", "private"),
            ("Cache-Control", "no-store"),
            ("Cache-Control", "no-cache"),
            ("Cache-Control", "max-age=0"),
            ("Age", "600"),
            ("Expires", "Thu, 01 Jan 1970 00:00:00 GMT"),
            ("Vary", "Cookie"),
            ("cf-mitigated", "challenge"),
        ] {
            let mut fixture = fixture();
            fixture.reply.headers.insert(0, (name.into(), value.into()));
            let page = page();
            let mut ctx = context("owner", "digest");
            for _ in 0..2 {
                load(&page, &mut ctx, &fixture, URL, "meta.id").expect("network read");
            }
            assert_eq!(fixture.calls.load(Ordering::Relaxed), 2, "{name}");
            assert!(page.entry.get().is_none());
        }
        for suffix in [
            "record.json?key=test",
            "session/key.json",
            "token.json",
            "a%2fb.json",
        ] {
            assert!(!public_json(&format!("{ORIGIN}/{suffix}")));
        }
    }
}
