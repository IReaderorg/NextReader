//! Local desktop companion to a user gesture in the web presentation.
//! The client receives only the outcome. There is no general browser RPC.
use super::{
    PageOwner, ServerState, api, bool_of, lock, sources, store_verified_page, string, typed,
};
use crate::challenge::{ChallengeRequest, SiteLabels, SiteOutcome, SiteRequest, SolvedChallenge};
use omnira_engine::data::wasm_sources::WasmSourceSelection;
use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
use serde_json::{Map, Value};
use std::net::SocketAddr;
use std::sync::atomic::Ordering;

const DENIED: &str = "source.permission";

fn approved_root(selection: &WasmSourceSelection, raw: &str) -> Result<String, String> {
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED)?;
    if raw != origin || !selection.expected_origins.contains(&origin) {
        return Err(DENIED.into());
    }
    Ok(origin)
}

/// Both a foreground read and an explicitly resumed job need the isolated
/// Fetch window. A document receipt never authorizes a cookie transfer.
pub(super) fn fetch_document(
    solver: &dyn super::ChallengeSolver,
    cancelled: &std::sync::Arc<std::sync::atomic::AtomicBool>,
    request: &ChallengeRequest,
    labels: Option<SiteLabels>,
) -> Result<Option<SolvedChallenge>, String> {
    super::check_visit(cancelled)?;
    let result = solver.solve_scoped_labeled(request.clone(), cancelled.clone(), labels);
    super::check_visit(cancelled)?;
    let Some(mut page) = result? else {
        return Ok(None);
    };
    page.cookies.clear();
    if page.html.trim().is_empty() {
        return Err("source.verification".into());
    }
    Ok(Some(page))
}

/// Only host-issued login/verification receipts take this route. Never
/// capture a login form or return its document to a source.
pub(super) fn complete_session(
    solver: &dyn super::ChallengeSolver,
    cancelled: &std::sync::Arc<std::sync::atomic::AtomicBool>,
    request: &ChallengeRequest,
    mut labels: SiteLabels,
    api_origin: Option<&str>,
) -> Result<SolvedChallenge, String> {
    let site = validate_public_https_url(&request.url).map_err(|_| DENIED)?;
    let origin = NetworkPolicy::canonical_origin(&site).map_err(|_| DENIED)?;
    if !labels.valid() {
        return Err(DENIED.into());
    }
    if let Some(api) = api_origin {
        let target = validate_public_https_url(api).map_err(|_| DENIED)?;
        if target.origin().ascii_serialization() != api {
            return Err(DENIED.into());
        }
        if api != origin {
            labels.consent.push('\n');
            labels.consent.push_str(api);
        }
    }
    super::check_visit(cancelled)?;
    let outcome = solver.visit(SiteRequest {
        origin,
        url: request.url.clone(),
        labels,
        sign_in: true,
        capture: None,
        cancelled: cancelled.clone(),
    });
    super::check_visit(cancelled)?;
    match outcome? {
        SiteOutcome::Closed => Err("source.cancelled".into()),
        SiteOutcome::SignedIn { final_url, cookies } if !cookies.is_empty() => {
            Ok(SolvedChallenge {
                final_url,
                cookies,
                html: String::new(),
            })
        }
        _ => Err("source.verification".into()),
    }
}

pub(super) fn is_local(state: &ServerState) -> bool {
    state.lan_tls.is_none()
        && state
            .config
            .bind
            .parse::<SocketAddr>()
            .is_ok_and(|a| a.ip().is_loopback())
}

// A window can close, expire or lose its grants while it is open. Only a
// successful, current capture transfers the one-use session to the review UI.
struct PendingPage<'a> {
    state: &'a ServerState,
    ticket: Option<omnira_engine::data::wasm_sources::WasmBookPageSnapshot>,
    chapter: Option<String>,
}
impl Drop for PendingPage<'_> {
    fn drop(&mut self) {
        if let Some(receipt) = self.chapter.take() {
            let _ = api::wasm_chapter_page_finish_capture(
                self.state.db_path(),
                self.state.sources_dir(),
                receipt,
                String::new(),
                None,
            );
        }
        if let Some(ticket) = self.ticket.take() {
            let _ = api::wasm_book_page_close(
                self.state.db_path(),
                self.state.sources_dir(),
                ticket.session_id,
            );
        }
    }
}

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    if !is_local(state) {
        return Err(DENIED.into());
    }
    let key = string(params, "visit")?;
    if key.len() != 32 || !key.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(DENIED.into());
    }
    if method == "wasm_close_source_site" {
        state.site_visits.revoke(Some(&key));
        return Ok(Value::Null);
    }
    let solver = state
        .challenge_solver
        .as_deref()
        .ok_or("source.unsupported")?;
    let lease = state.site_visits.begin(key)?;
    let mut labels: SiteLabels = typed(params, "labels")?;
    if !labels.valid() {
        return Err(DENIED.into());
    }
    let selection: WasmSourceSelection = typed(params, "selection")?;
    let origin = approved_root(&selection, &string(params, "origin")?)?;
    let recover = bool_of(params, "recoverSession")?;
    let dir = state.sources_dir();
    let page = super::opt_string(params, "page")?;
    let saved = params
        .get("book")
        .map(|v| v.as_object().ok_or(DENIED))
        .transpose()?;
    let chapter = params
        .get("chapterIndex")
        .map(|_| super::u32_of(params, "chapterIndex"))
        .transpose()?;
    let fetch = super::opt_string(params, "fetchLabel")?;
    let chapter_fetch = super::opt_string(params, "chapterFetchLabel")?;
    if (recover && (saved.is_some() || page.is_some()))
        || (chapter.is_some() && (saved.is_none() || page.is_none()))
        || (saved.is_some() && page.is_some() && chapter.is_none())
        || (fetch.is_some() && (saved.is_none() || chapter.is_some()))
        || (chapter_fetch.is_some() && chapter.is_none())
        || saved.is_some_and(|book| book.len() != 3)
    {
        return Err(DENIED.into());
    }
    let destination = || -> Result<String, String> {
        let saved_page = saved.map(|book| string(book, "bookUrl")).transpose()?;
        let Some(url) = page.clone().or(saved_page) else {
            return selection.source_site_visit(&dir, &origin, false);
        };
        let parsed = validate_public_https_url(&url).map_err(|_| DENIED)?;
        if NetworkPolicy::canonical_origin(&parsed).map_err(|_| DENIED)? != origin {
            return Err(DENIED.into());
        }
        api::wasm_source_public_site(
            state.db_path(),
            dir.clone(),
            selection.clone(),
            url.clone(),
            saved.map(|b| super::u32_of(b, "bookId")).transpose()?,
            saved.map(|b| super::u32_of(b, "revision")).transpose()?,
            chapter,
        )?;
        Ok(url)
    };
    let closed = || Value::String("closed".into());
    let cancelled = || lease.cancelled.load(Ordering::Acquire);
    let (installed, url, receipt) = {
        let _guard = lock(&state.source_lock);
        if cancelled() {
            return Ok(closed());
        }
        let row = sources::active(&dir, &selection.source_id)?;
        // Mature visibility is a client preference. This local server has no
        // trusted way to grant it for a separate native window.
        let url = destination()?;
        let receipt = if recover {
            let permitted = api::wasm_source_access(dir.clone(), selection.clone())?
                .into_iter()
                .any(|r| r.origin == origin && r.can_use_cookies && r.cookies);
            if !permitted {
                return Err(DENIED.into());
            }
            let receipt = api::wasm_source_begin_webview(
                dir.clone(),
                selection.source_id.clone(),
                url.clone(),
            )?;
            // A legacy receipt never authorizes a session handoff here.
            receipt.starts_with("session1.").then_some(receipt)
        } else {
            None
        };
        (row, url, receipt)
    };
    if cancelled() {
        return Ok(closed());
    }
    let mut capture = PendingPage {
        state,
        ticket: None,
        chapter: None,
    };
    if let (Some(fetch), Some(book)) = (fetch.or(chapter_fetch), saved) {
        if let Some(index) = chapter {
            capture.chapter = api::wasm_chapter_page_begin_capture(
                state.db_path(),
                dir.clone(),
                selection.clone(),
                super::u32_of(book, "bookId")?,
                super::u32_of(book, "revision")?,
                index,
                url.clone(),
            )?;
        } else {
            capture.ticket = api::wasm_book_page_begin_capture(
                state.db_path(),
                dir.clone(),
                selection.clone(),
                super::u32_of(book, "bookId")?,
                super::u32_of(book, "revision")?,
                url.clone(),
            )?;
        }
        if capture.ticket.is_some() || capture.chapter.is_some() {
            labels.confirm = fetch;
            if !labels.valid() {
                return Err(DENIED.into());
            }
        }
    }
    if cancelled() {
        return Ok(closed());
    }
    let outcome = solver.visit(SiteRequest {
        origin: origin.clone(),
        url: url.clone(),
        labels,
        sign_in: receipt.is_some(),
        capture: (capture.ticket.is_some() || capture.chapter.is_some()).then(|| {
            ChallengeRequest {
                url: url.clone(),
                wait_selector: None,
                timeout_ms: None,
            }
        }),
        cancelled: lease.cancelled.clone(),
    });
    if cancelled() {
        return Ok(closed());
    }
    match (outcome?, receipt) {
        (SiteOutcome::Closed, _) => Ok(closed()),
        (result @ (SiteOutcome::Continued | SiteOutcome::Captured { .. }), None) => {
            let _guard = lock(&state.source_lock);
            if cancelled() {
                return Ok(closed());
            }
            if sources::active(&dir, &selection.source_id)? != installed {
                return Err("source.conflict".into());
            }
            if destination()? != url {
                return Err("source.conflict".into());
            }
            if cancelled() {
                return Ok(closed());
            }
            if let SiteOutcome::Captured { final_url, html } = result {
                if let Some(token) = capture.chapter.take() {
                    // Guest execution runs without the server lock. The receipt
                    // revalidates the linked target and grants before and after.
                    drop(_guard);
                    let text = api::wasm_chapter_page_finish_capture(
                        state.db_path(),
                        dir.clone(),
                        token,
                        final_url,
                        Some(html),
                    )?
                    .ok_or(DENIED)?;
                    if cancelled() {
                        return Ok(closed());
                    }
                    return Ok(serde_json::json!({"chapterText":text}));
                }
                let ticket = capture.ticket.as_ref().ok_or(DENIED)?;
                let snapshot = api::wasm_book_page_finish_capture(
                    state.db_path(),
                    dir.clone(),
                    ticket.session_id.clone(),
                    ticket.page_id.clone(),
                    final_url,
                    html,
                )?;
                let value = super::encode(snapshot)?;
                if cancelled() {
                    return Ok(closed());
                }
                capture.ticket = None;
                return Ok(value);
            }
            Ok(Value::String("continued".into()))
        }
        (SiteOutcome::SignedIn { final_url, cookies }, Some(receipt)) if !cookies.is_empty() => {
            let result = store_verified_page(
                state,
                &installed,
                &ChallengeRequest {
                    url,
                    wait_selector: None,
                    timeout_ms: None,
                },
                SolvedChallenge {
                    final_url,
                    cookies,
                    html: String::new(),
                },
                receipt,
                PageOwner::Visit(&lease.cancelled),
            );
            if cancelled() {
                return Ok(closed());
            }
            result?;
            Ok(Value::String("signedIn".into()))
        }
        _ => Err(DENIED.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_reviewed_origin_can_open_a_public_visit() {
        let selected = WasmSourceSelection {
            source_id: "example".into(),
            expected_sha256: "a".repeat(64),
            expected_origins: vec!["https://example.org".into()],
            expected_cover_origins: vec!["https://img.example.org".into()],
        };
        assert_eq!(
            approved_root(&selected, "https://example.org").expect("approved public root"),
            "https://example.org"
        );
        for value in [
            "http://example.org",
            "https://img.example.org",
            "https://example.org/book?x=private",
            "https://example.org@other.test",
            "https://example.org.other.test",
        ] {
            assert!(approved_root(&selected, value).is_err());
        }
    }
}
