use crate::{
    CliError, CliResult,
    args::{Globals, Mode},
    config::Config,
    diagnostics, fixture, messages, transport,
};
use nextreader_engine::{
    api,
    data::ownership,
    domain::diagnostics::{LibraryDiagnosticCounts, LibraryDiagnostics, RuntimeDiagnostics},
};
use nextreader_server::{
    ServerConfig, ServerState,
    instance::{self, Endpoint},
};
use serde_json::{Value, json};
use std::sync::{Arc, OnceLock};
use std::{
    fs::{self, File, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};

static CANCELLED: AtomicBool = AtomicBool::new(false);

pub(crate) fn interrupts() -> CliResult<()> {
    ctrlc::set_handler(|| CANCELLED.store(true, Ordering::Relaxed))
        .map_err(|_| CliError::new("unavailable"))
}

pub(crate) struct Context {
    root: PathBuf,
    _profile_lease: Option<File>,
    endpoint: Option<Endpoint>,
    owner: OnceLock<Result<Arc<File>, String>>,
    local: OnceLock<Result<ServerState, String>>,
    pub(crate) page_size: u32,
    pub(crate) deadline: Instant,
    pub(crate) operation_id: Option<String>,
    pub(crate) profile: Option<String>,
    pub(crate) dry_run: bool,
    pub(crate) yes: bool,
    pub(crate) consent: bool,
    pub(crate) quiet: bool,
    pub(crate) verbose: bool,
    pub(crate) spanish: bool,
}

impl Context {
    pub(crate) fn new(args: Globals, isolated: bool, started: Instant) -> CliResult<Self> {
        let invalid = || CliError::new("invalid_input");
        if args.data_dir.is_some() && args.profile.is_some() {
            return Err(invalid());
        }
        let (root, profile_lease, config, endpoint) = if isolated {
            if args.mode == Mode::Server || args.data_dir.is_some() {
                return Err(invalid());
            }
            (PathBuf::new(), None, Config::default(), None)
        } else {
            let (root, lease) = match args.profile.as_deref() {
                Some(profile) => {
                    let (root, guard) = fixture::resolve(profile)?;
                    (root, Some(guard))
                }
                None => {
                    let selected = args
                        .data_dir
                        .unwrap_or_else(nextreader_server::default_data_dir);
                    if selected.as_os_str().is_empty() {
                        return Err(invalid());
                    }
                    (std::path::absolute(selected)?, None)
                }
            };
            if root.to_str().is_none() {
                return Err(invalid());
            }
            if let Ok(meta) = root.symlink_metadata()
                && (ownership::link(&meta) || !meta.is_dir())
            {
                return Err(CliError::new("permission"));
            }
            let config = Config::load(&root)?;
            let endpoint = match args.mode {
                Mode::Local => None,
                _ => instance::discover(&root).map_err(|_| CliError::new("unavailable"))?,
            };
            if args.mode == Mode::Server && endpoint.is_none() {
                return Err(CliError::new("unavailable"));
            }
            (root, lease, config, endpoint)
        };
        Ok(Self {
            operation_id: None,
            root,
            _profile_lease: profile_lease,
            endpoint,
            owner: OnceLock::new(),
            local: OnceLock::new(),
            page_size: args.page_size.unwrap_or(config.page_size),
            profile: args.profile,
            dry_run: args.dry_run,
            yes: args.yes,
            consent: args.consent,
            quiet: args.quiet,
            verbose: args.verbose,
            spanish: args.locale.as_deref().unwrap_or(&config.locale) == "es",
            deadline: started + Duration::from_millis(args.timeout.unwrap_or(config.timeout_ms)),
        })
    }
    pub(crate) fn check(&self) -> CliResult<()> {
        if CANCELLED.load(Ordering::Relaxed) {
            return Err(CliError::new("interrupted"));
        }
        if Instant::now() >= self.deadline {
            return Err(CliError::new("timeout"));
        }
        Ok(())
    }
    pub(crate) fn request_id(&self) -> CliResult<String> {
        nextreader_engine::data::telemetry::fresh_id().map_err(CliError::engine)
    }
    pub(crate) fn cancelled(&self) -> bool {
        self.check().is_err()
    }

    pub(crate) fn progress(&self, stage: &str, done: u64, total: u64) {
        if !self.quiet
            && (self.verbose
                || done == 0
                || done == total
                || done.is_multiple_of((total / 10).max(1)))
        {
            let _ = writeln!(
                std::io::stderr().lock(),
                "{}  {stage}  {done}/{total}",
                messages::label("progress", self.spanish)
            );
        }
    }

    pub(crate) fn confirm(&self) -> CliResult<()> {
        if self.dry_run || self.yes {
            Ok(())
        } else {
            Err(CliError::new("confirmation_required"))
        }
    }

    pub(crate) fn require_consent(&self) -> CliResult<()> {
        self.consent
            .then_some(())
            .ok_or_else(|| CliError::new("consent_required"))
    }

    pub(crate) fn sources_dir(&self) -> String {
        self.root
            .join("wasm_sources")
            .to_string_lossy()
            .into_owned()
    }

    pub(crate) fn root(&self) -> &Path {
        &self.root
    }
    pub(crate) fn db(&self) -> String {
        self.root
            .join("library.sqlite3")
            .to_string_lossy()
            .into_owned()
    }
    pub(crate) fn is_server(&self) -> bool {
        self.endpoint.is_some()
    }

    pub(crate) fn diagnostics(&self, check_integrity: bool) -> CliResult<LibraryDiagnostics> {
        self.check()?;
        let path = self.root.join("library.sqlite3");
        if let Ok(meta) = path.symlink_metadata()
            && (ownership::link(&meta) || !meta.is_file())
        {
            return Err(CliError::new("permission"));
        }
        let result = if let Some(endpoint) = &self.endpoint {
            serde_json::from_value(transport::request(
                &self.root,
                endpoint,
                "library_diagnostics",
                json!({"checkIntegrity":check_integrity}),
                self.operation_id.as_deref(),
                self.deadline,
                || self.check(),
            )?)?
        } else {
            api::library_diagnostics(self.db(), check_integrity).map_err(CliError::engine)?
        };
        self.check()?;
        Ok(result)
    }

    pub(crate) fn runtime(&self) -> CliResult<RuntimeDiagnostics> {
        self.check()?;
        let result = if self.is_server() {
            serde_json::from_value(self.rpc("runtime_diagnostics", json!({}))?)?
        } else {
            api::runtime_diagnostics(self.db()).map_err(CliError::engine)?
        };
        self.check()?;
        Ok(result)
    }

    fn claim(&self) -> CliResult<()> {
        self.owner
            .get_or_init(|| ownership::claim(&self.root))
            .as_ref()
            .map(|_| ())
            .map_err(|e| CliError::engine(e.clone()))
    }

    pub(crate) fn local_state(&self) -> CliResult<&ServerState> {
        if self.is_server() || self.root.as_os_str().is_empty() {
            return Err(CliError::new("unavailable"));
        }
        self.claim()?;
        self.local
            .get_or_init(|| ServerState::new(ServerConfig::new(&self.root)))
            .as_ref()
            .map_err(|e| CliError::engine(e.clone()))
    }

    pub(crate) fn rpc(&self, method: &str, params: Value) -> CliResult<Value> {
        self.call(method, params, self.deadline, || self.check())
    }

    /// Retire the submitted request even when its caller has already
    /// timed out. No ordinary command is retried or restarted here.
    pub(crate) fn cleanup(&self, method: &str, params: Value) -> CliResult<Value> {
        let end = Instant::now() + Duration::from_secs(3);
        self.call(method, params, end, || {
            (Instant::now() < end)
                .then_some(())
                .ok_or_else(|| CliError::new("timeout"))
        })
    }

    fn call(
        &self,
        method: &str,
        params: Value,
        deadline: Instant,
        check: impl Fn() -> CliResult<()>,
    ) -> CliResult<Value> {
        check()?;
        if let Some(endpoint) = &self.endpoint {
            transport::request(
                &self.root,
                endpoint,
                method,
                params,
                self.operation_id.as_deref(),
                deadline,
                check,
            )
        } else {
            nextreader_server::rpc::terminal_with_cancel(
                self.local_state()?,
                method,
                &params,
                &|| check().is_err(),
            )
            .map_err(CliError::engine)
        }
    }

    pub(crate) fn counts(&self) -> CliResult<LibraryDiagnosticCounts> {
        let report = self.diagnostics(false)?;
        diagnostics::valid(&report)?;
        report.counts.ok_or_else(|| CliError::new("contract"))
    }

    // Even list calls may acquire a SQLite pool, so local reads go through
    // the same ownership gate as writers. Never open a missing library here.
    pub(crate) fn read_only(&self) -> CliResult<()> {
        self.library()
    }

    pub(crate) fn library(&self) -> CliResult<()> {
        self.profile_access(false, true)
    }

    /// The installed-source registry can precede the first imported book.
    pub(crate) fn sources(&self) -> CliResult<()> {
        self.profile_access(false, false)
    }

    /// Create a directory only after validating the complete input. No
    /// command may silently repair a damaged library or orphaned journal.
    pub(crate) fn initialize(&self) -> CliResult<()> {
        self.profile_access(true, false)
    }

    fn profile_access(&self, create: bool, require_db: bool) -> CliResult<()> {
        self.check()?;
        if !self.is_server() && !self.root.try_exists()? {
            if !create {
                return Err(CliError::new("not_found"));
            }
            if self.dry_run {
                return Ok(());
            }
            fs::create_dir_all(&self.root)?;
        }
        let exists = self.rpc("terminal_access", json!({}))?;
        match exists.as_bool() {
            Some(false) if require_db => Err(CliError::new("not_found")),
            Some(false) => Ok(()),
            Some(true) => diagnostics::valid(&self.diagnostics(false)?),
            None => Err(CliError::new("contract")),
        }
    }

    pub(crate) fn metadata_guard(&self) -> CliResult<File> {
        self.check()?;
        fs::create_dir_all(&self.root)?;
        let file = ownership::open_single(
            &self.root.join(".nextreader-cli.lock"),
            OpenOptions::new().read(true).write(true).create(true),
        )?;
        file.try_lock().map_err(|_| CliError::new("busy"))?;
        Ok(file)
    }
}
