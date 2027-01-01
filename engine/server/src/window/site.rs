//! Native, bounded source visits. The toolbar belongs to a separate WebView.
//! The remote page has no IPC callback and cannot complete a visit itself.
use super::cookies;
use super::imp::{CHALLENGE_TIMEOUT, UserEvent};
use crate::challenge::{
    SiteLabels, SiteOutcome, SiteRequest, capture_pending, parse_captured, scoped_capture_script,
};
use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
use std::borrow::Cow;
use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::mpsc::Sender;
use std::time::{Duration, Instant};
use tao::dpi::LogicalSize;
use tao::event_loop::{EventLoopProxy, EventLoopWindowTarget};
use tao::window::{Window, WindowBuilder};
use tempfile::TempDir;
use wry::dpi::{LogicalPosition, LogicalSize as ViewSize};
use wry::http::{HeaderValue, Method, Request, Response as HttpResponse, StatusCode};
use wry::{
    NewWindowResponse, PageLoadEvent, Rect, Theme, WebContext, WebView, WebViewBuilder,
    WebViewBuilderExtWindows,
};

const UNAVAILABLE: &str = "source.unsupported";
type Response = Result<SiteOutcome, String>;

#[cfg(test)]
mod tests;

pub(super) struct Job {
    pub id: u64,
    pub request: SiteRequest,
    pub respond: Sender<Response>,
    pub deadline: Instant,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Action {
    Back,
    Reload,
    Close,
    Continue,
}

// Wry maps a custom protocol to an HTTPS host on WebView2. Use an exact,
// isolated document instead of NavigateToString, whose starting URI can
// differ from the final about:blank URI and be cancelled by navigation policy.
const TOOLBAR_PROTOCOL: &str = "omnira-controls";
const TOOLBAR_URI: &str = "omnira-controls://localhost/toolbar.html";
const TOOLBAR_PAGE: &str = "https://omnira-controls.localhost/toolbar.html";

fn toolbar_response(request: &Request<Vec<u8>>, html: &str) -> HttpResponse<Cow<'static, [u8]>> {
    if request.method() != Method::GET || request.uri() != TOOLBAR_URI {
        let mut response = HttpResponse::new(Cow::Borrowed(&[] as &[u8]));
        *response.status_mut() = StatusCode::NOT_FOUND;
        return response;
    }
    let mut response = HttpResponse::new(Cow::Owned(html.as_bytes().to_vec()));
    let headers = response.headers_mut();
    headers.insert(
        "content-type",
        HeaderValue::from_static("text/html; charset=utf-8"),
    );
    headers.insert("cache-control", HeaderValue::from_static("no-store"));
    headers.insert(
        "x-content-type-options",
        HeaderValue::from_static("nosniff"),
    );
    response
}

fn toolbar_navigation(url: &str) -> bool {
    url == TOOLBAR_PAGE
}

fn toolbar_action(url: &str, message: &str) -> Option<Action> {
    if !toolbar_navigation(url) {
        return None;
    }
    Some(match message {
        "back" => Action::Back,
        "reload" => Action::Reload,
        "continue" => Action::Continue,
        "close" => Action::Close,
        _ => return None,
    })
}

pub(super) struct Surface {
    pub browser: Browser,
    job: Job,
    capture: Cell<Option<u64>>,
}

pub(super) struct Browser {
    // WebViews must close before releasing either environment or directory.
    toolbar: WebView,
    pub page: WebView,
    _toolbar_context: WebContext,
    _page_context: WebContext,
    _profile: TempDir,
    pub window: Window,
    document: Rc<RefCell<Document>>,
    closing: Rc<Cell<bool>>,
    sign_in: bool,
}

#[derive(Default)]
struct Document {
    revision: u64,
    ready: Option<String>,
}

impl Document {
    fn leaving(&mut self) {
        self.revision = self.revision.wrapping_add(1);
        self.ready = None;
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Resume {
    Wait,
    Check,
    Return,
}

fn resume_step(requested: &str, current: &str, ready: Option<&str>) -> Resume {
    if ready != Some(current) {
        return Resume::Wait;
    }
    let (Ok(requested), Ok(current)) = (
        validate_public_https_url(requested),
        validate_public_https_url(current),
    ) else {
        return Resume::Wait;
    };
    if requested == current {
        Resume::Check
    } else if requested.origin() == current.origin() {
        Resume::Return
    } else {
        Resume::Wait
    }
}

fn allowed_navigation(url: &str) -> bool {
    url.len() <= 4096 && validate_public_https_url(url).is_ok()
}

fn same_origin(origin: &str, url: &str) -> bool {
    url.len() <= 4096
        && validate_public_https_url(url)
            .and_then(|u| NetworkPolicy::canonical_origin(&u))
            .is_ok_and(|value| value == origin)
}

fn escape(label: &str) -> String {
    label
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

pub(super) fn fallback_labels() -> SiteLabels {
    SiteLabels {
        back: "Back".into(),
        reload: "Reload".into(),
        close: "Close".into(),
        confirm: "Continue".into(),
        fetch: Some("Fetch page".into()),
        consent: "Use this session for this source only.".into(),
    }
}

fn controls(origin: &str, labels: &SiteLabels, sign_in: bool) -> Option<String> {
    // After validating the localized copy, the server can append a single
    // approved API origin. This is display-only and never a navigation grant.
    let (notice, api) = if sign_in {
        let (text, api) = match labels.consent.split_once('\n') {
            Some((text, api)) if same_origin(api, api) => (text, api),
            Some(_) => return None,
            None => (labels.consent.as_str(), ""),
        };
        if text.trim().is_empty() || text.len() > 1024 || text.chars().any(char::is_control) {
            return None;
        }
        (escape(text), escape(api))
    } else {
        (String::new(), String::new())
    };
    Some(format!(
        r#"<!doctype html><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none';style-src 'unsafe-inline';script-src 'unsafe-inline';base-uri 'none';form-action 'none'">
<style>
:root {{ color-scheme: light dark; font: 15px/1.3 system-ui; color: CanvasText; background: Canvas }}
body {{ box-sizing: border-box; height: 100vh; margin: 0; padding: 8px 14px; overflow-wrap: anywhere;
  display: flex; flex-direction: column; gap: 6px; overflow: auto; text-align: center }}
nav {{ display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 8px; flex: none }}
strong, bdi {{ display: block; flex: none; unicode-bidi: isolate }}
bdi {{ font-weight: 600; padding: 4px; border-block: 1px solid GrayText }}
button {{ font: inherit; min-height: 44px; padding: 4px 8px; border-radius: 22px; cursor: pointer;
  border: 1px solid GrayText; background: ButtonFace; color: ButtonText }}
button[id=continue] {{ background: Highlight; color: HighlightText; border-color: Highlight }}
:focus-visible {{ outline: 2px solid CanvasText; outline-offset: 2px }}
p {{ margin: auto 0; min-height: 2.6em; overflow: auto; white-space: pre-wrap; scrollbar-gutter: stable }}
p:empty, bdi:empty {{ display: none }}
</style>
<strong dir="ltr">{}</strong>
<p dir="auto" tabindex="0">{}</p>
<bdi dir="ltr">{}</bdi>
<nav><button id="back" dir="auto">{}</button><button id="reload" dir="auto">{}</button>
<button id="continue" dir="auto">{}</button><button id="close" dir="auto">{}</button></nav>
<script>
for (const button of document.querySelectorAll('button')) {{
  button.addEventListener('click', event => {{
    if (event.isTrusted) window.ipc.postMessage(button.id);
  }});
}}
</script>"#,
        escape(origin),
        notice,
        api,
        escape(&labels.back),
        escape(&labels.reload),
        escape(&labels.confirm),
        escape(&labels.close),
    ))
}

fn toolbar_height(height: f64, sign_in: bool) -> f64 {
    if sign_in {
        (height / 3.0).clamp(208.0, 276.0)
    } else {
        104.0
    }
}

fn bounds(window: &Window, sign_in: bool) -> (Rect, Rect) {
    let size = window.inner_size().to_logical::<f64>(window.scale_factor());
    let height = toolbar_height(size.height, sign_in);
    let width = size.width.max(1.0);
    (
        Rect {
            position: LogicalPosition::new(0.0, 0.0).into(),
            size: ViewSize::new(width, height).into(),
        },
        Rect {
            position: LogicalPosition::new(0.0, height).into(),
            size: ViewSize::new(width, (size.height - height).max(1.0)).into(),
        },
    )
}

impl Surface {
    pub fn start(
        job: Job,
        target: &EventLoopWindowTarget<UserEvent>,
        proxy: &EventLoopProxy<UserEvent>,
    ) -> Option<Self> {
        let reply = job.respond.clone();
        if job.request.cancelled() || job.deadline <= Instant::now() {
            let _ = reply.send(Ok(SiteOutcome::Closed));
            return None;
        }
        match Browser::build(target, proxy, job.id, &job.request.url, Some(&job.request)) {
            Ok(browser) => Some(Self {
                browser,
                job,
                capture: Cell::new(None),
            }),
            Err(()) => {
                let _ = reply.send(Err(UNAVAILABLE.into()));
                None
            }
        }
    }
}

impl Browser {
    pub fn build(
        target: &EventLoopWindowTarget<UserEvent>,
        proxy: &EventLoopProxy<UserEvent>,
        id: u64,
        address: &str,
        visit: Option<&SiteRequest>,
    ) -> Result<Self, ()> {
        if std::env::var_os("WEBVIEW2_USER_DATA_FOLDER").is_some() {
            return Err(());
        }
        let url = validate_public_https_url(address).map_err(|_| ())?;
        let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| ())?;
        if visit.is_some_and(|request| request.origin != origin) {
            return Err(());
        }
        let sign_in = visit.is_some_and(|request| request.sign_in);
        // Old desktop clients did not include the localized labels.
        let fallback = fallback_labels();
        let labels = visit.map(|request| &request.labels).unwrap_or(&fallback);
        let html = controls(&origin, labels, sign_in).ok_or(())?;
        let window = WindowBuilder::new()
            .with_title(format!("Omnira — {origin}"))
            .with_inner_size(LogicalSize::new(1000.0, 800.0))
            .with_min_inner_size(LogicalSize::new(600.0, 480.0))
            .with_visible(false)
            .build(target)
            .map_err(|_| ())?;
        let profile = tempfile::Builder::new()
            .prefix("omnira-visit-")
            .tempdir()
            .map_err(|_| ())?;
        let document = Rc::new(RefCell::new(Document::default()));
        let requested = document.clone();
        let mut toolbar_context = WebContext::new(Some(profile.path().join("controls")));
        let mut page_context = WebContext::new(Some(profile.path().join("site")));
        let (top, body) = bounds(&window, sign_in);
        let channel = proxy.clone();
        let closing = Rc::new(Cell::new(false));
        let close_requested = closing.clone();
        let toolbar = WebViewBuilder::new_with_web_context(&mut toolbar_context)
            .with_theme(Theme::Auto)
            .with_bounds(top)
            .with_incognito(true)
            .with_devtools(false)
            .with_default_context_menus(false)
            .with_browser_accelerator_keys(false)
            .with_https_scheme(true)
            .with_custom_protocol(TOOLBAR_PROTOCOL.into(), move |_, request| {
                toolbar_response(&request, &html)
            })
            .with_navigation_handler(|url| toolbar_navigation(&url))
            .with_new_window_req_handler(|_, _| NewWindowResponse::Deny)
            .with_url(TOOLBAR_URI)
            .with_ipc_handler(move |message| {
                if let Some(action) = toolbar_action(&message.uri().to_string(), message.body()) {
                    // A status or cookie callback may already be in the UI queue.
                    if action == Action::Close {
                        close_requested.set(true);
                    } else if matches!(action, Action::Back | Action::Reload) {
                        // Supersede script replies that are already queued, even
                        // if the Back gesture eventually stays on this page.
                        let mut state = requested.borrow_mut();
                        state.revision = state.revision.wrapping_add(1);
                    }
                    let _ = channel.send_event(UserEvent::SiteAction { id, action });
                }
            })
            .build_as_child(&window)
            .map_err(|_| ())?;

        let changed = document.clone();
        let loaded = document.clone();
        let builder = WebViewBuilder::new_with_web_context(&mut page_context);
        // Keep the default user agent on visits. Only a user-initiated
        // Fetch on an approved public book can request DOM capture.
        let builder = if visit.is_some() {
            builder
        } else {
            builder.with_user_agent(omnira_engine::api::wasm_source_user_agent())
        };
        let page = builder
            .with_bounds(body)
            .with_theme(Theme::Auto)
            .with_incognito(true)
            .with_default_context_menus(false)
            .with_browser_accelerator_keys(false)
            .with_devtools(false)
            .with_autoplay(false)
            .with_clipboard(false)
            .with_download_started_handler(|_, _| false)
            .with_new_window_req_handler(|_, _| NewWindowResponse::Deny)
            .with_navigation_handler(move |url| {
                if !allowed_navigation(&url) {
                    return false;
                }
                changed.borrow_mut().leaving();
                true
            })
            .with_on_page_load_handler(move |event, url| {
                let mut doc = loaded.borrow_mut();
                if matches!(event, PageLoadEvent::Finished) && allowed_navigation(&url) {
                    doc.ready = Some(url);
                } else {
                    doc.leaving();
                }
            })
            .with_url(address)
            .build_as_child(&window)
            .map_err(|_| ())?;
        window.set_visible(true);
        window.set_focus();
        Ok(Self {
            toolbar,
            page,
            _toolbar_context: toolbar_context,
            _page_context: page_context,
            _profile: profile,
            window,
            document,
            closing,
            sign_in,
        })
    }

    pub fn resize(&self) {
        let (top, body) = bounds(&self.window, self.sign_in);
        let _ = self.toolbar.set_bounds(top);
        let _ = self.page.set_bounds(body);
    }

    pub fn navigate(&self, action: Action) {
        match action {
            Action::Reload => {
                self.start_navigation(|| self.page.reload().is_ok());
            }
            Action::Back => {
                let _ = self.page.evaluate_script("history.back()");
            }
            _ => {}
        }
    }

    fn start_navigation(&self, start: impl FnOnce() -> bool) {
        let revision = self.revision();
        if start() && self.revision() == revision {
            self.document.borrow_mut().leaving();
        }
    }

    pub fn closing(&self) -> bool {
        self.closing.get()
    }

    pub fn revision(&self) -> u64 {
        self.document.borrow().revision
    }

    fn resume_step(&self, address: &str) -> Resume {
        let Ok(current) = self.page.url() else {
            return Resume::Wait;
        };
        resume_step(address, &current, self.document.borrow().ready.as_deref())
    }

    pub fn showing(&self, address: &str) -> bool {
        self.resume_step(address) == Resume::Check
    }

    /// Only an explicit toolbar press returns from a same-site login route.
    /// Never submit a form, capture the login page or follow a return URL from it.
    pub fn continue_request(&self, address: &str) -> bool {
        match self.resume_step(address) {
            Resume::Wait => false,
            Resume::Check => true,
            Resume::Return => {
                self.start_navigation(|| self.page.load_url(address).is_ok());
                false
            }
        }
    }
}

impl Drop for Browser {
    fn drop(&mut self) {
        self.window.set_visible(false);
        let _ = self.page.clear_all_browsing_data();
    }
}

impl Surface {
    pub fn expired(&self, now: Instant) -> bool {
        self.browser.closing() || self.job.request.cancelled() || now >= self.job.deadline
    }

    pub fn next_wake(&self, now: Instant) -> Instant {
        self.job.deadline.min(now + Duration::from_millis(300))
    }

    pub fn captured(&self, id: u64, revision: u64, raw: &str) -> Option<Response> {
        if id != self.job.id || self.capture.get() != Some(revision) {
            return None;
        }
        self.capture.set(None);
        if self.expired(Instant::now()) {
            return Some(Ok(SiteOutcome::Closed));
        }
        let expected = &self.job.request.url;
        if !self.browser.showing(expected) || self.browser.revision() != revision {
            return None;
        }
        if capture_pending(raw) {
            // Still on a challenge or waiting for the requested selector.
            // Keep the window open and wait for the next user gesture.
            return None;
        }
        Some(public_page(expected, raw))
    }

    pub fn action(
        &self,
        id: u64,
        action: Action,
        proxy: &EventLoopProxy<UserEvent>,
    ) -> Option<Response> {
        if id != self.job.id {
            return None;
        }
        if self.expired(Instant::now()) {
            return Some(Ok(SiteOutcome::Closed));
        }
        let browser = &self.browser;
        match action {
            Action::Close => return Some(Ok(SiteOutcome::Closed)),
            Action::Back | Action::Reload => {
                // A delayed script completion can arrive before WebView2's
                // navigation callback. Invalidate it at the toolbar gesture.
                self.capture.set(None);
                browser.navigate(action);
            }
            Action::Continue => {
                let url = browser.page.url().ok()?;
                if browser.document.borrow().ready.as_ref() != Some(&url)
                    || !same_origin(&self.job.request.origin, &url)
                {
                    return None;
                }
                if let Some(request) = &self.job.request.capture {
                    if self.job.request.sign_in || request.url != self.job.request.url {
                        return Some(Err("source.permission".into()));
                    }
                    if !browser.showing(&request.url) {
                        browser.continue_request(&request.url);
                        return None;
                    }
                    let revision = browser.revision();
                    if self.capture.replace(Some(revision)) == Some(revision) {
                        return None;
                    }
                    let script = scoped_capture_script(request);
                    let proxy = proxy.clone();
                    if browser
                        .page
                        .evaluate_script_with_callback(&script, move |raw| {
                            let _ = proxy.send_event(UserEvent::SiteCapture { id, revision, raw });
                        })
                        .is_err()
                    {
                        return Some(Err(UNAVAILABLE.into()));
                    }
                    return None;
                }
                if !self.job.request.sign_in {
                    return Some(Ok(SiteOutcome::Continued));
                }
                // Read only the visible page's applicable, live cookies on an
                // explicit confirmation. Never return the query or fragment.
                let revision = browser.revision();
                let cookies = cookies::harvest(&browser.page, &url);
                if self.expired(Instant::now()) {
                    return Some(Ok(SiteOutcome::Closed));
                }
                if !browser.showing(&url) || browser.revision() != revision {
                    return None;
                }
                let cookies = match cookies {
                    Ok(cookies) => cookies,
                    Err(error) => return Some(Err(error)),
                };
                if cookies.is_empty() {
                    return None;
                }
                let mut target = validate_public_https_url(&url).ok()?;
                target.set_query(None);
                target.set_fragment(None);
                return Some(Ok(SiteOutcome::SignedIn {
                    final_url: target.to_string(),
                    cookies,
                }));
            }
        }
        None
    }

    pub fn finish(self, result: Response) {
        let sender = self.job.respond.clone();
        drop(self);
        let _ = sender.send(result);
    }
}

fn public_page(expected: &str, raw: &str) -> Response {
    let page = parse_captured(raw).ok_or("page.invalid")?;
    if page.html.len() > omnira_source_host::page::MAX_BYTES {
        return Err("page.limit".into());
    }
    if page.url != expected
        || page.content_type != "text/html"
        || page.html.trim().is_empty()
        || !page.text.is_empty()
    {
        return Err("page.permission".into());
    }
    Ok(SiteOutcome::Captured {
        final_url: page.url,
        html: page.html,
    })
}

pub(super) fn run(proxy: &EventLoopProxy<UserEvent>, request: SiteRequest, id: u64) -> Response {
    let (respond, receiver) = std::sync::mpsc::channel();
    let timeout = if let Some(page) = &request.capture {
        page.timeout_ms
            .map(|ms| Duration::from_millis(ms.into()))
            .unwrap_or(omnira_source_host::page::REVIEW_LIFETIME)
            .min(omnira_source_host::page::REVIEW_LIFETIME)
            .min(CHALLENGE_TIMEOUT)
    } else {
        CHALLENGE_TIMEOUT
    };
    proxy
        .send_event(UserEvent::Visit(Job {
            id,
            request,
            respond,
            deadline: Instant::now() + timeout,
        }))
        .map_err(|_| UNAVAILABLE.to_string())?;
    receiver
        .recv_timeout(timeout + Duration::from_secs(5))
        .map_err(|_| UNAVAILABLE.to_string())?
}
