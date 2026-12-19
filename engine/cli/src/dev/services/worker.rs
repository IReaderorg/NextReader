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
                while !simulation.stopped() {
                    match accept(&public) {
                        Ok(Some(stream)) => simulation.respond(stream, record.port),
                        Ok(None) => thread::sleep(POLL),
                        Err(_) => {
                            simulation.stop();
                            break;
                        }
                    }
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
