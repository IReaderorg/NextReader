//! Desktop window mode: runs `omnira-server` as a native Windows
//! application whose UI is the embedded web build.
//!
//! The server still listens on a loopback port so the web UI talks to the Rust
//! engine over HTTP exactly as it does in a browser. On Windows the binary
//! opens a native window hosting the compiled Flutter web UI in WebView2, and
//! handles Cloudflare/WAF verification by opening a second native window,
//! harvesting the verified page and cookies, and retrying the source call
//! transparently for the web UI.

use crate::ServerConfig;
use std::path::PathBuf;

/// Options for the desktop window shell.
#[derive(Debug, Clone)]
pub struct DesktopOptions {
    pub title: String,
    pub data_dir: PathBuf,
    /// When `true`, opens the embedded WebView2 main app window (`--window`).
    /// When `false`, serves over loopback HTTP only (`--headless`) while still
    /// running the native Windows event loop so WASM sources can open a
    /// native WebView2 verification window on demand.
    pub show_main_window: bool,
}

impl DesktopOptions {
    pub fn new(data_dir: impl Into<PathBuf>) -> Self {
        Self {
            title: "Omnira".into(),
            data_dir: data_dir.into(),
            show_main_window: true,
        }
    }

    pub fn headless(data_dir: impl Into<PathBuf>) -> Self {
        Self {
            title: "Omnira".into(),
            data_dir: data_dir.into(),
            show_main_window: false,
        }
    }
}

/// Runs the server inside a native desktop window. Only returns on failure.
#[cfg(all(target_os = "windows", feature = "desktop"))]
pub fn run_desktop(config: ServerConfig, options: DesktopOptions) -> Result<(), String> {
    imp::run(config, options)
}

/// Runs the server inside a native desktop window. Only supported on Windows.
#[cfg(not(all(target_os = "windows", feature = "desktop")))]
pub fn run_desktop(_config: ServerConfig, _options: DesktopOptions) -> Result<(), String> {
    Err(
        "desktop window mode requires the Windows desktop feature. Pass --headless to serve the web UI"
            .into(),
    )
}

#[cfg(all(target_os = "windows", feature = "desktop"))]
mod cookies;
#[cfg(all(target_os = "windows", feature = "desktop"))]
mod site;

#[cfg(all(target_os = "windows", feature = "desktop"))]
mod imp {
    use super::{DesktopOptions, ServerConfig, cookies, site};
    use crate::challenge::{
        ChallengeRequest, ChallengeSolver, SolvedChallenge, capture_pending, captured_body,
        parse_captured, parse_status, scoped_capture_script, status_script,
    };
    use crate::challenge::{SiteLabels, SiteOutcome, SiteRequest};
    use crate::{RunningServer, start_with_challenge};
    use std::collections::VecDeque;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use std::sync::mpsc::{self, RecvTimeoutError, Sender};
    use std::time::{Duration, Instant};
    use tao::dpi::LogicalSize;
    use tao::event::{Event, StartCause, WindowEvent};
    use tao::event_loop::{ControlFlow, EventLoopBuilder, EventLoopProxy, EventLoopWindowTarget};
    use tao::window::WindowBuilder;
    use wry::{NewWindowResponse, Theme, WebContext, WebViewBuilder, WebViewBuilderExtWindows};

    const POLL_INTERVAL: Duration = Duration::from_millis(400);
    pub(super) const CHALLENGE_TIMEOUT: Duration = Duration::from_secs(300);
    const DEFAULT_BIND: &str = "127.0.0.1:8787";

    pub(super) enum UserEvent {
        Challenge(ChallengeJob),
        Visit(site::Job),
        SiteAction { id: u64, action: site::Action },
        SiteCapture { id: u64, revision: u64, raw: String },
        Status { id: u64, revision: u64, raw: String },
        Captured { id: u64, revision: u64, raw: String },
    }

    pub(super) struct ChallengeJob {
        id: u64,
        request: ChallengeRequest,
        cancelled: Arc<AtomicBool>,
        respond: Sender<Result<Option<SolvedChallenge>, String>>,
        deadline: Instant,
    }

    struct WindowChallengeSolver {
        proxy: EventLoopProxy<UserEvent>,
        next_id: AtomicU64,
    }

    impl ChallengeSolver for WindowChallengeSolver {
        fn visit(&self, request: SiteRequest) -> Result<SiteOutcome, String> {
            let id = self.next_id.fetch_add(1, Ordering::Relaxed) + 1;
            site::run(&self.proxy, request, id)
        }

        fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
            self.solve_current(request, Arc::new(AtomicBool::new(false)))
        }

        fn solve_current(
            &self,
            request: &ChallengeRequest,
            cancelled: Arc<AtomicBool>,
        ) -> Result<Option<SolvedChallenge>, String> {
            if cancelled.load(Ordering::Acquire) {
                return Ok(None);
            }
            let id = self.next_id.fetch_add(1, Ordering::Relaxed) + 1;
            let (respond, receiver) = mpsc::channel();
            let job = ChallengeJob {
                id,
                request: request.clone(),
                cancelled,
                respond,
                deadline: Instant::now() + CHALLENGE_TIMEOUT,
            };
            self.proxy
                .send_event(UserEvent::Challenge(job))
                .map_err(|_| "the Omnira window is closing".to_string())?;
            match receiver.recv_timeout(CHALLENGE_TIMEOUT + Duration::from_secs(10)) {
                Ok(outcome) => outcome,
                Err(RecvTimeoutError::Timeout) => {
                    Err("timed out waiting for the verification window".into())
                }
                Err(RecvTimeoutError::Disconnected) => {
                    Err("the verification window could not be opened".into())
                }
            }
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
                labels.unwrap_or_else(site::fallback_labels),
            )
        }
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum Phase {
        Polling,
        Capturing,
    }

    struct ActiveChallenge {
        id: u64,
        job: ChallengeJob,
        phase: Phase,
        next_poll: Instant,
        browser: site::Browser,
    }

    impl ActiveChallenge {
        fn new(job: ChallengeJob, browser: site::Browser) -> Self {
            let now = Instant::now();
            Self {
                id: job.id,
                job,
                phase: Phase::Polling,
                next_poll: now + POLL_INTERVAL,
                browser,
            }
        }

        fn current(&self) -> bool {
            !self.browser.closing()
                && !self.job.cancelled.load(Ordering::Acquire)
                && Instant::now() < self.job.deadline
        }

        fn continue_request(&mut self, proxy: &EventLoopProxy<UserEvent>) {
            if self.phase == Phase::Polling
                && self.current()
                && self.browser.continue_request(&self.job.request.url)
            {
                self.poll(proxy);
            }
        }

        fn poll(&mut self, proxy: &EventLoopProxy<UserEvent>) {
            if self.phase != Phase::Polling {
                return;
            }
            self.next_poll = Instant::now() + POLL_INTERVAL;
            if !self.current() || !self.browser.showing(&self.job.request.url) {
                return;
            }
            let script = status_script(self.job.request.wait_selector.as_deref());
            let id = self.id;
            let revision = self.browser.revision();
            let proxy = proxy.clone();
            let _ = self
                .browser
                .page
                .evaluate_script_with_callback(&script, move |raw| {
                    let _ = proxy.send_event(UserEvent::Status { id, revision, raw });
                });
        }

        fn capture(&mut self, proxy: &EventLoopProxy<UserEvent>) {
            if self.phase == Phase::Capturing {
                return;
            }
            if !self.current() || !self.browser.showing(&self.job.request.url) {
                return;
            }
            self.phase = Phase::Capturing;
            let id = self.id;
            let revision = self.browser.revision();
            let script = scoped_capture_script(&self.job.request);
            let proxy = proxy.clone();
            if self
                .browser
                .page
                .evaluate_script_with_callback(&script, move |raw| {
                    let _ = proxy.send_event(UserEvent::Captured { id, revision, raw });
                })
                .is_err()
            {
                self.phase = Phase::Polling;
            }
        }

        fn finish_capture(
            &mut self,
            revision: u64,
            raw: &str,
        ) -> Option<Result<Option<SolvedChallenge>, String>> {
            let same_page = || {
                self.browser.revision() == revision && self.browser.showing(&self.job.request.url)
            };
            if !self.current() {
                return Some(Ok(None));
            }
            if same_page() && !capture_pending(raw) {
                let result = solve_captured(self, raw);
                // WebView2 pumps window events during the URL-scoped cookie read.
                if !self.current() {
                    return Some(Ok(None));
                }
                if same_page() {
                    return Some(result);
                }
            }
            // A navigation may have replaced the document. Retain the user's
            // isolated session and wait for this same request to finish.
            self.phase = Phase::Polling;
            self.next_poll = Instant::now() + POLL_INTERVAL;
            None
        }
    }

    pub(super) fn run(mut config: ServerConfig, options: DesktopOptions) -> Result<(), String> {
        let event_loop = EventLoopBuilder::<UserEvent>::with_user_event().build();
        let proxy = event_loop.create_proxy();
        let solver = Arc::new(WindowChallengeSolver {
            proxy: proxy.clone(),
            next_id: AtomicU64::new(0),
        });

        let server = start_desktop_server(&mut config, solver, options.show_main_window)?;
        let base_url = server.base_url();
        if options.show_main_window {
            println!(
                "Omnira window on {base_url} (data: {})",
                options.data_dir.display()
            );
        } else {
            println!("Omnira server listening on {base_url}");
            println!("  data dir: {}", options.data_dir.display());
            match config.web_root.as_ref() {
                Some(root) => println!("  web root: {}", root.display()),
                None => println!(
                    "  web root: not found (build the web UI with `flutter build web` in app/ or pass --web-root)"
                ),
            }
            println!("  webview:  enabled (native WebView2 verification window)");
        }

        let mut main_id = None;
        let mut _main_window = None;
        let mut _main_webview = None;
        let mut _main_context = None;

        if options.show_main_window {
            let main_window = WindowBuilder::new()
                .with_title(&options.title)
                .with_inner_size(LogicalSize::new(1280.0, 820.0))
                .with_min_inner_size(LogicalSize::new(960.0, 600.0))
                .build(&event_loop)
                .map_err(|e| format!("cannot create the Omnira window: {e}"))?;
            main_id = Some(main_window.id());

            let webview_dir = options.data_dir.join("webview");
            let mut main_context = WebContext::new(Some(webview_dir.join("main")));
            let navigation_base = base_url.clone();
            let main_webview = WebViewBuilder::new_with_web_context(&mut main_context)
                .with_url(&base_url)
                .with_theme(Theme::Auto)
                .with_navigation_handler(move |url| {
                    if url.starts_with(&navigation_base)
                        || url.starts_with("about:")
                        || url.starts_with("data:")
                        || url.starts_with("blob:")
                    {
                        true
                    } else {
                        open_external(&url);
                        false
                    }
                })
                .with_new_window_req_handler(|url, _| {
                    open_external(&url);
                    NewWindowResponse::Deny
                })
                .build(&main_window)
                .map_err(|e| format!("cannot start the embedded browser (WebView2): {e}"))?;
            main_window.set_focus();
            _main_window = Some(main_window);
            _main_webview = Some(main_webview);
            _main_context = Some(main_context);
        }

        let mut server = Some(server);
        let mut active: Option<ActiveChallenge> = None;
        let mut visit: Option<site::Surface> = None;
        let mut queue: VecDeque<ChallengeJob> = VecDeque::new();

        event_loop.run(move |event, target, control_flow| {
            *control_flow = ControlFlow::Wait;
            match event {
                Event::UserEvent(UserEvent::Visit(job)) => {
                    if active.is_some() || visit.is_some() || !queue.is_empty() {
                        let _ = job.respond.send(Err("source.conflict".into()));
                    } else {
                        visit = site::Surface::start(job, target, &proxy);
                    }
                }
                Event::UserEvent(UserEvent::SiteCapture { id, revision, raw }) => {
                    if let Some(result) =
                        visit.as_ref().and_then(|v| v.captured(id, revision, &raw))
                        && let Some(window) = visit.take()
                    {
                        window.finish(result);
                    }
                }
                Event::UserEvent(UserEvent::SiteAction { id, action }) => {
                    if let Some(result) = visit.as_ref().and_then(|v| v.action(id, action, &proxy))
                        && let Some(window) = visit.take()
                    {
                        window.finish(result);
                    } else if let Some(current) = active.as_mut().filter(|job| job.id == id) {
                        match action {
                            site::Action::Close => {
                                cancel(&mut active);
                            }
                            site::Action::Continue => current.continue_request(&proxy),
                            _ => current.browser.navigate(action),
                        }
                    }
                }
                Event::UserEvent(UserEvent::Challenge(job)) => {
                    if visit.is_some() || queue.len() >= 8 {
                        let _ = job.respond.send(Err("source.conflict".into()));
                    } else {
                        queue.push_back(job);
                    }
                }
                Event::UserEvent(UserEvent::Status { id, revision, raw }) => {
                    if let Some(current) = active.as_mut().filter(|job| job.id == id)
                        && current.phase == Phase::Polling
                        && current.browser.revision() == revision
                        && parse_status(&raw).is_some_and(|status| status.ready)
                    {
                        current.capture(&proxy);
                    }
                }
                Event::UserEvent(UserEvent::Captured { id, revision, raw }) => {
                    if let Some(current) = active.as_mut().filter(|job| job.id == id)
                        && let Some(result) = current.finish_capture(revision, &raw)
                        && let Some(current) = active.take()
                    {
                        let _ = current.job.respond.send(result);
                    }
                }
                Event::WindowEvent {
                    window_id,
                    event: WindowEvent::Resized(_) | WindowEvent::ScaleFactorChanged { .. },
                    ..
                } => {
                    let browser = visit
                        .as_ref()
                        .map(|v| &v.browser)
                        .or_else(|| active.as_ref().map(|job| &job.browser));
                    if let Some(host) = browser.filter(|v| v.window.id() == window_id) {
                        host.resize();
                    }
                }
                Event::WindowEvent {
                    window_id,
                    event: WindowEvent::CloseRequested,
                    ..
                } => {
                    let closing = main_id == Some(window_id);
                    if (closing
                        || visit
                            .as_ref()
                            .is_some_and(|v| v.browser.window.id() == window_id))
                        && let Some(window) = visit.take()
                    {
                        window.finish(Ok(SiteOutcome::Closed));
                    }
                    if closing
                        || active
                            .as_ref()
                            .is_some_and(|job| job.browser.window.id() == window_id)
                    {
                        cancel(&mut active);
                    }
                    if closing {
                        queue.clear();
                        if let Some(server) = server.take() {
                            server.stop();
                        }
                        *control_flow = ControlFlow::Exit;
                    }
                }
                Event::MainEventsCleared => {
                    let now = Instant::now();
                    if visit.as_ref().is_some_and(|v| v.expired(now))
                        && let Some(window) = visit.take()
                    {
                        window.finish(Ok(SiteOutcome::Closed));
                    }
                    if active.as_ref().is_some_and(|job| !job.current()) {
                        cancel(&mut active);
                    }
                    if let Some(window) = &visit {
                        *control_flow = ControlFlow::WaitUntil(window.next_wake(now));
                    } else {
                        if active.is_none() {
                            active = next_challenge(&mut queue, target, &proxy);
                        }
                        if let Some(current) = active.as_mut() {
                            if now >= current.next_poll {
                                current.poll(&proxy);
                            }
                            let wake = if current.phase == Phase::Polling {
                                current.next_poll.min(current.job.deadline)
                            } else {
                                current.job.deadline.min(now + POLL_INTERVAL)
                            };
                            *control_flow = ControlFlow::WaitUntil(wake);
                        }
                    }
                }
                Event::NewEvents(StartCause::ResumeTimeReached { .. }) => {
                    // Polling is driven from MainEventsCleared, which follows
                    // this event in the same iteration.
                }
                Event::LoopDestroyed => {
                    if let Some(window) = visit.take() {
                        window.finish(Ok(SiteOutcome::Closed));
                    }
                    cancel(&mut active);
                    queue.clear();
                    if let Some(server) = server.take() {
                        server.stop();
                    }
                }
                _ => {}
            }
        });
    }

    fn start_desktop_server(
        config: &mut ServerConfig,
        solver: Arc<WindowChallengeSolver>,
        allow_fallback_port: bool,
    ) -> Result<RunningServer, String> {
        let solver: Arc<dyn ChallengeSolver> = solver;
        match start_with_challenge(config.clone(), Some(solver.clone())) {
            Ok(server) => Ok(server),
            Err(error) if allow_fallback_port && config.bind == DEFAULT_BIND => {
                // Another instance (or an older dev server) holds the default
                // port; fall back to an ephemeral loopback port for this window.
                config.bind = "127.0.0.1:0".into();
                start_with_challenge(config.clone(), Some(solver)).map_err(|fallback| {
                    format!("{error}; retrying on an ephemeral port also failed: {fallback}")
                })
            }
            Err(error) => Err(error),
        }
    }

    fn cancel(active: &mut Option<ActiveChallenge>) {
        if let Some(current) = active.take() {
            let _ = current.job.respond.send(Ok(None));
        }
    }

    fn next_challenge(
        queue: &mut VecDeque<ChallengeJob>,
        target: &EventLoopWindowTarget<UserEvent>,
        proxy: &EventLoopProxy<UserEvent>,
    ) -> Option<ActiveChallenge> {
        while let Some(job) = queue.pop_front() {
            if Instant::now() >= job.deadline || job.cancelled.load(Ordering::Acquire) {
                let _ = job.respond.send(Ok(None));
                continue;
            }
            match site::Browser::build(target, proxy, job.id, &job.request.url, None) {
                Ok(browser) => return Some(ActiveChallenge::new(job, browser)),
                Err(()) => {
                    let _ = job.respond.send(Err("source.unsupported".into()));
                }
            }
        }
        None
    }

    fn solve_captured(
        challenge: &ActiveChallenge,
        raw: &str,
    ) -> Result<Option<SolvedChallenge>, String> {
        if !challenge.current() || !challenge.browser.showing(&challenge.job.request.url) {
            return Err("source.conflict".into());
        }
        let page = parse_captured(raw)
            .ok_or_else(|| "the verification page did not return any content".to_string())?;
        let body = captured_body(&page.content_type, &page.html, &page.text);
        if body.trim().is_empty() {
            return Err("the verification page was empty".into());
        }
        let final_url = page.url;
        if !challenge.browser.showing(&final_url)
            || !challenge.browser.showing(&challenge.job.request.url)
        {
            return Err("source.permission".into());
        }
        let revision = challenge.browser.revision();
        let cookies = cookies::harvest(&challenge.browser.page, &final_url)?;
        if !challenge.current()
            || !challenge.browser.showing(&final_url)
            || challenge.browser.revision() != revision
        {
            return Err("source.cancelled".into());
        }
        Ok(Some(SolvedChallenge {
            final_url,
            html: body,
            cookies,
        }))
    }

    fn open_external(url: &str) {
        if !url.starts_with("http://") && !url.starts_with("https://") {
            return;
        }
        let _ = std::process::Command::new("rundll32")
            .args(["url.dll,FileProtocolHandler", url])
            .spawn();
    }
}
