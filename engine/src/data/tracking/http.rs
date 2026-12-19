//! The only outbound tracking adapter. Service HTTP owns DNS, address,
//! redirect, timeout and streamed-byte policy. Provider modules supply fixed
//! paths and validated IDs, with query text and credentials encoded separately.
use super::Result;
use crate::{data::service_http, domain::tracking::TrackIssue};
use TrackIssue::{Busy, Credentials, InvalidResponse, Rejected, Unavailable};
use nextreader_source_host::policy::validate_public_https_url;
use serde_json::{Value, json};
use std::time::Duration;
use url::{Url, form_urlencoded::Serializer};
use zeroize::Zeroizing;

const JSON: &str = "application/json";
const JSON_API: &str = "application/vnd.api+json";
const FORM: &str = "application/x-www-form-urlencoded";
const LIMIT: usize = 512 * 1024;
const TIMEOUT: Duration = Duration::from_secs(15);

pub(super) fn origin(address: &str) -> Result<String> {
    let address = address.trim();
    let url = validate_public_https_url(address).map_err(|_| Rejected)?;
    let host = url.host_str().ok_or(Rejected)?;
    // Check the original spelling too. URL normalization must not hide a
    // path, embedded user info or backslashes on the consent screen.
    let authority = address.split_once("://").ok_or(Rejected)?.1;
    let bare = authority.strip_suffix('/').unwrap_or(authority);
    if url.port_or_known_default() != Some(443)
        || url.path() != "/"
        || url.query().is_some()
        || !bare
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b':'))
        || !host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-'))
        || bare.ends_with(':')
    {
        return Err(Rejected);
    }
    Ok(url.origin().ascii_serialization())
}

pub(super) fn valid_token(token: &str) -> bool {
    !token.is_empty() && token.len() <= 8192 && token.bytes().all(|b| b.is_ascii_graphic())
}

/// Never forward a credential reflected verbatim by a provider in public
/// metadata. Skip partial matching of short strings such as numeric IDs.
pub(super) fn reflects_token(token: &str, value: &str) -> bool {
    value == token || (token.len() >= 8 && value.contains(token))
}

pub(super) struct Request<'a> {
    method: &'static str,
    url: Url,
    token: Option<&'a str>,
    accept: &'static str,
    content: &'static str,
    body: Option<Vec<u8>>,
    missing: bool,
}

impl<'a> Request<'a> {
    pub fn new(method: &'static str, origin: &str, path: &str) -> Result<Self> {
        let mut url = Url::parse(origin).map_err(|_| Rejected)?;
        url.set_path(path);
        Ok(Self {
            method,
            url,
            token: None,
            accept: JSON,
            content: JSON,
            body: None,
            missing: false,
        })
    }
    pub fn bearer(mut self, token: &'a str) -> Self {
        self.token = Some(token);
        self
    }
    pub fn query(mut self, fields: &[(&str, &str)]) -> Self {
        self.url
            .query_pairs_mut()
            .extend_pairs(fields.iter().copied());
        self
    }
    pub fn json_api(mut self) -> Self {
        self.accept = JSON_API;
        self.content = JSON_API;
        self
    }
    pub fn allow_missing(mut self) -> Self {
        self.missing = true;
        self
    }
    pub fn form(mut self, fields: &[(&str, &str)]) -> Result<Value> {
        let mut form = Serializer::new(String::new());
        form.extend_pairs(fields.iter().copied());
        self.content = FORM;
        self.body = Some(form.finish().into_bytes());
        self.send()
    }
    pub fn json(mut self, payload: Value) -> Result<Value> {
        self.body = Some(serde_json::to_vec(&payload).map_err(|_| Rejected)?);
        self.send()
    }
    pub fn send(self) -> Result<Value> {
        self.transfer(TIMEOUT)
    }

    fn transfer(self, timeout: Duration) -> Result<Value> {
        let mut headers = vec![("Accept", self.accept)];
        if self.body.is_some() {
            headers.push(("Content-Type", self.content))
        }
        let auth;
        if let Some(token) = self.token {
            if !valid_token(token) {
                return Err(Credentials);
            }
            auth = Zeroizing::new(format!("Bearer {token}"));
            headers.push(("Authorization", auth.as_str()));
        }
        let (status, bytes) = service_http::send_bytes_timeout(
            self.method,
            self.url.as_str(),
            &headers,
            self.body,
            LIMIT,
            timeout,
        )
        .map_err(|e| match e.as_str() {
            "service.limit" => InvalidResponse,
            "service.invalid" => Rejected,
            _ => Unavailable,
        })?;
        let bytes = Zeroizing::new(bytes);
        match status {
            200..=299 => {}
            404 if self.missing => return Ok(json!({})),
            401 | 403 => return Err(Credentials),
            429 => return Err(Busy),
            400 | 409 | 422 => return Err(Rejected),
            _ => return Err(Unavailable),
        }
        if bytes.is_empty() {
            return Ok(json!({}));
        }
        match serde_json::from_slice::<Value>(&bytes).map_err(|_| InvalidResponse)? {
            value @ Value::Object(_) => Ok(value),
            array @ Value::Array(_) => Ok(Value::Object(
                [("items".to_string(), array)].into_iter().collect(),
            )),
            _ => Err(InvalidResponse),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::{TcpListener, TcpStream};

    fn receive(timeout: Duration, reply: impl FnOnce(TcpStream) + Send + 'static) -> Result<Value> {
        let listener = TcpListener::bind("127.0.0.1:0").expect("server");
        let target = format!("http://{}", listener.local_addr().expect("address"));
        let task = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().expect("client");
            stream
                .set_read_timeout(Some(Duration::from_secs(2)))
                .expect("timeout");
            let mut reader = BufReader::new(&mut stream);
            for _ in 0..64 {
                let mut header = String::new();
                if reader.read_line(&mut header).expect("header") == 0 || header == "\r\n" {
                    break;
                }
            }
            reply(stream);
        });
        let value = service_http::with_test_origin("https://tracker.example", &target, || {
            Request::new("GET", "https://tracker.example", "/test")?.transfer(timeout)
        });
        task.join().expect("response");
        value
    }

    #[test]
    fn response_budget_covers_declared_and_chunked_bodies_and_stalled_transfers() {
        let declared = receive(TIMEOUT, |mut stream| {
            write!(
                stream,
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                LIMIT + 1
            )
            .expect("headers");
        });
        assert_eq!(declared, Err(InvalidResponse));
        let chunked = receive(TIMEOUT, |mut stream| {
            write!(stream,"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n{:x}\r\n",LIMIT+1).expect("headers");
            let mut bytes = vec![b' '; LIMIT + 1];
            bytes[..2].copy_from_slice(b"{}");
            stream.write_all(&bytes).expect("chunk");
            let _ = stream.write_all(b"\r\n0\r\n\r\n");
        });
        assert_eq!(chunked, Err(InvalidResponse));
        let stalled = receive(Duration::from_millis(250), |mut stream| {
            let _ = stream
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{");
            std::thread::sleep(Duration::from_millis(500));
            let _ = stream.write_all(b"}");
        });
        assert_eq!(stalled, Err(Unavailable));
    }
}
