//! Single-request HTTP/1.1 connections. Bound headers, bodies and total read
//! time independently. No redirects, outbound client, credentials or logs.
use super::{
    Preset,
    providers::{self, Reply},
};
use std::{
    io::{self, Read, Write},
    net::TcpStream,
    sync::atomic::{AtomicBool, Ordering},
    thread,
    time::{Duration, Instant},
};

const HEAD_BYTES: usize = 16 * 1024;
const BODY_BYTES: usize = 256 * 1024;
const READ_TIMEOUT: Duration = Duration::from_secs(2);

pub(super) struct Simulation {
    preset: Preset,
    stopping: AtomicBool,
    failed_once: AtomicBool,
    refreshed: AtomicBool,
}

impl Simulation {
    pub fn new(preset: Preset) -> Self {
        Self {
            preset,
            stopping: AtomicBool::new(false),
            failed_once: AtomicBool::new(false),
            refreshed: AtomicBool::new(false),
        }
    }
    pub fn stopped(&self) -> bool {
        self.stopping.load(Ordering::Relaxed)
    }
    pub fn stop(&self) {
        self.stopping.store(true, Ordering::Relaxed)
    }

    pub fn respond(&self, mut stream: TcpStream, port: u16) {
        if self.preset == Preset::Offline
            || stream
                .set_write_timeout(Some(Duration::from_secs(1)))
                .is_err()
        {
            return;
        }
        let reply = receive(&mut stream, port).and_then(|request| self.simulate(request));
        if !self.stopped() {
            let _ = send(stream, reply, self.preset);
        }
    }

    fn delay(&self, delay: Duration) {
        let until = Instant::now() + delay;
        while !self.stopped() && Instant::now() < until {
            thread::sleep(Duration::from_millis(10));
        }
    }

    fn simulate(&self, request: Request) -> Result<Reply, u16> {
        let mut reply = providers::reply(&request)?;
        match self.preset {
            Preset::Slow => self.delay(Duration::from_millis(350)),
            Preset::Timeout => {
                self.delay(Duration::from_secs(20));
                return Err(504);
            }
            Preset::GatewayTimeout => return Err(504),
            Preset::RateLimit => return Err(429),
            Preset::AuthRejected => return Err(401),
            Preset::Expired if request.refresh_grant() => {
                self.refreshed.store(true, Ordering::Relaxed);
            }
            Preset::Expired if !self.refreshed.load(Ordering::Relaxed) => return Err(401),
            Preset::Failure => return Err(500),
            Preset::Conflict => return Err(409),
            Preset::Retryable if !self.failed_once.swap(true, Ordering::Relaxed) => {
                return Err(503);
            }
            Preset::UnexpectedFields => reply.add_field(),
            _ => {}
        }
        Ok(reply)
    }
}

pub(super) struct Request {
    pub method: String,
    pub path: String,
    pub query: String,
    pub auth: Option<String>,
    pub api_key: Option<String>,
    pub bytes: Vec<u8>,
}

fn read(stream: &mut TcpStream, buffer: &mut [u8], deadline: Instant) -> Result<usize, u16> {
    let remaining = deadline
        .checked_duration_since(Instant::now())
        .ok_or(408u16)?;
    stream
        .set_read_timeout(Some(remaining))
        .map_err(|_| 408u16)?;
    match stream.read(buffer) {
        Ok(0) => Err(400),
        Ok(read) => Ok(read),
        Err(_) => Err(408),
    }
}

fn receive(stream: &mut TcpStream, port: u16) -> Result<Request, u16> {
    let deadline = Instant::now() + READ_TIMEOUT;
    let mut buffer = [0; HEAD_BYTES];
    let mut len = 0usize;
    loop {
        let start = len.saturating_sub(3);
        len += read(stream, &mut buffer[len..], deadline)?;
        if buffer[start..len].windows(4).any(|s| s == b"\r\n\r\n") {
            break;
        }
        if len == HEAD_BYTES {
            return Err(431);
        }
    }

    let mut headers = [httparse::EMPTY_HEADER; 32];
    let mut request = httparse::Request::new(&mut headers);
    let httparse::Status::Complete(end) = request.parse(&buffer[..len]).map_err(|_| 400u16)? else {
        return Err(400);
    };
    let header = |name: &str| -> Result<Option<&str>, u16> {
        let mut matches = request
            .headers
            .iter()
            .filter(|h| h.name.eq_ignore_ascii_case(name));
        let value = matches
            .next()
            .map(|h| std::str::from_utf8(h.value))
            .transpose()
            .map_err(|_| 400u16)?;
        if matches.next().is_some() {
            return Err(400);
        }
        Ok(value)
    };
    let host = format!("127.0.0.1:{port}");
    if header("host")? != Some(host.as_str())
        || header("origin")?.is_some_and(|origin| origin != format!("http://{host}"))
    {
        return Err(403);
    }
    if header("transfer-encoding")?.is_some()
        || header("expect")?.is_some()
        || request.version != Some(1)
    {
        return Err(400);
    }
    if header("cookie")?.is_some() || header("proxy-authorization")?.is_some() {
        return Err(401);
    }
    let method = request.method.ok_or(400u16)?;
    let target = request.path.ok_or(400u16)?;
    if !target.starts_with('/') || target.starts_with("//") || target.contains('#') {
        return Err(400);
    }
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let length = header("content-length")?.unwrap_or("0");
    if !length.bytes().all(|b| b.is_ascii_digit()) {
        return Err(400);
    }
    let length = length.parse::<usize>().map_err(|_| 400u16)?;
    if length > BODY_BYTES {
        return Err(413);
    }
    let mut bytes = vec![0; length];
    let mut offset = len - end;
    if offset > length {
        return Err(400);
    }
    bytes[..offset].copy_from_slice(&buffer[end..len]);
    while offset < length {
        offset += read(stream, &mut bytes[offset..], deadline)?;
    }
    Ok(Request {
        method: method.to_owned(),
        path: path.to_owned(),
        query: query.to_owned(),
        auth: header("authorization")?.map(String::from),
        api_key: header("apikey")?.map(String::from),
        bytes,
    })
}

fn send(mut stream: TcpStream, result: Result<Reply, u16>, preset: Preset) -> io::Result<()> {
    let (mut code, mut kind, mut bytes) = match result {
        Ok(Reply::Json(_)) if preset == Preset::InvalidJson => {
            (200, "application/json", b"{".to_vec())
        }
        Ok(Reply::Json(value)) => (200, "application/json", value.to_string().into_bytes()),
        Ok(Reply::Html(page)) => (200, "text/html; charset=utf-8", page.as_bytes().to_vec()),
        Ok(Reply::Wav(bytes)) => (200, "audio/wav", bytes),
        Ok(Reply::Empty) => (204, "application/json", Vec::new()),
        Err(code) => (
            code,
            "application/json",
            br#"{"error":"simulation"}"#.to_vec(),
        ),
    };
    let mut extra = String::new();
    if code == 429 {
        extra.push_str("Retry-After: 1\r\n");
    }
    let mut length = bytes.len();
    if code == 200 {
        match preset {
            Preset::InvalidContentType => kind = "text/plain",
            Preset::Interrupted => bytes.truncate(length / 2),
            Preset::Partial => {
                code = 206;
                bytes.truncate(length / 2);
                extra = format!(
                    "Content-Range: bytes 0-{}/{length}\r\n",
                    bytes.len().saturating_sub(1)
                );
                length = bytes.len();
            }
            _ => {}
        }
    }
    let mut response=format!("HTTP/1.1 {code} Simulation\r\nContent-Type: {kind}\r\nContent-Length: {length}\r\n{extra}Cache-Control: no-store\r\nConnection: close\r\n\r\n").into_bytes();
    response.extend(bytes);
    stream.write_all(&response)
}
