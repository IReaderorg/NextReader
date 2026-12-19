use super::*;
use std::io::{Read, Write};

fn pending() -> (Incoming, Shutdown, SocketAddr) {
    let socket = TcpListener::bind("127.0.0.1:0").expect("test port");
    let address = socket.local_addr().expect("local address");
    let (incoming, shutdown) = Incoming::new(socket).expect("register listener");
    (incoming, shutdown, address)
}

#[test]
fn accepts_queued_and_later_arrivals_as_blocking_worker_streams() {
    let (mut incoming, shutdown, address) = pending();
    let mut clients: Vec<_> = (0..4)
        .map(|_| TcpStream::connect(address).expect("queued client"))
        .collect();
    let server = std::thread::spawn(move || {
        for _ in 0..5 {
            let (mut stream, peer) = incoming.accept().expect("accept").expect("connection");
            assert!(peer.ip().is_loopback());
            stream
                .set_read_timeout(Some(Duration::from_secs(5)))
                .expect("socket deadline");
            stream.write_all(b"r").expect("ready");
            let mut input = [0];
            stream.read_exact(&mut input).expect("wait for response");
            assert_eq!(input, *b"x");
        }
        assert!(incoming.accept().expect("shutdown").is_none());
    });
    for mut client in clients.drain(..).chain(std::iter::once_with(|| {
        TcpStream::connect(address).expect("later client")
    })) {
        client
            .set_read_timeout(Some(Duration::from_secs(5)))
            .expect("socket deadline");
        let mut ready = [0];
        client.read_exact(&mut ready).expect("ready");
        assert_eq!(ready, *b"r");
        client.write_all(b"x").expect("respond");
    }
    shutdown.stop();
    server.join().expect("server completes");
}

#[test]
fn shutdown_takes_priority_over_clients_already_queued() {
    let (mut incoming, shutdown, address) = pending();
    let _client = TcpStream::connect(address).expect("queued client");
    shutdown.stop();
    shutdown.stop();
    assert!(incoming.accept().expect("accept").is_none());
}

#[test]
fn shutdown_does_not_need_a_client_connection() {
    let (mut incoming, shutdown, _) = pending();
    let server = std::thread::spawn(move || {
        assert!(incoming.accept().expect("idle stop").is_none());
    });
    shutdown.stop();
    server.join().expect("empty listener completes");
}
