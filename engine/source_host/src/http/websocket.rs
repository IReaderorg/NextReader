//! Short, receive-only WebSocket sessions. The guest cannot set handshake
//! headers, choose the TCP destination, send data or keep a socket handle.
use super::extended::{
    INVALID, LIMIT, PERMISSION, RATE_LIMITED, TIMEOUT, UNAVAILABLE, UNSUPPORTED,
};
use super::{ControlledRequest, schedule::remaining};
use crate::policy::public_addresses;
use std::cell::Cell;
use std::io::{self, Read, Write};
use std::net::{SocketAddr, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::time::{Duration, Instant};
use tungstenite::{
    Error, HandshakeError, Message, client_tls_with_config, protocol::WebSocketConfig,
};

pub(super) const MAX_MESSAGES: u8 = 16;
pub(super) const MAX_MESSAGE: usize = 16 * 1024;
pub(super) const MAX_WINDOW: usize = 64 * 1024;
const POLL: Duration = Duration::from_millis(100);
const HANDSHAKE_BYTES: usize = 64 * 1024;

pub(super) fn read(
    request: &ControlledRequest<'_>,
    max_messages: u8,
    authorized: &dyn Fn() -> bool,
) -> Result<Vec<String>, String> {
    let url = request.url;
    if url.scheme() != "wss"
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
        || !request.headers.is_empty()
        || request.method != "GET"
        || request.body.is_some()
    {
        return Err(PERMISSION.into());
    }
    if !(1..=MAX_MESSAGES).contains(&max_messages) || request.max_bytes == 0 {
        return Err(LIMIT.into());
    }
    let budget = Budget {
        deadline: Instant::now() + request.timeout.min(Duration::from_secs(5)),
        cancelled: request.cancelled,
        authorized,
        incoming: Cell::new(HANDSHAKE_BYTES),
        outgoing: Cell::new(16 * 1024),
    };
    let host = url.host_str().ok_or(PERMISSION)?;
    let socket = budget.connect(host, url.port_or_known_default().ok_or(PERMISSION)?)?;
    let mut left = request.max_bytes.min(MAX_WINDOW);
    let config = WebSocketConfig::default()
        .read_buffer_size(4096)
        .write_buffer_size(0)
        .max_write_buffer_size(4096)
        .max_message_size(Some(MAX_MESSAGE.min(left)))
        .max_frame_size(Some(MAX_MESSAGE));
    // This API only upgrades the pinned stream. There is no redirect handling
    // or second resolver. Rustls checks the original name against WebPKI.
    let result = client_tls_with_config(url.as_str(), socket, Some(config), None);
    budget.remaining()?;
    let (mut client, response) = result.map_err(|error| match error {
        HandshakeError::Failure(error) => code(error),
        HandshakeError::Interrupted(_) => UNAVAILABLE,
    })?;
    if response.headers().contains_key("sec-websocket-extensions")
        || response.headers().contains_key("sec-websocket-protocol")
    {
        return Err(UNSUPPORTED.into());
    }
    // Bound raw TLS traffic too, including fragmented messages, empty frames
    // and control traffic which do not count toward the guest's data budget.
    budget.incoming.set(left + 48 * 1024);
    budget.outgoing.set(8 * 1024);
    let mut messages = Vec::new();
    let mut controls = 0;
    while messages.len() < usize::from(max_messages) && left > 0 {
        let next = client.read();
        if let Err(error) = budget.remaining() {
            if error == TIMEOUT && !messages.is_empty() {
                return Ok(messages);
            }
            return Err(error);
        }
        match next {
            Ok(Message::Text(text)) => {
                left = left.checked_sub(text.len()).ok_or(LIMIT)?;
                messages.push(text.to_string());
            }
            Ok(Message::Ping(_) | Message::Pong(_)) => {
                controls += 1;
                if controls > 16 {
                    return Err(LIMIT.into());
                }
            }
            Ok(Message::Close(_)) => {
                let _ = client.flush();
                return Ok(messages);
            }
            Ok(Message::Binary(_) | Message::Frame(_)) => return Err(UNSUPPORTED.into()),
            Err(error) => return Err(code(error).into()),
        }
    }
    let _ = client.close(None);
    Ok(messages)
}

fn code(error: Error) -> &'static str {
    match error {
        Error::Capacity(_) | Error::WriteBufferFull(_) | Error::AttackAttempt => LIMIT,
        Error::Io(error) if error.kind() == io::ErrorKind::FileTooLarge => LIMIT,
        Error::Protocol(_) | Error::Utf8(_) | Error::HttpFormat(_) => INVALID,
        Error::Http(response) => match response.status().as_u16() {
            300..=399 | 401 | 403 | 407 => PERMISSION,
            429 => RATE_LIMITED,
            503 if response.headers().contains_key("retry-after") => RATE_LIMITED,
            _ => UNAVAILABLE,
        },
        _ => UNAVAILABLE,
    }
}

struct Budget<'a> {
    deadline: Instant,
    cancelled: &'a AtomicBool,
    authorized: &'a dyn Fn() -> bool,
    incoming: Cell<usize>,
    outgoing: Cell<usize>,
}

// OS name resolution can block longer than the entire operation. Only the
// hostname goes to the bounded worker. An expired lookup can never connect.
static LOOKUPS: AtomicUsize = AtomicUsize::new(0);
struct Slot;

impl Drop for Slot {
    fn drop(&mut self) {
        LOOKUPS.fetch_sub(1, Ordering::Release);
    }
}

impl Budget<'_> {
    fn remaining(&self) -> Result<Duration, String> {
        if !(self.authorized)() {
            return Err(PERMISSION.into());
        }
        remaining(self.deadline, self.cancelled)
    }

    fn addresses(&self, host: &str, port: u16) -> Result<Vec<SocketAddr>, String> {
        self.remaining()?;
        LOOKUPS
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |n| {
                (n < 4).then_some(n + 1)
            })
            .map_err(|_| UNAVAILABLE)?;
        let slot = Slot;
        let host = host.trim_matches(['[', ']']).to_owned();
        let (send, receive) = mpsc::sync_channel(1);
        let _lookup = std::thread::Builder::new()
            .spawn(move || {
                let _slot = slot;
                let _ = send.send(public_addresses(&host, port, false));
            })
            .map_err(|_| UNAVAILABLE)?;
        loop {
            match receive.recv_timeout(self.remaining()?.min(POLL)) {
                Ok(Ok(addresses)) => return Ok(addresses),
                Ok(Err(error)) if error.kind() == io::ErrorKind::PermissionDenied => {
                    return Err(PERMISSION.into());
                }
                Err(RecvTimeoutError::Timeout) => continue,
                _ => return Err(UNAVAILABLE.into()),
            }
        }
    }

    fn connect(&self, host: &str, port: u16) -> Result<Socket<'_>, String> {
        let addresses = self.addresses(host, port)?;
        for address in addresses.into_iter().take(4) {
            let timeout = self.remaining()?.min(Duration::from_millis(400));
            if let Ok(stream) = TcpStream::connect_timeout(&address, timeout) {
                self.remaining()?;
                return Ok(Socket {
                    stream,
                    budget: self,
                });
            }
        }
        self.remaining()?;
        Err(UNAVAILABLE.into())
    }
}

/// Enforce the absolute deadline underneath rustls and the frame parser.
/// A slow trickle of bytes cannot extend the window.
struct Socket<'a> {
    stream: TcpStream,
    budget: &'a Budget<'a>,
}

impl Socket<'_> {
    fn transfer(
        &mut self,
        outgoing: bool,
        mut operation: impl FnMut(&mut TcpStream, usize) -> io::Result<usize>,
    ) -> io::Result<usize> {
        let left = if outgoing {
            &self.budget.outgoing
        } else {
            &self.budget.incoming
        };
        if left.get() == 0 {
            return Err(io::ErrorKind::FileTooLarge.into());
        }
        loop {
            let timeout = Some(self.budget.remaining().map_err(io::Error::other)?.min(POLL));
            if outgoing {
                self.stream.set_write_timeout(timeout)?;
            } else {
                self.stream.set_read_timeout(timeout)?;
            }
            match operation(&mut self.stream, left.get()) {
                Ok(size) => {
                    left.set(left.get() - size);
                    return Ok(size);
                }
                Err(error)
                    if matches!(
                        error.kind(),
                        io::ErrorKind::TimedOut
                            | io::ErrorKind::WouldBlock
                            | io::ErrorKind::Interrupted
                    ) =>
                {
                    continue;
                }
                Err(error) => return Err(error),
            }
        }
    }
}

impl Read for Socket<'_> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let length = buf.len();
        self.transfer(false, |socket, max| {
            socket.read(&mut buf[..length.min(max)])
        })
    }
}

impl Write for Socket<'_> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.transfer(true, |socket, max| socket.write(&buf[..buf.len().min(max)]))
    }

    fn flush(&mut self) -> io::Result<()> {
        self.stream.flush()
    }
}
