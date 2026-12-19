//! Local HTTP server that exposes the Rust engine to the Flutter web UI.
//!
//! The server owns the data directory (`library.sqlite3` and `wasm_sources/`),
//! serves the compiled Flutter web build, and answers JSON RPC calls on
//! `POST /rpc`. Every RPC method maps one-to-one onto a `nextreader_engine::api`
//! function with the same snake_case name, except that the server injects the
//! database path and WASM sources directory.

pub mod challenge;
pub mod dpapi;
pub mod http;
pub mod instance;
mod lan;
pub use lan::LanIdentity;
mod origin;
pub mod platform;
pub mod rpc;
pub mod window;

use challenge::ChallengeSolver;
use std::fs;
use std::net::{SocketAddr, TcpListener};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

#[derive(Debug, Clone)]
pub struct ServerConfig {
    pub bind: String,
    /// Optional exact origin for a separately served development UI.
    pub allowed_origin: Option<String>,
    /// Only explicit mutual TLS mode accepts private network connections.
    pub lan: Option<LanIdentity>,
    pub data_dir: PathBuf,
    pub web_root: Option<PathBuf>,
}

impl ServerConfig {
    pub fn new(data_dir: impl Into<PathBuf>) -> Self {
        Self {
            bind: "127.0.0.1:8787".into(),
            allowed_origin: None,
            lan: None,
            data_dir: data_dir.into(),
            web_root: None,
        }
    }
}

pub struct ServerState {
    pub config: ServerConfig,
    registration: Option<instance::Registration>,
    lan_tls: Option<lan::LanTls>,
    pub upload_counter: AtomicU64,
    pub db_lock: Mutex<()>,
    pub source_lock: Mutex<()>,
    pub platform_lock: Mutex<()>,
    // Only accessed while holding platform_lock. A restart rechecks the stores.
    cloud_credentials_migrated: AtomicBool,
    tracking_credentials_migrated: AtomicBool,
    pub challenge_solver: Option<Arc<dyn ChallengeSolver>>,
}

impl ServerState {
    pub fn new(config: ServerConfig) -> Result<Self, String> {
        Self::with_challenge(config, None)
    }

    pub fn with_challenge(
        config: ServerConfig,
        challenge_solver: Option<Arc<dyn ChallengeSolver>>,
    ) -> Result<Self, String> {
        origin::validate_setting(config.allowed_origin.as_deref())?;
        if config.lan.is_some() && config.allowed_origin.is_some() {
            return Err("LAN mode only supports the built-in same-origin web UI.".into());
        }
        let lan_tls = config
            .lan
            .as_ref()
            .map(|identity| lan::LanTls::new(identity, config.web_root.as_deref()))
            .transpose()?;
        fs::create_dir_all(&config.data_dir)
            .map_err(|e| format!("cannot create data directory: {e}"))?;
        Ok(Self {
            config,
            registration: None,
            lan_tls,
            upload_counter: AtomicU64::new(0),
            db_lock: Mutex::new(()),
            source_lock: Mutex::new(()),
            platform_lock: Mutex::new(()),
            cloud_credentials_migrated: AtomicBool::new(false),
            tracking_credentials_migrated: AtomicBool::new(false),
            challenge_solver,
        })
    }

    pub fn db_path(&self) -> String {
        self.config
            .data_dir
            .join("library.sqlite3")
            .to_string_lossy()
            .into_owned()
    }

    pub fn sources_dir(&self) -> String {
        self.config
            .data_dir
            .join("wasm_sources")
            .to_string_lossy()
            .into_owned()
    }

    pub fn uploads_dir(&self) -> PathBuf {
        self.config.data_dir.join("uploads")
    }

    pub fn vault_path(&self) -> PathBuf {
        self.config.data_dir.join("vault.json")
    }

    pub fn backups_dir(&self) -> PathBuf {
        self.config.data_dir.join("backups")
    }

    pub fn prefs_path(&self) -> PathBuf {
        self.config.data_dir.join("preferences.json")
    }

    pub fn next_upload_id(&self) -> u64 {
        self.upload_counter.fetch_add(1, Ordering::Relaxed)
    }
}

pub struct RunningServer {
    pub addr: SocketAddr,
    secure: bool,
    stop: Arc<AtomicBool>,
    join: Option<JoinHandle<()>>,
}

impl RunningServer {
    pub fn base_url(&self) -> String {
        let scheme = if self.secure { "https" } else { "http" };
        format!("{scheme}://{}", self.addr)
    }

    pub fn stop(mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

impl Drop for RunningServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
    }
}

/// Binds the configured address and serves requests on background threads.
pub fn start(config: ServerConfig) -> Result<RunningServer, String> {
    start_with_challenge(config, None)
}

/// Like [`start`], but with a [`ChallengeSolver`] that satisfies WASM source
/// WebView verification requests transparently inside RPC calls.
pub fn start_with_challenge(
    config: ServerConfig,
    challenge_solver: Option<Arc<dyn ChallengeSolver>>,
) -> Result<RunningServer, String> {
    let secure = config.lan.is_some();
    let address = if secure {
        lan::bind_address(&config.bind)?
    } else {
        origin::bind_address(&config.bind)?
    };
    let mut state = ServerState::with_challenge(config, challenge_solver)?;
    let listener = TcpListener::bind(address).map_err(|e| format!("cannot bind {address}: {e}"))?;
    listener
        .set_nonblocking(true)
        .map_err(|e| format!("cannot configure listener: {e}"))?;
    let addr = listener
        .local_addr()
        .map_err(|e| format!("cannot read listener address: {e}"))?;
    state.registration = Some(instance::Registration::new(
        &state.config.data_dir,
        addr,
        secure,
    )?);
    let state = Arc::new(state);
    let stop = Arc::new(AtomicBool::new(false));
    let stop_flag = Arc::clone(&stop);
    let join = thread::spawn(move || {
        let mut workers = Vec::<JoinHandle<()>>::new();
        while !stop_flag.load(Ordering::Relaxed) {
            match listener.accept() {
                Ok((stream, peer)) => {
                    if secure
                        && (!lan::local_ip(peer.ip())
                            || !stream
                                .local_addr()
                                .is_ok_and(|addr| lan::local_ip(addr.ip())))
                    {
                        continue;
                    }
                    workers.retain(|worker| !worker.is_finished());
                    if workers.len() >= 32 {
                        continue;
                    }
                    let _ = stream.set_nonblocking(false);
                    let _ = stream.set_read_timeout(Some(Duration::from_secs(60)));
                    let _ = stream.set_write_timeout(Some(Duration::from_secs(60)));
                    let state = Arc::clone(&state);
                    if let Ok(worker) = thread::Builder::new().spawn(move || {
                        let _ = http::handle_connection(stream, &state);
                    }) {
                        workers.push(worker);
                    }
                }
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                    thread::sleep(Duration::from_millis(5));
                }
                Err(_) => break,
            }
        }
    });
    Ok(RunningServer {
        addr,
        secure,
        stop,
        join: Some(join),
    })
}

/// Default data directory shared with the native desktop app.
pub fn default_data_dir() -> PathBuf {
    if let Ok(dir) = std::env::var("NEXTREADER_DATA_DIR")
        && !dir.trim().is_empty()
    {
        return PathBuf::from(dir);
    }
    if cfg!(windows)
        && let Ok(appdata) = std::env::var("APPDATA")
        && !appdata.trim().is_empty()
    {
        return PathBuf::from(appdata)
            .join("dev.nextreader")
            .join("NextReader");
    }
    if let Ok(xdg) = std::env::var("XDG_DATA_HOME")
        && !xdg.trim().is_empty()
    {
        return PathBuf::from(xdg).join("dev.nextreader").join("NextReader");
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| ".".into());
    PathBuf::from(home)
        .join(".local")
        .join("share")
        .join("dev.nextreader")
        .join("NextReader")
}

/// Finds the compiled Flutter web build (`app/build/web`) near the current
/// directory or the executable.
pub fn default_web_root() -> Option<PathBuf> {
    if let Ok(root) = std::env::var("NEXTREADER_WEB_ROOT")
        && !root.trim().is_empty()
    {
        let path = PathBuf::from(root);
        if path.join("index.html").is_file() {
            return Some(path);
        }
    }
    let mut candidates = vec![PathBuf::from("app/build/web"), PathBuf::from("build/web")];
    if let Ok(exe) = std::env::current_exe() {
        let mut dir = exe.parent().map(Path::to_path_buf);
        for _ in 0..5 {
            let Some(current) = dir else { break };
            candidates.push(current.join("app").join("build").join("web"));
            candidates.push(current.join("build").join("web"));
            dir = current.parent().map(Path::to_path_buf);
        }
    }
    candidates
        .into_iter()
        .find(|path| path.join("index.html").is_file())
}
