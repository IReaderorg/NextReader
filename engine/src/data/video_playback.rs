//! A short-lived capability for the platform media decoder or one approved peer.
//! Only the engine knows the upstream URL. No generic proxy, credential
//! forwarding, directory access or on-disk media cache is exposed.
use super::wasm_sources::video::{AdaptiveSession, VideoAsset};
pub mod captions;
pub mod destinations;
pub mod offline;
pub mod progress;
use std::{
    collections::HashMap,
    io::{self, Read, Write},
    net::{Ipv4Addr, TcpListener, TcpStream},
    sync::{
        Arc, LazyLock, Mutex, OnceLock, Weak,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const MAX_PLAYERS: usize = 3;
const MAX_CONNECTIONS: usize = 5;
const MAX_AGE: Duration = Duration::from_secs(6 * 60 * 60);
const RECHECK: Duration = Duration::from_secs(10);
const UNAVAILABLE: &str = "video.unavailable";

static PLAYERS: LazyLock<Mutex<HashMap<String, Weak<Player>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

enum Asset {
    Remote(Arc<VideoAsset>),
    Local(Box<offline::Saved>),
}

struct Player {
    asset: Asset,
    adaptive: OnceLock<AdaptiveSession>,
    host: String,
    path: String,
    created: Instant,
    lifetime: Duration,
    live_reader: Mutex<()>,
    caption_job: Mutex<Option<String>>,
    stopped: AtomicBool,
    connections: AtomicUsize,
    used: AtomicBool,
    completion_recorded: AtomicBool,
    stream_outcome: AtomicUsize,
    destination: Option<destinations::Scope>,
}

pub fn open(asset: VideoAsset) -> Result<String, String> {
    register(Asset::Remote(Arc::new(asset)))
}

fn register(asset: Asset) -> Result<String, String> {
    let (ticket, _player) = start_listener(asset, Ipv4Addr::LOCALHOST, None)?;
    Ok(ticket)
}

/// Called during installation writes as well as profile locks. Match only
/// immutable grant identities here. Destination players follow their owner.
pub(in crate::data) fn revoke(dir: &str, id: Option<&str>) {
    let mut stopped = Vec::new();
    {
        let players = PLAYERS.lock().unwrap_or_else(|e| e.into_inner());
        for player in players.values().filter_map(Weak::upgrade) {
            if matches!(&player.asset, Asset::Remote(asset) if asset.uses_source(dir, id)) {
                player.stopped.store(true, Ordering::Release);
                stopped.push(player);
            }
        }
    }
    for player in stopped {
        captions::stop(&player);
    }
}

fn start_listener(
    asset: Asset,
    local: Ipv4Addr,
    destination: Option<destinations::Scope>,
) -> Result<(String, Arc<Player>), String> {
    // Reserve capacity before binding. Destinations have a separate limit
    // and depend on an already registered parent ticket.
    let registry = if destination.is_none() {
        let mut players = PLAYERS.lock().map_err(|_| UNAVAILABLE)?;
        players.retain(|_, entry| entry.strong_count() > 0);
        if players.len() >= MAX_PLAYERS {
            return Err("video.limit".into());
        }
        Some(players)
    } else {
        None
    };
    let mut random = [0; 32];
    getrandom::fill(&mut random).map_err(|_| UNAVAILABLE)?;
    let path = format!("/{}", omnira_source_host::runtime::sha256_hex(&random));
    let listener = TcpListener::bind((local, 0)).map_err(|_| UNAVAILABLE)?;
    listener.set_nonblocking(true).map_err(|_| UNAVAILABLE)?;
    let host = listener.local_addr().map_err(|_| UNAVAILABLE)?.to_string();
    let ticket = format!("http://{host}{path}");
    let lifetime = match &asset {
        Asset::Remote(remote) => match remote.quality().expires_at {
            Some(end) => {
                let until = Duration::from_secs(u64::try_from(end).map_err(|_| "video.expired")?);
                let now = SystemTime::now()
                    .duration_since(UNIX_EPOCH)
                    .map_err(|_| "video.expired")?;
                until.checked_sub(now).ok_or("video.expired")?.min(MAX_AGE)
            }
            None => MAX_AGE,
        },
        Asset::Local(_) => MAX_AGE,
    };
    let player = Arc::new(Player {
        asset,
        adaptive: OnceLock::new(),
        host,
        path,
        created: Instant::now(),
        lifetime,
        live_reader: Mutex::new(()),
        caption_job: Mutex::new(None),
        stopped: AtomicBool::new(false),
        connections: AtomicUsize::new(0),
        used: AtomicBool::new(false),
        completion_recorded: AtomicBool::new(false),
        stream_outcome: AtomicUsize::new(0),
        destination,
    });
    if let Some(mut players) = registry {
        // Make setup revocable before consulting the installation. A source
        // writer can hold the installation lock while stopping this ticket.
        players.insert(ticket.clone(), Arc::downgrade(&player));
        drop(players);
        if !player.active() {
            return Err("video.stale".into());
        }
        if let Asset::Remote(remote) = &player.asset {
            if let Some(session) = AdaptiveSession::new(remote, &ticket)? {
                player.adaptive.set(session).map_err(|_| UNAVAILABLE)?;
            } else if !remote.still_allowed() {
                return Err("video.stale".into());
            }
        }
    }
    if !player.active() {
        return Err("video.stale".into());
    }
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_io()
        .enable_time()
        .build()
        .map_err(|_| UNAVAILABLE)?;
    let _guard = runtime.enter();
    let socket = tokio::net::TcpListener::from_std(listener).map_err(|_| UNAVAILABLE)?;
    drop(_guard);
    let worker = Arc::clone(&player);
    thread::Builder::new()
        .name("media-listener".into())
        .spawn(move || {
            runtime.block_on(worker.listen(socket));
            worker.stopped.store(true, Ordering::Release);
            captions::stop(&worker);
            if let Some(scope) = &worker.destination {
                let _ = scope.stop(&worker);
            }
        })
        .map_err(|_| UNAVAILABLE)?;
    if !player.active() {
        return Err("video.stale".into());
    }
    Ok((ticket, player))
}

fn current(ticket: &str) -> Result<Arc<Player>, String> {
    PLAYERS
        .lock()
        .map_err(|_| UNAVAILABLE)?
        .get(ticket)
        .and_then(Weak::upgrade)
        .filter(|player| player.active())
        .ok_or_else(|| "video.expired".into())
}

fn review_asset<'a>(dir: &str, player: &'a Player) -> Result<&'a VideoAsset, String> {
    match &player.asset {
        Asset::Remote(asset)
            if player.destination.is_none() && asset.belongs_to(dir) && player.active() =>
        {
            Ok(asset)
        }
        _ => Err("video.permission".into()),
    }
}

pub fn redirect_origin(dir: &str, ticket: &str) -> Result<Option<String>, String> {
    let player = current(ticket)?;
    review_asset(dir, &player)?.pending_redirect()
}

pub fn redirect_decision(
    dir: &str,
    ticket: &str,
    origin: &str,
    approved: bool,
) -> Result<(), String> {
    let player = current(ticket)?;
    review_asset(dir, &player)?.decide_redirect(origin, approved)
}

pub fn timeline(ticket: &str) -> Result<crate::domain::video::VideoTimeline, String> {
    let player = current(ticket)?;
    match &player.asset {
        Asset::Remote(asset) if asset.still_allowed() => {
            let mut timeline = asset.timeline().clone();
            timeline.preview_interval_ms = asset.preview_interval_ms();
            Ok(timeline)
        }
        Asset::Remote(_) => Err("video.stale".into()),
        Asset::Local(saved) => saved.timeline(),
    }
}

/// A single, cropped frame belonging to this player. No separate image
/// fetcher or reusable upstream sprite address is exposed to the UI.
pub fn preview(ticket: &str, position_ms: u32) -> Result<Vec<u8>, String> {
    let player = current(ticket)?;
    let Asset::Remote(asset) = &player.asset else {
        return Err("video.unsupported".into());
    };
    if !asset.still_allowed() {
        return Err("video.stale".into());
    }
    let bytes = asset.preview(position_ms)?;
    if !player.active() || !asset.still_allowed() {
        return Err("video.stale".into());
    }
    Ok(bytes)
}

/// Read a reviewed track through the same grant and limits as playback.
/// No subtitle URL or raw HTTP response is returned to the player.
pub fn subtitles(
    ticket: &str,
    index: usize,
) -> Result<Vec<crate::domain::video::VideoCue>, String> {
    let player = current(ticket)?;
    let asset = match &player.asset {
        Asset::Remote(asset) => asset,
        Asset::Local(saved) => return saved.subtitles(index),
    };
    remote_subtitles(asset, index, &|| player.active())
}

pub(super) fn remote_subtitles(
    asset: &VideoAsset,
    index: usize,
    active: &dyn Fn() -> bool,
) -> Result<Vec<crate::domain::video::VideoCue>, String> {
    if index >= asset.subtitles() {
        return Err("video.caption".into());
    }
    let stream = asset.open_while(None, Some(index), active)?;
    if stream.length > 2 * 1024 * 1024 {
        return Err("video.limit".into());
    }
    let mut buffer = Vec::with_capacity(stream.length as usize);
    stream
        .body
        .take(stream.length)
        .read_to_end(&mut buffer)
        .map_err(|_| "video.network")?;
    if buffer.len() as u64 != stream.length || !active() || !asset.still_allowed() {
        return Err("video.stale".into());
    }
    crate::domain::video::subtitles::parse(&buffer)
}

pub fn close(ticket: &str) -> Result<(), String> {
    let player = PLAYERS
        .lock()
        .map_err(|_| UNAVAILABLE)?
        .remove(ticket)
        .and_then(|entry| entry.upgrade());
    if let Some(player) = player {
        player.stopped.store(true, Ordering::Release);
        captions::stop(&player);
    }
    Ok(())
}

impl Player {
    fn active(&self) -> bool {
        !self.stopped.load(Ordering::Acquire)
            && self.created.elapsed() < self.lifetime
            && !matches!(&self.asset, Asset::Local(saved) if !saved.active())
            && self
                .destination
                .as_ref()
                .is_none_or(|scope| scope.active(self))
    }

    async fn listen(self: &Arc<Self>, socket: tokio::net::TcpListener) {
        let mut rechecked = Instant::now();
        while self.active() {
            if self.destination.is_some() && rechecked.elapsed() >= RECHECK {
                if matches!(&self.asset, Asset::Remote(asset) if !asset.destination_allowed()) {
                    break;
                }
                rechecked = Instant::now();
            }
            // Recover abandoned requests, including a tab closed during launch.
            if !self.used.load(Ordering::Acquire)
                && self.created.elapsed() > Duration::from_secs(120)
            {
                break;
            }
            let (socket, peer) =
                match tokio::time::timeout(Duration::from_secs(2), socket.accept()).await {
                    Err(_) => continue,
                    Ok(Err(_)) => break,
                    Ok(Ok(connection)) => connection,
                };
            let accepted = match &self.destination {
                Some(scope) => peer.ip() == scope.peer,
                None => peer.ip().is_loopback(),
            };
            if !accepted
                || !self.active()
                || self.connections.load(Ordering::Acquire) >= MAX_CONNECTIONS
            {
                continue;
            }
            let Ok(socket) = socket.into_std() else {
                continue;
            };
            self.connections.fetch_add(1, Ordering::AcqRel);
            let player = Arc::clone(self);
            let worker = thread::Builder::new()
                .name("media-read".into())
                .spawn(move || {
                    let _ = player.serve(socket);
                    player.connections.fetch_sub(1, Ordering::AcqRel);
                });
            if worker.is_err() {
                self.connections.fetch_sub(1, Ordering::AcqRel);
            }
        }
    }

    // A media player may read hundreds of ranges or segments. Record the
    // first upstream outcome and at most one later failure per session.
    fn report_stream(&self, start: Instant, error: Option<&str>) {
        let Asset::Remote(remote) = &self.asset else {
            return;
        };
        if self.destination.is_some()
            || !self.active()
            || matches!(
                error,
                Some("video.range" | "video.cancelled" | "source.cancelled")
            )
        {
            return;
        }
        let outcome = if error.is_some() { 2 } else { 1 };
        if self.stream_outcome.fetch_max(outcome, Ordering::Relaxed) < outcome {
            remote.stream_health(error, start.elapsed());
        }
    }

    fn serve(&self, mut socket: TcpStream) -> io::Result<()> {
        socket.set_nonblocking(false)?;
        socket.set_read_timeout(Some(Duration::from_secs(4)))?;
        socket.set_write_timeout(Some(Duration::from_secs(15)))?;
        let mut bytes = [0; 16 * 1024];
        let mut count = 0;
        let started = Instant::now();
        let request = loop {
            if !self.active() || started.elapsed() > Duration::from_secs(6) || count == bytes.len()
            {
                return empty(&mut socket, "400 Bad Request");
            }
            let read = socket.read(&mut bytes[count..])?;
            if read == 0 {
                return Ok(());
            }
            count += read;
            let mut headers = [httparse::EMPTY_HEADER; 64];
            let mut message = httparse::Request::new(&mut headers);
            match message.parse(&bytes[..count]) {
                Ok(httparse::Status::Partial) => continue,
                Ok(httparse::Status::Complete(n)) if n == count => {
                    break self.request(&message);
                }
                _ => return empty(&mut socket, "400 Bad Request"),
            }
        };
        let Some(request) = request else {
            return empty(&mut socket, "404 Not Found");
        };
        if request.method == "OPTIONS" {
            return empty(&mut socket, "204 No Content");
        }
        if !self.active() {
            return empty(&mut socket, "410 Gone");
        }
        let direct_live = self.adaptive.get().is_none()
            && matches!(&self.asset,
            Asset::Remote(asset) if asset.quality().live && !asset.quality().seekable);
        // A station must not multiply a reader's long-lived upstream socket
        // for parallel decoder probes or a second local client.
        let _reader = if direct_live {
            let Ok(guard) = self.live_reader.try_lock() else {
                return empty(&mut socket, "409 Conflict");
            };
            Some(guard)
        } else {
            None
        };
        self.used.store(true, Ordering::Release);
        let range = request.range.as_deref();
        let started = Instant::now();
        let opened = match &self.asset {
            Asset::Remote(asset) => match self.adaptive.get() {
                Some(session) => session.open(asset, &request.path, range, &|| self.active()),
                None => asset.open_while(range, None, &|| self.active()),
            },
            Asset::Local(saved) => saved.open(range),
        };
        if let Err(error) = &opened
            && request.method == "GET"
        {
            self.report_stream(started, Some(error.as_str()));
        }
        let mut stream = match opened {
            Ok(stream) => stream,
            Err(error) => {
                return empty(
                    &mut socket,
                    match error.as_str() {
                        "video.range" => "416 Range Not Satisfiable",
                        "video.expired" | "video.permission" | "video.stale" => "410 Gone",
                        "video.unsupported" => "415 Unsupported Media Type",
                        "video.limit" => "413 Content Too Large",
                        _ => "502 Bad Gateway",
                    },
                );
            }
        };
        if !self.active() {
            return empty(&mut socket, "410 Gone");
        }
        let status = if stream.content_range.is_some() {
            "206 Partial Content"
        } else {
            "200 OK"
        };
        let headers = if self.destination.is_some() {
            HANDOFF_HEADERS
        } else {
            HEADERS
        };
        write!(
            socket,
            "HTTP/1.1 {status}\r\n{headers}Content-Type: {}\r\n",
            stream.mime
        )?;
        if stream.live {
            socket.write_all(b"Accept-Ranges: none\r\n")?;
        } else {
            write!(
                socket,
                "Content-Length: {}\r\nAccept-Ranges: bytes\r\n",
                stream.length
            )?;
        }
        if let Some(range) = &stream.content_range {
            write!(socket, "Content-Range: {range}\r\n")?;
        }
        socket.write_all(b"\r\n")?;
        if request.method == "HEAD" {
            return Ok(());
        }
        let mut remaining = stream.length;
        let mut rechecked = Instant::now();
        let mut buf = [0; 64 * 1024];
        while remaining != 0 && self.active() {
            let limit = remaining.min(buf.len() as u64) as usize;
            let size = stream.body.read(&mut buf[..limit]).inspect_err(|_| {
                self.report_stream(started, Some("source.network"));
            })?;
            if size == 0 || !self.active() {
                if !stream.live && remaining != 0 && self.active() {
                    self.report_stream(started, Some("source.network"));
                }
                break;
            }
            if remaining == stream.length {
                self.report_stream(started, None);
            }
            if rechecked.elapsed() >= RECHECK {
                if matches!(&self.asset, Asset::Remote(asset) if !asset.still_allowed()) {
                    self.stopped.store(true, Ordering::Release);
                    break;
                }
                rechecked = Instant::now();
            }
            socket.write_all(&buf[..size])?;
            remaining -= size as u64;
        }
        Ok(())
    }

    fn request(&self, message: &httparse::Request<'_, '_>) -> Option<MediaRequest> {
        let method = match message.method? {
            "GET" => "GET",
            "HEAD" => "HEAD",
            "OPTIONS" if self.destination.is_none() => "OPTIONS",
            _ => return None,
        };
        let mut host = false;
        let mut range = None;
        for header in message.headers.iter() {
            if self.destination.is_some()
                && ["origin", "cookie", "authorization", "proxy-authorization"]
                    .iter()
                    .any(|name| header.name.eq_ignore_ascii_case(name))
            {
                return None;
            }
            if header.name.eq_ignore_ascii_case("host") {
                if host || header.value != self.host.as_bytes() {
                    return None;
                }
                host = true;
            } else if header.name.eq_ignore_ascii_case("range") {
                if range.is_some() || header.value.len() > 96 {
                    return None;
                }
                range = Some(std::str::from_utf8(header.value).ok()?.to_owned());
            } else if header.name.eq_ignore_ascii_case("transfer-encoding")
                || header.name.eq_ignore_ascii_case("content-length") && header.value != b"0"
            {
                return None;
            }
        }
        if !host {
            return None;
        }
        let path = message.path?.strip_prefix(&self.path)?;
        if path != "/video"
            && !self
                .adaptive
                .get()
                .is_some_and(|session| session.accepts(path))
        {
            return None;
        }
        Some(MediaRequest {
            method,
            range,
            path: path.to_owned(),
        })
    }
}

struct MediaRequest {
    method: &'static str,
    range: Option<String>,
    path: String,
}

// Anonymous media embeds can come from an opaque webview origin. Access
// requires the per-player random path. No cookies or credentials are used.
const HEADERS: &str = "Connection: close\r\nCache-Control: no-store\r\n\
    Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Methods: GET, HEAD, OPTIONS\r\n\
    Access-Control-Allow-Headers: Range\r\nAccess-Control-Expose-Headers: Content-Range, Accept-Ranges\r\n\
    Referrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n";

const HANDOFF_HEADERS: &str = "Connection: close\r\nCache-Control: no-store\r\n\
    Referrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n";

fn empty(socket: &mut TcpStream, status: &str) -> io::Result<()> {
    write!(
        socket,
        "HTTP/1.1 {status}\r\n{HEADERS}Content-Length: 0\r\n\r\n"
    )
}
