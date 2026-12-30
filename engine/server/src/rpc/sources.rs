//! Server-owned installation selection. Ordinary GUI and guarded CLI reads
//! share the same engine operations. Only the GUI may request a WebView.
use super::{
    ChallengeSolver, PageOwner, ServerState, api, bool_of, bytes, check_visit, encode, lock,
    opt_string, opt_u32, parse_challenge, retry_with_challenge, store_verified_page, string,
    string_list, typed, u32_of,
};
use omnira_engine::data::{
    source_comparison,
    wasm_sources::{self, WasmInstalledSource},
};
use omnira_source_host::{
    policy::NetworkPolicy,
    repository::{WASM_LIMIT, approve_manifest_origins},
    webview::WEBVIEW_REQUIRED_MARKER,
};
use serde::Deserialize;
use serde_json::{Map, Value};
use std::cell::{OnceCell, RefCell};
use std::sync::{Arc, atomic::AtomicBool};

const INVALID: &str = "source.invalid";
const CONFLICT: &str = "source.conflict";
const PERMISSION: &str = "source.permission";
const MISSING: &str = "source.not_found";

/// Caller holds source_lock. Preserve the whole row across verification, even
/// when a newly installed module has the same digest and different grants.
pub(super) fn active(dir: &str, id: &str) -> Result<WasmInstalledSource, String> {
    api::wasm_list_sources(dir.into())?
        .into_iter()
        .find(|row| row.id == id && row.enabled)
        .ok_or_else(|| "source.disabled".into())
}

pub(super) struct Review {
    selected: OnceCell<WasmInstalledSource>,
    pub(super) receipt: RefCell<Option<String>>,
    pub(super) labels: Option<crate::challenge::SiteLabels>,
    cancelled: Arc<AtomicBool>,
}

pub(super) fn interactive_read(method: &str, params: &Map<String, Value>) -> bool {
    match method {
        // Only a consented, cancellable foreground query may open a window.
        // Schema reads and cancellation never enter the solver.
        "wasm_discovery_query" => {
            params.contains_key("sourceVisit")
                && params.contains_key("visitSelection")
                && params.get("consent").and_then(Value::as_bool) == Some(true)
        }
        "wasm_source_listings"
        | "wasm_source_filtered_books"
        | "wasm_source_book_list"
        | "wasm_source_search"
        | "wasm_source_book_details"
        | "wasm_source_catalog"
        | "wasm_source_chapters"
        | "wasm_source_chapter_content" => true,
        _ => false,
    }
}

pub(super) fn dispatch(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
    solver: Option<&dyn ChallengeSolver>,
) -> Result<Value, String> {
    let Some(solver) = solver else {
        return invoke(state, method, params, None);
    };
    let lease = params
        .get("sourceVisit")
        .map(|key| state.site_visits.reading(key.as_str().ok_or(INVALID)?))
        .transpose()?;
    let labels = params
        .get("visitLabels")
        .map(|_| typed::<crate::challenge::SiteLabels>(params, "visitLabels"))
        .transpose()?;
    if labels.as_ref().is_some_and(|labels| !labels.valid()) {
        return Err(INVALID.into());
    }
    let review = Review {
        selected: OnceCell::new(),
        receipt: RefCell::new(None),
        labels,
        cancelled: lease
            .as_ref()
            .map(|entry| entry.cancelled.clone())
            .unwrap_or_default(),
    };
    retry_with_challenge(
        solver,
        &review.cancelled,
        Some(&review),
        || invoke(state, method, params, Some(&review)),
        |request, solved| {
            store_verified_page(
                state,
                review.selected.get().ok_or(CONFLICT)?,
                request,
                solved,
                review.receipt.take().ok_or(CONFLICT)?,
                PageOwner::Visit(&review.cancelled),
            )
        },
    )
}

fn invoke(
    state: &ServerState,
    method: &str,
    params: &Map<String, Value>,
    review: Option<&Review>,
) -> Result<Value, String> {
    let dir = state.sources_dir();
    let guard = lock(&state.source_lock);
    let checked = if let Some(review) = review {
        // A close can arrive while another source operation holds the lock.
        check_visit(&review.cancelled)?;
        let selected = if matches!(
            method,
            "wasm_source_filtered_books" | "wasm_discovery_query"
        ) {
            params
                .get("selection")
                .and_then(Value::as_object)
                .ok_or(INVALID)?
        } else {
            params
        };
        let row = active(&dir, &string(selected, "sourceId")?)?;
        if let Some(guard) = params.get("visitSelection") {
            let expected = Expected::deserialize(guard).map_err(|_| INVALID)?;
            if row.id != expected.id
                || row.sha256 != expected.sha256
                || row.approved_origins != expected.expected_origins
                || row.cover_origins != expected.expected_cover_origins
            {
                return Err(CONFLICT.into());
            }
        }
        if review
            .selected
            .get()
            .is_some_and(|expected| expected != &row)
        {
            return Err(CONFLICT.into());
        }
        Some(review.selected.get_or_init(|| row))
    } else {
        None
    };
    if matches!(
        method,
        "wasm_source_catalog" | "wasm_source_filtered_books" | "wasm_discovery_query"
    ) {
        // Several guest calls can run here. The engine guards each snapshot,
        // revalidation and final publication without a server mutex over I/O.
        drop(guard);
    }
    if let Some(review) = review {
        check_visit(&review.cancelled)?;
    }
    let result = query(dir, method, params, checked);
    if let (Some(row), Some(review), Err(error)) = (checked, review, &result)
        && let Some(request) = parse_challenge(error)
    {
        check_visit(&review.cancelled)?;
        // Only a challenge within the same grants may reach the solver.
        NetworkPolicy::strict(row.approved_origins.clone())
            .validate_cached_response(&request.url, "")
            .map_err(|_| PERMISSION)?;
        let receipt =
            wasm_sources::source_begin_webview_read(&state.sources_dir(), &row.id, error)?;
        review.receipt.replace(Some(receipt));
    }
    result
}

fn query(
    dir: String,
    method: &str,
    params: &Map<String, Value>,
    checked: Option<&WasmInstalledSource>,
) -> Result<Value, String> {
    let id = || string(params, "sourceId");
    match method {
        "wasm_discovery_query" => encode(api::wasm_discovery_query(
            dir,
            typed(params, "selection")?,
            typed(params, "request")?,
            string(params, "operationId")?,
            bool_of(params, "consent")?,
        )?),
        "wasm_source_catalog" => {
            let digest = string(params, "expectedSha256")?;
            let key = string(params, "bookKey")?;
            if let Some(row) = checked {
                if row.sha256 != digest {
                    return Err("catalog.stale".into());
                }
                return encode(wasm_sources::source_catalog_reviewed(&dir, row, &key)?);
            }
            encode(api::wasm_source_catalog(dir, id()?, digest, key)?)
        }
        "wasm_source_listings" => encode(api::wasm_source_listings(dir, id()?)?),
        "wasm_source_filter_fields" => encode(api::wasm_source_filter_fields(
            dir,
            typed(params, "selection").map_err(|_| INVALID)?,
        )?),
        "wasm_source_filters" => encode(api::wasm_source_filters(
            dir,
            typed(params, "selection").map_err(|_| INVALID)?,
        )?),
        "wasm_source_filtered_books" => encode(api::wasm_source_filtered_books(
            dir,
            typed(params, "selection").map_err(|_| INVALID)?,
            opt_string(params, "listingId").map_err(|_| INVALID)?,
            opt_string(params, "query").map_err(|_| INVALID)?,
            u32_of(params, "page").map_err(|_| INVALID)?,
            typed(params, "filters").map_err(|_| INVALID)?,
        )?),
        "wasm_source_book_list" => encode(api::wasm_source_book_list(
            dir,
            id()?,
            string(params, "listingId")?,
            u32_of(params, "page")?,
        )?),
        "wasm_source_search" => encode(api::wasm_source_search(
            dir,
            id()?,
            string(params, "query")?,
            u32_of(params, "page")?,
        )?),
        "wasm_source_book_details" => encode(api::wasm_source_book_details(
            dir,
            id()?,
            string(params, "bookKey")?,
        )?),
        "wasm_source_chapters" => encode(api::wasm_source_chapters(
            dir,
            id()?,
            string(params, "bookKey")?,
            opt_u32(params, "page")?,
        )?),
        "wasm_source_chapter_content" => encode(api::wasm_source_chapter_content(
            dir,
            id()?,
            string(params, "chapterKey")?,
        )?),
        _ => Err(INVALID.into()),
    }
}

fn consent(params: &Map<String, Value>) -> Result<(), String> {
    if params.get("consent").and_then(Value::as_bool) == Some(true) {
        Ok(())
    } else {
        Err("source.consent".into())
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Expected {
    #[serde(alias = "sourceId")]
    id: String,
    #[serde(alias = "expectedSha256")]
    sha256: String,
    expected_origins: Vec<String>,
    expected_cover_origins: Vec<String>,
}

fn select(
    rows: &mut Vec<WasmInstalledSource>,
    params: &Value,
) -> Result<WasmInstalledSource, String> {
    let expected = Expected::deserialize(params).map_err(|_| INVALID)?;
    let index = rows
        .iter()
        .position(|row| row.id == expected.id && !row.nsfw)
        .ok_or(MISSING)?;
    let row = rows.swap_remove(index);
    if row.sha256 != expected.sha256
        || row.approved_origins != expected.expected_origins
        || row.cover_origins != expected.expected_cover_origins
    {
        return Err(CONFLICT.into());
    }
    Ok(row)
}

fn install(dir: String, params: &Map<String, Value>) -> Result<Value, String> {
    consent(params)?;
    let encoded = params
        .get("wasmBytes")
        .and_then(Value::as_str)
        .ok_or(INVALID)?;
    if encoded.len() as u64 > WASM_LIMIT.div_ceil(3) * 4 {
        return Err("source.limit".into());
    }
    let data = bytes(params, "wasmBytes").map_err(|_| INVALID)?;
    if data.len() as u64 > WASM_LIMIT {
        return Err("source.limit".into());
    }
    let approved = string_list(params, "approvedOrigins").map_err(|_| INVALID)?;
    let covers = string_list(params, "coverOrigins").map_err(|_| INVALID)?;
    let inspected = wasm_sources::inspect_bytes(&data).map_err(|_| INVALID)?;
    if inspected.nsfw
        || !covers.is_empty()
        || api::wasm_list_sources(dir.clone())
            .map_err(|_| "source.storage")?
            .iter()
            .any(|row| row.id == inspected.id && row.nsfw)
    {
        return Err(PERMISSION.into());
    }
    if string(params, "expectedSha256").map_err(|_| INVALID)? != inspected.sha256 {
        return Err(CONFLICT.into());
    }
    approve_manifest_origins(&inspected.base_urls, &approved)?;
    encode(api::wasm_install_from_bytes(dir, data, approved, covers).map_err(|_| "source.storage")?)
}

/// Headless requests never return guest diagnostics, browser markers or paths.
fn query_error(error: String) -> String {
    match error.as_str() {
        "catalog.stale" | "catalog.storage" | "catalog.limit" | "source.disabled" | INVALID
        | CONFLICT => error,
        _ if error.contains(WEBVIEW_REQUIRED_MARKER) => "catalog.verification".into(),
        _ => "source.unavailable".into(),
    }
}

pub(super) fn terminal(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    let args = params.as_object().ok_or(INVALID)?;
    if args.contains_key("dir") || args.contains_key("db") {
        return Err(PERMISSION.into());
    }
    let dir = state.sources_dir();
    // Poll and cleanup may operate only on terminal-created tokens.
    if matches!(method, "wasm_compare_poll" | "wasm_compare_cancel") {
        if args.len() != 1 {
            return Err(PERMISSION.into());
        }
        let token = args.get("token").and_then(Value::as_str).ok_or(INVALID)?;
        if method == "wasm_compare_poll" {
            return encode(source_comparison::poll_terminal(&dir, token)?);
        }
        source_comparison::cancel_terminal(&dir, token);
        return Ok(Value::Null);
    }

    let _guard = lock(&state.source_lock);
    if method == "wasm_install_from_bytes" {
        return install(dir, args);
    }
    let mut rows = api::wasm_list_sources(dir.clone()).map_err(|_| "source.storage")?;
    match method {
        "wasm_list_sources" => {
            rows.retain(|row| !row.nsfw);
            for row in &mut rows {
                row.repository_url = None;
                row.description.clear();
            }
            encode(rows)
        }
        "wasm_compare_start" => {
            consent(args)?;
            let sources = args
                .get("sources")
                .and_then(Value::as_array)
                .ok_or(INVALID)?;
            if sources.is_empty() || sources.len() > 128 {
                return Err(INVALID.into());
            }
            let query = args.get("query").and_then(Value::as_str).ok_or(INVALID)?;
            let selected = sources
                .iter()
                .map(|source| select(&mut rows, source))
                .collect::<Result<Vec<_>, _>>()?;
            encode(source_comparison::start_terminal(&dir, query, selected)?)
        }
        "source_diagnostics" => {
            let row = select(&mut rows, params)?;
            encode(api::source_diagnostics(dir, row.id).map_err(|_| "source.storage")?)
        }
        "wasm_set_source_enabled" => {
            let row = select(&mut rows, params)?;
            let enabled = bool_of(args, "enabled").map_err(|_| INVALID)?;
            if enabled {
                consent(args)?;
                if row.approved_origins.is_empty() {
                    return Err(PERMISSION.into());
                }
            }
            encode(
                api::wasm_set_source_enabled(dir, row.id, enabled).map_err(|_| "source.storage")?,
            )
        }
        "wasm_source_filter_fields"
        | "wasm_source_filters"
        | "wasm_source_filtered_books"
        | "wasm_source_book_list"
        | "wasm_source_search"
        | "wasm_source_book_details"
        | "wasm_source_chapters" => {
            if !matches!(method, "wasm_source_filters" | "wasm_source_filter_fields") {
                consent(args)?;
            }
            let selected = match method {
                "wasm_source_filters"
                | "wasm_source_filter_fields"
                | "wasm_source_filtered_books" => args.get("selection").ok_or(INVALID)?,
                _ => params,
            };
            let row = select(&mut rows, selected)?;
            if !row.enabled || row.approved_origins.is_empty() {
                return Err(PERMISSION.into());
            }
            if !matches!(
                method,
                "wasm_source_book_details" | "wasm_source_filters" | "wasm_source_filter_fields"
            ) && u32_of(args, "page").map_err(|_| INVALID)? == 0
            {
                return Err(INVALID.into());
            }
            query(dir, method, args, None).map_err(query_error)
        }
        _ => Err(PERMISSION.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    use crate::challenge::{
        ChallengeCookie, ChallengeRequest, SiteLabels, SiteOutcome, SiteRequest, SolvedChallenge,
    };
    use std::sync::atomic::{AtomicUsize, Ordering};

    const SITE: &str = "https://example.org";
    const LOGIN: &str = "https://example.org/verify";
    const API: &str = "https://api.example.org";
    const CONSENT: &str = "Use this session for the selected source";

    fn review() -> Review {
        Review {
            selected: OnceCell::new(),
            receipt: RefCell::new(None),
            labels: Some(SiteLabels {
                back: "Back".into(),
                reload: "Reload".into(),
                close: "Close".into(),
                confirm: "Continue".into(),
                fetch: Some("Fetch page".into()),
                consent: CONSENT.into(),
            }),
            cancelled: Arc::default(),
        }
    }

    fn receipt(api: Option<&str>) -> String {
        let token = "a".repeat(32);
        match api {
            Some(origin) => format!("verify1.{}.{token}|{origin}", "b".repeat(32)),
            None => format!("session1.{token}"),
        }
    }

    fn challenge(url: &str) -> String {
        let marker = serde_json::json!({"url": url});
        format!("{WEBVIEW_REQUIRED_MARKER}{marker}")
    }

    fn cookie() -> ChallengeCookie {
        ChallengeCookie {
            name: "fixture".into(),
            value: "synthetic".into(),
            domain: "example.org".into(),
            path: "/".into(),
            secure: true,
            expires_at_unix: Some(2_000_000_000),
        }
    }

    #[derive(Clone, Copy)]
    enum Answer {
        Confirm,
        Close,
        CancelDuringReturn,
        CancelWithWindowError,
        NoCookies,
        VisitOnly,
    }

    struct NativeVisit {
        visits: AtomicUsize,
        api: Option<&'static str>,
        answer: Answer,
    }

    impl NativeVisit {
        fn new(api: Option<&'static str>, answer: Answer) -> Self {
            Self {
                visits: AtomicUsize::new(0),
                api,
                answer,
            }
        }
    }

    impl ChallengeSolver for NativeVisit {
        fn solve(&self, _: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
            panic!("an isolated receipt must never open the persistent document solver")
        }

        fn visit(&self, request: SiteRequest) -> Result<SiteOutcome, String> {
            assert_eq!(self.visits.fetch_add(1, Ordering::SeqCst), 0);
            assert!(request.sign_in && !request.cancelled());
            assert_eq!(request.origin, SITE);
            assert_eq!(request.url, LOGIN);
            let expected = match self.api {
                Some(api) if api != SITE => format!("{CONSENT}\n{api}"),
                _ => CONSENT.to_owned(),
            };
            assert_eq!(request.labels.consent, expected);
            assert_eq!(request.labels.confirm, "Continue");
            match self.answer {
                Answer::Close => return Ok(SiteOutcome::Closed),
                Answer::VisitOnly => return Ok(SiteOutcome::Continued),
                Answer::CancelDuringReturn => request.cancelled.store(true, Ordering::Release),
                Answer::CancelWithWindowError => {
                    request.cancelled.store(true, Ordering::Release);
                    return Err("source.unavailable".into());
                }
                Answer::Confirm | Answer::NoCookies => {}
            }
            Ok(SiteOutcome::SignedIn {
                final_url: request.url,
                cookies: if matches!(self.answer, Answer::NoCookies) {
                    Vec::new()
                } else {
                    vec![cookie()]
                },
            })
        }
    }

    struct ReadVisit {
        returned: &'static str,
        visits: AtomicUsize,
        revoke: bool,
    }

    impl ChallengeSolver for ReadVisit {
        fn solve(&self, _: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
            panic!("a scoped fetch cannot use the automatic solver")
        }

        fn solve_scoped_labeled(
            &self,
            request: ChallengeRequest,
            cancelled: Arc<AtomicBool>,
            labels: Option<SiteLabels>,
        ) -> Result<Option<SolvedChallenge>, String> {
            SiteRequest::fetch(
                self,
                request,
                cancelled,
                labels.expect("localized controls"),
            )
        }

        fn visit(&self, request: SiteRequest) -> Result<SiteOutcome, String> {
            assert_eq!(self.visits.fetch_add(1, Ordering::SeqCst), 0);
            assert!(!request.sign_in && !request.cancelled());
            assert_eq!(request.labels.confirm, "Fetch page");
            assert_eq!(request.origin, SITE);
            let capture = request.capture.as_ref().expect("explicit fetch");
            assert_eq!(capture.url, request.url);
            assert_eq!(capture.wait_selector.as_deref(), Some("article"));
            assert_eq!(capture.timeout_ms, Some(15000));
            if self.revoke {
                request.cancelled.store(true, Ordering::Release);
            }
            Ok(SiteOutcome::Captured {
                final_url: self.returned.into(),
                html: "<article>Public</article>".into(),
            })
        }
    }

    #[test]
    fn rendered_fetch_on_the_reviewed_page_replays_only_the_interrupted_read_once() {
        let target = "https://example.org/chapter/1";
        for (returned, revoke, interrupts_again, expected) in [
            (target, false, false, None),
            (target, false, true, Some("source.verification")),
            (target, true, false, Some("source.cancelled")),
            (
                "https://example.org/chapter/2",
                false,
                false,
                Some(PERMISSION),
            ),
        ] {
            let solver = ReadVisit {
                returned,
                visits: AtomicUsize::new(0),
                revoke,
            };
            let review = review();
            let mut runs = 0;
            let mut deliveries = 0;
            let result = super::retry_with_challenge(
                &solver,
                &review.cancelled,
                Some(&review),
                || {
                    runs += 1;
                    if runs == 1 || interrupts_again {
                        let scope = "a".repeat(32);
                        review
                            .receipt
                            .replace(Some(format!("read1.{scope}.{}", "b".repeat(32))));
                        let marker = serde_json::json!({
                            "url": if runs == 1 { target } else { LOGIN },
                            "read_scope": scope,
                            "wait_selector": "article",
                            "timeout_ms": 15000
                        });
                        return Err(format!("{WEBVIEW_REQUIRED_MARKER}{marker}"));
                    }
                    Ok(Value::String("chapter".into()))
                },
                |request, solved| {
                    deliveries += 1;
                    assert!(review.receipt.take().is_some());
                    assert_eq!(request.url, target);
                    assert_eq!(solved.final_url, target);
                    assert_eq!(solved.html, "<article>Public</article>");
                    assert!(solved.cookies.is_empty());
                    Ok(())
                },
            );
            assert_eq!(result.as_ref().err().map(String::as_str), expected);
            let delivered = usize::from(!revoke && returned == target);
            assert_eq!((runs, deliveries), (1 + delivered, delivered));
            assert_eq!(solver.visits.load(Ordering::SeqCst), 1);
        }
    }

    #[test]
    fn isolated_receipts_deliver_only_cookies_then_replay_once() {
        for api in [None, Some(API), Some(SITE)] {
            let review = review();
            let solver = NativeVisit::new(api, Answer::Confirm);
            let mut runs = 0;
            let mut deliveries = 0;
            let result = super::retry_with_challenge(
                &solver,
                &review.cancelled,
                Some(&review),
                || {
                    runs += 1;
                    if runs == 1 {
                        review.receipt.replace(Some(receipt(api)));
                        return Err(challenge(LOGIN));
                    }
                    assert!(review.receipt.borrow().is_none());
                    Ok(Value::String("catalog".into()))
                },
                |request, solved| {
                    deliveries += 1;
                    assert_eq!(review.receipt.take(), Some(receipt(api)));
                    assert_eq!(request.url, LOGIN);
                    assert_eq!(solved.final_url, LOGIN);
                    assert!(solved.html.is_empty());
                    assert_eq!(solved.cookies, [cookie()]);
                    Ok(())
                },
            )
            .expect("the original catalog operation succeeds on its only replay");
            assert_eq!(result, "catalog");
            assert_eq!(
                (runs, deliveries, solver.visits.load(Ordering::SeqCst)),
                (2, 1, 1)
            );
        }
    }

    #[test]
    fn a_fresh_challenge_on_replay_cannot_open_another_window() {
        for (api, expected) in [
            (None, "source.authentication"),
            (Some(API), "source.verification"),
        ] {
            let review = review();
            let solver = NativeVisit::new(api, Answer::Confirm);
            let mut runs = 0;
            let mut deliveries = 0;
            let result = super::retry_with_challenge(
                &solver,
                &review.cancelled,
                Some(&review),
                || {
                    runs += 1;
                    review.receipt.replace(Some(receipt(api)));
                    // A different URL cannot be rejected by URL deduplication alone.
                    Err(challenge(if runs == 1 {
                        LOGIN
                    } else {
                        "https://example.org/again"
                    }))
                },
                |_, solved| {
                    assert!(solved.html.is_empty());
                    assert_eq!(review.receipt.take(), Some(receipt(api)));
                    deliveries += 1;
                    Ok(())
                },
            );
            assert_eq!(
                result.expect_err("the API still requires verification"),
                expected
            );
            assert_eq!(
                (runs, deliveries, solver.visits.load(Ordering::SeqCst)),
                (2, 1, 1)
            );
        }
    }

    #[test]
    fn close_revocation_or_incomplete_consent_prevents_delivery_and_replay() {
        for api in [None, Some(API)] {
            for (answer, expected) in [
                (Answer::Close, "source.cancelled"),
                (Answer::CancelDuringReturn, "source.cancelled"),
                (Answer::CancelWithWindowError, "source.cancelled"),
                (Answer::NoCookies, "source.verification"),
                (Answer::VisitOnly, "source.verification"),
            ] {
                let review = review();
                let solver = NativeVisit::new(api, answer);
                let mut runs = 0;
                let result = super::retry_with_challenge(
                    &solver,
                    &review.cancelled,
                    Some(&review),
                    || {
                        runs += 1;
                        review.receipt.replace(Some(receipt(api)));
                        Err(challenge(LOGIN))
                    },
                    |_, _| panic!("a closed or unconfirmed visit cannot deliver cookies"),
                );
                assert_eq!(result.expect_err("no completed session"), expected);
                assert_eq!((runs, solver.visits.load(Ordering::SeqCst)), (1, 1));
            }
        }
    }

    #[test]
    fn isolated_receipts_never_reach_the_persistent_page_rpc() {
        let dir = tempfile::tempdir().expect("isolated browser fixture");
        let state = ServerState::new(crate::ServerConfig::new(dir.path())).expect("server");
        for api in [Some(API), None] {
            let params = serde_json::json!({
                "receipt": receipt(api),
                "sourceId": "test.review",
                "url": LOGIN,
                "finalUrl": LOGIN,
                "body": "<p>synthetic document</p>",
                "cookies": [{
                    "name": "fixture", "value": "synthetic", "domain": "example.org",
                    "path": "/", "secure": true
                }]
            });
            let result =
                super::super::dispatch(&state, "wasm_source_cache_webview_checked", &params);
            assert_eq!(
                result.expect_err("reject before page delivery"),
                "source.unsupported"
            );
        }
    }

    #[test]
    fn a_removed_installation_cannot_accept_a_late_visit_or_replay() {
        let dir = tempfile::tempdir().expect("empty source registry");
        let state = ServerState::new(crate::ServerConfig::new(dir.path())).expect("server");
        for api in [Some(API), None] {
            let review = review();
            let solver = NativeVisit::new(api, Answer::Confirm);
            let mut runs = 0;
            let result = super::retry_with_challenge(
                &solver,
                &review.cancelled,
                Some(&review),
                || {
                    runs += 1;
                    // Only the captured selection remains after removal. The
                    // live registry must be consulted again before delivery.
                    review.selected.get_or_init(|| WasmInstalledSource {
                        id: "test.review".into(),
                        name: "Review fixture".into(),
                        lang: "en".into(),
                        version: 1,
                        abi: 1,
                        nsfw: false,
                        enabled: true,
                        sha256: "a".repeat(64),
                        approved_origins: vec![SITE.into(), API.into()],
                        cover_origins: vec![],
                        repository_url: None,
                        description: String::new(),
                    });
                    review.receipt.replace(Some(receipt(api)));
                    Err(challenge(LOGIN))
                },
                |request, solved| {
                    assert!(solved.html.is_empty());
                    store_verified_page(
                        &state,
                        review.selected.get().expect("selection before the visit"),
                        request,
                        solved,
                        review.receipt.take().expect("one-use receipt"),
                        PageOwner::Visit(&review.cancelled),
                    )
                },
            );
            assert_eq!(
                result.expect_err("installation no longer active"),
                "source.disabled"
            );
            assert_eq!((runs, solver.visits.load(Ordering::SeqCst)), (1, 1));
            assert!(review.receipt.borrow().is_none());
        }
    }

    #[test]
    fn missing_labels_and_non_origin_api_values_cannot_start_a_visit() {
        for (api, labels, expected) in [
            (None, false, "source.authentication"),
            (Some(API), false, "source.authentication"),
            (Some("https://api.example.org/private"), true, PERMISSION),
        ] {
            let mut review = review();
            if !labels {
                review.labels = None;
            }
            let solver = NativeVisit::new(api, Answer::Confirm);
            let result = super::retry_with_challenge(
                &solver,
                &review.cancelled,
                Some(&review),
                || {
                    review.receipt.replace(Some(receipt(api)));
                    Err(challenge(LOGIN))
                },
                |_, _| panic!("missing consent must prevent delivery"),
            );
            assert_eq!(result.expect_err("invalid consent context"), expected);
            assert_eq!(solver.visits.load(Ordering::SeqCst), 0);
        }
    }

    #[test]
    fn close_after_the_retry_decision_stops_before_source_selection() {
        let dir = tempfile::tempdir().expect("private fixture");
        let state = ServerState::new(crate::ServerConfig::new(dir.path())).expect("server");
        let key = "c".repeat(32);
        let lease = state.site_visits.reading(&key).expect("read");
        let held = lock(&state.source_lock);
        let (ready, waiting) = std::sync::mpsc::sync_channel(0);
        std::thread::scope(|scope| {
            let worker = scope.spawn(|| {
                let review = Review {
                    selected: OnceCell::new(),
                    receipt: RefCell::new(None),
                    labels: None,
                    cancelled: lease.cancelled.clone(),
                };
                check_visit(&review.cancelled).expect("retry allowed");
                ready.send(()).expect("ready");
                invoke(&state, "wasm_source_search", &Map::new(), Some(&review))
            });
            waiting.recv().expect("retry queued");
            state.site_visits.revoke(Some(&key));
            drop(held);
            // An empty argument map would fail selection if the retry ran.
            let result = worker.join().expect("retry");
            assert_eq!(result.unwrap_err(), "source.cancelled");
        });
    }
}
