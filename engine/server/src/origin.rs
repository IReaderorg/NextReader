//! Browser access to this local service. A valid CORS response alone cannot
//! prevent a cross-origin write. Check the request before reading its body.
use std::net::{Ipv4Addr, SocketAddr};

fn address(value: &str) -> Option<SocketAddr> {
    if let Some(raw) = value.strip_prefix("localhost:") {
        let port = raw.parse::<u16>().ok()?;
        return (raw == port.to_string()).then_some(SocketAddr::from((Ipv4Addr::LOCALHOST, port)));
    }
    let socket = value.parse::<SocketAddr>().ok()?;
    (socket.ip().is_loopback() && socket.to_string() == value).then_some(socket)
}

pub fn bind_address(value: &str) -> Result<SocketAddr, String> {
    address(value).ok_or_else(|| {
        "Omnira requires a loopback bind address, for example 127.0.0.1:8787 or [::1]:8787."
            .into()
    })
}

pub fn validate_setting(value: Option<&str>) -> Result<(), String> {
    let Some(origin) = value else {
        return Ok(());
    };
    let valid = origin.split_once("://").is_some_and(|(scheme, authority)| {
        let default = match scheme {
            "http" => 80,
            "https" => 443,
            _ => return false,
        };
        // Browser origins omit the default port. Accept only their exact
        // serialized form so a typo cannot widen the configured exception.
        match address(authority) {
            Some(socket) => socket.port() != 0 && socket.port() != default,
            None => address(&format!("{authority}:{default}")).is_some(),
        }
    });
    if valid {
        Ok(())
    } else {
        Err("Use one exact loopback origin such as http://localhost:8080 for --allow-origin or NEXTREADER_ALLOWED_ORIGIN.".into())
    }
}

pub enum Rejection {
    Forbidden,
    MediaType,
}

#[derive(Default)]
pub struct Headers {
    pub length: Option<String>,
    pub expect: Option<String>,
    pub accept_encoding: Option<String>,
    pub no_transform: bool,
    host: Option<String>,
    origin: Option<String>,
    content_type: Option<String>,
    fetch_site: Option<String>,
    fetch_mode: Option<String>,
    referer: Option<String>,
    request_method: Option<String>,
    request_headers: Option<String>,
}

impl Headers {
    pub fn parse<'a>(lines: impl Iterator<Item = &'a str>) -> Result<Self, String> {
        let mut headers = Self::default();
        for line in lines {
            let (name, value) = line.split_once(':').ok_or("malformed request header")?;
            if name.is_empty()
                || !name
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"!#$%&'*+-.^_~|".contains(&b))
                || value.bytes().any(|b| b.is_ascii_control() && b != b'\t')
            {
                return Err("malformed request header".into());
            }
            let field = match name.to_ascii_lowercase().as_str() {
                "host" => &mut headers.host,
                "origin" => &mut headers.origin,
                "content-length" => &mut headers.length,
                "expect" => &mut headers.expect,
                "content-type" => &mut headers.content_type,
                "sec-fetch-site" => &mut headers.fetch_site,
                "sec-fetch-mode" => &mut headers.fetch_mode,
                "referer" => &mut headers.referer,
                "access-control-request-method" => &mut headers.request_method,
                "access-control-request-headers" => &mut headers.request_headers,
                "accept-encoding" => {
                    let codings = headers.accept_encoding.get_or_insert_with(String::new);
                    if !codings.is_empty() {
                        codings.push(',');
                    }
                    codings.push_str(value);
                    continue;
                }
                "authorization" | "proxy-authorization" | "cookie" | "range" | "if-range" => {
                    headers.no_transform = true;
                    continue;
                }
                "cache-control" => {
                    headers.no_transform |= value
                        .split(',')
                        .any(|part| part.trim().eq_ignore_ascii_case("no-transform"));
                    continue;
                }
                "transfer-encoding" => return Err("unsupported request framing".into()),
                _ => continue,
            };
            if field
                .replace(value.trim_matches([' ', '\t']).to_owned())
                .is_some()
            {
                return Err("duplicate request header".into());
            }
        }
        if headers.host.as_deref().is_none_or(str::is_empty) {
            return Err("missing Host header".into());
        }
        Ok(headers)
    }

    /// A binary document is a distinct, non-simple RPC content type. Do
    /// not accept parameters or content-type lists for this framing.
    pub(super) fn document_upload(&self) -> bool {
        self.content_type.as_deref().is_some_and(|value| {
            value.eq_ignore_ascii_case("application/vnd.nextreader.document.v1")
        })
    }

    pub fn authorize<'a>(
        &self,
        local: SocketAddr,
        secure: bool,
        method: &str,
        path: &str,
        allowed: Option<&'a str>,
    ) -> Result<Option<&'a str>, Rejection> {
        let host = self
            .host
            .as_deref()
            .ok_or(Rejection::Forbidden)?
            .to_ascii_lowercase();
        let (scheme, default_port) = if secure { ("https", 443) } else { ("http", 80) };
        let authority =
            if local.port() == default_port && !host.ends_with(&format!(":{default_port}")) {
                format!("{host}:{default_port}")
            } else {
                host.clone()
            };
        // Never resolve a browser-controlled hostname. Even a matching
        // Host/Origin pair must name the actual local socket.
        let localhost =
            local.ip().is_loopback() && authority == format!("localhost:{}", local.port());
        if (!secure && !local.ip().is_loopback()) || (authority != local.to_string() && !localhost)
        {
            return Err(Rejection::Forbidden);
        }
        let same = format!("{scheme}://{host}");
        let cors = match self.origin.as_deref() {
            Some(value) if value == same => None,
            Some(value) if !secure && Some(value) == allowed => allowed,
            Some(_) => return Err(Rejection::Forbidden),
            None => {
                // Preserve direct navigations and command-line clients. A
                // browser JSON POST must supply the browser's own Origin.
                let browser = self.fetch_site.is_some()
                    || self.fetch_mode.is_some()
                    || self.referer.is_some();
                let remote = self
                    .fetch_site
                    .as_deref()
                    .is_some_and(|v| matches!(v, "same-site" | "cross-site"));
                let navigation = method == "GET"
                    && self.fetch_mode.as_deref() == Some("navigate")
                    && !matches!(path, "/health" | "/rpc");
                if (browser && method == "POST")
                    || (remote && !navigation)
                    || self.request_method.is_some()
                    || self.request_headers.is_some()
                {
                    return Err(Rejection::Forbidden);
                }
                None
            }
        };
        if method == "OPTIONS"
            && (self
                .request_method
                .as_deref()
                .is_some_and(|v| !matches!(v, "GET" | "HEAD" | "POST"))
                || self.request_headers.as_deref().is_some_and(|v| {
                    v.split(',')
                        .any(|h| !h.trim().eq_ignore_ascii_case("content-type"))
                }))
        {
            return Err(Rejection::Forbidden);
        }
        if method == "POST"
            && path == "/rpc"
            && !self.document_upload()
            && !self
                .content_type
                .as_deref()
                .and_then(|v| v.split(';').next())
                .is_some_and(|v| v.trim().eq_ignore_ascii_case("application/json"))
        {
            return Err(Rejection::MediaType);
        }
        Ok(cors)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn authenticated_lan_origin_names_the_socket_with_https() {
        let addr = "192.168.10.3:443".parse().expect("private address");
        let accepts = |secure, host, origin| {
            let host = format!("Host: {host}");
            let origin = format!("Origin: {origin}");
            Headers::parse(
                [
                    host.as_str(),
                    origin.as_str(),
                    "Content-Type: application/json",
                ]
                .into_iter(),
            )
            .expect("headers")
            .authorize(addr, secure, "POST", "/rpc", None)
            .is_ok()
        };
        assert!(accepts(true, "192.168.10.3", "https://192.168.10.3"));
        assert!(!accepts(true, "192.168.10.3", "http://192.168.10.3"));
        assert!(!accepts(true, "localhost", "https://localhost"));
        assert!(!accepts(true, "192.168.10.9", "https://192.168.10.9"));
        assert!(!accepts(
            false,
            "192.168.10.3:443",
            "http://192.168.10.3:443"
        ));
    }
}
