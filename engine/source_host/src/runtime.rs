use crate::cache::{DEFAULT_HTTP_CACHE_TTL_SECS, HttpCache};
use crate::capabilities::Negotiation;
use crate::content;
use crate::cookies::CookieJar;
use crate::html::HtmlTable;
use crate::http::{
    self, BrowserTransport, DEFAULT_MAX_REDIRECTS, DEFAULT_MAX_RESPONSE_BYTES, HttpBroker,
    HttpTransport,
};
use crate::media::{self, ManifestReview};
use crate::policy::NetworkPolicy;
use crate::webview::{
    UnavailableWebView, WebViewFetcher, parse_webview_required, webview_required_error,
};
use omnira_source_sdk::media::{Command, Operation, Request, Response, VERSION};
use omnira_source_sdk::protocol::{
    ABI_VERSION, BookDetails, BookPage, ChapterPage, ChapterPageContent, FilterDef, FilterValue,
    HostHttpRequest, HostWebViewRequest, Listing, SourceManifest, SourceRequest, SourceResponse,
    pack_ptr_len, unpack_ptr_len,
};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use wasmi::errors::LimiterError;
use wasmi::{Caller, Config, Engine, Linker, Module, ResourceLimiter, Store};

mod chapter;
mod library_keys;
mod playback;
mod projection;
mod snapshot;
pub use library_keys::illustrated_path;
pub use omnira_source_sdk::content::{PlaybackContext, PlaybackExchange};
pub use playback::{
    LOOKUP_LIMIT as PLAYBACK_LOOKUP_LIMIT, PlaybackSession, STEP_LIMIT as PLAYBACK_STEP_LIMIT,
    step_handle as playback_step_handle,
};
pub use snapshot::PlaybackIndexSnapshot;
mod variants;

#[cfg(test)]
mod cover_tests;

const MAX_CACHED_MODULES: usize = 32;
const MAX_WASM_BYTES: usize = 8 * 1024 * 1024;
#[cfg(test)]
pub(crate) const MAX_GUEST_PAYLOAD: usize = 32 * 1024 * 1024;
#[cfg(not(test))]
pub(crate) const MAX_GUEST_PAYLOAD: usize = 128 * 1024 * 1024;
const INVALID_RESPONSE: &str = "source.invalid_response";

// A guest may echo an entire provider response. Only forward stable codes to
// the app, never arbitrary guest text or the details of a JSON decoder error.
/// Convert a guest error to a host-owned code safe for UI and CLI reporting.
pub fn guest_code(message: &str) -> &'static str {
    guest_code_or(message, INVALID_RESPONSE)
}

pub(crate) fn guest_code_or(message: &str, fallback: &'static str) -> &'static str {
    const CODES: &[&str] = &[
        INVALID_RESPONSE,
        "source.network",
        "source.authentication",
        "source.verification",
        "source.rate_limited",
        "source.removed",
        "source.unavailable",
        "source.subscription",
        "source.region",
        "source.stale",
        "source.expired",
        "source.unsupported",
        "source.permission",
        "source.incompatible",
        "source.capabilities",
        "source.limit",
        "source.cancelled",
        "source.timeout",
        "media.unsupported",
        "media.expired",
        "media.invalid",
        "media.permission",
        "media.limit",
        "page.incomplete",
        "page.invalid",
        "page.unsupported",
        "page.limit",
    ];
    if let Some(code) = CODES.iter().copied().find(|code| *code == message) {
        return code;
    }
    // Legacy sources return HTTP status strings followed by private URLs.
    match message
        .strip_prefix("HTTP ")
        .and_then(|s| s.split_ascii_whitespace().next())
    {
        Some("401") => "source.authentication",
        Some("403") => "source.permission",
        Some("404" | "410") => "source.removed",
        Some("429") => "source.rate_limited",
        Some(code) if code.len() == 3 && code.bytes().all(|b| b.is_ascii_digit()) => {
            "source.unavailable"
        }
        _ => fallback,
    }
}

fn interrupted_read(
    command: &impl serde::Serialize,
    ctx: &mut SourceContext,
    error: String,
) -> String {
    // A guest's bare error is not authority to start a session. Only the
    // preceding transport response can nominate a previously granted site.
    if error == "source.verification"
        && let Some(redirect) = ctx.http_cache.verification_redirect.take()
    {
        let page = HostWebViewRequest {
            url: redirect.page,
            wait_selector: None,
            timeout_ms: None,
        };
        return match ctx
            .http_cache
            .wait_for_browser(command, &page.url, Some(&redirect.requester))
        {
            Ok(scope) => crate::webview::webview_read_error(&page, Some(&scope)),
            Err(error) => error,
        };
    }
    let Some(page) = parse_webview_required(&error) else {
        return error;
    };
    // Match the checked URL, selector and timeout from this invocation. A
    // guest can wrap an error, but it cannot nominate a different document.
    if ctx.http_cache.browser_request.take() != Some(browser_request(&page)) {
        return "source.permission".into();
    }
    // Never copy a correlation ID supplied by a guest. Bind this invocation,
    // including the exact page/filters/episode, to a fresh marker.
    match ctx.http_cache.wait_for_page(command, &page.url) {
        Ok(scope) => crate::webview::webview_read_error(&page, Some(&scope)),
        Err(error) => error,
    }
}

fn browser_request(page: &HostWebViewRequest) -> String {
    sha256_hex(webview_required_error(page).as_bytes())
}

#[test]
fn rendered_handoff_matches_one_host_import_in_the_current_invocation() {
    let mut ctx = SourceContext::new(NetworkPolicy::strict(vec!["https://reader.test".into()]));
    let page = HostWebViewRequest {
        url: "https://reader.test/read/3".into(),
        wait_selector: Some("#content".into()),
        timeout_ms: Some(8000),
    };
    let command = SourceRequest::Listings;
    let marker = webview_required_error(&page);
    let denied = |context: &mut SourceContext, candidate: String| {
        assert_eq!(
            interrupted_read(&command, context, candidate),
            "source.permission"
        );
    };
    denied(&mut ctx, marker.clone());
    for changed in [
        HostWebViewRequest {
            url: "https://reader.test/read/4".into(),
            ..page.clone()
        },
        HostWebViewRequest {
            wait_selector: None,
            ..page.clone()
        },
        HostWebViewRequest {
            timeout_ms: None,
            ..page.clone()
        },
    ] {
        ctx.http_cache.browser_request = Some(browser_request(&page));
        denied(&mut ctx, webview_required_error(&changed));
    }
    ctx.http_cache.browser_request = Some(browser_request(&page));
    ctx.http_cache.start_read(&command).expect("next command");
    denied(&mut ctx, marker.clone());
    ctx.http_cache.browser_request = Some(browser_request(&page));
    let reply = interrupted_read(&command, &mut ctx, marker.clone());
    assert!(crate::webview::webview_read_scope(&reply).is_some());
    denied(&mut ctx, marker);
}

pub(crate) fn guest_error(message: &str, policy: &NetworkPolicy) -> String {
    // Keep only the structured, origin-checked request for interactive handoff.
    if message.len() <= 16 * 1024
        && let Some(mut request) = parse_webview_required(message)
    {
        if request.url.contains(['\\', '#'])
            || request
                .url
                .chars()
                .any(|c| c.is_control() || c.is_whitespace())
            || policy.validate_cached_response(&request.url, "").is_err()
            || request
                .wait_selector
                .as_deref()
                .is_some_and(|s| s.len() > 512 || s.chars().any(char::is_control))
        {
            return "source.permission".into();
        }
        request.timeout_ms = request.timeout_ms.map(|n| n.clamp(1000, 90_000));
        return webview_required_error(&request);
    }
    let code = guest_code(message);
    if code != message && !message.is_empty() {
        eprintln!("[omnira.source] guest error -> {code}: {message}");
    }
    code.into()
}

fn retain_catalog_covers(response: &mut SourceResponse, policy: &NetworkPolicy) {
    match response {
        SourceResponse::BookPage { page } => {
            for book in &mut page.books {
                crate::discovery::retain_cover(&mut book.cover_url, policy);
            }
        }
        SourceResponse::BookDetails { details } => {
            crate::discovery::retain_cover(&mut details.cover_url, policy);
        }
        _ => {}
    }
}

pub const REQUEST_DELAY_SETTING_KEY: &str = "__omnira_request_delay_ms";
pub const MAX_REQUEST_DELAY_MS: u32 = 10_000;

/// Parse the optional per-source request delay setting (`__omnira_request_delay_ms`)
/// clamped to `0..=10_000` ms.
pub fn parse_request_delay_ms(settings: &BTreeMap<String, String>) -> u32 {
    settings
        .get(REQUEST_DELAY_SETTING_KEY)
        .and_then(|raw| raw.trim().parse::<u32>().ok())
        .map(|ms| ms.min(MAX_REQUEST_DELAY_MS))
        .unwrap_or(0)
}

#[derive(Debug, Clone)]
pub struct ExecutionLimits {
    pub max_memory_bytes: usize,
    pub max_fuel: u64,
    pub max_requests: u32,
    pub deadline: Duration,
    pub max_response_bytes: usize,
    pub max_redirects: usize,
    pub min_request_interval_ms: u32,
}

impl Default for ExecutionLimits {
    fn default() -> Self {
        Self {
            max_memory_bytes: 512 * 1024 * 1024,
            max_fuel: u64::MAX / 2,
            max_requests: u32::MAX / 2,
            deadline: Duration::from_secs(600),
            max_response_bytes: DEFAULT_MAX_RESPONSE_BYTES,
            max_redirects: DEFAULT_MAX_REDIRECTS,
            min_request_interval_ms: 0,
        }
    }
}

struct StoreLimiter {
    max_memory_bytes: usize,
}

impl ResourceLimiter for StoreLimiter {
    fn memory_growing(
        &mut self,
        _current: usize,
        desired: usize,
        _maximum: Option<usize>,
    ) -> Result<bool, LimiterError> {
        Ok(desired <= self.max_memory_bytes)
    }

    fn table_growing(
        &mut self,
        _current: usize,
        desired: usize,
        _maximum: Option<usize>,
    ) -> Result<bool, LimiterError> {
        Ok(desired <= 10_000)
    }

    fn instances(&self) -> usize {
        16
    }

    fn tables(&self) -> usize {
        16
    }

    fn memories(&self) -> usize {
        4
    }
}

/// Validated public declarations for one selected module or bundle variant.
/// These fields carry no saved credentials, profile values or network grants.
pub struct InstallationReview {
    pub listings: Option<Vec<crate::protocol::Listing>>,
    pub supported_types: Vec<String>,
    /// Collision-prone hints. Never substitute these for a source ID or grant.
    pub ireader_ids: Vec<i64>,
    pub review: ManifestReview,
    pub features: Negotiation,
    pub settings: Option<Arc<crate::preferences::Schema>>,
    pub accounts: Vec<crate::accounts::DeviceAccount>,
    pub dependencies: Vec<crate::dependencies::Requirement>,
    pub discovery: Option<crate::discovery::Schema>,
    pub bundled: bool,
}

/// Information from a reader-reviewed service, scoped to a single anonymous
/// invocation. Indexing receives just display names. An approved link lookup
/// receives one public manifest or the selected provider and reviewed title.
pub enum PlaybackAccess<'a> {
    Index(&'a [(u8, &'a str)]),
    Selected { slot: u8, manifest: &'a str },
    Provider { title: Option<&'a str> },
}

/// The exact public catalog title shown for approval. Never turn an opaque
/// reference or a URL into extra information sent with a provider lookup.
pub fn playback_provider_title(title: &str) -> bool {
    if title.is_empty()
        || title.len() > 256
        || title.trim() != title
        || title.contains(char::is_control)
        || title.contains("//")
        || title.contains('\\')
    {
        return false;
    }
    let lower = title.to_ascii_lowercase();
    !lower.contains("http:") && !lower.contains("https:") && !lower.contains("www.")
}

pub struct SourceContext {
    pub policy: NetworkPolicy,
    pub cookies: CookieJar,
    pub http_cache: HttpCache,
    pub settings: BTreeMap<String, String>,
    pub limits: ExecutionLimits,
    pub cancelled: Arc<AtomicBool>,
    pub user_agent: Option<String>,
}

impl SourceContext {
    pub fn request_delay(&self) -> Duration {
        let ms = self
            .limits
            .min_request_interval_ms
            .max(parse_request_delay_ms(&self.settings));
        Duration::from_millis(u64::from(ms))
    }

    fn broker<'a>(
        &'a mut self,
        transport: &'a dyn HttpTransport,
        started_at: Instant,
    ) -> HttpBroker<'a> {
        HttpBroker::new(transport, &self.policy, &mut self.cookies)
            .with_limits(
                self.limits.deadline.saturating_sub(started_at.elapsed()),
                self.limits.max_response_bytes,
                self.limits.max_redirects,
            )
            .with_user_agent(self.user_agent.as_deref())
    }

    fn check_alive(&self, started_at: Instant) -> Result<(), String> {
        if self.cancelled.load(Ordering::Relaxed) {
            return Err("source.cancelled".into());
        }
        if started_at.elapsed() >= self.limits.deadline {
            return Err("source.timeout".into());
        }
        Ok(())
    }

    fn without_session(&self) -> Self {
        let mut clean = Self::new(NetworkPolicy::strict(Vec::new()));
        clean.limits = self.limits.clone();
        clean.limits.max_requests = 0;
        clean.cancelled = Arc::clone(&self.cancelled);
        clean
    }

    /// A selected lookup starts without a cookie jar, cache or settings from
    /// the catalog. Keep stricter caller limits, including a zero request budget.
    pub fn for_resolution(
        policy: NetworkPolicy,
        cancelled: Arc<AtomicBool>,
        mut limits: ExecutionLimits,
    ) -> Self {
        let defaults = ExecutionLimits::default();
        limits.max_memory_bytes = limits.max_memory_bytes.min(defaults.max_memory_bytes);
        limits.max_fuel = limits.max_fuel.min(defaults.max_fuel);
        limits.max_redirects = limits.max_redirects.min(defaults.max_redirects);
        limits.deadline = limits.deadline.min(Duration::from_secs(45));
        limits.max_requests = limits.max_requests.min(32);
        limits.max_response_bytes = limits.max_response_bytes.min(16 * 1024 * 1024);
        Self {
            limits,
            cancelled,
            ..Self::new(policy)
        }
    }

    pub fn new(policy: NetworkPolicy) -> Self {
        Self {
            policy,
            cookies: CookieJar::new(),
            http_cache: HttpCache::new(),
            settings: BTreeMap::new(),
            limits: ExecutionLimits::default(),
            cancelled: Arc::new(AtomicBool::new(false)),
            user_agent: None,
        }
    }
}

/// Both spellings describe the same ABI 1 wire protocol. Choose one
/// complete symbol family before linking. Neither package IDs nor the
/// bytes used for integrity and permission checks are translated.
struct AbiSymbols {
    host: &'static str,
    version: &'static str,
    alloc: &'static str,
    call: &'static str,
    dealloc: &'static str,
}

impl AbiSymbols {
    const CURRENT: Self = Self {
        host: "omnira_host",
        version: "omnira_abi_version",
        alloc: "omnira_alloc",
        call: "omnira_call",
        dealloc: "omnira_dealloc",
    };
    const ORIGINAL: Self = Self {
        host: "nextreader_host",
        version: "nextreader_abi_version",
        alloc: "nextreader_alloc",
        call: "nextreader_call",
        dealloc: "nextreader_dealloc",
    };

    fn for_module(module: &Module) -> &'static Self {
        if module.get_export(Self::CURRENT.version).is_none()
            && module.get_export(Self::ORIGINAL.version).is_some()
        {
            &Self::ORIGINAL
        } else {
            &Self::CURRENT
        }
    }
}

struct CallState<'a> {
    symbols: &'static AbiSymbols,
    limiter: StoreLimiter,
    host: &'a WasmSourceHost,
    module: &'a Module,
    digest: Option<&'a str>,
    http_contract: Option<Result<http::Contract, String>>,
    transport: &'a dyn HttpTransport,
    ctx: &'a mut SourceContext,
    html: HtmlTable,
    projection: Option<projection::Fields>,
    requests_made: u32,
    read_retries: u8,
    started_at: Instant,
}

impl CallState<'_> {
    // A temporary browser session only participates in anonymous ABI 1 GETs
    // that explicitly allow cookies. Never persist either response or cookies.
    fn verified_get(
        &self,
        request: &HostHttpRequest,
    ) -> Option<(&dyn http::Access, &str, &str, String)> {
        let access = self.host.access.as_deref()?;
        let (id, digest) = self.ctx.http_cache.owner()?;
        if !access.foreground()
            || !request.use_cookies
            || !request.method.eq_ignore_ascii_case("GET")
            || request.body.is_some()
            || self.digest != Some(digest)
            || self.host.source_id.as_deref() != Some(id)
            || request
                .headers
                .keys()
                .any(|key| key.eq_ignore_ascii_case("authorization"))
        {
            return None;
        }
        let url = self
            .ctx
            .policy
            .validate_cached_url(&request.url, false)
            .ok()?;
        let origin = NetworkPolicy::canonical_origin(&url).ok()?;
        Some((access, id, digest, origin))
    }

    fn verified_response(
        &self,
        request: &HostHttpRequest,
    ) -> Result<Option<omnira_source_sdk::protocol::HostHttpResponse>, String> {
        let Some((access, id, digest, origin)) = self.verified_get(request) else {
            return Ok(None);
        };
        let Some(lease) = access.verification_jar(id, digest, &origin) else {
            return Ok(None);
        };
        if self.requests_made >= self.ctx.limits.max_requests {
            return Err("source.limit".into());
        }
        let current = || {
            self.check_alive()?;
            if access
                .verification_jar(id, digest, &origin)
                .is_some_and(|live| Arc::ptr_eq(&live, &lease))
            {
                Ok(())
            } else {
                Err("source.cancelled".to_owned())
            }
        };
        let mut jar = lease.lock().map_err(|_| "source.conflict")?.clone();
        current()?;
        let result = HttpBroker::new(self.transport, &self.ctx.policy, &mut jar)
            .with_limits(
                self.ctx
                    .limits
                    .deadline
                    .saturating_sub(self.started_at.elapsed()),
                self.ctx.limits.max_response_bytes,
                self.ctx.limits.max_redirects,
            )
            .with_user_agent(self.ctx.user_agent.as_deref())
            .execute(request);
        current()?;
        result.map(Some)
    }

    fn observe_redirect(
        &mut self,
        req: &HostHttpRequest,
        response: &omnira_source_sdk::protocol::HostHttpResponse,
    ) {
        if req.allow_redirects || !matches!(response.status, 301 | 302 | 303 | 307 | 308) {
            return;
        }
        let Some((_, _, _, origin)) = self.verified_get(req) else {
            return;
        };
        if let Some(page) = crate::webview::verification_page(&self.ctx.policy, req, response) {
            self.ctx.http_cache.remember_verification(page, origin);
        }
    }

    // Load declarations on the first extended request only. The nested
    // manifest sandbox has no requests, credentials or identity for recursion.
    fn http_contract(&mut self) -> Result<&http::Contract, String> {
        if self.ctx.limits.max_requests == 0 {
            return Err("source.permission".into());
        }
        let contract = self
            .http_contract
            .get_or_insert_with(|| self.host.http_contract(self.module, self.digest, self.ctx));
        contract.as_ref().map_err(Clone::clone)
    }

    fn check_alive(&self) -> Result<(), String> {
        self.ctx.check_alive(self.started_at)
    }
}

#[derive(Default)]
struct CachedModule {
    // Reserve the digest before compiling. Only callers for these bytes
    // wait on this slot. A failure is removed, allowing a later retry.
    module: Arc<OnceLock<Result<Module, String>>>,
    // Only the offline declaration. Never retain app approvals or credentials.
    http: HashMap<String, http::Contract>,
    declarations: Arc<Mutex<variants::Declarations>>,
    schemas: HashMap<String, Option<Arc<crate::preferences::Schema>>>,
}

/// Keep a digest attached to its actual module during multi-call operations.
/// A caller cannot pair a module with a different installation's digest.
pub struct CompiledSource {
    digest: String,
    module: Module,
    cache: std::sync::Weak<Mutex<HashMap<String, CachedModule>>>,
}

impl CompiledSource {
    pub fn sha256(&self) -> &str {
        &self.digest
    }
}

/// Pure-Rust `wasmi` host for external `.wasm` sources.
/// Caches compiled `wasmi::Module` instances by SHA-256 digest so batch operations
/// reuse compiled modules with zero JIT (compatible with iOS, Android, and Desktop).
#[derive(Clone)]
pub struct WasmSourceHost {
    engine: Engine,
    cache: Arc<Mutex<HashMap<String, CachedModule>>>,
    transport: Arc<dyn HttpTransport>,
    webview: Option<Arc<dyn WebViewFetcher>>,
    access: Option<Arc<dyn http::Access>>,
    schedule: Arc<http::Schedule>,
    source_id: Option<Arc<str>>,
    index_page: Option<snapshot::Page>,
    chapter_page: Option<Arc<chapter::Capture>>,
    library_keys: bool,
    foreground_read: bool,
}

impl Default for WasmSourceHost {
    fn default() -> Self {
        Self::new(
            Arc::new(BrowserTransport::new()),
            Arc::new(UnavailableWebView),
        )
    }
}

impl WasmSourceHost {
    pub fn new(transport: Arc<dyn HttpTransport>, webview: Arc<dyn WebViewFetcher>) -> Self {
        let mut config = Config::default();
        config.consume_fuel(true);
        let engine = Engine::new(&config);
        Self {
            engine,
            cache: Arc::new(Mutex::new(HashMap::new())),
            transport,
            webview: Some(webview),
            access: None,
            schedule: Arc::new(http::Schedule::default()),
            source_id: None,
            index_page: None,
            chapter_page: None,
            library_keys: false,
            foreground_read: false,
        }
    }

    /// Enable linked-library identities for installed illustrated catalogs.
    /// Author tools and direct ABI clients continue to see unmodified keys.
    pub fn with_library_keys(mut self) -> Self {
        self.library_keys = true;
        self
    }

    pub fn with_http_access(mut self, access: Arc<dyn http::Access>) -> Self {
        self.access = Some(access);
        self
    }

    /// Share compilation and request scheduling, never the active profile.
    pub fn scoped_http_access(&self, access: Arc<dyn http::Access>) -> Self {
        self.clone().with_http_access(access)
    }

    /// Give an independent synthetic scenario a fresh rate schedule while
    /// retaining this module's compiled code. Live clients always share their
    /// existing schedule, including any rate-limit cooldown.
    pub fn replay_session(&self, access: Arc<dyn http::Access>) -> Result<Self, String> {
        if !self.transport.offline_replay() {
            return Err("source.permission".into());
        }
        let mut host = self.scoped_http_access(access);
        host.schedule = Arc::new(http::Schedule::default());
        Ok(host)
    }

    /// Keep authorized chapter assets on the same injected single-hop transport
    /// as the guest request. The caller must enforce policy through HttpBroker.
    pub fn transport(&self) -> &dyn HttpTransport {
        self.transport.as_ref()
    }

    pub fn compile_cached(&self, wasm_bytes: &[u8]) -> Result<(String, Module), String> {
        if wasm_bytes.is_empty() || wasm_bytes.len() > MAX_WASM_BYTES {
            return Err("WASM module size out of bounds".into());
        }
        let digest = sha256_hex(wasm_bytes);
        let mut retired = None;
        let slot = {
            let mut cache = self.cache.lock().map_err(|_| "source.unavailable")?;
            if let Some(existing) = cache.get(&digest) {
                Arc::clone(&existing.module)
            } else {
                if cache.len() >= MAX_CACHED_MODULES {
                    // Never evict an in-flight compile and start another one
                    // for the same digest. Keep the existing module bound.
                    let evict = cache
                        .iter()
                        .find(|(_, row)| row.module.get().is_some())
                        .map(|(key, _)| key.clone())
                        .ok_or("source.limit")?;
                    retired = cache.remove(&evict);
                }
                Arc::clone(&cache.entry(digest.clone()).or_default().module)
            }
        };
        // Releasing a large evicted module and compiling its replacement
        // both happen outside the cache lock.
        drop(retired);
        let compiled = slot.get_or_init(|| {
            Module::new(&self.engine, wasm_bytes).map_err(|e| format!("invalid WASM module: {e}"))
        });
        if compiled.is_err()
            && let Ok(mut cache) = self.cache.lock()
            && cache
                .get(&digest)
                .is_some_and(|row| Arc::ptr_eq(&row.module, &slot))
        {
            cache.remove(&digest);
        }
        compiled.clone().map(|module| (digest, module))
    }

    pub fn cached_module_count(&self) -> usize {
        self.cache
            .lock()
            .map(|cache| {
                cache
                    .values()
                    .filter(|row| matches!(row.module.get(), Some(Ok(_))))
                    .count()
            })
            .unwrap_or(0)
    }

    pub fn prepare(&self, wasm_bytes: &[u8]) -> Result<CompiledSource, String> {
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        Ok(CompiledSource {
            digest,
            module,
            cache: Arc::downgrade(&self.cache),
        })
    }

    pub fn execute_prepared(
        &self,
        prepared: &CompiledSource,
        request: &SourceRequest,
        ctx: &mut SourceContext,
    ) -> Result<SourceResponse, String> {
        if !prepared.cache.ptr_eq(&Arc::downgrade(&self.cache)) {
            return Err("source.stale".into());
        }
        self.execute_bound(&prepared.module, Some(prepared.sha256()), request, ctx)
    }

    fn cached_contract(&self, digest: Option<&str>) -> Option<http::Contract> {
        let cache = self.cache.lock().ok()?;
        cache
            .get(digest?)?
            .http
            .get(self.source_id.as_deref().unwrap_or_default())
            .cloned()
    }

    fn http_contract(
        &self,
        module: &Module,
        digest: Option<&str>,
        ctx: &SourceContext,
    ) -> Result<http::Contract, String> {
        if let Some(entry) = self.cached_contract(digest) {
            return Ok(entry);
        }
        let (review, features) = self
            .review(module, ctx, digest)
            .map_err(|error| guest_code(&error).to_owned())?;
        Ok(http::Contract::new(review.manifest.id, digest, &features))
    }

    fn remember_http_contract(
        &self,
        digest: Option<&str>,
        review: &ManifestReview,
        features: &Negotiation,
    ) -> Result<http::Contract, String> {
        if !crate::repository::is_valid_source_id(&review.manifest.id) {
            return Err(INVALID_RESPONSE.into());
        }
        let contract = http::Contract::new(review.manifest.id.clone(), digest, features);
        if let Some(key) = digest
            && let Ok(mut cache) = self.cache.lock()
            && let Some(row) = cache.get_mut(key)
        {
            row.http.insert(
                self.source_id.as_deref().unwrap_or_default().to_owned(),
                contract.clone(),
            );
        }
        Ok(contract)
    }

    pub fn execute(
        &self,
        wasm_bytes: &[u8],
        request: &SourceRequest,
        ctx: &mut SourceContext,
    ) -> Result<SourceResponse, String> {
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        self.execute_bound(&module, Some(&digest), request, ctx)
    }

    pub fn execute_module(
        &self,
        module: &Module,
        request: &SourceRequest,
        ctx: &mut SourceContext,
    ) -> Result<SourceResponse, String> {
        self.execute_bound(module, None, request, ctx)
    }

    /// One pinned, offline schema per module digest and source variant. This
    /// cache contains no profile settings, account grants or selected values.
    pub fn preferences(
        &self,
        wasm: &[u8],
        ctx: &SourceContext,
    ) -> Result<Option<Arc<crate::preferences::Schema>>, String> {
        let (digest, module) = self.compile_cached(wasm)?;
        self.schema(&module, &digest, ctx)
    }

    fn schema(
        &self,
        module: &Module,
        digest: &str,
        ctx: &SourceContext,
    ) -> Result<Option<Arc<crate::preferences::Schema>>, String> {
        use crate::preferences::{ID, MAX_BYTES, Schema, VERSION};
        let key = self.source_id.as_deref().unwrap_or_default();
        if let Some(schema) = self
            .cache
            .lock()
            .ok()
            .and_then(|cache| cache.get(digest)?.schemas.get(key).cloned())
        {
            return Ok(schema);
        }
        let (_, contract) = self.review(module, ctx, Some(digest))?;
        let result = if contract
            .enabled
            .iter()
            .any(|e| e.id == ID && e.version == VERSION)
        {
            let input = serde_json::json!({"op":"preferences", "version":VERSION});
            let bytes = self.invoke(
                module,
                &input,
                &mut ctx.without_session(),
                MAX_BYTES,
                Some(digest),
            )?;
            Some(Arc::new(Schema::decode(&bytes)?))
        } else {
            None
        };
        if let Ok(mut cache) = self.cache.lock()
            && let Some(row) = cache.get_mut(digest)
        {
            row.schemas.insert(key.to_owned(), result.clone());
        }
        Ok(result)
    }

    fn invoke_active(
        &self,
        module: &Module,
        digest: Option<&str>,
        request: &impl serde::Serialize,
        ctx: &mut SourceContext,
        max: usize,
    ) -> Result<Vec<u8>, String> {
        let schema = match digest {
            Some(digest) if self.source_id.is_some() => self.schema(module, digest, ctx)?,
            _ => None,
        };
        let Some(schema) = schema else {
            return self.invoke(module, request, ctx, max, digest);
        };
        let view = schema.project(&ctx.settings)?;
        let mut original = std::mem::replace(&mut ctx.settings, view);
        let result = self.invoke(module, request, ctx, max, digest);
        if result.is_ok() {
            schema.restore(&mut original, std::mem::take(&mut ctx.settings));
        }
        ctx.settings = original;
        result
    }

    /// Read the selected source's public requirements without using any session.
    pub fn dependencies(
        &self,
        wasm: &[u8],
        ctx: &SourceContext,
    ) -> Result<Vec<crate::dependencies::Requirement>, String> {
        use crate::dependencies::{ID, VERSION};
        let (digest, module) = self.compile_cached(wasm)?;
        let (review, features) = self.review(&module, ctx, Some(&digest))?;
        if !features
            .enabled
            .iter()
            .any(|entry| entry.id == ID && entry.version == VERSION)
        {
            return Err("source.unsupported".into());
        }
        self.dependency_rows(&module, &digest, ctx, &review.manifest.id)
    }

    fn dependency_rows(
        &self,
        module: &Module,
        digest: &str,
        ctx: &SourceContext,
        owner: &str,
    ) -> Result<Vec<crate::dependencies::Requirement>, String> {
        use crate::dependencies::{self, MAX_REPLY_BYTES, VERSION};
        let command = serde_json::json!({ "op": "dependencies", "version": VERSION });
        let bytes = self
            .invoke(
                module,
                &command,
                &mut ctx.without_session(),
                MAX_REPLY_BYTES,
                Some(digest),
            )
            .map_err(|error| {
                if error == media::LIMIT {
                    "source.limit".to_owned()
                } else {
                    error
                }
            })?;
        dependencies::checked_response(&bytes, owner)
    }

    /// Only obtain public client metadata. Credentials, codes and tokens are
    /// handled outside WASM and never included in a source's input or output.
    pub fn accounts(
        &self,
        wasm: &[u8],
        ctx: &SourceContext,
    ) -> Result<Vec<crate::accounts::DeviceAccount>, String> {
        use crate::accounts::{self, ID, MAX_REPLY_BYTES, VERSION};
        let (digest, module) = self.compile_cached(wasm)?;
        let (review, features) = self.review(&module, ctx, Some(&digest))?;
        if !features
            .enabled
            .iter()
            .any(|entry| entry.id == ID && entry.version == VERSION)
        {
            return Ok(Vec::new());
        }
        let bytes = self.invoke(
            &module,
            &accounts::command(),
            &mut ctx.without_session(),
            MAX_REPLY_BYTES,
            Some(&digest),
        )?;
        accounts::checked_response(&bytes, &review.manifest.base_urls)
    }

    /// The schema runs without a session. Only a submitted discovery request
    /// can use the current source's approved interactive HTTP operations.
    pub fn discovery(
        &self,
        wasm: &[u8],
        request: &crate::discovery::Request,
        ctx: &mut SourceContext,
    ) -> Result<crate::discovery::Response, String> {
        use crate::discovery::{self, ID, MAX_REPLY_BYTES, VERSION};
        request.validate(&ctx.policy)?;
        let command = discovery::command(request)?;
        let (digest, module) = self.compile_cached(wasm)?;
        let (review, features) = self.review(&module, ctx, Some(&digest))?;
        if features.extractor_only()
            || !features
                .enabled
                .iter()
                .any(|entry| entry.id == ID && entry.version == VERSION)
        {
            return Err("source.unsupported".to_owned());
        }
        let bytes = if request.operation == "schema" {
            self.invoke(
                &module,
                &command,
                &mut ctx.without_session(),
                MAX_REPLY_BYTES,
                Some(&digest),
            )?
        } else {
            let id = self
                .source_id
                .as_deref()
                .ok_or("source.selection_required")?;
            if id != review.manifest.id {
                return Err("source.permission".to_owned());
            }
            ctx.http_cache.bind_owner(id, &digest)?;
            ctx.http_cache.start_read(&command)?;
            let result = self.invoke_active(&module, Some(&digest), &command, ctx, MAX_REPLY_BYTES);
            ctx.http_cache.end_read();
            result?
        };
        let response =
            discovery::checked_response(&bytes, request, &ctx.policy, features.optional_covers());
        if request.operation == "query" {
            return response.map_err(|error| interrupted_read(&command, ctx, error));
        }
        response
    }

    /// One explicitly selected delta. The caller commits the resulting cursor
    /// together with the local chapter rows after checking the session again.
    pub fn updates(
        &self,
        wasm: &[u8],
        request: &crate::updates::Request,
        ctx: &mut SourceContext,
    ) -> Result<crate::updates::Response, String> {
        use crate::updates::{self, ID, MAX_REPLY_BYTES, VERSION};
        request.validate(&ctx.policy)?;
        let command = updates::command(request)?;
        let id = self
            .source_id
            .as_deref()
            .ok_or("source.selection_required")?;
        let (digest, module) = self.compile_cached(wasm)?;
        let (review, features) = self.review(&module, ctx, Some(&digest))?;
        if review.manifest.id != id {
            return Err("source.stale".into());
        }
        if features.extractor_only()
            || !features
                .enabled
                .iter()
                .any(|entry| entry.id == ID && entry.version == VERSION)
        {
            return Err("source.unsupported".into());
        }
        ctx.http_cache.bind_owner(id, &digest)?;
        let bytes = self.invoke_active(&module, Some(&digest), &command, ctx, MAX_REPLY_BYTES)?;
        updates::checked_response(&bytes, request, &ctx.policy)
    }

    fn execute_bound(
        &self,
        module: &Module,
        digest: Option<&str>,
        request: &SourceRequest,
        ctx: &mut SourceContext,
    ) -> Result<SourceResponse, String> {
        if let Some((id, expected)) = ctx.http_cache.owner() {
            if digest != Some(expected) {
                return Err("source.stale".into());
            }
            if self.source_id.is_none() {
                return self
                    .for_source(id)?
                    .execute_bound(module, digest, request, ctx);
            }
            if self.source_id.as_deref() != Some(id) {
                return Err(crate::repository::SOURCE_ID_MISMATCH.into());
            }
        }
        if let (Some(id), Some(digest)) = (self.source_id.as_deref(), digest) {
            ctx.http_cache.bind_owner(id, digest)?;
        }
        if matches!(request, SourceRequest::Manifest) {
            let (review, _) = self.review(module, ctx, digest)?;
            return Ok(SourceResponse::Manifest {
                manifest: review.manifest,
            });
        }
        // All ABI 1 entry points, including raw Module and prepared handles,
        // pass here. A cache miss requires an offline review. Recheck the
        // selection and current grants even when returning an empty list.
        let (extractor_only, optional_covers, illustrated) = match self.cached_contract(digest) {
            Some(contract) if !contract.extractor_only => {
                (false, contract.optional_covers, contract.illustrated)
            }
            _ => {
                let (_, features) = self.review(module, ctx, digest)?;
                (
                    features.extractor_only(),
                    features.optional_covers(),
                    features
                        .enabled
                        .iter()
                        .any(|f| f.id == content::ILLUSTRATED_ID && f.version == 1),
                )
            }
        };
        if extractor_only {
            return match request {
                SourceRequest::Listings => Ok(SourceResponse::Listings {
                    listings: Vec::new(),
                }),
                SourceRequest::Filters => Ok(SourceResponse::Filters {
                    filters: Vec::new(),
                }),
                _ => Err("source.unsupported".into()),
            };
        }
        // An interactive return belongs to the exact guest command, including
        // book, chapter, query, cursor and filters. Never make it a URL-only hit.
        let origin = ctx
            .policy
            .approved_origins
            .first()
            .filter(|o| self.library_keys && illustrated && o.starts_with("https://"))
            .cloned();
        let guest = origin
            .as_deref()
            .and_then(|o| library_keys::guest(request, o));
        let request = guest.as_ref().unwrap_or(request);
        ctx.http_cache.start_read(request)?;
        // Only active, installed reader commands get a fallback budget.
        // Background downloads already have resumable, job-level recovery.
        let mut active = self.clone();
        active.foreground_read = matches!(
            request,
            SourceRequest::BookDetails { .. }
                | SourceRequest::Chapters { .. }
                | SourceRequest::ChapterContent { .. }
        ) && self.source_id.is_some()
            && self.access.as_deref().is_some_and(http::Access::foreground);
        let bytes = active.invoke_active(module, digest, request, ctx, MAX_GUEST_PAYLOAD);
        ctx.http_cache.end_read();
        let mut response: SourceResponse =
            serde_json::from_slice(&bytes?).map_err(|_| INVALID_RESPONSE)?;
        if let SourceResponse::Error { message } = response {
            if message == "source.unsupported" && self.source_id.is_none() {
                return Err(self.bare_error(module, digest, ctx));
            }
            let error = guest_error(&message, &ctx.policy);
            return Err(interrupted_read(request, ctx, error));
        }
        if optional_covers {
            retain_catalog_covers(&mut response, &ctx.policy);
        }
        if let Some(origin) = origin {
            library_keys::project(&mut response, &origin)?;
        }
        Ok(response)
    }

    /// Review the exact module without exposing settings, grants or cookies.
    pub fn inspect_contract(
        &self,
        wasm_bytes: &[u8],
        ctx: &SourceContext,
    ) -> Result<(ManifestReview, Negotiation), String> {
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        self.review(&module, ctx, Some(&digest))
    }

    pub fn inspect_media(
        &self,
        wasm_bytes: &[u8],
        ctx: &SourceContext,
    ) -> Result<ManifestReview, String> {
        self.inspect_contract(wasm_bytes, ctx)
            .map(|(review, _)| review)
    }

    /// Also used by standalone clients that need to distinguish skipped features.
    pub fn inspect_capabilities(
        &self,
        wasm_bytes: &[u8],
        ctx: &SourceContext,
    ) -> Result<Negotiation, String> {
        self.inspect_contract(wasm_bytes, ctx)
            .map(|(_, capabilities)| capabilities)
    }

    /// One bounded work page, part or asset. Even a deferred asset lookup
    /// runs offline. Fetching a returned URL requires a fresh host decision.
    pub fn content(
        &self,
        wasm_bytes: &[u8],
        request: &content::Request,
        ctx: &SourceContext,
    ) -> Result<content::Response, String> {
        let command = content::command(request)?;
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        let (_, contract) = self.review(&module, ctx, Some(&digest))?;
        if !contract
            .enabled
            .iter()
            .any(|entry| entry.id == content::ID && entry.version == content::VERSION)
        {
            return Err("source.unsupported".into());
        }
        let enabled = |name: &str| {
            contract
                .enabled
                .iter()
                .any(|entry| entry.id == name && entry.version == content::VERSION)
        };
        let lookup = if contract.extractor_only() {
            content::Lookup::extractor(request)?
        } else {
            content::Lookup::Offline {
                illustrated: enabled(content::ILLUSTRATED_ID),
                playback: enabled(content::PLAYBACK_INDEX_ID),
            }
        };
        let bytes = self
            .invoke(
                &module,
                &command,
                &mut ctx.without_session(),
                content::MAX_REPLY_BYTES,
                Some(&digest),
            )
            .map_err(|error| {
                if error == media::LIMIT {
                    content::LIMIT.to_owned()
                } else {
                    error
                }
            })?;
        let lookup = lookup.with_choices(enabled(crate::capabilities::EXTRACTOR_CHOICES));
        let mut response = content::checked_response(&bytes, request, &ctx.policy, lookup)?;
        crate::dependencies::require_routing(
            &response,
            lookup,
            enabled(crate::capabilities::EXTRACTOR_ROUTING),
        )?;
        crate::broadcast::require(
            &response.work,
            contract.enabled.iter().any(|entry| {
                entry.id == crate::broadcast::ID && entry.version == crate::broadcast::VERSION
            }),
        )?;
        crate::storyboard::apply(
            &mut response.work,
            contract.enabled.iter().any(|entry| {
                entry.id == crate::storyboard::ID && entry.version == crate::storyboard::VERSION
            }),
            &ctx.policy,
        );
        Ok(response)
    }

    /// The caller must pin a single approved source or extractor and supply
    /// its own policy. Listing, inspection and ordinary content stay offline.
    pub fn resolve_content(
        &self,
        wasm: &[u8],
        request: &content::Request,
        ctx: &mut SourceContext,
    ) -> Result<content::Response, String> {
        self.resolve_selected(wasm, request, ctx, false, None, None)
    }

    /// Resolve one page of the explicitly reviewed playback catalog. The caller
    /// binds the offline marker, work and grant across pages. A mixed-role guest
    /// cannot substitute an extractor or illustrated operation for this request.
    pub fn resolve_playback_index(
        &self,
        wasm: &[u8],
        request: &content::Request,
        ctx: &mut SourceContext,
    ) -> Result<content::Response, String> {
        if request.part_key.is_some() || request.asset_key.is_some() {
            return Err("source.permission".into());
        }
        self.resolve_selected(wasm, request, ctx, true, None, None)
    }

    /// Resolve one registered extractor under its own temporary context.
    /// The catalog's jar, service grants and actor settings are unavailable.
    pub fn resolve_playback_extractor(
        &self,
        wasm: &[u8],
        request: &content::Request,
        ctx: &SourceContext,
        session: &PlaybackSession,
    ) -> Result<content::Response, String> {
        if request.part_key.is_some() || request.asset_key.is_some() {
            return Err("source.permission".into());
        }
        self.resolve_selected(wasm, request, ctx, false, None, Some(session))
    }

    /// Resolve a catalog or one server under a separate, reader-approved
    /// service grant. The caller pins the installation and service revision.
    pub fn resolve_playback_service(
        &self,
        wasm: &[u8],
        request: &content::Request,
        ctx: &SourceContext,
        access: PlaybackAccess<'_>,
    ) -> Result<content::Response, String> {
        if request.part_key.is_some() || request.asset_key.is_some() {
            return Err("source.permission".into());
        }
        let index = matches!(&access, PlaybackAccess::Index(_));
        self.resolve_selected(wasm, request, ctx, index, Some(access), None)
    }

    /// A caller-approved provider invocation. Only a negotiated provider
    /// may use this session and only for its selected, exact work handle.
    pub fn resolve_playback_provider(
        &self,
        wasm: &[u8],
        request: &content::Request,
        ctx: &SourceContext,
        title: Option<&str>,
        session: &PlaybackSession,
    ) -> Result<content::Response, String> {
        if request.part_key.is_some() || request.asset_key.is_some() {
            return Err("source.permission".into());
        }
        self.resolve_selected(
            wasm,
            request,
            ctx,
            false,
            Some(PlaybackAccess::Provider { title }),
            Some(session),
        )
    }

    fn resolve_selected(
        &self,
        wasm: &[u8],
        request: &content::Request,
        ctx: &SourceContext,
        playback: bool,
        access: Option<PlaybackAccess<'_>>,
        session: Option<&PlaybackSession>,
    ) -> Result<content::Response, String> {
        let command = content::resolve_command(request)?;
        let id = self
            .source_id
            .as_deref()
            .ok_or("source.selection_required")?;
        // Share the selected module, transport and rate schedule only. A
        // caller's authenticated host must not lend its account to a resolver.
        let mut resolver = Self {
            access: None,
            webview: None,
            ..self.clone()
        };
        let index_settings = &ctx.settings;
        let mut ctx = SourceContext::for_resolution(
            ctx.policy.clone(),
            Arc::clone(&ctx.cancelled),
            ctx.limits.clone(),
        );
        let (digest, module) = self.compile_cached(wasm)?;
        let (review, features) = resolver.review(&module, &ctx, Some(&digest))?;
        let enabled = |name: &str| {
            features
                .enabled
                .iter()
                .any(|entry| entry.id == name && entry.version == content::VERSION)
        };
        if review.manifest.id != id || ctx.policy.approved_origins.is_empty() {
            return Err("source.permission".into());
        }
        if !enabled(content::ID) || !enabled(content::RESOLVE_ID) {
            return Err("source.unsupported".into());
        }
        let provider = matches!(&access, Some(PlaybackAccess::Provider { .. }));
        let steps = provider
            && enabled(crate::capabilities::PLAYBACK_STEPS)
            && playback::step_handle(&request.work_key);
        let lookup = if playback::subtitle_request(
            request,
            access.as_ref(),
            enabled(crate::capabilities::SUBTITLE_PROVIDERS),
        )? {
            ctx.limits.max_requests = ctx.limits.max_requests.min(2);
            content::Lookup::SubtitleProvider
        } else if provider {
            if !enabled(crate::capabilities::PLAYBACK_PROVIDERS) {
                return Err("source.unsupported".into());
            }
            if steps && enabled(crate::capabilities::PLAYBACK_EDITIONS) {
                content::Lookup::Editions
            } else {
                content::Lookup::Provider
            }
        } else if enabled(crate::capabilities::PLAYBACK_PROVIDERS)
            && content::playback_provider_key(&request.work_key).is_some()
        {
            // A provider handle must never fall through to ordinary link
            // extraction with the broader catalog grant.
            return Err("source.permission".into());
        } else if playback {
            if !enabled(content::PLAYBACK_INDEX_ID) || features.extractor_only() {
                return Err("source.unsupported".into());
            }
            if enabled(crate::capabilities::PLAYBACK_SERVICES) {
                content::Lookup::ResolvePlaybackServices
            } else {
                content::Lookup::ResolvePlayback
            }
        } else if features.extractor_only()
            || enabled(content::PLAYBACK_LINKS_ID)
                && content::playback_handle(&request.work_key)
                && request.part_key.is_none()
                && request.asset_key.is_none()
        {
            // A same-source links callback has the same terminal-only output
            // contract as an independent extractor. It has no ambient account.
            content::Lookup::extractor(request)?
        } else if request.asset_key.is_some() || enabled("source.extractor") {
            content::Lookup::Standard
        } else if enabled(content::ILLUSTRATED_ID) {
            content::Lookup::ResolveIllustrated
        } else if request.part_key.is_none() && enabled(content::PLAYBACK_INDEX_ID) {
            // The generic author command can infer playback only when it is
            // the sole supported work-level role, before invoking the guest.
            if enabled(crate::capabilities::PLAYBACK_SERVICES) {
                content::Lookup::ResolvePlaybackServices
            } else {
                content::Lookup::ResolvePlayback
            }
        } else {
            return Err("source.permission".into());
        };
        // The CLI and installed reader use the same boundary. A server
        // selection or extractor must never inherit catalog preferences.
        if matches!(lookup, content::Lookup::ResolvePlaybackServices)
            && enabled(crate::capabilities::PLAYBACK_SWITCHES)
            && let Some(schema) = self.schema(&module, &digest, &ctx)?
        {
            ctx.settings = schema.playback_switches(index_settings);
        }
        let response_policy = ctx.policy.clone();
        let extractor_session = session.filter(|_| access.is_none());
        if extractor_session.is_none()
            && features.enabled.iter().any(|feature| {
                feature.id == crate::capabilities::EXTRACTOR_CONTEXT && feature.required
            })
        {
            // An older direct caller cannot substitute anonymous content for
            // an extractor which requires an active scoped invocation.
            return Err("source.permission".into());
        }
        if let Some(scoped) = extractor_session {
            if !features.extractor_only()
                || !enabled(crate::capabilities::EXTRACTOR_CONTEXT)
                || ctx.policy.allow_loopback
                || !lookup.selected_extractor()
                || scoped.has_exchange()
                || scoped.temporary_cookies() != enabled("host.http.cookies")
            {
                return Err("source.permission".into());
            }
            let origin = ctx
                .policy
                .approved_origins
                .iter()
                .find(|site| scoped.authorizes_extractor(id, &digest, &request.work_key, site))
                .cloned()
                .ok_or("source.permission")?;
            // A reviewed CDN may occur in the response, but cannot receive
            // the selected service key, cookie or private request headers.
            ctx.policy = NetworkPolicy::strict(vec![origin]);
            ctx.limits.max_requests = ctx.limits.max_requests.min(2);
            ctx.limits.max_redirects = 0;
            resolver.transport = playback::provider(
                Arc::clone(&resolver.transport),
                &ctx.policy,
                Arc::clone(&ctx.cancelled),
                Some(scoped.clone()),
                false,
            )?;
        }
        if let Some(access) = access {
            if !enabled(crate::capabilities::PLAYBACK_SERVICES) || features.extractor_only() {
                return Err("source.unsupported".into());
            }
            match access {
                PlaybackAccess::Index(services) => {
                    if services.len() > 2 || content::playback_handle(&request.work_key) {
                        return Err("source.permission".into());
                    }
                    for &(slot, origin) in services {
                        let url = crate::policy::validate_public_https_url(origin)
                            .map_err(|_| "source.permission")?;
                        if !matches!(slot, 1 | 2)
                            || NetworkPolicy::reviewable_origin(&url).as_deref() != Ok(origin)
                        {
                            return Err("source.permission".into());
                        }
                        let name = url.domain().ok_or("source.permission")?;
                        ctx.settings
                            .insert(format!("playback.service.{slot}"), name.into());
                    }
                }
                PlaybackAccess::Selected { slot, manifest } => {
                    if !matches!(slot, 1 | 2)
                        || !content::playback_handle(&request.work_key)
                        || ctx.policy.allow_loopback
                        || !ctx.policy.cover_origins.is_empty()
                        || ctx.policy.approved_origins.len() > 7
                    {
                        return Err("source.permission".into());
                    }
                    let url = ctx
                        .policy
                        .validate_cached_url(manifest, false)
                        .map_err(|_| "source.permission")?;
                    let origin =
                        NetworkPolicy::reviewable_origin(&url).map_err(|_| "source.permission")?;
                    if ctx.policy.approved_origins.first() != Some(&origin) {
                        return Err("source.permission".into());
                    }
                    let origins = serde_json::to_string(&ctx.policy.approved_origins)
                        .map_err(|_| INVALID_RESPONSE)?;
                    ctx.settings
                        .insert("playback.manifest".into(), manifest.into());
                    ctx.settings.insert("playback.origins".into(), origins);
                    // Media origins may be returned to the player. They are
                    // never request origins for the resolver itself.
                    ctx.policy = NetworkPolicy::strict(vec![origin]);
                    ctx.limits.max_redirects = 0;
                    let target = request
                        .work_key
                        .strip_prefix(&format!("links.v1.svc.{slot}."))
                        .ok_or("source.permission")?;
                    resolver.transport = playback::scoped(
                        Arc::clone(&resolver.transport),
                        manifest,
                        target,
                        Arc::clone(&ctx.cancelled),
                    )?;
                }
                PlaybackAccess::Provider { title } => {
                    let key = content::playback_provider_key(&request.work_key)
                        .ok_or("source.permission")?;
                    if request.cursor.is_some()
                        || title.is_some_and(|value| !playback_provider_title(value))
                    {
                        return Err("source.permission".into());
                    }
                    if let Some(session) = session {
                        let [origin] = ctx.policy.approved_origins.as_slice() else {
                            return Err("source.permission".into());
                        };
                        if !enabled(crate::capabilities::PLAYBACK_CONTEXT)
                            || session.temporary_cookies() && !enabled("host.http.cookies")
                            || session.has_exchange()
                                && !enabled(crate::capabilities::PLAYBACK_EXCHANGE)
                            || !session.authorizes(id, &digest, &request.work_key, origin)
                        {
                            return Err("source.permission".into());
                        }
                        if session.has_exchange() {
                            resolver.access = Some(Arc::new(session.clone()));
                        }
                    }
                    resolver.transport = playback::provider(
                        Arc::clone(&resolver.transport),
                        &ctx.policy,
                        Arc::clone(&ctx.cancelled),
                        session.cloned(),
                        steps,
                    )?;
                    // A reviewed session keeps its two-request budget. An
                    // anonymous lookup of a trusted provider can search, open
                    // the article and retry a moved site at its new address.
                    let budget = if steps {
                        playback::STEP_LIMIT
                    } else if session.is_some() {
                        2
                    } else {
                        playback::LOOKUP_LIMIT
                    };
                    ctx.limits.max_requests = ctx.limits.max_requests.min(budget);
                    ctx.limits.max_redirects = 0;
                    ctx.settings.insert("playback.provider".into(), key.into());
                    if let Some(title) = title {
                        ctx.settings.insert("playback.title".into(), title.into());
                    }
                }
            }
        }
        ctx.http_cache.bind_owner(id, &digest)?;
        let hints = if playback && enabled(crate::capabilities::INDEX_CONTINUATIONS) {
            self.index_page
                .as_ref()
                .map(|page| page.take_hints(&mut ctx).map(|scope| (page, scope)))
                .transpose()?
        } else {
            None
        };
        // Only pass a hint back to its own illustrated selection. This is
        // invocation state, never a persisted preference or another resolver's
        // input. Project schema defaults before adding the ephemeral hint.
        let cursor_key = crate::capabilities::ILLUSTRATED_CURSOR;
        let cursor = index_settings.get(cursor_key).filter(|raw| {
            !provider
                && !playback
                && !features.extractor_only()
                && !enabled("source.extractor")
                && request.part_key.is_some()
                && enabled(crate::capabilities::ILLUSTRATED_INDEX_HINT)
                && crate::capabilities::illustrated_index_hint(raw)
        });
        if let Some(value) = cursor {
            if let Some(schema) = self.schema(&module, &digest, &ctx)? {
                ctx.settings = schema.project(&ctx.settings)?;
            }
            ctx.settings.insert(cursor_key.to_owned(), value.clone());
        }
        let bytes = if provider
            || lookup == content::Lookup::SubtitleProvider
            || extractor_session.is_some()
            || cursor.is_some()
        {
            // Schema defaults and aliases must not replace a reviewed title
            // or introduce unreviewed settings into this isolated invocation.
            resolver.invoke(
                &module,
                &command,
                &mut ctx,
                content::MAX_REPLY_BYTES,
                Some(&digest),
            )
        } else {
            resolver.invoke_active(
                &module,
                Some(&digest),
                &command,
                &mut ctx,
                content::MAX_REPLY_BYTES,
            )
        }
        .map_err(|error| {
            if error == media::LIMIT {
                content::LIMIT.to_owned()
            } else {
                error
            }
        })?;
        let choices = enabled(crate::capabilities::EXTRACTOR_CHOICES);
        let lookup = if lookup.selected_extractor() && features.public_stream_extractor() {
            content::Lookup::OnlineExtractor { choices }
        } else {
            lookup.with_choices(choices)
        };
        let mut response = content::checked_response(&bytes, request, &response_policy, lookup)?;
        crate::dependencies::require_routing(
            &response,
            lookup,
            enabled(crate::capabilities::EXTRACTOR_ROUTING),
        )?;
        crate::broadcast::require(&response.work, enabled(crate::broadcast::ID))?;
        crate::storyboard::apply(
            &mut response.work,
            enabled(crate::storyboard::ID),
            &response_policy,
        );
        if response.next_cursor.is_some()
            && let Some((page, scope)) = hints
        {
            page.keep_hints(scope, &mut ctx)?;
        }
        Ok(response)
    }

    /// Descriptors only. Re-negotiate against this same module at every call.
    pub fn media(
        &self,
        wasm_bytes: &[u8],
        request: &Request,
        ctx: &SourceContext,
    ) -> Result<Response, String> {
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        let (review, features) = self.review(&module, ctx, Some(&digest))?;
        if features.extractor_only() {
            return Err("source.unsupported".into());
        }
        media::resolve(review.media.as_ref(), request, &ctx.policy, || {
            let command = Command {
                op: Operation::Media,
                version: VERSION,
                request: request.clone(),
            };
            self.invoke(
                &module,
                &command,
                &mut ctx.without_session(),
                media::MAX_REPLY_BYTES,
                Some(&digest),
            )
        })
    }

    /// The caller rechecks the linked book revision and installation on apply.
    /// Supplied documents may use the host HTML functions but no session or IO.
    pub fn parse_book_page(
        &self,
        wasm_bytes: &[u8],
        book_key: &str,
        document: &crate::page::Document,
        action: omnira_source_sdk::page::Action,
        ctx: &SourceContext,
    ) -> Result<SourceResponse, String> {
        let (digest, module) = self.compile_cached(wasm_bytes)?;
        let (review, features) = self.review(&module, ctx, Some(&digest))?;
        if features.extractor_only() {
            return Err("source.unsupported".into());
        }
        let command = document.command(book_key, action, &review, &ctx.policy)?;
        let reply = self
            .invoke(
                &module,
                &command,
                &mut ctx.without_session(),
                crate::page::MAX_BYTES,
                Some(&digest),
            )
            .map_err(|error| {
                if error == media::LIMIT {
                    "page.limit".to_string()
                } else {
                    error
                }
            })?;
        crate::page::checked_response(&reply, &command, &ctx.policy)
    }

    fn invoke_raw(
        &self,
        module: &Module,
        request: &impl serde::Serialize,
        ctx: &mut SourceContext,
        max_reply: usize,
        digest: Option<&str>,
    ) -> Result<Vec<u8>, String> {
        let started_at = Instant::now();
        ctx.check_alive(started_at)?;

        let max_memory_bytes = ctx.limits.max_memory_bytes;
        let max_fuel = ctx.limits.max_fuel;
        let symbols = AbiSymbols::for_module(module);
        let state = CallState {
            symbols,
            limiter: StoreLimiter { max_memory_bytes },
            host: self,
            module,
            digest,
            http_contract: None,
            transport: self.transport.as_ref(),
            ctx,
            html: HtmlTable::new(),
            projection: None,
            requests_made: 0,
            read_retries: if self.foreground_read {
                http::READ_RETRIES
            } else {
                0
            },
            started_at,
        };

        let mut store = Store::new(&self.engine, state);
        store.limiter(|s| &mut s.limiter);
        store
            .set_fuel(max_fuel)
            .map_err(|e| format!("failed setting WASM fuel: {e}"))?;

        let mut linker = Linker::<CallState<'_>>::new(&self.engine);
        register_host_imports(&mut linker, symbols.host)?;

        let instance = linker
            .instantiate_and_start(&mut store, module)
            .map_err(|e| map_trap_error("failed instantiating WASM module", e))?;

        let abi_fn = instance
            .get_typed_func::<(), u32>(&store, symbols.version)
            .map_err(|_| format!("WASM module missing {} export", symbols.version))?;
        let abi = abi_fn
            .call(&mut store, ())
            .map_err(|e| map_trap_error("ABI check failed", e))?;
        if abi != ABI_VERSION {
            return Err(format!(
                "unsupported source ABI version {abi} (expected {ABI_VERSION})"
            ));
        }

        let payload =
            serde_json::to_vec(request).map_err(|e| format!("failed encoding request: {e}"))?;
        let (in_ptr, in_len) = write_guest_bytes(&mut store, &instance, &payload)?;

        let call_fn = instance
            .get_typed_func::<(i32, i32), i64>(&store, symbols.call)
            .map_err(|_| format!("WASM module missing {} export", symbols.call))?;
        let packed = call_fn
            .call(&mut store, (in_ptr, in_len))
            .map_err(|e| map_trap_error("source execution failed", e))?;

        if let Ok(dealloc) = instance.get_typed_func::<(i32, i32), ()>(&store, symbols.dealloc) {
            let _ = dealloc.call(&mut store, (in_ptr, in_len));
        }

        let (out_ptr, out_len) = unpack_ptr_len(packed);
        store.data().check_alive()?;
        if max_reply < MAX_GUEST_PAYLOAD && out_len > 0 && out_len as usize > max_reply {
            return Err(media::LIMIT.into());
        }
        read_guest_bytes(&store, &instance, out_ptr, out_len)
    }

    pub fn inspect_manifest(
        &self,
        wasm_bytes: &[u8],
        ctx: &mut SourceContext,
    ) -> Result<SourceManifest, String> {
        match self.execute(wasm_bytes, &SourceRequest::Manifest, ctx)? {
            SourceResponse::Manifest { manifest } => Ok(manifest),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn listings(
        &self,
        wasm_bytes: &[u8],
        ctx: &mut SourceContext,
    ) -> Result<Vec<Listing>, String> {
        match self.execute(wasm_bytes, &SourceRequest::Listings, ctx)? {
            SourceResponse::Listings { listings } => Ok(listings),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn filters(
        &self,
        wasm_bytes: &[u8],
        ctx: &mut SourceContext,
    ) -> Result<Vec<FilterDef>, String> {
        match self.execute(wasm_bytes, &SourceRequest::Filters, ctx)? {
            SourceResponse::Filters { filters } => Ok(filters),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn book_list(
        &self,
        wasm_bytes: &[u8],
        listing_id: impl Into<String>,
        page: u32,
        filters: Vec<FilterValue>,
        ctx: &mut SourceContext,
    ) -> Result<BookPage, String> {
        match self.execute(
            wasm_bytes,
            &SourceRequest::BookList {
                listing_id: listing_id.into(),
                page,
                filters,
            },
            ctx,
        )? {
            SourceResponse::BookPage { page } => Ok(page),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn search(
        &self,
        wasm_bytes: &[u8],
        query: impl Into<String>,
        page: u32,
        filters: Vec<FilterValue>,
        ctx: &mut SourceContext,
    ) -> Result<BookPage, String> {
        match self.execute(
            wasm_bytes,
            &SourceRequest::Search {
                query: query.into(),
                page,
                filters,
            },
            ctx,
        )? {
            SourceResponse::BookPage { page } => Ok(page),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn book_details(
        &self,
        wasm_bytes: &[u8],
        book_key: impl Into<String>,
        ctx: &mut SourceContext,
    ) -> Result<BookDetails, String> {
        match self.execute(
            wasm_bytes,
            &SourceRequest::BookDetails {
                book_key: book_key.into(),
            },
            ctx,
        )? {
            SourceResponse::BookDetails { details } => Ok(details),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn chapters(
        &self,
        wasm_bytes: &[u8],
        book_key: impl Into<String>,
        page: Option<u32>,
        ctx: &mut SourceContext,
    ) -> Result<ChapterPage, String> {
        match self.execute(
            wasm_bytes,
            &SourceRequest::Chapters {
                book_key: book_key.into(),
                page,
            },
            ctx,
        )? {
            SourceResponse::ChapterPage { page } => Ok(page),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn chapter_content(
        &self,
        wasm_bytes: &[u8],
        chapter_key: impl Into<String>,
        ctx: &mut SourceContext,
    ) -> Result<Vec<ChapterPageContent>, String> {
        match self.execute(
            wasm_bytes,
            &SourceRequest::ChapterContent {
                chapter_key: chapter_key.into(),
            },
            ctx,
        )? {
            SourceResponse::ChapterContent { pages } => Ok(pages),
            _ => Err(INVALID_RESPONSE.into()),
        }
    }

    pub fn fetch_cover(&self, url: &str, ctx: &mut SourceContext) -> Result<Vec<u8>, String> {
        let mut broker = HttpBroker::new(self.transport.as_ref(), &ctx.policy, &mut ctx.cookies)
            .with_limits(
                ctx.limits.deadline,
                ctx.limits.max_response_bytes,
                ctx.limits.max_redirects,
            )
            .with_user_agent(ctx.user_agent.as_deref());
        broker.fetch_cover(url)
    }
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    let mut hex = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{byte:02x}");
    }
    hex
}

fn map_trap_error(prefix: &str, err: wasmi::Error) -> String {
    // Only a typed VM trap identifies a spent CPU budget. Other traps
    // retain their stage for the CLI and must not become guest error codes.
    if err.as_trap_code() == Some(wasmi::TrapCode::OutOfFuel) {
        "source.limit".into()
    } else {
        format!("{prefix}: {err}")
    }
}

fn write_guest_bytes(
    store: &mut Store<CallState<'_>>,
    instance: &wasmi::Instance,
    bytes: &[u8],
) -> Result<(i32, i32), String> {
    if bytes.is_empty() {
        return Ok((0, 0));
    }
    if bytes.len() > MAX_GUEST_PAYLOAD {
        return Err("host payload exceeds guest memory transfer limit".into());
    }
    let alloc = instance
        .get_typed_func::<i32, i32>(&*store, store.data().symbols.alloc)
        .map_err(|_| format!("WASM module missing {} export", store.data().symbols.alloc))?;
    let len = i32::try_from(bytes.len()).map_err(|_| "payload too large".to_string())?;
    let ptr = alloc
        .call(&mut *store, len)
        .map_err(|e| map_trap_error("guest allocation failed", e))?;
    if ptr == 0 {
        return Err("guest allocation returned null".into());
    }
    let memory = instance
        .get_memory(&*store, "memory")
        .ok_or_else(|| "WASM module missing memory export".to_string())?;
    memory
        .write(&mut *store, ptr as u32 as usize, bytes)
        .map_err(|e| format!("failed writing guest memory: {e}"))?;
    Ok((ptr, len))
}

fn read_guest_bytes(
    store: &Store<CallState<'_>>,
    instance: &wasmi::Instance,
    ptr: i32,
    len: i32,
) -> Result<Vec<u8>, String> {
    if ptr == 0 || len <= 0 {
        return Ok(Vec::new());
    }
    let size = usize::try_from(len).map_err(|_| "negative guest length".to_string())?;
    if size > MAX_GUEST_PAYLOAD {
        return Err("guest payload exceeds limit".into());
    }
    let memory = instance
        .get_memory(store, "memory")
        .ok_or_else(|| "WASM module missing memory export".to_string())?;
    let mut buf = vec![0u8; size];
    memory
        .read(store, ptr as u32 as usize, &mut buf)
        .map_err(|e| format!("failed reading guest memory: {e}"))?;
    Ok(buf)
}

fn read_caller_bytes(
    caller: &Caller<'_, CallState<'_>>,
    ptr: i32,
    len: i32,
) -> Result<Vec<u8>, String> {
    if ptr == 0 || len <= 0 {
        return Ok(Vec::new());
    }
    let size = usize::try_from(len).map_err(|_| "negative guest length".to_string())?;
    if size > MAX_GUEST_PAYLOAD {
        return Err("guest payload exceeds limit".into());
    }
    let memory = caller
        .get_export("memory")
        .and_then(|e| e.into_memory())
        .ok_or_else(|| "WASM module missing memory export".to_string())?;
    let mut buf = vec![0u8; size];
    memory
        .read(caller, ptr as u32 as usize, &mut buf)
        .map_err(|e| format!("failed reading guest memory: {e}"))?;
    Ok(buf)
}

fn write_caller_bytes(caller: &mut Caller<'_, CallState<'_>>, bytes: &[u8]) -> i64 {
    if bytes.is_empty() || bytes.len() > MAX_GUEST_PAYLOAD {
        return 0;
    }
    let Some(alloc) = caller
        .get_export(caller.data().symbols.alloc)
        .and_then(|e| e.into_func())
        .and_then(|f| f.typed::<i32, i32>(&*caller).ok())
    else {
        return 0;
    };
    let Ok(len) = i32::try_from(bytes.len()) else {
        return 0;
    };
    let Ok(ptr) = alloc.call(&mut *caller, len) else {
        return 0;
    };
    if ptr == 0 {
        return 0;
    }
    let Some(memory) = caller.get_export("memory").and_then(|e| e.into_memory()) else {
        return 0;
    };
    if memory
        .write(&mut *caller, ptr as u32 as usize, bytes)
        .is_err()
    {
        return 0;
    }
    pack_ptr_len(ptr, len)
}

fn encode_json_to_guest<T: serde::Serialize>(
    caller: &mut Caller<'_, CallState<'_>>,
    value: &T,
) -> i64 {
    match serde_json::to_vec(value) {
        Ok(bytes) => write_caller_bytes(caller, &bytes),
        Err(_) => 0,
    }
}

fn http_error(caller: &mut Caller<'_, CallState<'_>>, message: &str) -> i64 {
    encode_json_to_guest(caller, &Result::<(), _>::Err(guest_code(message)))
}

fn extended_request(state: &mut CallState<'_>, bytes: &[u8]) -> Result<http::Reply, String> {
    let contract = state.http_contract()?.clone();
    let mut execution = http::Execution {
        contract: &contract,
        access: state.host.access.as_deref(),
        transport: state.transport,
        schedule: &state.host.schedule,
        policy: &state.ctx.policy,
        limits: &state.ctx.limits,
        started: state.started_at,
        cancelled: &state.ctx.cancelled,
        requests: &mut state.requests_made,
        read_retries: &mut state.read_retries,
    };
    let reply = execution.dispatch(bytes);
    // A reviewed, host-issued session expiry is a separate cookie-only
    // handoff. It must not require a public document import.
    if contract.isolated_browser
        && let Err(error) = &reply
        && let Some(page) = parse_webview_required(error)
    {
        state.ctx.http_cache.browser_request = Some(browser_request(&page));
    }
    reply
}

fn register_host_imports(
    linker: &mut Linker<CallState<'_>>,
    namespace: &'static str,
) -> Result<(), String> {
    linker
        .func_wrap(
            namespace,
            "http_request",
            |mut caller: Caller<'_, CallState<'_>>, ptr: i32, len: i32| -> i64 {
                #[derive(serde::Deserialize)]
                struct Route {
                    #[serde(default)]
                    op: String,
                    version: Option<u32>,
                    #[serde(default)]
                    name: String,
                }
                // Consume even on malformed requests. Never carry a selection
                // into a different call after an error or another operation.
                let mut projection = caller.data_mut().projection.take();
                if caller.data().ctx.cancelled.load(Ordering::Relaxed) {
                    return http_error(&mut caller, "source.cancelled");
                }
                if caller.data().started_at.elapsed() >= caller.data().ctx.limits.deadline {
                    return http_error(&mut caller, "source.timeout");
                }
                let Ok(req_bytes) = read_caller_bytes(&caller, ptr, len) else {
                    return http_error(&mut caller, "source.limit");
                };
                let Ok(route) = serde_json::from_slice::<Route>(&req_bytes) else {
                    return http_error(&mut caller, INVALID_RESPONSE);
                };
                match (route.op.as_str(), route.version) {
                    ("contract", Some(1)) => {
                        // Pure compatibility probe, including while manifest IO is
                        // disabled. This never consults permissions or credentials.
                        let answer = crate::capabilities::probe(&req_bytes);
                        return encode_json_to_guest(&mut caller, &answer);
                    }
                    ("pagination", Some(1)) => {
                        let owner = caller
                            .data_mut()
                            .http_contract()
                            .ok()
                            .and_then(http::Contract::continuation_owner)
                            .map(|(id, digest)| (id.to_owned(), digest.to_owned()));
                        let Some((id, digest)) = owner else {
                            return http_error(&mut caller, "source.permission");
                        };
                        let answer = caller
                            .data_mut()
                            .ctx
                            .http_cache
                            .continuations
                            .exchange(&id, &digest, &req_bytes);
                        return encode_json_to_guest(&mut caller, &answer);
                    }
                    ("utility", Some(1)) if route.name == "json_projection" => {
                        let state = caller.data_mut();
                        let Some(version) = state
                            .http_contract()
                            .ok()
                            .filter(|c| !c.enabled)
                            .and_then(|c| c.json_projection)
                        else {
                            return http_error(&mut caller, "source.permission");
                        };
                        let answer = projection::Fields::parse(&req_bytes, version).map(|fields| {
                            state.projection = Some(fields);
                            true
                        });
                        return encode_json_to_guest(&mut caller, &answer);
                    }
                    ("utility", Some(1)) => {
                        return match crate::utilities::dispatch(
                            &req_bytes,
                            &mut caller.data_mut().html,
                        ) {
                            Ok(bytes) => write_caller_bytes(&mut caller, &bytes),
                            Err(error) => http_error(&mut caller, &error),
                        };
                    }
                    ("request", Some(2)) | ("events" | "websocket" | "session_get", Some(1)) => {
                        let reply = extended_request(caller.data_mut(), &req_bytes);
                        return encode_json_to_guest(&mut caller, &reply);
                    }
                    ("", None) => {}
                    _ => return http_error(&mut caller, "source.unsupported"),
                }
                let result: Result<omnira_source_sdk::protocol::HostHttpResponse, String> =
                    (|| {
                        let req: HostHttpRequest =
                            serde_json::from_slice(&req_bytes).map_err(|_| INVALID_RESPONSE)?;
                        let state = caller.data_mut();
                        if let Some(capture) = state.host.chapter_page.as_deref() {
                            if projection.is_some()
                                || !req.method.eq_ignore_ascii_case("GET")
                                || req.body.as_deref().is_some_and(|s| !s.is_empty())
                            {
                                return Err("source.permission".into());
                            }
                            return capture.read(&req.url, &state.ctx.policy);
                        }
                        // A v2 guest must use the scoped request envelope.
                        // Falling back to ABI 1 would expose legacy cookies,
                        // bypass write review and skip rate limits.
                        if state.ctx.limits.max_requests != 0 && state.http_contract()?.enabled {
                            return Err("source.permission".into());
                        }
                        if let Some(fields) = &projection {
                            fields.validate_request(&req)?;
                        }
                        state.ctx.http_cache.verification_redirect = None;
                        if projection.is_none()
                            && state.ctx.limits.max_requests != 0
                            && let Some(response) = state.verified_response(&req)?
                        {
                            state.requests_made += 1;
                            state.observe_redirect(&req, &response);
                            return Ok(response);
                        }
                        state.ctx.http_cache.bind_cookies(&mut state.ctx.cookies)?;
                        // Serve fresh persistent HTTP cache hits before touching the network.
                        if let Some(cached) = state.ctx.http_cache.get(&req) {
                            state
                                .ctx
                                .policy
                                .validate_cached_response(&req.url, &cached.final_url)
                                .map_err(|_| "source.permission")?;
                            return Ok(cached);
                        }
                        if state.requests_made >= state.ctx.limits.max_requests {
                            return Err(format!(
                                "request limit ({}) exceeded",
                                state.ctx.limits.max_requests
                            ));
                        }
                        state.requests_made += 1;
                        let cancelled = Arc::clone(&state.ctx.cancelled);
                        let min_interval = state.ctx.request_delay();
                        let retry = state.host.foreground_read.then_some(http::ReadRetry {
                            schedule: &state.host.schedule,
                            cancelled: &cancelled,
                            deadline: state.started_at + state.ctx.limits.deadline,
                            requests: &mut state.requests_made,
                            max_requests: state.ctx.limits.max_requests,
                            budget: &mut state.read_retries,
                            min_interval,
                        });
                        // Only reviewed, anonymous projected index requests
                        // can reuse a read. They still consume the page budget.
                        if let Some(page) = &state.host.index_page
                            && let Some(fields) = projection.take()
                        {
                            return page.read(
                                state.ctx,
                                state.started_at,
                                state.transport,
                                &req,
                                &fields,
                                retry,
                            );
                        }
                        let resp = state
                            .ctx
                            .broker(state.transport, state.started_at)
                            .execute_read(&req, retry)?;
                        // A login or a redirect can rotate the cookie jar. A
                        // cached handshake must never stand in for signing in.
                        if !state.ctx.http_cache.bind_cookies(&mut state.ctx.cookies)? {
                            state.ctx.http_cache.put_request(&req, &resp);
                        }
                        state.observe_redirect(&req, &resp);
                        Ok(resp)
                    })();
                // Project only the outgoing copy, including on cache hits.
                let result = result.and_then(|mut response| {
                    if let Some(fields) = projection {
                        caller.data().check_alive()?;
                        fields.apply(&mut response)?;
                        caller.data().check_alive()?;
                    }
                    Ok::<_, String>(response)
                });
                encode_json_to_guest(&mut caller, &result)
            },
        )
        .map_err(|e| format!("link http_request: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "webview_fetch",
            |mut caller: Caller<'_, CallState<'_>>, ptr: i32, len: i32| -> i64 {
                let result: Result<omnira_source_sdk::protocol::HostHttpResponse, String> =
                    (|| {
                        caller.data().check_alive()?;
                        let req_bytes = read_caller_bytes(&caller, ptr, len)?;
                        if req_bytes.len() > 16 * 1024 {
                            return Err("source.limit".into());
                        }
                        let req: HostWebViewRequest = serde_json::from_slice(&req_bytes)
                            .map_err(|_| "source.invalid_response")?;
                        let req = crate::webview::checked_request(&req)?;
                        let state = caller.data_mut();
                        // A reviewed session may never read cached pages or cookies
                        // from the legacy browser, even if its contract was skipped.
                        if let Some(capture) = state.host.chapter_page.as_deref() {
                            return capture.read(&req.url, &state.ctx.policy);
                        }
                        if state.http_contract()?.isolated_browser {
                            return Err("source.permission".into());
                        }
                        let webview = state.host.webview.as_deref().ok_or("source.permission")?;
                        state.ctx.http_cache.bind_cookies(&mut state.ctx.cookies)?;
                        if let Some(cached) = state.ctx.http_cache.get_url(&req.url) {
                            let page = crate::webview::checked_legacy_result(
                                &state.ctx.policy,
                                &req,
                                crate::webview::WebViewResult {
                                    response: cached,
                                    cookies: Vec::new(),
                                },
                                state.ctx.limits.max_response_bytes,
                            )?;
                            return Ok(page.response);
                        }
                        let _ = state.ctx.policy.validate_request_url(&req.url, false)?;
                        if state.requests_made >= state.ctx.limits.max_requests {
                            return Err("request limit exceeded".into());
                        }
                        state.requests_made += 1;
                        let fetched = webview.fetch(&req).inspect_err(|error| {
                            if parse_webview_required(error).as_ref() == Some(&req) {
                                state.ctx.http_cache.browser_request = Some(browser_request(&req));
                            }
                        })?;
                        state.check_alive()?;
                        let fetched = crate::webview::checked_legacy_result(
                            &state.ctx.policy,
                            &req,
                            fetched,
                            state.ctx.limits.max_response_bytes,
                        )?;
                        for cookie in fetched.cookies {
                            state.ctx.cookies.insert(cookie);
                        }
                        state.ctx.http_cache.bind_cookies(&mut state.ctx.cookies)?;
                        state.ctx.http_cache.put_url(
                            &req.url,
                            &fetched.response,
                            Duration::from_secs(DEFAULT_HTTP_CACHE_TTL_SECS),
                        );
                        Ok(fetched.response)
                    })();
                encode_json_to_guest(&mut caller, &result)
            },
        )
        .map_err(|e| format!("link webview_fetch: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "html_parse",
            |mut caller: Caller<'_, CallState<'_>>, ptr: i32, len: i32| -> i32 {
                if caller.data().check_alive().is_err() {
                    return 0;
                }
                let Ok(bytes) = read_caller_bytes(&caller, ptr, len) else {
                    return 0;
                };
                let html = String::from_utf8_lossy(&bytes);
                caller.data_mut().html.parse(&html).unwrap_or(0)
            },
        )
        .map_err(|e| format!("link html_parse: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "html_select",
            |mut caller: Caller<'_, CallState<'_>>, handle: i32, ptr: i32, len: i32| -> i64 {
                let result: Result<Vec<i32>, String> = (|| {
                    caller.data().check_alive()?;
                    let bytes = read_caller_bytes(&caller, ptr, len)?;
                    let sel = String::from_utf8(bytes)
                        .map_err(|_| "CSS selector must be valid UTF-8".to_string())?;
                    caller.data_mut().html.select(handle, &sel)
                })();
                encode_json_to_guest(&mut caller, &result)
            },
        )
        .map_err(|e| format!("link html_select: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "html_text",
            |mut caller: Caller<'_, CallState<'_>>, handle: i32| -> i64 {
                if caller.data().check_alive().is_err() {
                    return 0;
                }
                let text = caller.data().html.text(handle).unwrap_or_default();
                write_caller_bytes(&mut caller, text.as_bytes())
            },
        )
        .map_err(|e| format!("link html_text: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "html_attr",
            |mut caller: Caller<'_, CallState<'_>>, handle: i32, ptr: i32, len: i32| -> i64 {
                if caller.data().check_alive().is_err() {
                    return 0;
                }
                let value: Option<String> = read_caller_bytes(&caller, ptr, len)
                    .ok()
                    .and_then(|b| String::from_utf8(b).ok())
                    .and_then(|name| caller.data().html.attr(handle, &name).ok().flatten());
                encode_json_to_guest(&mut caller, &value)
            },
        )
        .map_err(|e| format!("link html_attr: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "html_outer",
            |mut caller: Caller<'_, CallState<'_>>, handle: i32| -> i64 {
                if caller.data().check_alive().is_err() {
                    return 0;
                }
                let html = caller.data().html.outer_html(handle).unwrap_or_default();
                write_caller_bytes(&mut caller, html.as_bytes())
            },
        )
        .map_err(|e| format!("link html_outer: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "html_drop",
            |mut caller: Caller<'_, CallState<'_>>, handle: i32| {
                caller.data_mut().html.drop_handle(handle);
            },
        )
        .map_err(|e| format!("link html_drop: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "setting_get",
            |mut caller: Caller<'_, CallState<'_>>, ptr: i32, len: i32| -> i64 {
                let value: Option<String> = read_caller_bytes(&caller, ptr, len)
                    .ok()
                    .and_then(|b| String::from_utf8(b).ok())
                    .filter(|key| !crate::preferences::reserved(key))
                    .and_then(|key| caller.data().ctx.settings.get(&key).cloned());
                encode_json_to_guest(&mut caller, &value)
            },
        )
        .map_err(|e| format!("link setting_get: {e}"))?;

    linker
        .func_wrap(
            namespace,
            "setting_set",
            |mut caller: Caller<'_, CallState<'_>>,
             k_ptr: i32,
             k_len: i32,
             v_ptr: i32,
             v_len: i32|
             -> i32 {
                let (Ok(kb), Ok(vb)) = (
                    read_caller_bytes(&caller, k_ptr, k_len),
                    read_caller_bytes(&caller, v_ptr, v_len),
                ) else {
                    return 0;
                };
                let (Ok(k), Ok(v)) = (String::from_utf8(kb), String::from_utf8(vb)) else {
                    return 0;
                };
                if k.is_empty()
                    || k.len() > 128
                    || v.len() > 4096
                    || crate::preferences::reserved(&k)
                {
                    return 0;
                }
                let ctx = &mut caller.data_mut().ctx;
                let settings = &mut ctx.settings;
                if settings.len() >= 128 && !settings.contains_key(&k) {
                    return 0;
                }
                if settings.get(&k) != Some(&v) {
                    ctx.http_cache.clear();
                    settings.insert(k, v);
                }
                1
            },
        )
        .map_err(|e| format!("link setting_set: {e}"))?;

    Ok(())
}
