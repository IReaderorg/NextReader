//! A provider can request a small set of content preferences. Only the host
//! observes response cookies and only while the original approval is active.
use super::{DENIED, NetworkPolicy, Url, exchange::Exchange};
use crate::{
    content::playback_provider_key, cookies::CookieJar, policy::validate_public_https_url,
};
use omnira_source_sdk::content::{LookupFormat, PlaybackContext, PlaybackExchange};
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, Ordering},
};

type Consent = Arc<dyn Fn() -> bool + Send + Sync>;

/// Private to one selected resolver and its playback ticket. Never serialize
/// this value or pass its headers through the guest or UI.
#[derive(Clone)]
pub struct PlaybackSession(Arc<Session>);

struct Session {
    extractor: bool,
    source: String,
    digest: String,
    handle: String,
    origin: String,
    options: PlaybackContext,
    received: AtomicBool,
    consent: Option<Consent>,
    cookies: Mutex<CookieJar>,
    exchange: Option<(Exchange, Consent)>,
}

impl PlaybackSession {
    pub fn new(
        source: &str,
        digest: &str,
        handle: &str,
        origin: &str,
        options: PlaybackContext,
        cookie_consent: Option<Consent>,
    ) -> Result<Self, String> {
        if playback_provider_key(handle).is_none() {
            return Err(DENIED.into());
        }
        Self::open(
            source,
            digest,
            handle,
            origin,
            options,
            cookie_consent,
            false,
        )
    }

    /// Start a new empty jar, never a view of the caller's or account's jar.
    pub fn extractor(
        source: &str,
        digest: &str,
        handle: &str,
        origin: &str,
        cookie_consent: Option<Consent>,
    ) -> Result<Self, String> {
        if !crate::content::valid_extractor_key(handle) {
            return Err(DENIED.into());
        }
        let options = PlaybackContext {
            temporary_cookies: cookie_consent.is_some(),
            same_origin_referrer: true,
            ..Default::default()
        };
        Self::open(
            source,
            digest,
            handle,
            origin,
            options,
            cookie_consent,
            true,
        )
    }

    fn open(
        source: &str,
        digest: &str,
        handle: &str,
        origin: &str,
        options: PlaybackContext,
        cookie_consent: Option<Consent>,
        extractor: bool,
    ) -> Result<Self, String> {
        let site = validate_public_https_url(origin).map_err(|_| DENIED)?;
        if NetworkPolicy::reviewable_origin(&site).as_deref() != Ok(origin)
            || options.temporary_cookies != cookie_consent.is_some()
            || cookie_consent.as_ref().is_some_and(|grant| !grant())
            || !options.valid()
        {
            return Err(DENIED.into());
        }
        Ok(Self(Arc::new(Session {
            extractor,
            source: source.into(),
            digest: digest.into(),
            handle: handle.into(),
            origin: origin.into(),
            options,
            received: AtomicBool::new(false),
            consent: cookie_consent,
            cookies: Mutex::new(CookieJar::new()),
            exchange: None,
        })))
    }

    /// Consume a fresh session. A public service exchange has only the
    /// selected origin's existing write grant, never the reader's account.
    pub fn with_exchange(
        mut self,
        paths: PlaybackExchange,
        approved: Consent,
    ) -> Result<Self, String> {
        let state = Arc::get_mut(&mut self.0).ok_or(DENIED)?;
        if state.extractor
            || state.received.load(Ordering::Acquire)
            || state.options.temporary_cookies
            || state.exchange.is_some()
            || !paths.valid()
            || !approved()
        {
            return Err(DENIED.into());
        }
        state.exchange = Some((Exchange::new(paths), approved));
        Ok(self)
    }

    pub(in crate::runtime) fn has_exchange(&self) -> bool {
        self.exchange().is_some()
    }

    pub(super) fn exchange(&self) -> Option<&Exchange> {
        self.0.exchange.as_ref().map(|(value, _)| value)
    }

    /// Recheck the exact selection before restoring cached transport state.
    pub fn authorizes(&self, source: &str, digest: &str, handle: &str, origin: &str) -> bool {
        !self.0.extractor && self.matches(source, digest, handle, origin)
    }

    pub fn authorizes_extractor(
        &self,
        source: &str,
        digest: &str,
        handle: &str,
        origin: &str,
    ) -> bool {
        self.0.extractor && self.matches(source, digest, handle, origin)
    }

    pub fn same_session(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }

    fn matches(&self, source: &str, digest: &str, handle: &str, origin: &str) -> bool {
        let s = &self.0;
        s.source == source
            && s.digest == digest
            && s.handle == handle
            && s.origin == origin
            && self.active()
    }

    pub fn active(&self) -> bool {
        self.0.consent.as_ref().is_none_or(|grant| grant())
            && self.0.exchange.as_ref().is_none_or(|(_, grant)| grant())
    }

    pub(in crate::runtime) fn temporary_cookies(&self) -> bool {
        self.0.options.temporary_cookies
    }

    fn same_site(&self, url: &Url) -> bool {
        url.username().is_empty()
            && url.password().is_none()
            && url.fragment().is_none()
            && url.origin().ascii_serialization() == self.0.origin
    }

    pub(super) fn lookup_headers(
        &self,
        url: &Url,
        defaults: &[(String, String)],
    ) -> Result<Vec<(String, String)>, String> {
        if !self.same_site(url) {
            #[cfg(test)]
            return Err(DENIED.into());
            #[cfg(not(test))]
            return Ok(defaults.to_vec());
        }
        let mut headers = defaults.to_vec();
        if let Some(value) = match self.0.options.accept {
            LookupFormat::Default => None,
            LookupFormat::Json => Some("application/json"),
            LookupFormat::Html => Some("text/html,application/xhtml+xml"),
        } {
            headers.retain(|(name, _)| !name.eq_ignore_ascii_case("accept"));
            headers.push(("Accept".into(), value.into()));
        }
        if self.0.options.language.is_some() {
            headers.retain(|(name, _)| !name.eq_ignore_ascii_case("accept-language"));
        }
        headers.extend(self.media_headers(url)?);
        Ok(headers)
    }

    /// Only same-origin, individually approved requests receive context.
    /// Recompute it on each GET so withdrawal and cookie expiry take effect.
    pub fn media_headers(&self, url: &Url) -> Result<Vec<(String, String)>, String> {
        let mut headers = Vec::new();
        if !self.active() {
            return Err("source.expired".into());
        }
        if !self.same_site(url) {
            return Ok(headers);
        }
        let session = &self.0;
        if let Some(lang) = &session.options.language {
            headers.push(("Accept-Language".into(), lang.clone()));
        }
        if session.options.same_origin_referrer && session.received.load(Ordering::Acquire) {
            headers.push(("Referer".into(), format!("{}/", session.origin)));
        }
        if self.temporary_cookies()
            && let Some(value) = session
                .cookies
                .lock()
                .map_err(|_| DENIED)?
                .cookie_header(url)
        {
            if value.len() > 8192 {
                return Err("source.limit".into());
            }
            headers.push(("Cookie".into(), value));
        }
        Ok(headers)
    }

    /// Consume only successful replies from this resolver. A parent-domain
    /// cookie cannot authorize another origin or alter an account's saved jar.
    pub fn received<'a>(
        &self,
        url: &Url,
        cookies: impl IntoIterator<Item = &'a str>,
    ) -> Result<(), String> {
        if !self.active() {
            return Err("source.expired".into());
        }
        if !self.same_site(url) {
            return Ok(());
        }
        if self.temporary_cookies() {
            let mut jar = self.0.cookies.lock().map_err(|_| DENIED)?;
            for raw in cookies.into_iter().take(16) {
                if raw.len() > 4096 || !raw.is_ascii() || raw.bytes().any(|b| b.is_ascii_control())
                {
                    continue;
                }
                let mut fields = raw.split(';');
                let Some((key, _)) = fields.next().and_then(|item| item.split_once('=')) else {
                    continue;
                };
                if key.is_empty()
                    || !key
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"-_.$".contains(&b))
                    || fields.any(|field| {
                        field.split_once('=').is_some_and(|(name, value)| {
                            name.trim().eq_ignore_ascii_case("domain")
                                && !value
                                    .trim()
                                    .trim_start_matches('.')
                                    .eq_ignore_ascii_case(url.host_str().unwrap_or_default())
                        })
                    })
                {
                    continue;
                }
                jar.store_set_cookie(raw, url);
            }
        }
        self.0.received.store(true, Ordering::Release);
        Ok(())
    }
}

impl crate::http::Access for PlaybackSession {
    fn allow_write(&self, id: &str, digest: &str, origin: &str, method: &str) -> bool {
        method == "POST"
            && self.has_exchange()
            && self.authorizes(id, digest, &self.0.handle, origin)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicBool, Ordering};

    const SITE: &str = "https://resolver.example.org";
    const KEY: &str = "links.v1.builtin.example.movie.test";

    #[test]
    fn extractor_context_belongs_to_one_installed_service_and_one_opaque_key() {
        let active = Arc::new(AtomicBool::new(true));
        let new_session = || {
            let allowed = Arc::clone(&active);
            PlaybackSession::extractor(
                "example",
                "fixture",
                "episode-7",
                SITE,
                Some(Arc::new(move || allowed.load(Ordering::Acquire))),
            )
            .expect("explicit service consent")
        };
        let first = new_session();
        let other = new_session();
        let site = Url::parse(&format!("{SITE}/lookup")).expect("service");
        let media = Url::parse(&format!("{SITE}/video/segment")).expect("media");
        let foreign = Url::parse("https://other.example.org/file").expect("foreign");
        assert!(first.authorizes_extractor("example", "fixture", "episode-7", SITE));
        assert!(!first.authorizes_extractor("example", "fixture", "episode-8", SITE));
        assert!(!first.authorizes_extractor("another", "fixture", "episode-7", SITE));
        assert!(!first.authorizes("example", "fixture", "episode-7", SITE));
        assert!(first.same_session(&first.clone()));
        assert!(!first.same_session(&other));
        assert!(
            first
                .lookup_headers(&site, &[])
                .expect("initial request")
                .is_empty()
        );
        first
            .received(&site, ["lease=fixture; Secure; Path=/video"])
            .expect("accept checked headers");
        let headers = first.media_headers(&media).expect("media request");
        assert!(headers.contains(&("Referer".into(), format!("{SITE}/"))));
        assert!(headers.contains(&("Cookie".into(), "lease=fixture".into())));
        assert!(
            other
                .media_headers(&media)
                .expect("separate session")
                .is_empty()
        );
        assert!(
            first
                .media_headers(&foreign)
                .expect("unrelated origin")
                .is_empty()
        );
        assert!(first.lookup_headers(&foreign, &[]).is_err());
        active.store(false, Ordering::Release);
        assert!(!first.authorizes_extractor("example", "fixture", "episode-7", SITE));
        assert!(first.media_headers(&media).is_err());
    }

    #[test]
    fn header_policy_is_tied_to_the_actual_selection_and_active_grant() {
        let policy = PlaybackContext {
            language: Some("de".into()),
            accept: LookupFormat::Json,
            same_origin_referrer: true,
            temporary_cookies: true,
        };
        let enabled = Arc::new(AtomicBool::new(true));
        let active = Arc::clone(&enabled);
        assert!(PlaybackSession::new("example", "sha", KEY, SITE, policy.clone(), None).is_err());
        let session = PlaybackSession::new(
            "example",
            "sha",
            KEY,
            SITE,
            policy,
            Some(Arc::new(move || active.load(Ordering::Acquire))),
        )
        .expect("approved context");
        let first = Url::parse(&format!("{SITE}/stream?id=1")).expect("lookup");
        let next = Url::parse(&format!("{SITE}/hls/stream")).expect("second step");
        let other = Url::parse("https://media.example.org/stream").expect("third party");
        assert!(session.authorizes("example", "sha", KEY, SITE));
        assert!(!session.authorizes("other", "sha", KEY, SITE));
        assert!(!session.authorizes("example", "previous", KEY, SITE));
        assert!(!session.authorizes(
            "example",
            "sha",
            "links.v1.builtin.example.movie.other",
            SITE
        ));
        assert!(!session.authorizes("example", "sha", KEY, "https://media.example.org"));
        let headers = session.lookup_headers(&first, &[]).expect("lookup");
        assert_eq!(
            headers,
            [
                ("Accept".into(), "application/json".into()),
                ("Accept-Language".into(), "de".into())
            ]
        );
        assert!(session.lookup_headers(&other, &[]).is_err());
        session
            .received(
                &first,
                [
                    "lease=x; Secure; Path=/hls",
                    "ignored=y; Domain=example.org",
                    "invalid=value\r\nBad: header",
                ],
            )
            .expect("response");
        let media = session.media_headers(&next).expect("same origin");
        assert!(media.contains(&("Cookie".into(), "lease=x".into())));
        assert!(media.contains(&("Referer".into(), format!("{SITE}/"))));
        assert!(media.contains(&("Accept-Language".into(), "de".into())));
        assert!(!media.iter().any(|(name, _)| name == "Accept"));
        assert!(
            session
                .media_headers(&other)
                .expect("public origin")
                .is_empty()
        );
        assert!(
            !session
                .lookup_headers(&first, &[])
                .expect("second lookup")
                .iter()
                .any(|(name, _)| name == "Cookie")
        );
        enabled.store(false, Ordering::Release);
        assert!(session.media_headers(&next).is_err());
        assert!(session.received(&first, ["lease=y"]).is_err());
    }

    #[test]
    fn sessions_are_private_and_legacy_lookups_keep_their_headers() {
        let session = PlaybackSession::new("s", "d", KEY, SITE, PlaybackContext::default(), None)
            .expect("anonymous");
        let url = Url::parse(SITE).expect("origin");
        session.received(&url, ["sid=ignored"]).expect("anonymous");
        let headers = vec![("Accept".into(), "text/plain".into())];
        assert_eq!(
            session
                .lookup_headers(&url, &headers)
                .expect("same headers"),
            headers
        );
        assert!(session.media_headers(&url).expect("no context").is_empty());
        for origin in [
            "http://resolver.example.org",
            "https://resolver.example.org/unreviewed",
            "https://localhost",
            "https://127.0.0.1",
        ] {
            assert!(
                PlaybackSession::new("s", "d", KEY, origin, PlaybackContext::default(), None)
                    .is_err()
            );
        }
    }
}
