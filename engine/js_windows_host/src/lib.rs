#![cfg(windows)]

mod isolate;
mod policy;
mod staging;
const WORKER: &[u8] = include_bytes!(env!("PINNED_SOURCE_WORKER"));

use std::{
    fs::File,
    io,
    os::windows::io::AsHandle,
    sync::mpsc::{RecvTimeoutError, sync_channel},
    time::{Duration, Instant},
};

enum Progress {
    Broker(Option<Instant>),
    Finished(io::Result<()>),
}

/// One trusted supervisor, one disposable job and one operation per invocation.
/// The I/O thread owns no job handle. A blocked pipe cannot defer containment.
pub fn run() -> io::Result<()> {
    let deadline = Instant::now() + Duration::from_secs(15);
    let from_app = File::from(io::stdin().as_handle().try_clone_to_owned()?);
    let to_app = File::from(io::stdout().as_handle().try_clone_to_owned()?);
    let stage = staging::Stage::create(WORKER)?;
    let mut child = isolate::launch(&stage)?;
    if child.finished() {
        return Err(io::ErrorKind::BrokenPipe.into());
    }
    let to_child = child.input.take().ok_or(io::ErrorKind::BrokenPipe)?;
    let from_child = child.output.take().ok_or(io::ErrorKind::BrokenPipe)?;
    let (send, receive) = sync_channel(1);
    std::thread::Builder::new()
        .name("worker-transport".into())
        .spawn(move || {
            let result = policy::relay(from_app, to_app, from_child, to_child, |time| {
                send.send(Progress::Broker(time))
                    .map_err(|_| io::ErrorKind::BrokenPipe.into())
            });
            let _ = send.send(Progress::Finished(result));
        })?;
    let mut stop = deadline;
    loop {
        let remaining = stop
            .checked_duration_since(Instant::now())
            .ok_or(io::ErrorKind::TimedOut)?;
        match receive.recv_timeout(remaining) {
            Ok(Progress::Broker(broker)) => stop = broker.unwrap_or(deadline).min(deadline),
            Ok(Progress::Finished(result)) => {
                #[cfg(debug_assertions)]
                if result.is_err() {
                    eprintln!("worker exit status {:#x}", child.diagnostic());
                }
                return result;
            }
            Err(RecvTimeoutError::Timeout) => return Err(io::ErrorKind::TimedOut.into()),
            Err(RecvTimeoutError::Disconnected) => return Err(io::ErrorKind::BrokenPipe.into()),
        }
    }
}

#[cfg(test)]
static INTEGRATION_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
