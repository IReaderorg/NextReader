//! Synthetic loopback HTTP shared by application adapter tests.
use super::service_http;
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::time::{Duration, Instant};

pub(crate) struct Received {
    pub line: String,
    pub headers: HashMap<String, String>,
    pub bytes: Vec<u8>,
}

fn receive(stream: &mut TcpStream) -> Received {
    stream.set_nonblocking(false).expect("blocking stream");
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .expect("timeout");
    let mut input = BufReader::new(stream);
    let mut line = String::new();
    input.read_line(&mut line).expect("request line");
    let mut headers = HashMap::new();
    for _ in 0..96 {
        let mut header = String::new();
        input.read_line(&mut header).expect("header");
        if header == "\r\n" {
            break;
        }
        let (name, value) = header.split_once(':').expect("name");
        headers.insert(name.to_ascii_lowercase(), value.trim().to_owned());
    }
    let length = headers
        .get("content-length")
        .and_then(|v| v.parse().ok())
        .unwrap_or(0usize);
    assert!(length <= 8 * 1024 * 1024);
    let mut bytes = vec![0; length];
    input.read_exact(&mut bytes).expect("payload");
    Received {
        line,
        headers,
        bytes,
    }
}

pub(crate) struct Reply(pub u16, pub Vec<u8>, pub Option<String>);

pub(crate) fn json(text: &str) -> Reply {
    Reply(200, text.as_bytes().to_vec(), None)
}

pub(crate) fn provider<T>(
    origin: &str,
    responses: Vec<Reply>,
    request: impl FnOnce() -> T,
) -> (T, Vec<Received>) {
    provider_with(origin, responses, || {}, request)
}

pub(crate) fn provider_with<T>(
    origin: &str,
    responses: Vec<Reply>,
    before_reply: impl FnMut() + Send + 'static,
    request: impl FnOnce() -> T,
) -> (T, Vec<Received>) {
    provider_with_headers(origin, responses, "", before_reply, request)
}

pub(crate) fn provider_with_headers<T>(
    origin: &str,
    responses: Vec<Reply>,
    headers: &'static str,
    mut before_reply: impl FnMut() + Send + 'static,
    request: impl FnOnce() -> T,
) -> (T, Vec<Received>) {
    let listener = TcpListener::bind("127.0.0.1:0").expect("local mock");
    listener.set_nonblocking(true).expect("poll");
    let test_url = format!("http://{}", listener.local_addr().expect("address"));
    let worker = std::thread::spawn(move || {
        let mut requests = Vec::new();
        for Reply(status, bytes, location) in responses {
            let deadline = Instant::now() + Duration::from_secs(10);
            let mut stream = loop {
                if let Ok((s, _)) = listener.accept() {
                    break s;
                }
                assert!(Instant::now() < deadline, "missing request");
                std::thread::sleep(Duration::from_millis(4));
            };
            requests.push(receive(&mut stream));
            before_reply();
            let redirect = location
                .map(|url| format!("Location: {url}\r\n"))
                .unwrap_or_default();
            write!(stream,"HTTP/1.1 {status} Reply\r\nContent-Length: {}\r\n{headers}{redirect}Connection: close\r\n\r\n",bytes.len()).expect("reply");
            stream.write_all(&bytes).expect("body");
        }
        requests
    });
    let outcome = service_http::with_test_origin(origin, &test_url, request);
    (outcome, worker.join().expect("mock completed"))
}
