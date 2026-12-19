//! The registered terminal uses one request per connection. It keeps both
//! halves open while it waits. EOF, extra bytes or a socket error stop work.
//! Only call after consuming the entire verified terminal request body.
use std::{io::ErrorKind, net::TcpStream};

pub(super) fn disconnected(socket: &TcpStream) -> bool {
    if socket.set_nonblocking(true).is_err() {
        return true;
    }
    let pending = socket.peek(&mut [0u8; 1]);
    if socket.set_nonblocking(false).is_err() {
        return true;
    }
    !matches!(pending,Err(error) if matches!(error.kind(), ErrorKind::WouldBlock | ErrorKind::Interrupted))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::Write,
        net::{Shutdown, TcpListener},
        time::{Duration, Instant},
    };

    fn pair() -> (TcpStream, TcpStream) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("loopback");
        let client =
            TcpStream::connect(listener.local_addr().expect("assigned address")).expect("connect");
        let server = listener.accept().expect("accept").0;
        assert!(!disconnected(&server));
        (client, server)
    }

    fn assert_stopped(server: &TcpStream) {
        let deadline = Instant::now() + Duration::from_secs(2);
        while !disconnected(server) {
            assert!(Instant::now() < deadline, "the update should stop");
            std::thread::yield_now();
        }
    }

    #[test]
    fn dropped_interrupted_and_pipelined_terminal_requests_stop_work() {
        let (client, server) = pair();
        drop(client);
        assert_stopped(&server);
        let (client, server) = pair();
        client.shutdown(Shutdown::Write).expect("half close");
        assert_stopped(&server);
        let (mut client, server) = pair();
        client.write_all(b"unexpected").expect("unexpected bytes");
        assert_stopped(&server);
        let mut byte = [0];
        assert_eq!(server.peek(&mut byte).expect("peek"), 1);
        assert_eq!(byte, [b'u']);
    }
}
