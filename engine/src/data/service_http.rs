//! Shared outbound transport for application services. Adapters own endpoints,
//! authorization and response shapes. This module owns destination checks,
//! redirect policy, timeouts, streaming and limits on decoded bytes.

use nextreader_source_host::policy::{is_public_ip, validate_public_https_url};
use reqwest::{
    blocking::{Body, Client},
    dns::{Addrs, Name, Resolve, Resolving},
    header::{HeaderMap, HeaderName, HeaderValue, LOCATION},
};
use std::io::{self, Cursor, Read};
use std::sync::{Arc, OnceLock};
use std::time::Duration;
use url::{Host, Url};

const INVALID: &str = "service.invalid";
const NETWORK: &str = "service.network";
const LIMIT: &str = "service.limit";
const TIMEOUT: &str = "service.timeout";
type Stream = Box<dyn Read + Send>;

pub(crate) struct Response {
    pub status: u16,
    pub body: Stream,
    pub location: Option<String>,
    pub content_length: Option<u64>,
}

/// Check the addresses actually returned to the connector. Validating a
/// separate DNS lookup leaves a gap if a name changes between lookups.
struct PublicResolver;
impl Resolve for PublicResolver {
    fn resolve(&self, name: Name) -> Resolving {
        Box::pin(async move {
            let addresses: Vec<_> = tokio::net::lookup_host((name.as_str(), 0)).await?.collect();
            if addresses.is_empty() || addresses.iter().any(|address| !is_public_ip(address.ip())) {
                return Err(io::Error::new(io::ErrorKind::PermissionDenied, INVALID).into());
            }
            Ok(Box::new(addresses.into_iter()) as Addrs)
        })
    }
}

// Both blocking file transfers and abortable provider calls use the same
// network policy. reqwest exposes separate types for the two builders.
macro_rules! service_client {
    ($builder:expr) => {
        $builder
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .dns_resolver(Arc::new(PublicResolver))
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(45))
            .pool_max_idle_per_host(3)
            .pool_idle_timeout(Duration::from_secs(30))
            .build()
            .map_err(|_| NETWORK)
    };
}

mod provider;
pub(crate) use provider::{post_provider_json, provider_bytes, provider_events, trusted_endpoint};

fn client() -> Result<&'static Client, String> {
    static CLIENT: OnceLock<Client> = OnceLock::new();
    if let Some(client) = CLIENT.get() {
        return Ok(client);
    }
    let client = service_client!(Client::builder())?;
    Ok(CLIENT.get_or_init(|| client))
}

fn destination(raw: &str) -> Result<Url, String> {
    let url = validate_public_https_url(raw).map_err(|_| INVALID)?;
    if matches!(url.host(),Some(Host::Ipv6(ip)) if !is_public_ip(ip.into())) {
        return Err(INVALID.into());
    }
    #[cfg(test)]
    if let Some(base) = ORIGINS.with(|origins| {
        origins
            .borrow()
            .iter()
            .rev()
            .find(|(expected, _)| *expected == url.origin().ascii_serialization())
            .map(|(_, target)| target.clone())
    }) {
        let mut local = base;
        local.set_path(url.path());
        local.set_query(url.query());
        return Ok(local);
    }
    Ok(url)
}

fn request_headers(headers: &[(&str, &str)]) -> Result<HeaderMap, String> {
    let mut result = HeaderMap::new();
    for &(key, value) in headers {
        let key = HeaderName::from_bytes(key.as_bytes()).map_err(|_| INVALID)?;
        if matches!(
            key.as_str(),
            "host" | "transfer-encoding" | "content-length" | "connection" | "proxy-authorization"
        ) {
            return Err(INVALID.into());
        }
        let mut value = HeaderValue::from_str(value).map_err(|_| INVALID)?;
        value.set_sensitive(true);
        result.append(key, value);
    }
    Ok(result)
}

pub(crate) fn send(
    method: &str,
    url: &str,
    headers: &[(&str, &str)],
    body: Option<(Stream, u64)>,
    max_bytes: usize,
) -> Result<Response, String> {
    let url = destination(url)?;
    let method = reqwest::Method::from_bytes(method.as_bytes()).map_err(|_| INVALID)?;
    let mut request = client()?
        .request(method, url)
        .headers(request_headers(headers)?);
    if max_bytes > 32 * 1024 * 1024 || body.as_ref().is_some_and(|(_, n)| *n > 1024 * 1024) {
        request = request.timeout(Duration::from_secs(300));
    }
    if let Some((stream, length)) = body {
        request = request.body(Body::sized(stream, length));
    }
    let response = request
        .send()
        .map_err(|e| if e.is_timeout() { TIMEOUT } else { NETWORK })?;
    let content_length = response.content_length();
    if content_length.is_some_and(|n| n > max_bytes as u64) {
        return Err(LIMIT.into());
    }
    let location = response
        .headers()
        .get(LOCATION)
        .and_then(|s| s.to_str().ok())
        .map(str::to_owned);
    Ok(Response {
        status: response.status().as_u16(),
        body: Box::new(Bounded::new(response, max_bytes)),
        location,
        content_length,
    })
}

pub(crate) fn send_bytes(
    method: &str,
    url: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
) -> Result<(u16, Vec<u8>), String> {
    let body = body.map(|bytes| {
        let len = bytes.len() as u64;
        (Box::new(Cursor::new(bytes)) as Stream, len)
    });
    let mut response = send(method, url, headers, body, max_bytes)?;
    let mut bytes = Vec::new();
    response
        .body
        .read_to_end(&mut bytes)
        .map_err(stream_error)?;
    Ok((response.status, bytes))
}

pub(crate) fn stream_error(error: io::Error) -> String {
    match error.kind() {
        io::ErrorKind::FileTooLarge => LIMIT,
        io::ErrorKind::TimedOut => TIMEOUT,
        _ => NETWORK,
    }
    .into()
}

/// A plain take(n) silently turns oversized chunked or compressed responses
/// into truncated successes. Probe for EOF before returning success.
struct Bounded<R> {
    inner: R,
    remaining: usize,
}
impl<R> Bounded<R> {
    fn new(inner: R, remaining: usize) -> Self {
        Self { inner, remaining }
    }
}
impl<R: Read> Read for Bounded<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        if self.remaining == 0 {
            return if self.inner.read(&mut [0])? == 0 {
                Ok(0)
            } else {
                Err(io::Error::new(io::ErrorKind::FileTooLarge, LIMIT))
            };
        }
        let len = buf.len().min(self.remaining);
        let read = self.inner.read(&mut buf[..len])?;
        self.remaining -= read;
        Ok(read)
    }
}

#[cfg(test)]
thread_local! {
    static ORIGINS:std::cell::RefCell<Vec<(String,Url)>>=const{std::cell::RefCell::new(Vec::new())};
}
#[cfg(test)]
pub(crate) fn with_test_origin<T>(origin: &str, local: &str, call: impl FnOnce() -> T) -> T {
    struct Guard;
    impl Drop for Guard {
        fn drop(&mut self) {
            ORIGINS.with(|origins| {
                origins.borrow_mut().pop();
            });
        }
    }
    let target = Url::parse(local).expect("fixture URL");
    assert_eq!(target.scheme(), "http");
    assert_eq!(target.host_str(), Some("127.0.0.1"));
    let origin = Url::parse(origin)
        .expect("test origin")
        .origin()
        .ascii_serialization();
    ORIGINS.with(|origins| origins.borrow_mut().push((origin, target)));
    let _guard = Guard;
    call()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;

    #[test]
    fn rejects_private_targets_credentials_and_oversized_responses() {
        for url in [
            "http://service.example/",
            "https://user:pass@service.example/",
            "https://[::1]/",
            "https://[::ffff:127.0.0.1]/",
            "https://127.0.0.1/",
            "https://localhost./",
            "https://10.1.2.3/",
            "https://example.org/#anything",
        ] {
            assert_eq!(send_bytes("GET", url, &[], None, 16), Err(INVALID.into()));
        }
        let mut body = Bounded::new(&b"abc"[..], 2);
        let mut bytes = Vec::new();
        assert_eq!(
            body.read_to_end(&mut bytes).expect_err("over limit").kind(),
            std::io::ErrorKind::FileTooLarge
        );
        assert_eq!(bytes, b"ab");
        assert_eq!(
            Bounded::new(&b"ab"[..], 2)
                .read_to_end(&mut Vec::new())
                .expect("at limit"),
            2
        );
    }

    #[test]
    fn never_resends_an_authorized_request_after_a_redirect() {
        let listener = TcpListener::bind("127.0.0.1:0").expect("listen");
        let target = format!("http://{}", listener.local_addr().expect("address"));
        let worker = std::thread::spawn(move || {
            let (mut socket, _) = listener.accept().expect("client");
            let mut reader = BufReader::new(&mut socket);
            let mut line = String::new();
            reader.read_line(&mut line).expect("request");
            assert_eq!(line, "GET /path?q=2 HTTP/1.1\r\n");
            loop {
                line.clear();
                if reader.read_line(&mut line).expect("header") == 0 || line == "\r\n" {
                    break;
                }
            }
            socket.write_all(b"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1/never\r\nContent-Length: 0\r\n\r\n").expect("reply");
        });
        with_test_origin("https://service.example", &target, || {
            let reply = send_bytes(
                "GET",
                "https://service.example/path?q=2",
                &[("Authorization", "Bearer test")],
                None,
                3,
            )
            .expect("first response");
            assert_eq!(reply.0, 302);
        });
        worker.join().expect("server");
    }
}
