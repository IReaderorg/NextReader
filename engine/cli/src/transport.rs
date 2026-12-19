//! Loopback only. No port scans, proxy, redirects, automatic replay or raw
//! method input. Verify the selected server on the same connection before
//! the request body can leave this process.
use crate::{CliError, CliResult};
use nextreader_server::instance::{self, Endpoint};
use serde_json::{Value, json};
use std::{
    io::{BufReader, Read, Write},
    net::TcpStream,
    path::Path,
    time::{Duration, Instant},
};

const MAX_HEADER: usize = 8192;
const MAX_MESSAGE: usize = 32 * 1024 * 1024;
fn unavailable() -> CliError {
    CliError::new("unavailable")
}
fn protocol() -> CliError {
    CliError::new("contract")
}

pub(crate) fn request(
    root: &Path,
    endpoint: &Endpoint,
    method: &str,
    params: Value,
    operation_id: Option<&str>,
    limit: Instant,
    check: impl Fn() -> CliResult<()>,
) -> CliResult<Value> {
    check()?;
    let mut envelope = json!({"terminal":endpoint.instance,"method":method,"params":params});
    if let Some(id) = operation_id {
        envelope["operationId"] = id.into();
    }
    let request = serde_json::to_vec(&envelope)?;
    drop(envelope);
    if request.len() > MAX_MESSAGE {
        return Err(CliError::new("limit"));
    }
    let remaining = || {
        limit
            .checked_duration_since(Instant::now())
            .filter(|d| !d.is_zero())
            .ok_or_else(|| CliError::new("timeout"))
    };
    let mut socket =
        TcpStream::connect_timeout(&endpoint.address, remaining()?.min(Duration::from_secs(2)))
            .map_err(|_| unavailable())?;
    if instance::discover(root)
        .map_err(|_| unavailable())?
        .as_ref()
        != Some(endpoint)
    {
        return Err(unavailable());
    }
    socket.set_write_timeout(Some(remaining()?.min(Duration::from_secs(10))))?;
    socket.set_read_timeout(Some(Duration::from_millis(150)))?;
    write!(socket,"POST /rpc HTTP/1.1\r\nHost: {}\r\nContent-Type: application/json\r\nExpect: 100-continue\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",endpoint.address,request.len()).map_err(|_|unavailable())?;
    let mut socket = BufReader::new(socket);
    let read = |socket: &mut BufReader<TcpStream>, mut bytes: &mut [u8]| -> CliResult<()> {
        while !bytes.is_empty() {
            check()?;
            remaining()?;
            match socket.read(bytes) {
                Ok(0) => return Err(unavailable()),
                Ok(size) => bytes = &mut bytes[size..],
                Err(error)
                    if matches!(
                        error.kind(),
                        std::io::ErrorKind::WouldBlock
                            | std::io::ErrorKind::TimedOut
                            | std::io::ErrorKind::Interrupted
                    ) =>
                {
                    continue;
                }
                Err(_) => return Err(unavailable()),
            }
        }
        Ok(())
    };
    let headers = |socket: &mut BufReader<TcpStream>, interim: bool| -> CliResult<usize> {
        let mut bytes = [0u8; MAX_HEADER];
        for i in 0..MAX_HEADER {
            read(socket, &mut bytes[i..i + 1])?;
            if !bytes[..=i].ends_with(b"\r\n\r\n") {
                continue;
            }
            let mut fields = [httparse::EMPTY_HEADER; 32];
            let mut response = httparse::Response::new(&mut fields);
            if !response
                .parse(&bytes[..=i])
                .map_err(|_| protocol())?
                .is_complete()
            {
                return Err(protocol());
            }
            if interim {
                let mut ids = response
                    .headers
                    .iter()
                    .filter(|h| h.name.eq_ignore_ascii_case("NextReader-Instance"));
                if response.code != Some(100)
                    || ids.next().map(|h| h.value) != Some(endpoint.instance.as_bytes())
                    || ids.next().is_some()
                {
                    return Err(unavailable());
                }
                return Ok(0);
            }
            if response.code != Some(200) {
                return Err(unavailable());
            }
            let mut lengths = response
                .headers
                .iter()
                .filter(|h| h.name.eq_ignore_ascii_case("content-length"));
            let length = lengths
                .next()
                .and_then(|h| std::str::from_utf8(h.value).ok())
                .and_then(|s| s.parse::<usize>().ok())
                .ok_or_else(protocol)?;
            if lengths.next().is_some()
                || response
                    .headers
                    .iter()
                    .any(|h| h.name.eq_ignore_ascii_case("transfer-encoding"))
            {
                return Err(protocol());
            }
            if length > MAX_MESSAGE {
                return Err(CliError::new("limit"));
            }
            return Ok(length);
        }
        Err(protocol())
    };
    headers(&mut socket, true)?;
    check()?;
    socket
        .get_mut()
        .write_all(&request)
        .map_err(|_| unavailable())?;
    let mut bytes = vec![0u8; headers(&mut socket, false)?];
    read(&mut socket, &mut bytes)?;
    let mut envelope: Value = serde_json::from_slice(&bytes)?;
    match envelope["ok"].as_bool() {
        Some(true) if envelope.get("result").is_some() => Ok(envelope["result"].take()),
        Some(false) => Err(CliError::engine(
            envelope["error"].as_str().ok_or_else(protocol)?.to_owned(),
        )),
        _ => Err(protocol()),
    }
}
