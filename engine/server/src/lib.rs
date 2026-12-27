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
mod incoming;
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
    /// Optional trusted build cache, kept outside the public web root and profile.
    pub web_gzip_dir: Option<PathBuf>,
}

impl ServerConfig {
    pub fn new(data_dir: impl Into<PathBuf>) -> Self {
        Self {
            bind: "127.0.0.1:8787".into(),
            allowed_origin: None,
            lan: None,
            data_dir: data_dir.into(),
            web_root: None,
            web_gzip_dir: None,
        }
    }
}

pub struct ServerState {
    pub config: ServerConfig,
    registration: Option<instance::Registration>,
    lan_tls: Option<lan::LanTls>,
    pub upload_counter: AtomicU64,
    pub db_lock: Mutex<()>,
    pub(crate) terminal_update: Mutex<()>,
    pub source_lock: Mutex<()>,
    pub platform_lock: Mutex<()>,
    // Only accessed while holding platform_lock. A restart rechecks the stores.
    cloud_credentials_migrated: AtomicBool,
    tracking_credentials_migrated: AtomicBool,
    pub challenge_solver: Option<Arc<dyn ChallengeSolver>>,
}

impl Drop for ServerState {
    fn drop(&mut self) {
        // Drop the pool's handle while this registration still owns the
        // profile. A failed launch or a direct CLI call owns no registration.
        if self.registration.is_some() {
            nextreader_engine::api::release_idle_library(self.db_path());
        }
    }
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
            terminal_update: Mutex::new(()),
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
    shutdown: incoming::Shutdown,
    join: Option<JoinHandle<()>>,
}

impl RunningServer {
    pub fn base_url(&self) -> String {
        let scheme = if self.secure { "https" } else { "http" };
        format!("{scheme}://{}", self.addr)
    }

    pub fn stop(self) {
        drop(self);
    }
}

impl Drop for RunningServer {
    fn drop(&mut self) {
        self.shutdown.stop();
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
    let addr = listener
        .local_addr()
        .map_err(|e| format!("cannot read listener address: {e}"))?;
    let (mut incoming, shutdown) =
        incoming::Incoming::new(listener).map_err(|e| format!("cannot configure listener: {e}"))?;
    state.registration = Some(instance::Registration::new(
        &state.config.data_dir,
        addr,
        secure,
    )?);
    let state = Arc::new(state);
    let join = thread::Builder::new()
        .name("nextreader-http".into())
        .spawn(move || {
            let mut workers = Vec::<JoinHandle<()>>::new();
            while let Ok(Some((stream, peer))) = incoming.accept() {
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
                let _ = stream.set_read_timeout(Some(Duration::from_secs(60)));
                let _ = stream.set_write_timeout(Some(Duration::from_secs(60)));
                let state = Arc::clone(&state);
                if let Ok(worker) = thread::Builder::new().spawn(move || {
                    let _ = http::handle_connection(stream, &state);
                }) {
                    workers.push(worker);
                }
            }
        })
        .map_err(|e| format!("cannot start HTTP listener: {e}"))?;
    Ok(RunningServer {
        addr,
        secure,
        shutdown,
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

/// Resolve an explicit override or a web build owned by this executable.
/// The launcher validates the final path after applying any --web-root flag.
pub fn default_web_root() -> Option<PathBuf> {
    web_root_from(
        std::env::var_os("NEXTREADER_WEB_ROOT").map(PathBuf::from),
        std::env::current_exe().ok().as_deref(),
    )
}

fn web_root_from(configured: Option<PathBuf>, executable: Option<&Path>) -> Option<PathBuf> {
    // Never fall back to another UI when the configured root is invalid.
    if configured.is_some() {
        return configured;
    }
    let bin = executable.filter(|exe| exe.is_absolute())?.parent()?;
    for relative in ["web", "app/build/web", "build/web"] {
        if let Some(root) = bundled_web(bin, relative) {
            return Some(root);
        }
    }

    // Only the workspace's normal Cargo outputs may use the sibling app.
    // Custom target directories use the explicit root passed by dev.ps1.
    if !bin.ends_with("engine/target/debug") && !bin.ends_with("engine/target/release") {
        return None;
    }
    let repo = bin.ancestors().nth(3)?;
    for marker in [
        "engine/Cargo.toml",
        "engine/server/Cargo.toml",
        "app/pubspec.yaml",
    ] {
        if !repo.join(marker).is_file() {
            return None;
        }
    }
    bundled_web(repo, "app/build/web")
}

fn bundled_web(owner: &Path, relative: &str) -> Option<PathBuf> {
    use nextreader_engine::data::ownership::link;

    let mut root = owner.to_path_buf();
    for component in Path::new(relative) {
        root.push(component);
        let info = root.symlink_metadata().ok()?;
        if !info.is_dir() || link(&info) {
            return None;
        }
    }
    let index = root.join("index.html").symlink_metadata().ok()?;
    (index.is_file() && !link(&index)).then_some(root)
}

#[cfg(test)]
mod web_root_tests {
    use super::*;

    fn build(root: &Path, relative: &str) -> PathBuf {
        let path = root.join(relative);
        fs::create_dir_all(&path).expect("web folder");
        fs::write(path.join("index.html"), "fixture").expect("entry");
        path
    }

    #[test]
    fn web_root_ignores_unrelated_ancestors_and_prefers_the_bundle() {
        let home = tempfile::tempdir().expect("private folder");
        let bin = home.path().join("installed");
        let exe = bin.join("nextreader-server.exe");
        build(home.path(), "app/build/web");
        build(home.path(), "build/web");
        assert_eq!(web_root_from(None, None), None);
        assert_eq!(web_root_from(None, Some(&exe)), None);
        let beside = build(&bin, "build/web");
        assert_eq!(web_root_from(None, Some(&exe)), Some(beside));
        let app = build(&bin, "app/build/web");
        assert_eq!(web_root_from(None, Some(&exe)), Some(app));
        let bundled = build(&bin, "web");
        assert_eq!(web_root_from(None, Some(&exe)), Some(bundled));

        for configured in [
            build(home.path(), "explicit"),
            home.path().join("missing"),
            PathBuf::new(),
        ] {
            assert_eq!(
                web_root_from(Some(configured.clone()), Some(&exe)),
                Some(configured)
            );
        }
    }

    #[test]
    fn web_root_requires_a_cargo_checkout_for_the_sibling_app() {
        let home = tempfile::tempdir().expect("private folder");
        let repo = home.path();
        let app = build(repo, "app/build/web");
        let debug = repo.join("engine/target/debug/nextreader-server");
        let release = repo.join("engine/target/release/nextreader-server");
        assert_eq!(web_root_from(None, Some(&debug)), None);
        fs::create_dir_all(repo.join("engine/server")).expect("workspace");
        for marker in [
            "engine/Cargo.toml",
            "engine/server/Cargo.toml",
            "app/pubspec.yaml",
        ] {
            fs::write(repo.join(marker), "").expect("manifest");
        }
        for exe in [debug, release] {
            assert_eq!(web_root_from(None, Some(&exe)), Some(app.clone()));
        }
        assert_eq!(
            web_root_from(None, Some(&repo.join("tools/nextreader-server"))),
            None
        );
    }

    #[cfg(unix)]
    #[test]
    fn web_root_does_not_follow_a_redirected_bundle() {
        let home = tempfile::tempdir().expect("private folder");
        let outside = build(home.path(), "other");
        let bin = home.path().join("installed");
        fs::create_dir(&bin).expect("installation");
        std::os::unix::fs::symlink(outside, bin.join("web")).expect("redirect");
        assert_eq!(
            web_root_from(None, Some(&bin.join("nextreader-server"))),
            None
        );
    }
}
