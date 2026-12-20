//! Explicit trust boundary for checkout-only developer tools.
//! The caller selects an absolute project. No script, module or interpreter
//! name can come from the working directory or command-line passthrough.
pub(super) mod architecture;
pub(super) mod contracts;
pub(super) mod metrics;

use crate::{CliError, CliResult, Context};
use clap::Args;
use nextreader_engine::data::ownership;
use serde_json::Value;
use std::{
    env,
    fs::OpenOptions,
    io::Read,
    path::{Component, Path, PathBuf},
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant},
};

const MAX_BYTES: u64 = 256 * 1024;

#[derive(Args)]
pub(crate) struct Checkout {
    /// Trust this absolute local NextReader checkout to run its tool/dev.py.
    #[arg(long, value_name = "TRUSTED_ABSOLUTE_DIRECTORY")]
    project: PathBuf,
}

fn valid_base(base: &str) -> bool {
    if base.is_empty()
        || base.len() > 255
        || base.contains("..")
        || (matches!(base.len(), 40 | 64) && base.bytes().all(|b| b == b'0'))
    {
        return false;
    }
    let (name, suffix) = base.split_at(base.find(['~', '^']).unwrap_or(base.len()));
    name.split('/').all(|part| {
        !part.is_empty()
            && !part.starts_with(['.', '-'])
            && !part.ends_with('.')
            && !part.ends_with(".lock")
            && part
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
    }) && suffix
        .split(['~', '^'])
        .all(|n| n.len() <= 6 && n.bytes().all(|b| b.is_ascii_digit()))
}

fn local_absolute(path: &Path) -> bool {
    #[cfg(windows)]
    {
        use std::path::Prefix;
        let Some(Component::Prefix(prefix)) = path.components().next() else {
            return false;
        };
        if !matches!(prefix.kind(), Prefix::Disk(_) | Prefix::VerbatimDisk(_)) {
            return false;
        }
    }
    path.is_absolute()
        && !path
            .components()
            .any(|part| matches!(part, Component::ParentDir))
}

impl Checkout {
    fn script(&self) -> CliResult<PathBuf> {
        if !local_absolute(&self.project) || self.project.parent().is_none() {
            return Err(CliError::new("invalid_input"));
        }
        let check_directory = |path: &Path| -> CliResult<()> {
            let metadata = path.symlink_metadata()?;
            if !metadata.is_dir() || ownership::link(&metadata) {
                return Err(CliError::new("permission"));
            }
            Ok(())
        };
        for ancestor in self.project.ancestors() {
            check_directory(ancestor)?;
        }
        for (directory, file) in [
            ("engine", "Cargo.toml"),
            ("app", "pubspec.yaml"),
            ("tool", "dev.py"),
        ] {
            let folder = self.project.join(directory);
            check_directory(&folder)?;
            ownership::open_single(&folder.join(file), OpenOptions::new().read(true))?;
        }
        Ok(self.project.join("tool/dev.py"))
    }

    fn audit(
        &self,
        ctx: &Context,
        tool: &'static str,
        action: &'static str,
        base: Option<&str>,
    ) -> CliResult<Option<(i32, Value)>> {
        if base.is_some_and(|value| !valid_base(value)) {
            return Err(CliError::new("invalid_input"));
        }
        let option = base.map(|value| ("--base", value));
        self.request(ctx, tool, action, option.as_slice())
    }

    /// The small operation-specific adapters below this module own all flags,
    /// arguments, accepted result fields and application-level exit mappings.
    fn request(
        &self,
        ctx: &Context,
        tool: &'static str,
        action: &'static str,
        options: &[(&'static str, &str)],
    ) -> CliResult<Option<(i32, Value)>> {
        ctx.check()?;
        let script = self.script()?;
        if ctx.dry_run {
            return Ok(None);
        }
        let python = if cfg!(windows) {
            "python.exe"
        } else {
            "python3"
        };
        let mut command = Command::new(executable(&self.project, python)?);
        command
            .current_dir(&self.project)
            .env_clear()
            .args(["-E", "-s", "-S", "-B", "-X", "utf8"])
            .arg(script)
            .args([tool, action, "--json"])
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        #[cfg(windows)]
        if let Some(system) = env::var_os("SystemRoot") {
            command.env("SystemRoot", system);
        }
        if tool == "architecture" || (tool, action) == ("contracts", "diff") {
            // Historical comparisons need only one trusted binary directory.
            // Never inherit the caller's full PATH or any Git overrides.
            let name = if cfg!(windows) { "git.exe" } else { "git" };
            let git = executable(&self.project, name)?;
            command.env(
                "PATH",
                git.parent().ok_or_else(|| CliError::new("unavailable"))?,
            );
        }
        for (key, value) in options {
            command.arg(key).arg(value);
        }
        ctx.check()?;
        let mut child = command.spawn().map_err(|_| CliError::new("unavailable"))?;
        let result = collect(ctx, &mut child);
        if result.is_err() {
            let _ = child.kill();
            let _ = child.wait();
        }
        let (exit, report) = result?;
        if report["schemaVersion"] != 1
            || report["command"] != tool
            || report["operation"] != action
        {
            return Err(CliError::new("contract"));
        }
        Ok(Some((exit, report)))
    }
}

fn executable(project: &Path, name: &str) -> CliResult<PathBuf> {
    let path = env::var_os("PATH").ok_or_else(|| CliError::new("unavailable"))?;
    let caller = env::current_dir()?.canonicalize()?;
    let project = project.canonicalize()?;
    for folder in env::split_paths(&path).take(128) {
        if !local_absolute(&folder) {
            continue;
        }
        let entry = folder.join(name);
        let Ok(meta) = entry.symlink_metadata() else {
            continue;
        };
        // Unix interpreter names often point to a versioned executable.
        // On Windows a reparse point can trigger a Store app installer.
        if cfg!(windows) && ownership::link(&meta) {
            continue;
        }
        let Ok(path) = entry.canonicalize() else {
            continue;
        };
        if local_absolute(&path)
            && path.parent() != Some(caller.as_path())
            && !path.starts_with(&project)
            && path.is_file()
        {
            return Ok(path);
        }
    }
    Err(CliError::new("unavailable"))
}

fn collect(ctx: &Context, child: &mut Child) -> CliResult<(i32, Value)> {
    let deadline = ctx.deadline.min(Instant::now() + Duration::from_secs(30));
    let poll = || {
        ctx.check()?;
        if Instant::now() >= deadline {
            return Err(CliError::new("timeout"));
        }
        thread::sleep(Duration::from_millis(5));
        Ok(())
    };
    // Drain even while Python is running. Waiting for process exit first
    // deadlocks when the JSON response exceeds the OS pipe buffer.
    let pipe = child
        .stdout
        .take()
        .ok_or_else(|| CliError::new("contract"))?;
    let reader = thread::Builder::new().spawn(move || {
        let mut bytes = Vec::new();
        pipe.take(MAX_BYTES + 1)
            .read_to_end(&mut bytes)
            .map(|_| bytes)
    })?;
    while !reader.is_finished() {
        poll()?;
    }
    let bytes = reader.join().map_err(|_| CliError::new("contract"))??;
    if bytes.len() as u64 > MAX_BYTES {
        return Err(CliError::new("limit"));
    }
    let exit = loop {
        if let Some(status) = child.try_wait()? {
            break status.code().ok_or_else(|| CliError::new("unavailable"))?;
        }
        poll()?;
    };
    ctx.check()?;
    if bytes.is_empty() && exit != 0 {
        return Err(CliError::new("unavailable"));
    }
    Ok((exit, serde_json::from_slice(&bytes)?))
}
