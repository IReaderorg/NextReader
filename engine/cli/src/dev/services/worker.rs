//! Private child of an explicit start. HTTP and control have independent
//! listeners so even four stalled HTTP requests cannot prevent a stop.
use super::{
    HANDSHAKE,
    control::{Directory, Launch, Operation, Record},
    http::Simulation,
};
use crate::{CliError, CliResult, Context, fixture::profile};
use std::{
    io::{self, ErrorKind, IsTerminal},
    net::{Ipv4Addr, TcpListener, TcpStream},
    sync::mpsc,
    thread,
    time::{Duration, Instant},
};

const POLL: Duration = Duration::from_millis(10);
const WORKERS: usize = 4;

pub(super) fn run(ctx: &Context, scope: &str) -> CliResult<()> {
    if io::stdin().is_terminal() {
        return Err(profile::refused());
    }
    // A broken parent pipe must not keep an idle child alive indefinitely.
    let (sender, receiver) = mpsc::sync_channel(1);
    thread::Builder::new().spawn(move || {
        let _ = sender.send(Launch::receive(io::stdin().lock()));
    })?;
    let launch = receiver
        .recv_timeout(HANDSHAKE)
        .map_err(|_| CliError::new("timeout"))??;
    ctx.check()?;
    let directory = Directory::open(scope, false)?.ok_or_else(profile::refused)?;
    let lease = directory.lock()?;
    let public = listener()?;
    let private = listener()?;
    let record = Record {
        launch,
        port: public.local_addr()?.port(),
        control_port: private.local_addr()?.port(),
    };
    let _publication = directory.publish(record, &lease)?;

    // No HTTP workers start before the parent's private activation handshake.
    let deadline = Instant::now() + HANDSHAKE;
    loop {
        ctx.check()?;
        if Instant::now() >= deadline {
            return Err(CliError::new("timeout"));
        }
        if control(&private, &record, false)? == Some(Operation::Activate) {
            break;
        }
        thread::sleep(POLL);
    }
    let expires = Instant::now() + Duration::from_secs(u64::from(launch.ttl_seconds));
    let simulation = Simulation::new(launch.preset);
    thread::scope(|scope| {
        for _ in 0..WORKERS {
            scope.spawn(|| {
                if respond(&public, record.port, &simulation, None).is_err() {
                    simulation.stop();
                }
            });
        }
        let mut result = Ok(());
        while !ctx.cancelled() && Instant::now() < expires && !simulation.stopped() {
            match control(&private, &record, true) {
                Ok(Some(Operation::Stop)) => break,
                Ok(_) => thread::sleep(POLL),
                Err(error) => {
                    result = Err(error.into());
                    break;
                }
            }
        }
        simulation.stop();
        result
    })
}

fn listener() -> io::Result<TcpListener> {
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
    listener.set_nonblocking(true)?;
    Ok(listener)
}

fn accept(listener: &TcpListener) -> io::Result<Option<TcpStream>> {
    match listener.accept() {
        Ok((stream, peer)) if peer.ip().is_loopback() => {
            stream.set_nonblocking(false)?;
            Ok(Some(stream))
        }
        Ok(_) => Ok(None),
        Err(error)
            if matches!(
                error.kind(),
                ErrorKind::WouldBlock
                    | ErrorKind::Interrupted
                    | ErrorKind::ConnectionAborted
                    | ErrorKind::ConnectionReset
            ) =>
        {
            Ok(None)
        }
        Err(error) => Err(error),
    }
}

fn control(listener: &TcpListener, record: &Record, active: bool) -> io::Result<Option<Operation>> {
    // One invalid peer cannot stop the instance or terminate its control loop.
    Ok(accept(listener)?.and_then(|stream| record.accept(stream, active).ok().flatten()))
}

fn respond(
    listener: &TcpListener,
    port: u16,
    simulation: &Simulation,
    started: Option<&mpsc::SyncSender<()>>,
) -> io::Result<()> {
    while !simulation.stopped() {
        if let Some(stream) = accept(listener)? {
            if let Some(signal) = started {
                let _ = signal.try_send(());
            }
            simulation.respond(stream, port);
        } else {
            thread::sleep(POLL);
        }
    }
    Ok(())
}

/// A scenario owns one ephemeral origin across several failure and recovery
/// steps. No subprocess, service directory or activation record is created.
pub(in crate::dev) struct Loopback {
    socket: TcpListener,
    port: u16,
}

impl Loopback {
    pub fn bind() -> io::Result<Self> {
        let socket = listener()?;
        let port = socket.local_addr()?.port();
        Ok(Self { socket, port })
    }

    pub fn origin(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    pub fn serve<T>(
        &self,
        preset: super::Preset,
        action: impl FnOnce(&mpsc::Receiver<()>) -> T,
    ) -> io::Result<T> {
        struct Stop<'a>(&'a Simulation);
        impl Drop for Stop<'_> {
            fn drop(&mut self) {
                self.0.stop();
            }
        }

        let simulation = Simulation::new(preset);
        let (sender, received) = mpsc::sync_channel(1);
        thread::scope(|scope| {
            let handler = thread::Builder::new().spawn_scoped(scope, || {
                respond(&self.socket, self.port, &simulation, Some(&sender))
            })?;
            let stop = Stop(&simulation);
            let result = action(&received);
            drop(stop);
            handler.join().map_err(|_| io::ErrorKind::Other)??;
            Ok(result)
        })
    }
}
