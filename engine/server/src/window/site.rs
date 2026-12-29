//! Native, bounded source visits. The toolbar belongs to a separate WebView.
//! The remote page has no IPC callback and cannot complete a visit itself.
use super::imp::{CHALLENGE_TIMEOUT, UserEvent, harvest_cookies};
use crate::challenge::{SiteLabels, SiteOutcome, SiteRequest};
use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
use std::cell::RefCell;
use std::rc::Rc;
use std::sync::mpsc::Sender;
use std::time::{Duration, Instant};
use tao::dpi::LogicalSize;
use tao::event_loop::{EventLoopProxy, EventLoopWindowTarget};
use tao::window::{Window, WindowBuilder};
use tempfile::TempDir;
use wry::dpi::{LogicalPosition, LogicalSize as ViewSize};
use wry::{
    NewWindowResponse, PageLoadEvent, Rect, Theme, WebContext, WebView, WebViewBuilder,
    WebViewBuilderExtWindows,
};

const UNAVAILABLE: &str = "source.unsupported";
type Response = Result<SiteOutcome, String>;

pub(super) struct Job {
    pub id: u64,
    pub request: SiteRequest,
    pub respond: Sender<Response>,
    pub deadline: Instant,
}

#[derive(Clone, Copy)]
pub(super) enum Action {
    Back,
    Reload,
    Close,
    Continue,
}

pub(super) struct Surface {
    pub browser: Browser,
    job: Job,
}

pub(super) struct Browser {
    // WebViews must close before releasing either environment or directory.
    toolbar: WebView,
    pub page: WebView,
    _toolbar_context: WebContext,
    _page_context: WebContext,
    _profile: TempDir,
    pub window: Window,
    ready: Rc<RefCell<Option<String>>>,
    sign_in: bool,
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

fn controls(origin: &str, labels: &SiteLabels, sign_in: bool) -> String {
    let notice = if sign_in {
        escape(&labels.consent)
    } else {
        String::new()
    };
    format!(
        r#"<!doctype html><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none';style-src 'unsafe-inline';script-src 'unsafe-inline';base-uri 'none';form-action 'none'">
<style>
:root {{ color-scheme: light dark; font: 15px system-ui }}
body {{ margin: 0; padding: 8px 14px; overflow: auto }}
nav {{ display: flex; flex-wrap: wrap; gap: 6px; align-items: center }}
strong {{ flex: 1; text-align: center; min-width: 180px; overflow-wrap: anywhere }}
button {{ font: inherit; min-height: 40px; padding: 6px 14px; border-radius: 24px; cursor: pointer }}
p {{ margin: 5px 0; text-align: center }}
</style>
<nav><button id="back" dir="auto">{}</button><button id="reload" dir="auto">{}</button>
<strong dir="ltr">{}</strong>
<button id="close" dir="auto">{}</button><button id="continue" dir="auto">{}</button></nav>
<p dir="auto">{}</p>
<script>
for (const button of document.querySelectorAll('button')) {{
  button.addEventListener('click', event => {{
    if (event.isTrusted) window.ipc.postMessage(button.id);
  }});
}}
</script>"#,
        escape(&labels.back),
        escape(&labels.reload),
        escape(origin),
        escape(&labels.close),
        escape(&labels.confirm),
        notice,
    )
}

fn bounds(window: &Window, sign_in: bool) -> (Rect, Rect) {
    let size = window.inner_size().to_logical::<f64>(window.scale_factor());
    let height = if sign_in { 148.0 } else { 84.0 };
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
        match Browser::build(
            target,
            proxy,
            job.id,
            &job.request.origin,
            Some(&job.request),
        ) {
            Ok(browser) => Some(Self { browser, job }),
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
        let sign_in = visit.is_some_and(|request| request.sign_in);
        let verification = SiteLabels {
            back: "←".into(),
            reload: "↻".into(),
            close: "×".into(),
            confirm: "✓".into(),
            consent: String::new(),
        };
        let labels = visit.map_or(&verification, |request| &request.labels);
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
        let mut toolbar_context = WebContext::new(Some(profile.path().join("controls")));
        let mut page_context = WebContext::new(Some(profile.path().join("site")));
        let (top, body) = bounds(&window, sign_in);
        let channel = proxy.clone();
        let toolbar = WebViewBuilder::new_with_web_context(&mut toolbar_context)
            .with_theme(Theme::Auto)
            .with_bounds(top)
            .with_incognito(true)
            .with_devtools(false)
            .with_default_context_menus(false)
            .with_browser_accelerator_keys(false)
            .with_navigation_handler(|url| url == "about:blank")
            .with_new_window_req_handler(|_, _| NewWindowResponse::Deny)
            .with_html(controls(&origin, labels, sign_in))
            .with_ipc_handler(move |message| {
                let action = match message.body().as_str() {
                    "back" => Action::Back,
                    "reload" => Action::Reload,
                    "close" => Action::Close,
                    "continue" => Action::Continue,
                    _ => return,
                };
                let _ = channel.send_event(UserEvent::SiteAction { id, action });
            })
            .build_as_child(&window)
            .map_err(|_| ())?;

        let ready = Rc::new(RefCell::new(None));
        let changed = ready.clone();
        let loaded = ready.clone();
        let expected = origin.clone();
        let builder = WebViewBuilder::new_with_web_context(&mut page_context);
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
                if !same_origin(&expected, &url) {
                    return false;
                }
                changed.borrow_mut().take();
                true
            })
            .with_on_page_load_handler(move |event, url| {
                *loaded.borrow_mut() = (matches!(event, PageLoadEvent::Finished)
                    && same_origin(&origin, &url))
                .then_some(url);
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
            ready,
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
                self.ready.borrow_mut().take();
                let _ = self.page.reload();
            }
            Action::Back => {
                let _ = self.page.evaluate_script("history.back()");
            }
            _ => {}
        }
    }

    pub fn showing(&self, address: &str) -> bool {
        let Some(url) = self.page.url().ok() else {
            return false;
        };
        self.ready.borrow().as_ref() == Some(&url)
            && validate_public_https_url(address).is_ok_and(|expected| {
                validate_public_https_url(&url).is_ok_and(|actual| actual == expected)
            })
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
        self.job.request.cancelled() || now >= self.job.deadline
    }

    pub fn next_wake(&self, now: Instant) -> Instant {
        self.job.deadline.min(now + Duration::from_millis(300))
    }

    pub fn action(&self, id: u64, action: Action) -> Option<Response> {
        if id != self.job.id {
            return None;
        }
        if self.expired(Instant::now()) {
            return Some(Ok(SiteOutcome::Closed));
        }
        let browser = &self.browser;
        match action {
            Action::Close => return Some(Ok(SiteOutcome::Closed)),
            Action::Back | Action::Reload => browser.navigate(action),
            Action::Continue => {
                let url = browser.page.url().ok()?;
                if browser.ready.borrow().as_ref() != Some(&url)
                    || !same_origin(&self.job.request.origin, &url)
                {
                    return None;
                }
                if !self.job.request.sign_in {
                    return Some(Ok(SiteOutcome::Continued));
                }
                // Read only the visible page's applicable, live cookies on an
                // explicit confirmation. Never return the query or fragment.
                let cookies = harvest_cookies(&browser.page, &url);
                if browser.page.url().ok().as_ref() != Some(&url)
                    || browser.ready.borrow().as_ref() != Some(&url)
                    || self.expired(Instant::now())
                {
                    return Some(Ok(SiteOutcome::Closed));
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

pub(super) fn run(proxy: &EventLoopProxy<UserEvent>, request: SiteRequest, id: u64) -> Response {
    let (respond, receiver) = std::sync::mpsc::channel();
    proxy
        .send_event(UserEvent::Visit(Job {
            id,
            request,
            respond,
            deadline: Instant::now() + CHALLENGE_TIMEOUT,
        }))
        .map_err(|_| UNAVAILABLE.to_string())?;
    receiver
        .recv_timeout(CHALLENGE_TIMEOUT + Duration::from_secs(5))
        .map_err(|_| UNAVAILABLE.to_string())?
}
