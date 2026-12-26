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
pub(super) struct PublicResolver;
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

pub(crate) mod gradio;
mod provider;
pub(crate) use provider::{
    StreamReport, lan_ollama, ollama_bytes, post_provider_json, provider_bytes, provider_events,
    public_get_into, trusted_endpoint,
};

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

fn transfer_timeout(max_bytes: usize, request_bytes: u64) -> Duration {
    if max_bytes > 32 * 1024 * 1024 || request_bytes > 1024 * 1024 {
        Duration::from_secs(300)
    } else {
        Duration::from_secs(45)
    }
}

pub(crate) fn send(
    method: &str,
    url: &str,
    headers: &[(&str, &str)],
    body: Option<(Stream, u64)>,
    max_bytes: usize,
) -> Result<Response, String> {
    let timeout = transfer_timeout(max_bytes, body.as_ref().map_or(0, |(_, n)| *n));
    send_with_timeout(method, destination(url)?, headers, body, max_bytes, timeout)
}

/// A conditional writer needs exactly one strong, quoted entity tag. Never
/// reflect a weak validator, wildcard, or list into an If-Match header.
pub(super) fn get_with_validator(
    url: &str,
    headers: &[(&str, &str)],
    limit: usize,
) -> Result<(u16, Option<String>, Vec<u8>), String> {
    let response = request(
        "GET",
        destination(url)?,
        headers,
        None,
        limit,
        transfer_timeout(limit, 0),
    )?;
    let status = response.status().as_u16();
    if status != 200 {
        return Ok((status, None, Vec::new()));
    }
    let tag = {
        let all = response.headers().get_all("etag");
        let mut tags = all.iter();
        let first = tags.next().and_then(|v| v.to_str().ok());
        first
            .filter(|s| {
                tags.next().is_none()
                    && (2..=1024).contains(&s.len())
                    && s.starts_with('"')
                    && s.ends_with('"')
                    && s.as_bytes()[1..s.len() - 1]
                        .iter()
                        .all(|&b| b == 33 || (35..=126).contains(&b))
            })
            .map(str::to_owned)
    };
    let expected = response.content_length();
    let mut bytes = Vec::new();
    Bounded::new(response, limit)
        .read_to_end(&mut bytes)
        .map_err(stream_error)?;
    if expected.is_some_and(|size| size != bytes.len() as u64) {
        return Err(NETWORK.into());
    }
    Ok((status, tag, bytes))
}

fn send_with_timeout(
    method: &str,
    url: Url,
    headers: &[(&str, &str)],
    body: Option<(Stream, u64)>,
    max_bytes: usize,
    timeout: Duration,
) -> Result<Response, String> {
    let response = request(method, url, headers, body, max_bytes, timeout)?;
    let location = response
        .headers()
        .get(LOCATION)
        .and_then(|s| s.to_str().ok())
        .map(str::to_owned);
    Ok(Response {
        status: response.status().as_u16(),
        content_length: response.content_length(),
        body: Box::new(Bounded::new(response, max_bytes)),
        location,
    })
}

fn request(
    method: &str,
    url: Url,
    headers: &[(&str, &str)],
    body: Option<(Stream, u64)>,
    max_bytes: usize,
    timeout: Duration,
) -> Result<reqwest::blocking::Response, String> {
    let method = reqwest::Method::from_bytes(method.as_bytes()).map_err(|_| INVALID)?;
    let mut request = client()?
        .request(method, url)
        .headers(request_headers(headers)?);
    request = request.timeout(timeout);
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
    Ok(response)
}

/// One anonymous GET. Do not retain response cookies or expose them to the
/// page parser. Destination resolution happens in the actual connector.
pub(crate) fn public_document(
    url: &str,
    max_bytes: usize,
) -> Result<nextreader_source_host::http::RawHttpResponse, String> {
    let response = request(
        "GET",
        destination(url)?,
        &[
            ("Accept", "text/html"),
            ("Accept-Encoding", "identity"),
            (
                "User-Agent",
                concat!("NextReader/", env!("CARGO_PKG_VERSION")),
            ),
        ],
        None,
        max_bytes,
        Duration::from_secs(8),
    )?;
    let status = response.status().as_u16();
    let mut headers = Vec::new();
    for (name, value) in response.headers() {
        if matches!(
            name.as_str(),
            "content-type"
                | "cache-control"
                | "content-range"
                | "content-disposition"
                | "www-authenticate"
                | "proxy-authenticate"
        ) {
            headers.push((
                name.as_str().to_owned(),
                value.to_str().map_err(|_| INVALID)?.to_owned(),
            ));
        }
    }
    let mut body = Vec::new();
    if status == 200 {
        Bounded::new(response, max_bytes)
            .read_to_end(&mut body)
            .map_err(stream_error)?;
    }
    Ok(nextreader_source_host::http::RawHttpResponse {
        status,
        headers,
        body,
    })
}

pub(crate) fn send_bytes(
    method: &str,
    url: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
) -> Result<(u16, Vec<u8>), String> {
    let timeout = transfer_timeout(
        max_bytes,
        body.as_ref().map_or(0, |bytes| bytes.len() as u64),
    );
    send_bytes_timeout(method, url, headers, body, max_bytes, timeout)
}

pub(crate) fn send_bytes_timeout(
    method: &str,
    url: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
) -> Result<(u16, Vec<u8>), String> {
    collect(method, destination(url)?, headers, body, max_bytes, timeout)
}

/// Only for paths on a user-configured project. Local development endpoints
/// are matched literally before URL parsing, then pinned to loopback. Keep
/// public catalog, image, Drive and tracker requests on the public client.
fn project_destination(raw: &str) -> Result<Url, String> {
    let Some(rest) = raw.strip_prefix("http://") else {
        return destination(raw);
    };
    if raw.contains(['\\', '#']) || raw.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err(INVALID.into());
    }
    let authority = rest.split(['/', '?']).next().ok_or(INVALID)?;
    super::sync_config::origin(&format!("http://{authority}")).map_err(|_| INVALID)?;
    let mut url = Url::parse(raw).map_err(|_| INVALID)?;
    url.set_host(Some("127.0.0.1")).map_err(|_| INVALID)?;
    Ok(url)
}

/// Read only the single bounded range header from a configured project.
/// A HEAD response has no document to collect, regardless of Content-Length.
pub(crate) fn project_head_range(
    url: &str,
    headers: &[(&str, &str)],
    timeout: Duration,
) -> Result<(u16, Option<String>), String> {
    let response = request(
        "HEAD",
        project_destination(url)?,
        headers,
        None,
        1024,
        timeout,
    )?;
    let values = response.headers().get_all("content-range");
    let mut ranges = values.iter();
    let range = ranges
        .next()
        .and_then(|value| value.to_str().ok())
        .filter(|value| value.len() <= 64 && ranges.next().is_none())
        .map(str::to_owned);
    Ok((response.status().as_u16(), range))
}

pub(crate) fn send_project_bytes(
    method: &str,
    url: &str,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
) -> Result<(u16, Vec<u8>), String> {
    collect(
        method,
        project_destination(url)?,
        headers,
        body,
        max_bytes,
        timeout,
    )
}

fn collect(
    method: &str,
    url: Url,
    headers: &[(&str, &str)],
    body: Option<Vec<u8>>,
    max_bytes: usize,
    timeout: Duration,
) -> Result<(u16, Vec<u8>), String> {
    let body = body.map(|bytes| {
        let len = bytes.len() as u64;
        (Box::new(Cursor::new(bytes)) as Stream, len)
    });
    let mut response = send_with_timeout(method, url, headers, body, max_bytes, timeout)?;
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
    fn only_a_configured_project_may_use_a_literal_http_loopback() {
        let url = "http://localhost:55443/rest/v1/users?select=display_name";
        assert!(destination(url).is_err());
        assert_eq!(
            project_destination(url).expect("configured").as_str(),
            "http://127.0.0.1:55443/rest/v1/users?select=display_name"
        );
        for invalid in [
            "http://127.1:3333",
            "http://127.0.0.1:0",
            "http://localhost.evil.invalid",
            "http://example.org",
            "http://@localhost",
            "http://127.0.0.1\\@remote.example",
            "http://2130706433",
            "http://127.0.0.1#private",
            "http://192.168.10.1",
            "http://127.0.0.1:123/abc\r\n",
        ] {
            assert!(project_destination(invalid).is_err());
        }
    }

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
