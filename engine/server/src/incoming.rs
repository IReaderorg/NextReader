//! Accept connections on readiness and let the existing workers handle blocking IO.
use mio::{Events, Interest, Poll, Token, Waker};
use std::io::{self, ErrorKind};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::Duration;

#[cfg(test)]
mod tests;

pub(super) struct Shutdown {
    stopped: Arc<AtomicBool>,
    wake: Waker,
}

impl Shutdown {
    pub(super) fn stop(&self) {
        self.stopped.store(true, Ordering::Release);
        let _ = self.wake.wake();
    }
}

pub(super) struct Incoming {
    listener: mio::net::TcpListener,
    poll: Poll,
    events: Events,
    stopped: Arc<AtomicBool>,
}

impl Incoming {
    pub(super) fn new(socket: TcpListener) -> io::Result<(Self, Shutdown)> {
        socket.set_nonblocking(true)?;
        let mut listener = mio::net::TcpListener::from_std(socket);
        let poll = Poll::new()?;
        poll.registry()
            .register(&mut listener, Token(0), Interest::READABLE)?;
        let wake = Waker::new(poll.registry(), Token(1))?;
        let stopped = Arc::new(AtomicBool::new(false));
        let shutdown = Shutdown {
            stopped: Arc::clone(&stopped),
            wake,
        };
        Ok((
            Self {
                listener,
                poll,
                events: Events::with_capacity(2),
                stopped,
            },
            shutdown,
        ))
    }

    pub(super) fn accept(&mut self) -> io::Result<Option<(TcpStream, SocketAddr)>> {
        // Drain queued connections before waiting. A readiness event can also
        // be spurious. In both cases WouldBlock is the only signal to wait.
        while !self.stopped.load(Ordering::Acquire) {
            match self.listener.accept() {
                Ok((stream, peer)) => {
                    let stream = TcpStream::from(stream);
                    if stream.set_nonblocking(false).is_err() {
                        continue;
                    }
                    return Ok(Some((stream, peer)));
                }
                Err(error) if error.kind() == ErrorKind::WouldBlock => {
                    // A finite timeout also bounds shutdown if the OS wake fails.
                    if let Err(error) = self
                        .poll
                        .poll(&mut self.events, Some(Duration::from_secs(1)))
                        && error.kind() != ErrorKind::Interrupted
                    {
                        return Err(error);
                    }
                }
                Err(error)
                    if matches!(
                        error.kind(),
                        ErrorKind::Interrupted
                            | ErrorKind::ConnectionAborted
                            | ErrorKind::ConnectionReset
                    ) => {}
                Err(error) => return Err(error),
            }
        }
        Ok(None)
    }
}
