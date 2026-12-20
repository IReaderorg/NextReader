use crate::cache::{DEFAULT_HTTP_CACHE_TTL_SECS, HttpCache};
use crate::cookies::CookieJar;
use crate::html::HtmlTable;
use crate::http::{
    BrowserTransport, DEFAULT_MAX_REDIRECTS, DEFAULT_MAX_RESPONSE_BYTES, HttpBroker, HttpTransport,
};
use crate::media::{self, ManifestReview};
use crate::policy::NetworkPolicy;
use crate::webview::{UnavailableWebView, WebViewFetcher};
use nextreader_source_sdk::media::{Command, Operation, Request, Response, VERSION};
use nextreader_source_sdk::protocol::{
    ABI_VERSION, BookDetails, BookPage, ChapterPage, ChapterPageContent, FilterDef, FilterValue,
    HostHttpRequest, HostWebViewRequest, Listing, SourceManifest, SourceRequest, SourceResponse,
    pack_ptr_len, unpack_ptr_len,
};
use sha2::{Digest, Sha256};
use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use wasmi::errors::LimiterError;
use wasmi::{Caller, Config, Engine, Linker, Module, ResourceLimiter, Store};

const MAX_CACHED_MODULES: usize = 32;
const MAX_WASM_BYTES: usize = 8 * 1024 * 1024;
pub(crate) const MAX_GUEST_PAYLOAD: usize = 8 * 1024 * 1024;

#[derive(Debug, Clone)]
pub struct ExecutionLimits {
    pub max_memory_bytes: usize,
    pub max_fuel: u64,
    pub max_requests: u32,
    pub deadline: Duration,
    pub max_response_bytes: usize,
    pub max_redirects: usize,
}

impl Default for ExecutionLimits {
    fn default() -> Self {
        Self {
            max_memory_bytes: 32 * 1024 * 1024,
            max_fuel: 50_000_000,
            max_requests: 100,
            deadline: Duration::from_secs(45),
            max_response_bytes: DEFAULT_MAX_RESPONSE_BYTES,
            max_redirects: DEFAULT_MAX_REDIRECTS,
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

pub struct SourceContext {
    pub policy: NetworkPolicy,
    pub cookies: CookieJar,
    pub http_cache: HttpCache,
    pub settings: BTreeMap<String, String>,
    pub limits: ExecutionLimits,
    pub cancelled: Arc<AtomicBool>,
}

impl SourceContext {
    fn without_session(&self) -> Self {
        let mut clean = Self::new(NetworkPolicy::strict(Vec::new()));
        clean.limits = self.limits.clone();
        clean.limits.max_requests = 0;
        clean.cancelled = Arc::clone(&self.cancelled);
        clean
    }

    pub fn new(policy: NetworkPolicy) -> Self {
        Self {
            policy,
            cookies: CookieJar::new(),
            http_cache: HttpCache::new(),
            settings: BTreeMap::new(),
            limits: ExecutionLimits::default(),
            cancelled: Arc::new(AtomicBool::new(false)),
        }
    }
}

struct CallState<'a> {
    limiter: StoreLimiter,
    transport: &'a dyn HttpTransport,
    webview: &'a dyn WebViewFetcher,
    ctx: &'a mut SourceContext,
    html: HtmlTable,
    requests_made: u32,
    started_at: Instant,
}

impl CallState<'_> {
    fn check_alive(&self) -> Result<(), String> {
        if self.ctx.cancelled.load(Ordering::Relaxed) {
            return Err("source operation cancelled".into());
        }
        if self.started_at.elapsed() > self.ctx.limits.deadline {
            return Err("source operation timed out".into());
        }
        Ok(())
    }
}

/// Pure-Rust `wasmi` host for external `.wasm` sources.
/// Caches compiled `wasmi::Module` instances by SHA-256 digest so batch operations
/// reuse compiled modules with zero JIT (compatible with iOS, Android, and Desktop).
pub struct WasmSourceHost {
    engine: Engine,
    cache: Mutex<HashMap<String, Module>>,
    transport: Arc<dyn HttpTransport>,
    webview: Arc<dyn WebViewFetcher>,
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
            cache: Mutex::new(HashMap::new()),
            transport,
            webview,
        }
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
        if let Ok(guard) = self.cache.lock()
            && let Some(existing) = guard.get(&digest)
        {
            return Ok((digest, existing.clone()));
        }
        let module = Module::new(&self.engine, wasm_bytes)
            .map_err(|e| format!("invalid WASM module: {e}"))?;
        if let Ok(mut guard) = self.cache.lock() {
            if !guard.contains_key(&digest)
                && guard.len() >= MAX_CACHED_MODULES
                && let Some(evict) = guard.keys().next().cloned()
            {
                guard.remove(&evict);
            }
            guard.insert(digest.clone(), module.clone());
        }
        Ok((digest, module))
    }

    pub fn cached_module_count(&self) -> usize {
        self.cache.lock().map(|g| g.len()).unwrap_or(0)
    }

    pub fn execute(
        &self,
        wasm_bytes: &[u8],
        request: &SourceRequest,
        ctx: &mut SourceContext,
    ) -> Result<SourceResponse, String> {
        let (_digest, module) = self.compile_cached(wasm_bytes)?;
        self.execute_module(&module, request, ctx)
    }

    pub fn execute_module(
        &self,
        module: &Module,
        request: &SourceRequest,
        ctx: &mut SourceContext,
    ) -> Result<SourceResponse, String> {
        let bytes = self.invoke(module, request, ctx, MAX_GUEST_PAYLOAD)?;
        if matches!(request, SourceRequest::Manifest) {
            media::extensions(&bytes)?;
        }
        let response: SourceResponse = serde_json::from_slice(&bytes)
            .map_err(|e| format!("invalid response from WASM source: {e}"))?;
        if let SourceResponse::Error { message } = response {
            return Err(message);
        }
        Ok(response)
    }

    /// Review the exact module without exposing settings, grants or cookies.
    pub fn inspect_media(
        &self,
        wasm_bytes: &[u8],
        ctx: &SourceContext,
    ) -> Result<ManifestReview, String> {
        let (_, module) = self.compile_cached(wasm_bytes)?;
        self.review(&module, ctx)
    }

    fn review(&self, module: &Module, ctx: &SourceContext) -> Result<ManifestReview, String> {
        let bytes = self.invoke(
            module,
            &SourceRequest::Manifest,
            &mut ctx.without_session(),
            MAX_GUEST_PAYLOAD,
        )?;
        media::decode_manifest(&bytes)
    }

    /// Descriptors only. Re-negotiate against this same module at every call.
    pub fn media(
        &self,
        wasm_bytes: &[u8],
        request: &Request,
        ctx: &SourceContext,
    ) -> Result<Response, String> {
        let (_, module) = self.compile_cached(wasm_bytes)?;
        let review = self.review(&module, ctx)?;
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
        action: nextreader_source_sdk::page::Action,
        ctx: &SourceContext,
    ) -> Result<SourceResponse, String> {
        let (_, module) = self.compile_cached(wasm_bytes)?;
        let review = self.review(&module, ctx)?;
        let command = document.command(book_key, action, &review, &ctx.policy)?;
        let reply = self
            .invoke(
                &module,
                &command,
                &mut ctx.without_session(),
                crate::page::MAX_BYTES,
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

    fn invoke(
        &self,
        module: &Module,
        request: &impl serde::Serialize,
        ctx: &mut SourceContext,
        max_reply: usize,
    ) -> Result<Vec<u8>, String> {
        if ctx.cancelled.load(Ordering::Relaxed) {
            return Err("source operation cancelled".into());
        }

        let max_memory_bytes = ctx.limits.max_memory_bytes;
        let max_fuel = ctx.limits.max_fuel;
        let state = CallState {
            limiter: StoreLimiter { max_memory_bytes },
            transport: self.transport.as_ref(),
            webview: self.webview.as_ref(),
            ctx,
            html: HtmlTable::new(),
            requests_made: 0,
            started_at: Instant::now(),
        };

        let mut store = Store::new(&self.engine, state);
        store.limiter(|s| &mut s.limiter);
        store
            .set_fuel(max_fuel)
            .map_err(|e| format!("failed setting WASM fuel: {e}"))?;

        let mut linker = Linker::<CallState<'_>>::new(&self.engine);
        register_host_imports(&mut linker)?;

        let instance = linker
            .instantiate_and_start(&mut store, module)
            .map_err(|e| format!("failed instantiating WASM module: {e}"))?;

        let abi_fn = instance
            .get_typed_func::<(), u32>(&store, "nextreader_abi_version")
            .map_err(|_| "WASM module missing nextreader_abi_version export".to_string())?;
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
            .get_typed_func::<(i32, i32), i64>(&store, "nextreader_call")
            .map_err(|_| "WASM module missing nextreader_call export".to_string())?;
        let packed = call_fn
            .call(&mut store, (in_ptr, in_len))
            .map_err(|e| map_trap_error("source execution failed", e))?;

        if let Ok(dealloc) = instance.get_typed_func::<(i32, i32), ()>(&store, "nextreader_dealloc")
        {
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
            other => Err(format!("unexpected manifest response: {other:?}")),
        }
    }

    pub fn listings(
        &self,
        wasm_bytes: &[u8],
        ctx: &mut SourceContext,
    ) -> Result<Vec<Listing>, String> {
        match self.execute(wasm_bytes, &SourceRequest::Listings, ctx)? {
            SourceResponse::Listings { listings } => Ok(listings),
            other => Err(format!("unexpected listings response: {other:?}")),
        }
    }

    pub fn filters(
        &self,
        wasm_bytes: &[u8],
        ctx: &mut SourceContext,
    ) -> Result<Vec<FilterDef>, String> {
        match self.execute(wasm_bytes, &SourceRequest::Filters, ctx)? {
            SourceResponse::Filters { filters } => Ok(filters),
            other => Err(format!("unexpected filters response: {other:?}")),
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
            other => Err(format!("unexpected book_list response: {other:?}")),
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
            other => Err(format!("unexpected search response: {other:?}")),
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
            other => Err(format!("unexpected book_details response: {other:?}")),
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
            other => Err(format!("unexpected chapters response: {other:?}")),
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
            other => Err(format!("unexpected chapter_content response: {other:?}")),
        }
    }

    pub fn fetch_cover(&self, url: &str, ctx: &mut SourceContext) -> Result<Vec<u8>, String> {
        let mut broker = HttpBroker::new(self.transport.as_ref(), &ctx.policy, &mut ctx.cookies)
            .with_limits(
                ctx.limits.deadline,
                ctx.limits.max_response_bytes,
                ctx.limits.max_redirects,
            );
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
    let text = err.to_string();
    if text.contains("all fuel consumed") || text.contains("out of fuel") {
        format!("{prefix}: CPU fuel limit exceeded (possible infinite loop)")
    } else {
        format!("{prefix}: {text}")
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
        .get_typed_func::<i32, i32>(&*store, "nextreader_alloc")
        .map_err(|_| "WASM module missing nextreader_alloc export".to_string())?;
    let len = i32::try_from(bytes.len()).map_err(|_| "payload too large".to_string())?;
    let ptr = alloc
        .call(&mut *store, len)
        .map_err(|e| format!("guest allocation failed: {e}"))?;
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
        .get_export("nextreader_alloc")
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

fn register_host_imports(linker: &mut Linker<CallState<'_>>) -> Result<(), String> {
    linker
        .func_wrap(
            "nextreader_host",
            "http_request",
            |mut caller: Caller<'_, CallState<'_>>, ptr: i32, len: i32| -> i64 {
                let result: Result<nextreader_source_sdk::protocol::HostHttpResponse, String> =
                    (|| {
                        caller.data().check_alive()?;
                        let req_bytes = read_caller_bytes(&caller, ptr, len)?;
                        let req: HostHttpRequest = serde_json::from_slice(&req_bytes)
                            .map_err(|e| format!("invalid http request: {e}"))?;
                        let state = caller.data_mut();
                        state.ctx.http_cache.bind_cookies(&mut state.ctx.cookies)?;
                        // Serve fresh persistent HTTP cache hits before touching the network.
                        if let Some(cached) = state.ctx.http_cache.get(&req) {
                            state
                                .ctx
                                .policy
                                .validate_cached_response(&req.url, &cached.final_url)?;
                            return Ok(cached);
                        }
                        if state.requests_made >= state.ctx.limits.max_requests {
                            return Err(format!(
                                "request limit ({}) exceeded",
                                state.ctx.limits.max_requests
                            ));
                        }
                        state.requests_made += 1;
                        let remaining = state
                            .ctx
                            .limits
                            .deadline
                            .saturating_sub(state.started_at.elapsed());
                        let max_bytes = state.ctx.limits.max_response_bytes;
                        let max_redirects = state.ctx.limits.max_redirects;
                        let resp = {
                            let mut broker = HttpBroker::new(
                                state.transport,
                                &state.ctx.policy,
                                &mut state.ctx.cookies,
                            )
                            .with_limits(
                                remaining,
                                max_bytes,
                                max_redirects,
                            );
                            broker.execute(&req)?
                        };
                        // A login or a redirect can rotate the cookie jar. A
                        // cached handshake must never stand in for signing in.
                        if !state.ctx.http_cache.bind_cookies(&mut state.ctx.cookies)? {
                            state.ctx.http_cache.put_request(&req, &resp);
                        }
                        Ok(resp)
                    })();
                encode_json_to_guest(&mut caller, &result)
            },
        )
        .map_err(|e| format!("link http_request: {e}"))?;

    linker
        .func_wrap(
            "nextreader_host",
            "webview_fetch",
            |mut caller: Caller<'_, CallState<'_>>, ptr: i32, len: i32| -> i64 {
                let result: Result<nextreader_source_sdk::protocol::HostHttpResponse, String> =
                    (|| {
                        caller.data().check_alive()?;
                        let req_bytes = read_caller_bytes(&caller, ptr, len)?;
                        let req: HostWebViewRequest = serde_json::from_slice(&req_bytes)
                            .map_err(|e| format!("invalid webview request: {e}"))?;
                        let state = caller.data_mut();
                        state.ctx.http_cache.bind_cookies(&mut state.ctx.cookies)?;
                        if let Some(cached) = state.ctx.http_cache.get_url(&req.url) {
                            state
                                .ctx
                                .policy
                                .validate_cached_response(&req.url, &cached.final_url)?;
                            return Ok(cached);
                        }
                        let _ = state.ctx.policy.validate_request_url(&req.url, false)?;
                        if state.requests_made >= state.ctx.limits.max_requests {
                            return Err("request limit exceeded".into());
                        }
                        state.requests_made += 1;
                        let fetched = state.webview.fetch(&req)?;
                        state
                            .ctx
                            .policy
                            .validate_cached_response(&req.url, &fetched.response.final_url)?;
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
            "nextreader_host",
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
            "nextreader_host",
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
            "nextreader_host",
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
            "nextreader_host",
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
            "nextreader_host",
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
            "nextreader_host",
            "html_drop",
            |mut caller: Caller<'_, CallState<'_>>, handle: i32| {
                caller.data_mut().html.drop_handle(handle);
            },
        )
        .map_err(|e| format!("link html_drop: {e}"))?;

    linker
        .func_wrap(
            "nextreader_host",
            "setting_get",
            |mut caller: Caller<'_, CallState<'_>>, ptr: i32, len: i32| -> i64 {
                let value: Option<String> = read_caller_bytes(&caller, ptr, len)
                    .ok()
                    .and_then(|b| String::from_utf8(b).ok())
                    .and_then(|key| caller.data().ctx.settings.get(&key).cloned());
                encode_json_to_guest(&mut caller, &value)
            },
        )
        .map_err(|e| format!("link setting_get: {e}"))?;

    linker
        .func_wrap(
            "nextreader_host",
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
                if k.is_empty() || k.len() > 128 || v.len() > 4096 {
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
