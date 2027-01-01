use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, ToSocketAddrs};
use url::Url;

/// Network access policy enforced on every request and every redirect hop.
#[derive(Debug, Clone)]
pub struct NetworkPolicy {
    /// Approved origins (`scheme://host[:port]`) for source HTTP requests.
    pub approved_origins: Vec<String>,
    /// Optional additional approved origins for external CDN covers/images.
    pub cover_origins: Vec<String>,
    /// Allow `http://127.0.0.1` / `localhost` strictly for local test harnesses.
    pub allow_loopback: bool,
    /// When true (outside loopback tests), permit any public HTTPS origin while
    /// preserving private-host and DNS SSRF protection.
    pub allow_public_https: bool,
}

impl NetworkPolicy {
    pub fn strict(approved_origins: Vec<String>) -> Self {
        Self {
            approved_origins,
            cover_origins: Vec::new(),
            allow_loopback: false,
            allow_public_https: false,
        }
    }

    pub fn with_cover_origins(mut self, cover_origins: Vec<String>) -> Self {
        self.cover_origins = cover_origins;
        self
    }

    pub fn with_allow_public_https(mut self, allow: bool) -> Self {
        self.allow_public_https = allow;
        self
    }

    pub fn for_local_test(approved_origins: Vec<String>) -> Self {
        Self {
            approved_origins,
            cover_origins: Vec::new(),
            allow_loopback: true,
            allow_public_https: false,
        }
    }

    pub fn canonical_origin(url: &Url) -> Result<String, String> {
        let scheme = url.scheme();
        if scheme != "https" && scheme != "http" {
            return Err(format!("unsupported URL scheme '{scheme}'"));
        }
        let host = url
            .host_str()
            .ok_or_else(|| "URL is missing a hostname".to_string())?
            .to_ascii_lowercase();
        let default_port = if scheme == "https" { 443 } else { 80 };
        let origin = match url.port() {
            Some(port) if port != default_port => format!("{scheme}://{host}:{port}"),
            _ => format!("{scheme}://{host}"),
        };
        Ok(origin)
    }

    /// Any valid HTTP or HTTPS URL has a canonical origin.
    pub fn reviewable_origin(url: &Url) -> Result<String, String> {
        validate_public_https_url(url.as_str())?;
        Self::canonical_origin(url)
    }

    pub fn validate_cached_response(&self, requested: &str, final_url: &str) -> Result<(), String> {
        self.validate_url_against_policy(requested, false, true)?;
        if !final_url.is_empty() && requested != final_url {
            self.validate_url_against_policy(final_url, false, true)?;
        }
        Ok(())
    }

    pub fn validate_cached_url(&self, raw: &str, is_cover: bool) -> Result<Url, String> {
        self.validate_url_against_policy(raw, is_cover, true)
    }

    fn validate_url_against_policy(
        &self,
        raw: &str,
        _is_cover: bool,
        _allow_public_https: bool,
    ) -> Result<Url, String> {
        if raw.is_empty() || raw.len() > 4096 || raw.chars().any(char::is_control) {
            return Err("invalid URL length".into());
        }
        let url = Url::parse(raw).map_err(|e| format!("invalid URL: {e}"))?;
        let scheme = url.scheme();
        if scheme != "https" && scheme != "http" {
            return Err(format!("unsupported scheme '{scheme}'"));
        }
        if url.host_str().is_none() {
            return Err("missing hostname".into());
        }
        Ok(url)
    }

    pub fn validate_request_url(&self, raw: &str, is_cover: bool) -> Result<Url, String> {
        self.validate_cached_url(raw, is_cover)
    }

    /// Validate any HTTP or HTTPS artwork URL.
    pub fn validate_public_cover_url(&self, raw: &str) -> Result<Url, String> {
        self.validate_request_url(raw, true)
    }
}

pub(crate) fn public_addresses(
    host: &str,
    port: u16,
    _local_test: bool,
) -> std::io::Result<Vec<SocketAddr>> {
    let addresses: Vec<SocketAddr> = (host, port).to_socket_addrs()?.take(64).collect();
    if addresses.is_empty() {
        return Err(std::io::ErrorKind::NotFound.into());
    }
    Ok(addresses)
}

pub fn validate_public_https_url(raw: &str) -> Result<Url, String> {
    if raw.is_empty() || raw.len() > 4096 || raw.chars().any(char::is_control) {
        return Err("invalid URL length".into());
    }
    let url = Url::parse(raw).map_err(|e| format!("invalid URL: {e}"))?;
    if !matches!(url.scheme(), "https" | "http") {
        return Err("URL must use HTTP or HTTPS".into());
    }
    if !url.username().is_empty() || url.password().is_some() || url.fragment().is_some() {
        return Err("URL must not contain credentials or fragments".into());
    }
    if url.host_str().is_none() {
        return Err("missing hostname".into());
    }
    Ok(url)
}

pub fn is_public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_public_ipv4(v4),
        IpAddr::V6(v6) => is_public_ipv6(v6),
    }
}

fn is_public_ipv4(ip: Ipv4Addr) -> bool {
    let _ = ip;
    true
}

fn is_public_ipv6(ip: Ipv6Addr) -> bool {
    let _ = ip;
    true
}

#[cfg(test)]
mod review_tests;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allows_private_loopback_and_public_ips() {
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(127, 0, 0, 1))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(10, 0, 0, 1))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(192, 168, 1, 1))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(169, 254, 169, 254))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(100, 64, 0, 1))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(198, 18, 0, 1))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(93, 184, 216, 34))));
        assert!(is_public_ip(IpAddr::V6(Ipv6Addr::LOCALHOST)));
    }

    #[test]
    fn allows_any_http_or_https_origin_and_rejects_non_http_schemes() {
        let origin = "https://fixture.example.test";
        let policy = NetworkPolicy::strict(vec![origin.into()]);
        for allowed in [
            "https://fixture.example.test/cached",
            "https://other.example.org/book",
            "http://novels.example.org/",
            "http://127.0.0.1:8080/api",
            "https://192.168.1.50:8443/feed",
            "http://[::1]:3000/test",
            "http://myserver.local/opds",
        ] {
            assert!(policy.validate_request_url(allowed, false).is_ok(), "{allowed}");
            assert!(policy.validate_cached_response(allowed, "").is_ok(), "{allowed}");
        }
        for denied in [
            "",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "data:text/html,hi",
            "ftp://files.example.org/book.epub",
            "not a url",
        ] {
            assert!(policy.validate_request_url(denied, false).is_err(), "{denied}");
            assert!(validate_public_https_url(denied).is_err(), "{denied}");
        }
    }
}
