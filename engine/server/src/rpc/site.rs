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
    match solver.visit(SiteRequest {
        origin,
        url: request.url.clone(),
        labels,
        sign_in: true,
        cancelled: cancelled.clone(),
    })? {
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
    let labels: SiteLabels = typed(params, "labels")?;
    if !labels.valid() {
        return Err(DENIED.into());
    }
    let selection: WasmSourceSelection = typed(params, "selection")?;
    let origin = approved_root(&selection, &string(params, "origin")?)?;
    let recover = bool_of(params, "recoverSession")?;
    let dir = state.sources_dir();
    let destination = || {
        let Some(book) = params.get("book") else {
            return selection.source_site_visit(&dir, &origin, false);
        };
        let book = book.as_object().ok_or(DENIED)?;
        if recover || book.len() != 3 {
            return Err(DENIED.into());
        }
        let url = selection.source_book_site_visit(
            &state.db_path(),
            &dir,
            super::u32_of(book, "bookId")?,
            super::u32_of(book, "revision")?,
            &string(book, "bookUrl")?,
        )?;
        let parsed = validate_public_https_url(&url).map_err(|_| DENIED)?;
        if NetworkPolicy::canonical_origin(&parsed).map_err(|_| DENIED)? != origin {
            return Err(DENIED.into());
        }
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
    let outcome = solver.visit(SiteRequest {
        origin: origin.clone(),
        url: url.clone(),
        labels,
        sign_in: receipt.is_some(),
        cancelled: lease.cancelled.clone(),
    })?;
    if cancelled() {
        return Ok(closed());
    }
    match (outcome, receipt) {
        (SiteOutcome::Closed, _) => Ok(closed()),
        (SiteOutcome::Continued, None) => {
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
