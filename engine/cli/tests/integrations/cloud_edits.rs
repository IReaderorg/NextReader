//! Two real CLI clients sharing a disposable running reader. The loopback
//! provider only acknowledges the upload after the second client commits.
use super::{Case, api};
use std::{
    io::{BufRead, BufReader, Read, Write},
    net::{TcpListener, TcpStream},
    thread,
    time::{Duration, Instant},
};

fn receive(listener: &TcpListener, deadline: Instant, expected: &str) -> TcpStream {
    let stream = loop {
        match listener.accept() {
            Ok((socket, _)) => break socket,
            Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                assert!(Instant::now() < deadline, "expected {expected}");
                thread::sleep(Duration::from_millis(5));
            }
            Err(_) => panic!("provider socket failed"),
        }
    };
    stream.set_nonblocking(false).expect("blocking");
    stream
        .set_read_timeout(Some(Duration::from_secs(3)))
        .expect("read budget");
    stream
        .set_write_timeout(Some(Duration::from_secs(3)))
        .expect("write budget");
    let mut reader = BufReader::new((&stream).take(16 * 1024));
    let mut line = String::new();
    reader.read_line(&mut line).expect("request line");
    assert!(line.starts_with(expected));
    let mut length = 0;
    for header in reader.by_ref().lines().take(48) {
        let header = header.expect("header");
        if header.is_empty() {
            break;
        }
        if let Some((key, value)) = header.split_once(':')
            && key.eq_ignore_ascii_case("content-length")
        {
            length = value.trim().parse::<usize>().expect("length");
        }
    }
    if expected.starts_with("GET ") {
        assert_eq!(length, 0);
    } else {
        assert!((1..=8192).contains(&length));
        reader
            .read_exact(&mut vec![0; length])
            .expect("first upload");
    }
    stream
}

const EMPTY: &[u8] = b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\nConnection: close\r\n\r\n[]";

#[test]
fn a_concurrent_progress_edit_is_preserved_and_sync_returns_a_redacted_conflict() {
    let case = Case::new();
    case.seed();
    let listener = TcpListener::bind("127.0.0.1:0").expect("synthetic provider");
    listener.set_nonblocking(true).expect("bounded accept");
    let url = format!(
        "http://{}",
        listener.local_addr().expect("assigned address")
    );
    let config = api::sync_config_load(case.db(), None).expect("configuration");
    api::sync_config_project(
        case.db(),
        config.revision,
        url,
        Some("synthetic-public-key".into()),
    )
    .expect("approve loopback");
    api::cloud_load(case.db(), "cli".into()).expect("device");
    #[cfg(not(windows))]
    {
        case.release_owner();
        let args = [
            "sync",
            "run",
            "--library",
            "--include-manifest",
            "--consent",
        ];
        assert_eq!(case.call(&args, None, 6)["code"], "storage");
    }
    let server = case.reader_server();
    let remote = ["--mode", "server", "--timeout", "12s"];
    let command = [
        &remote[..],
        &[
            "sync",
            "run",
            "--library",
            "--include-manifest",
            "--consent",
        ],
    ]
    .concat();
    thread::scope(|scope| {
        let syncing = scope.spawn(|| case.call(&command, None, 5));
        let deadline = Instant::now() + Duration::from_secs(8);
        receive(&listener, deadline, "GET /rest/v1/sync_manifest?")
            .write_all(EMPTY)
            .expect("no existing manifest");
        let mut stream = receive(&listener, deadline, "POST /rest/v1/synced_books?");
        // Any further request fails immediately instead of waiting for a peer.
        drop(listener);
        let save = [
            &remote[..],
            &[
                "book",
                "progress",
                "1",
                "--chapter",
                "2",
                "--progress",
                "0.875",
            ],
        ]
        .concat();
        assert_eq!(case.ok(&save)["chapter"], 2);
        stream.write_all(EMPTY).expect("reply");
        assert_eq!(syncing.join().expect("CLI")["code"], "conflict");
    });
    let status = case.ok(&[&remote[..], &["sync", "status"]].concat());
    assert_eq!(status["lastSyncedAtMs"], 0);
    assert!(status["report"].is_null());
    let position = case.ok(&[&remote[..], &["book", "progress", "1"]].concat());
    assert_eq!(position["chapter"], 2);
    assert_eq!(position["progress"], 0.875);
    server.stop();
}
