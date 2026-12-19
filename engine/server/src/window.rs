//! Desktop window mode: runs `nextreader-server` as a native Windows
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
            title: "NextReader".into(),
            data_dir: data_dir.into(),
            show_main_window: true,
        }
    }

    pub fn headless(data_dir: impl Into<PathBuf>) -> Self {
        Self {
            title: "NextReader".into(),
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
mod imp {
    use super::{DesktopOptions, ServerConfig};
    use crate::challenge::{
        CAPTURE_SCRIPT, ChallengeCookie, ChallengeRequest, ChallengeSolver, SolvedChallenge,
        captured_body, host_of, normalize_cookie, parse_captured, parse_status, status_script,
    };
    use crate::{RunningServer, start_with_challenge};
    use std::collections::VecDeque;
    use std::path::Path;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::sync::mpsc::{self, RecvTimeoutError, Sender};
    use std::time::{Duration, Instant};
    use tao::dpi::LogicalSize;
    use tao::event::{Event, StartCause, WindowEvent};
    use tao::event_loop::{ControlFlow, EventLoopBuilder, EventLoopProxy, EventLoopWindowTarget};
    use tao::window::{UserAttentionType, Window, WindowBuilder};
    use wry::{
        NewWindowResponse, Theme, WebContext, WebView, WebViewBuilder, WebViewBuilderExtWindows,
    };

    const POLL_INTERVAL: Duration = Duration::from_millis(400);
    const CHALLENGE_TIMEOUT: Duration = Duration::from_secs(300);
    /// Stay hidden while polling so pages with warm cookies or automatic JS
    /// checks complete invisibly without popping a window in front of the user.
    const SILENT_GRACE: Duration = Duration::from_secs(5);
    const DEFAULT_BIND: &str = "127.0.0.1:8787";

    enum UserEvent {
        Challenge(ChallengeJob),
        Status { id: u64, raw: String },
        Captured { id: u64, raw: String },
    }

    struct ChallengeJob {
        id: u64,
        request: ChallengeRequest,
        respond: Sender<Result<Option<SolvedChallenge>, String>>,
        deadline: Instant,
    }

    struct WindowChallengeSolver {
        proxy: EventLoopProxy<UserEvent>,
        next_id: AtomicU64,
    }

    impl ChallengeSolver for WindowChallengeSolver {
        fn solve(&self, request: &ChallengeRequest) -> Result<Option<SolvedChallenge>, String> {
            let id = self.next_id.fetch_add(1, Ordering::Relaxed) + 1;
            let (respond, receiver) = mpsc::channel();
            let job = ChallengeJob {
                id,
                request: request.clone(),
                respond,
                deadline: Instant::now() + CHALLENGE_TIMEOUT,
            };
            self.proxy
                .send_event(UserEvent::Challenge(job))
                .map_err(|_| "the NextReader window is closing".to_string())?;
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
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum Phase {
        Polling,
        Capturing,
    }

    /// Single reusable persistent WebView2 challenge worker backed by
    /// `data_dir/webview/challenge` so Chromium cookies stay warm across
    /// requests and restarts without creating a new OS window every time.
    struct ReusableChallengeHost {
        // Dropped first so the webview tears down before its host window.
        webview: WebView,
        _context: WebContext,
        window: Window,
        visible: bool,
    }

    impl ReusableChallengeHost {
        fn new(target: &EventLoopWindowTarget<UserEvent>, data_dir: &Path) -> Result<Self, ()> {
            let window = WindowBuilder::new()
                .with_title("Verify — NextReader")
                .with_inner_size(LogicalSize::new(1000.0, 780.0))
                .with_min_inner_size(LogicalSize::new(560.0, 480.0))
                .with_visible(false)
                .build(target)
                .map_err(|_| ())?;
            let mut context = WebContext::new(Some(data_dir.join("webview").join("challenge")));
            let webview = WebViewBuilder::new_with_web_context(&mut context)
                .with_url("about:blank")
                .with_user_agent(nextreader_engine::api::wasm_source_user_agent())
                .with_theme(Theme::Auto)
                .build(&window)
                .map_err(|_| ())?;
            Ok(Self {
                webview,
                _context: context,
                window,
                visible: false,
            })
        }

        fn begin_job(&mut self, url: &str) {
            let host = host_of(url);
            let title = if host.is_empty() {
                "Verify — NextReader".to_string()
            } else {
                format!("Verify {host} — NextReader")
            };
            self.window.set_title(&title);
            self.hide();
            let _ = self.webview.load_url(url);
        }

        fn reveal(&mut self) {
            if !self.visible {
                self.window.set_visible(true);
                self.window.set_focus();
                self.window
                    .request_user_attention(Some(UserAttentionType::Critical));
                self.visible = true;
            }
        }

        fn hide(&mut self) {
            if self.visible {
                self.window.set_visible(false);
                self.visible = false;
            }
        }

        fn park(&mut self) {
            self.hide();
            let _ = self.webview.load_url("about:blank");
        }
    }

    struct ActiveChallenge {
        id: u64,
        job: ChallengeJob,
        phase: Phase,
        next_poll: Instant,
        reveal_at: Instant,
    }

    impl ActiveChallenge {
        fn new(job: ChallengeJob) -> Self {
            let now = Instant::now();
            Self {
                id: job.id,
                job,
                phase: Phase::Polling,
                next_poll: now + POLL_INTERVAL,
                reveal_at: now + SILENT_GRACE,
            }
        }

        fn poll(&mut self, webview: &WebView, proxy: &EventLoopProxy<UserEvent>) {
            if self.phase != Phase::Polling {
                return;
            }
            self.next_poll = Instant::now() + POLL_INTERVAL;
            let script = status_script(self.job.request.wait_selector.as_deref());
            let id = self.id;
            let proxy = proxy.clone();
            let _ = webview.evaluate_script_with_callback(&script, move |raw| {
                let _ = proxy.send_event(UserEvent::Status { id, raw });
            });
        }

        fn capture(&mut self, webview: &WebView, proxy: &EventLoopProxy<UserEvent>) {
            if self.phase == Phase::Capturing {
                return;
            }
            self.phase = Phase::Capturing;
            let id = self.id;
            let proxy = proxy.clone();
            let _ = webview.evaluate_script_with_callback(CAPTURE_SCRIPT, move |raw| {
                let _ = proxy.send_event(UserEvent::Captured { id, raw });
            });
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
                "NextReader window on {base_url} (data: {})",
                options.data_dir.display()
            );
        } else {
            println!("NextReader server listening on {base_url}");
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
                .map_err(|e| format!("cannot create the NextReader window: {e}"))?;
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

        let data_dir = options.data_dir.clone();
        let mut server = Some(server);
        let mut challenge_host: Option<ReusableChallengeHost> = None;
        let mut active: Option<ActiveChallenge> = None;
        let mut queue: VecDeque<ChallengeJob> = VecDeque::new();

        event_loop.run(move |event, target, control_flow| {
            *control_flow = ControlFlow::Wait;
            match event {
                Event::UserEvent(UserEvent::Challenge(job)) => {
                    if active.is_some() {
                        queue.push_back(job);
                    } else if let Some(started) =
                        begin_challenge(job, &mut challenge_host, target, &data_dir)
                    {
                        active = Some(started);
                    }
                }
                Event::UserEvent(UserEvent::Status { id, raw }) => {
                    let polling = active
                        .as_ref()
                        .is_some_and(|current| current.id == id && current.phase == Phase::Polling);
                    if polling
                        && parse_status(&raw).is_some_and(|status| status.ready)
                        && let (Some(current), Some(host)) =
                            (active.as_mut(), challenge_host.as_ref())
                    {
                        current.capture(&host.webview, &proxy);
                    }
                }
                Event::UserEvent(UserEvent::Captured { id, raw }) => {
                    let matched = active.as_ref().is_some_and(|current| current.id == id);
                    if matched {
                        if let (Some(current), Some(host)) =
                            (active.take(), challenge_host.as_mut())
                        {
                            let outcome = solve_captured(&host.webview, &current, &raw);
                            let _ = current.job.respond.send(outcome);
                            host.park();
                        }
                        if let Some(next) =
                            next_challenge(&mut queue, &mut challenge_host, target, &data_dir)
                        {
                            active = Some(next);
                        }
                    }
                }
                Event::WindowEvent {
                    window_id,
                    event: WindowEvent::CloseRequested,
                    ..
                } => {
                    if main_id == Some(window_id) {
                        challenge_host = None;
                        if let Some(server) = server.take() {
                            server.stop();
                        }
                        *control_flow = ControlFlow::Exit;
                    } else if challenge_host
                        .as_ref()
                        .is_some_and(|host| host.window.id() == window_id)
                    {
                        if let Some(current) = active.take() {
                            let _ = current.job.respond.send(Ok(None));
                        }
                        if let Some(host) = challenge_host.as_mut() {
                            host.park();
                        }
                        if let Some(next) =
                            next_challenge(&mut queue, &mut challenge_host, target, &data_dir)
                        {
                            active = Some(next);
                        }
                    }
                }
                Event::MainEventsCleared => {
                    let now = Instant::now();
                    let expired = active
                        .as_ref()
                        .is_some_and(|current| now >= current.job.deadline);
                    if expired {
                        if let Some(current) = active.take() {
                            let _ = current.job.respond.send(Ok(None));
                        }
                        if let Some(host) = challenge_host.as_mut() {
                            host.park();
                        }
                        if let Some(next) =
                            next_challenge(&mut queue, &mut challenge_host, target, &data_dir)
                        {
                            active = Some(next);
                        }
                    }
                    if let (Some(current), Some(host)) = (active.as_mut(), challenge_host.as_mut())
                    {
                        // Reveal the hidden challenge window ONLY if silent polling did
                        // not pass within SILENT_GRACE (human verification needed).
                        if current.phase == Phase::Polling && now >= current.reveal_at {
                            host.reveal();
                        }
                        if now >= current.next_poll {
                            current.poll(&host.webview, &proxy);
                        }
                        let next_wake =
                            current
                                .next_poll
                                .min(current.job.deadline)
                                .min(if host.visible {
                                    current.job.deadline
                                } else {
                                    current.reveal_at
                                });
                        *control_flow = ControlFlow::WaitUntil(next_wake);
                    }
                }
                Event::NewEvents(StartCause::ResumeTimeReached { .. }) => {
                    // Polling is driven from MainEventsCleared, which follows
                    // this event in the same iteration.
                }
                Event::LoopDestroyed => {
                    challenge_host = None;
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

    fn next_challenge(
        queue: &mut VecDeque<ChallengeJob>,
        host: &mut Option<ReusableChallengeHost>,
        target: &EventLoopWindowTarget<UserEvent>,
        data_dir: &Path,
    ) -> Option<ActiveChallenge> {
        while let Some(job) = queue.pop_front() {
            if let Some(started) = begin_challenge(job, host, target, data_dir) {
                return Some(started);
            }
        }
        None
    }

    fn begin_challenge(
        job: ChallengeJob,
        host_slot: &mut Option<ReusableChallengeHost>,
        target: &EventLoopWindowTarget<UserEvent>,
        data_dir: &Path,
    ) -> Option<ActiveChallenge> {
        if host_slot.is_none() {
            match ReusableChallengeHost::new(target, data_dir) {
                Ok(created) => *host_slot = Some(created),
                Err(()) => {
                    let _ = job
                        .respond
                        .send(Err("cannot create hidden verification WebView2".into()));
                    return None;
                }
            }
        }
        if let Some(host) = host_slot.as_mut() {
            host.begin_job(&job.request.url);
            return Some(ActiveChallenge::new(job));
        }
        None
    }

    fn solve_captured(
        webview: &WebView,
        challenge: &ActiveChallenge,
        raw: &str,
    ) -> Result<Option<SolvedChallenge>, String> {
        let page = parse_captured(raw)
            .ok_or_else(|| "the verification page did not return any content".to_string())?;
        let body = captured_body(&page.content_type, &page.html, &page.text);
        if body.trim().is_empty() {
            return Err("the verification page was empty".into());
        }
        let final_url = if page.url.trim().is_empty() {
            challenge.job.request.url.clone()
        } else {
            page.url
        };
        let cookies = harvest_cookies(webview, &final_url);
        Ok(Some(SolvedChallenge {
            final_url,
            html: body,
            cookies,
        }))
    }

    fn harvest_cookies(webview: &WebView, url: &str) -> Vec<ChallengeCookie> {
        let list = webview
            .cookies_for_url(url)
            .or_else(|_| webview.cookies())
            .unwrap_or_default();
        let fallback = host_of(url);
        list.into_iter()
            .filter_map(|cookie| {
                normalize_cookie(
                    cookie.name().to_string(),
                    cookie.value().to_string(),
                    cookie.domain().map(str::to_string),
                    cookie.path().map(str::to_string),
                    cookie.secure(),
                    &fallback,
                )
            })
            .collect()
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
