//! Browser verification crosses a user interaction. Keep only a random
//! receipt, opaque revisions, issue time and a weak session link while open.
use super::access::browser::{Ticket, VerificationTicket, session_digest};
use super::{WasmCookie, cover_preview, source_guard, source_write_guard};
use omnira_source_host::{
    cache::is_cacheable_response,
    policy::NetworkPolicy,
    repository::SourceInstaller,
    webview::{WebViewResult, checked_legacy_result},
};
use omnira_source_sdk::protocol::HostHttpResponse;
use std::collections::{BTreeMap, VecDeque};
use std::sync::{Mutex, MutexGuard};
use std::time::{Duration, Instant};
use zeroize::Zeroize;

pub(crate) mod chapter;
#[cfg(test)]
mod receipt_tests;
mod session;

// Desktop waits up to 300 seconds plus ten seconds for delivery. Native
// defaults to 180 seconds. A late submission always needs a new handoff.
const TTL: Duration = Duration::from_secs(6 * 60);
const CAPACITY: usize = 64;
const CONFLICT: &str = "source.conflict";

enum BrowserSession {
    Chapter(Box<chapter::Target>),
    Account(Ticket),
    Verification {
        origin: String,
        ticket: VerificationTicket,
    },
}

struct Pending {
    revision: String,
    session: Option<BrowserSession>,
    issued: Instant,
}

impl Pending {
    fn valid(&self, now: Instant) -> bool {
        now.saturating_duration_since(self.issued) < TTL
    }

    fn matches(&self, current: &str, now: Instant) -> bool {
        self.valid(now) && current == self.revision
    }
}

#[derive(Default)]
struct Receipts(VecDeque<(String, Pending)>);

impl Receipts {
    fn issue(
        &mut self,
        revision: String,
        session: Option<BrowserSession>,
        scope: Option<&str>,
        now: Instant,
    ) -> Result<String, String> {
        self.0.retain(|(_, pending)| pending.valid(now));
        let mut bytes = [0; 16];
        getrandom::fill(&mut bytes).map_err(|_| "catalog.verification")?;
        // A host-issued prefix selects the isolated, manual consent screen.
        // Keep all 128 random bits. Registry membership alone grants delivery.
        let token = u128::from_be_bytes(bytes);
        let key = match (&session, scope) {
            (Some(BrowserSession::Chapter(_)), _) => format!("chapter1.{token:032x}"),
            (Some(BrowserSession::Account(_)), _) => format!("session1.{token:032x}"),
            (Some(BrowserSession::Verification { origin, .. }), Some(id)) => {
                format!("verify1.{id}.{token:032x}|{origin}")
            }
            (Some(BrowserSession::Verification { .. }), None) => return Err(CONFLICT.into()),
            (None, Some(id)) => format!("read1.{id}.{token:032x}"),
            (None, None) => format!("{token:032x}"),
        };
        if self.0.iter().any(|(token, _)| token == &key) {
            return Err(CONFLICT.into());
        }
        // A cancelled or closed browser need not call back. If all slots
        // are occupied, retire the oldest handle instead of growing the list.
        if self.0.len() >= CAPACITY {
            self.0.pop_front();
        }
        self.0.push_back((
            key.clone(),
            Pending {
                revision,
                session,
                issued: now,
            },
        ));
        Ok(key)
    }

    fn take(&mut self, receipt: &str, now: Instant) -> Result<Pending, String> {
        self.0.retain(|(_, pending)| pending.valid(now));
        let index = self
            .0
            .iter()
            .position(|(key, _)| key == receipt)
            .ok_or(CONFLICT)?;
        self.0
            .remove(index)
            .map(|(_, pending)| pending)
            .ok_or_else(|| CONFLICT.to_owned())
    }
}

fn registry() -> Result<MutexGuard<'static, Receipts>, String> {
    static RECEIPTS: Mutex<Receipts> = Mutex::new(Receipts(VecDeque::new()));
    RECEIPTS.lock().map_err(|_| CONFLICT.to_owned())
}

/// The unbound compatibility operation is only for legacy browser state.
pub(super) fn require_legacy_merge(
    installer: &SourceInstaller,
    source_id: &str,
) -> Result<(), String> {
    if session_digest(installer, source_id)?.is_some() {
        return Err("source.permission".into());
    }
    Ok(())
}

impl super::WasmSourceSelection {
    /// Re-resolve the saved target from the active profile, including on return.
    /// A URL supplied by a client is never a substitute for the saved link.
    pub fn source_book_site_visit(
        &self,
        db: &str,
        dir: &str,
        book_id: u32,
        revision: u32,
        book_url: &str,
    ) -> Result<String, String> {
        let (saved, _) = crate::data::migration::page::snapshot(db, book_id)?;
        if saved.revision != revision
            || saved.source_id != self.source_id
            || saved.book_url != book_url
        {
            return Err(CONFLICT.into());
        }
        self.source_public_page_visit(dir, &saved.book_url)
    }

    pub(crate) fn source_public_page_visit(&self, dir: &str, raw: &str) -> Result<String, String> {
        let url = omnira_source_host::policy::validate_public_https_url(raw)
            .map_err(|_| "source.permission")?;
        // Projected guest keys are local identifiers. They can address a
        // chapter inside the reader, but must never be sent to a website.
        let page = raw.split_once('?').map_or(raw, |(base, _)| base);
        if omnira_source_host::runtime::illustrated_path(page, &url.origin().ascii_serialization())
            .is_some()
        {
            return Err("source.unsupported".into());
        }
        if url.path() == "/"
            || url.fragment().is_some()
            || url.as_str() != raw
            || url.query().is_some_and(|query| {
                !query
                    .strip_prefix("lang=")
                    .is_some_and(super::resolution::book::language)
            })
        {
            return Err("source.permission".into());
        }
        self.source_site_visit(dir, raw, false)
    }

    /// An explicit visit on the current server profile. The caller supplies
    /// the profile's mature-content decision, never a client assertion.
    /// No receipt, guest execution, cookies, HTML or capture callback.
    pub fn source_site_visit(
        &self,
        dir: &str,
        url: &str,
        allow_mature: bool,
    ) -> Result<String, String> {
        let request = session::request(url)?;
        let _guard = source_guard();
        let installer = SourceInstaller::new(dir);
        let row = super::selected_install(&installer, self)?;
        if row.id != self.source_id || !row.enabled || (row.nsfw && !allow_mature) {
            return Err("source.permission".into());
        }
        // This revision verifies the installed binary, digest and exact HTTP
        // grant without loading the legacy browser jar or issuing a ticket.
        installer.session_webview_revision(&row.id, &request.url, &row.sha256)?;
        Ok(request.url)
    }
}

pub fn source_begin_webview(dir: &str, source_id: &str, url: &str) -> Result<String, String> {
    begin_webview(dir, source_id, url, None)
}

/// Server reads carry the marker returned by the actual interrupted command.
/// Do not fall back to a URL-only receipt when that command was replaced.
pub fn source_begin_webview_read(
    dir: &str,
    source_id: &str,
    marker: &str,
) -> Result<String, String> {
    let request = super::parse_webview_required(marker).ok_or(CONFLICT)?;
    let scope = super::webview_read_scope(marker).ok_or(CONFLICT)?;
    begin_webview(dir, source_id, &request.url, Some(&scope))
}

fn begin_webview(
    dir: &str,
    source_id: &str,
    url: &str,
    expected: Option<&str>,
) -> Result<String, String> {
    session::request(url)?;
    let _guard = source_guard();
    let installer = SourceInstaller::new(dir);
    let (revision, ticket, scope) = match session_digest(&installer, source_id)? {
        Some(digest) => {
            let revision = installer.session_webview_revision(source_id, url, &digest)?;
            let ticket = Ticket::begin(dir, source_id, digest, &session::origin(url)?)?;
            (revision, Some(BrowserSession::Account(ticket)), None)
        }
        None => {
            let (revision, scope) = installer.webview_binding(source_id, url)?;
            if expected.is_some() && expected != scope.as_deref() {
                return Err(CONFLICT.into());
            }
            let verification = if scope.is_some()
                && let Some(origin) = installer.verified_request_origin(source_id, url)?
            {
                let row = installer
                    .installed_source_bounded(source_id, 8 * 1024 * 1024)?
                    .filter(|row| row.enabled && row.abi == 1 && row.id == source_id)
                    .ok_or(CONFLICT)?;
                let ticket = VerificationTicket::begin(dir, source_id, &row.sha256, &origin)?;
                Some(BrowserSession::Verification { origin, ticket })
            } else {
                None
            };
            (revision, verification, scope)
        }
    };
    registry()?.issue(revision, ticket, scope.as_deref(), Instant::now())
}

/// A reviewed session receives only checked cookies in RAM. A legacy
/// verification may instead satisfy the source's webview_fetch import.
pub fn source_cache_webview_checked(
    dir: &str,
    source_id: &str,
    url: &str,
    final_url: &str,
    body: String,
    cookies: Vec<WasmCookie>,
    receipt: &str,
) -> Result<(), String> {
    source_cache_webview_if_current(
        dir,
        source_id,
        url,
        VerifiedSourcePage {
            final_url: final_url.to_owned(),
            body,
            cookies: cookies.into_iter().map(Into::into).collect(),
        },
        receipt,
        &|| true,
    )
}

/// A platform return is untrusted until the original receipt and page are checked.
pub struct VerifiedSourcePage {
    pub final_url: String,
    pub body: String,
    pub cookies: Vec<omnira_source_host::cookies::StoredCookie>,
}

/// The liveness callback runs under the source write guard. It must only
/// read cancellation state, never enter another engine operation.
pub fn source_cache_webview_if_current(
    dir: &str,
    source_id: &str,
    url: &str,
    page: VerifiedSourcePage,
    receipt: &str,
    active: &dyn Fn() -> bool,
) -> Result<(), String> {
    // Consume on the first attempt, even if a caller swaps the source or URL.
    let pending = registry()?.take(receipt, Instant::now())?;
    if matches!(&pending.session, Some(BrowserSession::Chapter(_))) {
        return Err("source.permission".into());
    }
    let _guard = source_write_guard();
    if !active() {
        return Err("source.cancelled".into());
    }
    let VerifiedSourcePage {
        final_url,
        mut body,
        mut cookies,
    } = page;
    if cookies.len() > 128 {
        body.zeroize();
        return Err("catalog.limit".into());
    }
    let installer = SourceInstaller::new(dir);
    if let Some(BrowserSession::Account(ticket)) = &pending.session {
        let bytes = body.len();
        body.zeroize();
        let current = installer
            .session_webview_revision(source_id, url, ticket.digest())
            .map_err(|_| CONFLICT)?;
        if !pending.matches(&current, Instant::now()) {
            return Err(CONFLICT.into());
        }
        if bytes > omnira_source_host::cache::MAX_CACHED_ENTRY_BYTES {
            return Err("catalog.limit".into());
        }
        let (origin, replacement) = session::capture(url, &final_url, cookies)?;
        return ticket.deliver(dir, source_id, &origin, replacement, || {
            active() && pending.valid(Instant::now())
        });
    }
    let verify = || {
        let current = installer
            .webview_revision(source_id, url)
            .map_err(|_| CONFLICT)?;
        if !active() {
            Err("source.cancelled".into())
        } else if pending.matches(&current, Instant::now()) {
            Ok(())
        } else {
            Err(CONFLICT.to_owned())
        }
    };
    verify()?;
    require_legacy_merge(&installer, source_id).map_err(|_| CONFLICT)?;
    if let Some(BrowserSession::Verification { origin, ticket }) = &pending.session {
        if !body.is_empty() {
            body.zeroize();
            return Err("source.permission".into());
        }
        let jar =
            omnira_source_host::webview::verification_cookies(url, &final_url, origin, cookies)?;
        // Retire the pending redirect. Neither the browser document nor
        // any credentials from this visit may enter the legacy disk cache.
        installer.reject_verified_page(source_id, url, verify)?;
        return ticket.deliver(jar, || active() && pending.valid(Instant::now()));
    }
    for cookie in &mut cookies {
        if cookie.path.is_empty() {
            cookie.path.push('/');
        }
    }
    let request = session::request(url)?;
    let row = installer
        .installed_source_bounded(source_id, 8 * 1024 * 1024)?
        .filter(|row| row.enabled && row.abi == 1 && row.id == source_id)
        .ok_or(CONFLICT)?;
    let policy = NetworkPolicy::strict(row.approved_origins).with_cover_origins(row.cover_origins);
    let mut headers = BTreeMap::new();
    headers.insert(
        "content-type".to_string(),
        "text/html; charset=utf-8".to_string(),
    );
    let response = HostHttpResponse {
        status: 200,
        final_url,
        headers,
        body,
    };
    // Preserve the installer's invalidation of an earlier successful page
    // for empty, oversized and still-challenged submissions. No cookie from
    // a rejected return may reach storage.
    if response.final_url == url && !is_cacheable_response(&response) {
        return installer.store_verified_page(source_id, url, &response, Vec::new(), verify);
    }
    let result = checked_legacy_result(
        &policy,
        &request,
        WebViewResult { response, cookies },
        omnira_source_host::cache::MAX_CACHED_ENTRY_BYTES,
    );
    let result = match result {
        Ok(result) => result,
        Err(error) => {
            installer.reject_verified_page(source_id, url, verify)?;
            return Err(session::catalog_error(error));
        }
    };
    let changed = !result.cookies.is_empty();
    installer.store_verified_page(source_id, url, &result.response, result.cookies, verify)?;
    if changed {
        cover_preview::invalidate(dir, source_id);
    }
    Ok(())
}

#[cfg(test)]
mod site_cases {
    use super::*;
    use crate::data::wasm_sources::{
        WasmSourceSelection, browser_tests::fixture, install_from_bytes,
    };

    #[test]
    fn visits_are_installation_bound_and_do_not_issue_or_capture() {
        let root = tempfile::tempdir().expect("profile");
        let dir = root.path().to_str().expect("path");
        let site = "https://fixture.example.test";
        let covers = "https://covers.example.test";
        let row = install_from_bytes(dir, &fixture(), vec![site.into()], vec![covers.into()])
            .expect("selection");
        let selected = WasmSourceSelection::from(&row);
        let url = format!("{site}/work");
        let installer = SourceInstaller::new(dir);
        assert_eq!(
            selected.source_site_visit(dir, &url, true).expect("site"),
            url
        );
        assert!(selected.source_site_visit(dir, covers, true).is_err());
        assert!(
            selected
                .source_site_visit(dir, &format!("{url}?access_token=example"), true)
                .is_err()
        );
        assert!(
            source_cache_webview_checked(dir, &row.id, &url, &url, "example".into(), vec![], &url)
                .is_err()
        );
        assert!(installer.load_http_cache(&row.id).is_empty());
        assert!(installer.load_cookies(&row.id).is_empty());
        install_from_bytes(dir, &fixture(), vec![site.into()], vec![]).expect("changed grants");
        assert!(selected.source_site_visit(dir, &url, true).is_err());
    }
}
