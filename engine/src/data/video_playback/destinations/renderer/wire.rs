//! A single HTTP/1.0 request over an exact IPv4 socket. No resolution, proxy,
//! redirect or response URL can select a peer or change the outgoing route.
use super::super::{INVALID, LIMIT, NETWORK, PERMISSION, UNSUPPORTED};
use super::Renderer;
use std::{
    io::{Read, Write},
    net::{Ipv4Addr, SocketAddr, SocketAddrV4, TcpStream},
    time::{Duration, Instant},
};

const HEADER_BYTES: usize = 8 * 1024;
const RESPONSE_BYTES: usize = 64 * 1024;
const TIMEOUT: Duration = Duration::from_secs(3);

pub(super) fn description(address: SocketAddrV4, path: &str) -> Result<(Ipv4Addr, String), String> {
    let request = format!(
        "GET {path} HTTP/1.0\r\nHost: {address}\r\nConnection: close\r\n\
         Accept: text/xml, application/xml\r\nAccept-Encoding: identity\r\n\r\n"
    );
    exchange(address, None, &request)
}

pub(super) fn command(
    device: &Renderer,
    operation: &'static str,
    body: &str,
) -> Result<String, String> {
    let request = format!(
        "POST {} HTTP/1.0\r\nHost: {}\r\nConnection: close\r\n\
         Content-Type: text/xml; charset=\"utf-8\"\r\nSOAPAction: \"{}#{operation}\"\r\n\
         Accept-Encoding: identity\r\nContent-Length: {}\r\n\r\n{body}",
        device.control,
        device.address,
        device.service,
        body.len(),
    );
    exchange(device.address, Some(device.local), &request).map(|(_, response)| response)
}

fn remaining(start: Instant) -> Result<Duration, String> {
    TIMEOUT
        .checked_sub(start.elapsed())
        .filter(|time| !time.is_zero())
        .ok_or_else(|| NETWORK.into())
}

fn exchange(
    address: SocketAddrV4,
    expected_local: Option<Ipv4Addr>,
    request: &str,
) -> Result<(Ipv4Addr, String), String> {
    if request.len() > 4096 {
        return Err(LIMIT.into());
    }
    let start = Instant::now();
    let endpoint = SocketAddr::V4(address);
    let mut socket = TcpStream::connect_timeout(&endpoint, TIMEOUT).map_err(|_| NETWORK)?;
    let SocketAddr::V4(local) = socket.local_addr().map_err(|_| NETWORK)? else {
        return Err(PERMISSION.into());
    };
    let local = *local.ip();
    if !local.is_private()
        || local == *address.ip()
        || expected_local.is_some_and(|expected| expected != local)
        || socket.peer_addr().map_err(|_| NETWORK)? != endpoint
    {
        return Err(PERMISSION.into());
    }
    socket
        .set_write_timeout(Some(remaining(start)?))
        .map_err(|_| NETWORK)?;
    socket.write_all(request.as_bytes()).map_err(|_| NETWORK)?;
    read(&mut socket, start).map(|body| (local, body))
}

fn header(bytes: &[u8]) -> Result<Option<(usize, Option<usize>)>, String> {
    let mut headers = [httparse::EMPTY_HEADER; 48];
    let mut response = httparse::Response::new(&mut headers);
    let used = match response.parse(bytes).map_err(|_| INVALID)? {
        httparse::Status::Partial if bytes.len() < HEADER_BYTES => return Ok(None),
        httparse::Status::Partial => return Err(LIMIT.into()),
        httparse::Status::Complete(n) => n,
    };
    if used > HEADER_BYTES || response.code != Some(200) {
        return Err(UNSUPPORTED.into());
    }
    let mut expected = None;
    for field in response.headers.iter() {
        if field.name.eq_ignore_ascii_case("content-length") {
            if expected.is_some() || !field.value.iter().all(u8::is_ascii_digit) {
                return Err(INVALID.into());
            }
            let size = std::str::from_utf8(field.value)
                .ok()
                .and_then(|v| v.parse::<usize>().ok())
                .filter(|n| (1..=RESPONSE_BYTES).contains(n))
                .ok_or(LIMIT)?;
            expected = Some(size);
        } else if field.name.eq_ignore_ascii_case("content-type") {
            let mime = std::str::from_utf8(field.value)
                .map_err(|_| INVALID)?
                .split(';')
                .next()
                .ok_or(INVALID)?
                .trim();
            if !mime.eq_ignore_ascii_case("text/xml")
                && !mime.eq_ignore_ascii_case("application/xml")
            {
                return Err(UNSUPPORTED.into());
            }
        } else if field.name.eq_ignore_ascii_case("transfer-encoding")
            || (field.name.eq_ignore_ascii_case("content-encoding")
                && !field.value.eq_ignore_ascii_case(b"identity"))
        {
            return Err(UNSUPPORTED.into());
        }
    }
    Ok(Some((used, expected)))
}

fn read(socket: &mut TcpStream, start: Instant) -> Result<String, String> {
    let mut bytes = Vec::new();
    let mut frame = None;
    let mut buf = [0; 4096];
    loop {
        socket
            .set_read_timeout(Some(remaining(start)?))
            .map_err(|_| NETWORK)?;
        let count = socket.read(&mut buf).map_err(|_| NETWORK)?;
        bytes.extend_from_slice(&buf[..count]);
        if frame.is_none() {
            frame = header(&bytes)?;
        }
        if let Some((start, length)) = frame {
            let body = &bytes[start..];
            if body.len() > length.unwrap_or(RESPONSE_BYTES) {
                return Err(LIMIT.into());
            }
            if length == Some(body.len()) || (count == 0 && length.is_none()) {
                return std::str::from_utf8(body)
                    .map(str::to_owned)
                    .map_err(|_| INVALID.into());
            }
        }
        if count == 0 {
            return Err(NETWORK.into());
        }
    }
}
