use crate::{
    CliError, CliResult,
    args::{Globals, Mode},
    config::Config,
    fixture, messages, transport,
};
use nextreader_engine::{api, data::ownership, domain::diagnostics::LibraryDiagnostics};
use nextreader_server::instance::{self, Endpoint};
use serde_json::json;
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
    deadline: Instant,
    pub(crate) profile: Option<String>,
    pub(crate) dry_run: bool,
    pub(crate) yes: bool,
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
            root,
            _profile_lease: profile_lease,
            endpoint,
            profile: args.profile,
            dry_run: args.dry_run,
            yes: args.yes,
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
                self.deadline,
                || self.check(),
            )?)?
        } else {
            api::library_diagnostics(self.db(), check_integrity).map_err(CliError::engine)?
        };
        self.check()?;
        Ok(result)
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
