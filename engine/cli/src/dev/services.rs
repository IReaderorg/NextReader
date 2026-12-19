//! Synthetic loopback integrations. This command never resolves a user library.
mod control;
mod http;
mod providers;
mod worker;

use self::control::{Directory, Launch, Operation};
pub(super) use self::{
    providers::{PUBLIC as PUBLIC_KEY, login},
    worker::Loopback,
};
use crate::{CliError, CliResult, Context, fixture::profile};
use clap::{Subcommand, ValueEnum};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    env,
    io::Write,
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant},
};

const VERSION: u8 = 1;
const HANDSHAKE: Duration = Duration::from_secs(5);
const MAX_TTL: u32 = 3600;

#[derive(Subcommand)]
pub(crate) enum ServicesCommand {
    /// Start a temporary loopback simulation in this developer namespace.
    Start {
        #[arg(long, value_enum, default_value = "success")]
        preset: Preset,
        /// Automatic shutdown in seconds (1 to 3600).
        #[arg(long, default_value_t = 900)]
        ttl_seconds: u32,
    },
    /// Report the public loopback port and preset.
    Status,
    /// Stop this namespace's simulation and remove its private activation data.
    Stop,
    #[command(hide = true)]
    Worker,
}

#[derive(Clone, Copy, PartialEq, Eq, ValueEnum, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub(crate) enum Preset {
    Success,
    Offline,
    Slow,
    Timeout,
    GatewayTimeout,
    RateLimit,
    InvalidJson,
    InvalidContentType,
    Expired,
    AuthRejected,
    Failure,
    Interrupted,
    Partial,
    Retryable,
    Conflict,
    UnexpectedFields,
}

pub(crate) fn run(ctx: &Context, command: ServicesCommand) -> CliResult<Value> {
    ctx.check()?;
    let scope = ctx.profile.as_deref().unwrap_or("default");
    profile::name(scope)?;
    match command {
        ServicesCommand::Start {
            preset,
            ttl_seconds,
        } => {
            if !(1..=MAX_TTL).contains(&ttl_seconds) {
                return Err(CliError::new("invalid_input"));
            }
            if ctx.dry_run {
                return Ok(
                    json!({"dryRun":true, "action":"start", "preset":preset, "ttlSeconds":ttl_seconds}),
                );
            }
            let directory = Directory::open(scope, true)?.ok_or_else(profile::refused)?;
            directory.check_available()?;
            start(ctx, scope, &directory, Launch::new(preset, ttl_seconds)?)
        }
        ServicesCommand::Worker => {
            if ctx.dry_run {
                return Err(CliError::new("invalid_input"));
            }
            worker::run(ctx, scope)?;
            Ok(stopped())
        }
        ServicesCommand::Status | ServicesCommand::Stop => {
            let stop = matches!(command, ServicesCommand::Stop);
            if ctx.dry_run {
                let action = if stop { "stop" } else { "status" };
                return Ok(json!({"dryRun":true, "action":action}));
            }
            let Some(directory) = Directory::open(scope, false)? else {
                return Ok(stopped());
            };
            let Some(active) = directory.active()? else {
                return Ok(stopped());
            };
            let operation = if stop {
                Operation::Stop
            } else {
                Operation::Status
            };
            if let Err(error) = active.send(operation) {
                // Expiry may release the lease between inspection and connect.
                if directory.active()?.is_none() {
                    return Ok(stopped());
                }
                return Err(error);
            }
            if !stop {
                return Ok(active.report());
            }
            let deadline = Instant::now() + HANDSHAKE;
            while directory
                .active()?
                .is_some_and(|next| next.launch == active.launch)
            {
                wait(ctx, deadline)?;
            }
            Ok(stopped())
        }
    }
}

fn stopped() -> Value {
    json!({"running":false, "apiVersion":VERSION})
}

fn wait(ctx: &Context, deadline: Instant) -> CliResult<()> {
    ctx.check()?;
    if Instant::now() >= deadline {
        return Err(CliError::new("timeout"));
    }
    thread::sleep(Duration::from_millis(10));
    Ok(())
}

fn start(ctx: &Context, scope: &str, directory: &Directory, launch: Launch) -> CliResult<Value> {
    let mut command = Command::new(env::current_exe()?);
    command
        .args([
            "--quiet",
            "--profile",
            scope,
            "--timeout",
            &format!("{}s", launch.ttl_seconds + 15),
            "dev",
            "services",
            "worker",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        isolate_parent_streams()?;
        command.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
    }
    let mut child = command.spawn()?;
    // The stdin pipe closes after this write. No private material in argv,
    // inherited variables, stdout or logs.
    child
        .stdin
        .take()
        .ok_or_else(|| CliError::new("unavailable"))?
        .write_all(&serde_json::to_vec(&launch)?)?;
    let deadline = Instant::now() + HANDSHAKE;
    loop {
        ctx.check()?;
        if child.try_wait()?.is_some() {
            directory.check_available()?;
            return Err(CliError::new("unavailable"));
        }
        if let Some(record) = directory.read()?
            && record.launch == launch
        {
            record.send(Operation::Activate)?;
            return Ok(record.report());
        }
        // A cancelled or failed start leaves an unactivated worker. It will
        // discard its reservation automatically after the same short deadline.
        wait(ctx, deadline)?;
    }
}

/// Windows inherits other open handles even when the child has its own stdio.
/// Otherwise a caller capturing CLI output waits for the full service lifetime.
#[cfg(windows)]
fn isolate_parent_streams() -> std::io::Result<()> {
    use std::{io, os::windows::io::AsRawHandle};
    use windows_sys::Win32::Foundation::{
        HANDLE_FLAG_INHERIT, INVALID_HANDLE_VALUE, SetHandleInformation,
    };

    for handle in [
        io::stdin().as_raw_handle(),
        io::stdout().as_raw_handle(),
        io::stderr().as_raw_handle(),
    ] {
        // SAFETY: these are borrowed standard handles for this CLI process.
        // The call only clears their inheritance flag. No handle is closed.
        if !handle.is_null()
            && handle != INVALID_HANDLE_VALUE
            && unsafe { SetHandleInformation(handle, HANDLE_FLAG_INHERIT, 0) } == 0
        {
            return Err(io::Error::last_os_error());
        }
    }
    Ok(())
}
