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

    /// Only a public HTTPS domain on the standard port can be shown for
    /// temporary image or media access. This never modifies the policy.
    pub fn reviewable_origin(url: &Url) -> Result<String, String> {
        validate_public_https_url(url.as_str())?;
        let domain = url.domain().ok_or("expected public media domain")?;
        if domain.len() > 253
            || !domain.contains('.')
            || url.port().is_some()
            || domain.split('.').any(|label| {
                !(1..=63).contains(&label.len())
                    || label.starts_with('-')
                    || label.ends_with('-')
                    || !label
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || c == b'-')
            })
        {
            return Err("invalid media origin".into());
        }
        Self::canonical_origin(url)
    }

    // Persisted pages can outlive their installation's original permissions.
    // Validate both URLs strictly against approved origins without contacting DNS.
    pub fn validate_cached_response(&self, requested: &str, final_url: &str) -> Result<(), String> {
        self.validate_url_against_policy(requested, false, false)?;
        if !final_url.is_empty() && requested != final_url {
            self.validate_url_against_policy(final_url, false, false)?;
        }
        Ok(())
    }

    pub fn validate_cached_url(&self, raw: &str, is_cover: bool) -> Result<Url, String> {
        self.validate_url_against_policy(raw, is_cover, self.allow_public_https)
    }

    fn validate_url_against_policy(
        &self,
        raw: &str,
        is_cover: bool,
        allow_public_https: bool,
    ) -> Result<Url, String> {
        if raw.is_empty() || raw.len() > 4096 {
            return Err("invalid URL length".into());
        }
        let url = Url::parse(raw).map_err(|e| format!("invalid URL: {e}"))?;
        if !url.username().is_empty() || url.password().is_some() {
            return Err("credentials in URL are forbidden".into());
        }
        let scheme = url.scheme();
        if !self.allow_loopback && scheme != "https" {
            return Err(format!("only HTTPS URLs are permitted (got '{scheme}')"));
        }
        if scheme != "https" && scheme != "http" {
            return Err(format!("unsupported scheme '{scheme}'"));
        }

        if !self.allow_loopback {
            validate_public_host(&url)?;
        }

        if (allow_public_https || is_cover) && !self.allow_loopback {
            return Ok(url);
        }

        let origin = Self::canonical_origin(&url)?;
        let allowed = self
            .approved_origins
            .iter()
            .any(|o| origins_match(o, &origin))
            || (is_cover && self.cover_origins.iter().any(|o| origins_match(o, &origin)));
        if !allowed {
            return Err(format!("origin not approved: {origin}"));
        }

        Ok(url)
    }

    pub fn validate_request_url(&self, raw: &str, is_cover: bool) -> Result<Url, String> {
        let url = self.validate_cached_url(raw, is_cover)?;
        // Resolve DNS and verify every returned IP address is public (SSRF defense).
        // Distinguish real private-IP blocks from transient DNS/network failures.
        if !self.allow_loopback {
            let host = url
                .host_str()
                .ok_or("missing hostname")?
                .to_ascii_lowercase();
            let port = url.port_or_known_default().unwrap_or(443);
            if matches!(url.host(), Some(url::Host::Domain(_))) {
                public_addresses(&host, port, false).map_err(|err| {
                    if err.kind() == std::io::ErrorKind::PermissionDenied {
                        "source.permission"
                    } else {
                        "source.network"
                    }
                })?;
            }
        }

        Ok(url)
    }

    /// Validate any public HTTPS artwork URL (including third-party CDNs and
    /// redirect hops) while retaining private-host and DNS SSRF protection.
    pub fn validate_public_cover_url(&self, raw: &str) -> Result<Url, String> {
        if self.allow_loopback {
            return self.validate_request_url(raw, true);
        }
        let url = validate_public_https_url(raw)?;
        let host = url
            .host_str()
            .ok_or("missing hostname")?
            .to_ascii_lowercase();
        let port = url.port_or_known_default().unwrap_or(443);
        if matches!(url.host(), Some(url::Host::Domain(_))) {
            public_addresses(&host, port, false).map_err(|err| {
                if err.kind() == std::io::ErrorKind::PermissionDenied {
                    "source.permission"
                } else {
                    "source.network"
                }
            })?;
        }
        Ok(url)
    }
}

/// Treat apex and `www.` forms of the same HTTPS/HTTP origin as equivalent
/// (e.g. `https://example.com` <-> `https://www.example.com`).
pub(crate) fn origins_match(approved: &str, candidate: &str) -> bool {
    if approved.eq_ignore_ascii_case(candidate) {
        return true;
    }
    let Some((a_scheme, a_rest)) = approved.split_once("://") else {
        return false;
    };
    let Some((c_scheme, c_rest)) = candidate.split_once("://") else {
        return false;
    };
    if !a_scheme.eq_ignore_ascii_case(c_scheme) {
        return false;
    }
    let a = a_rest.to_ascii_lowercase();
    let c = c_rest.to_ascii_lowercase();
    a.strip_prefix("www.").unwrap_or(&a) == c.strip_prefix("www.").unwrap_or(&c)
}

pub(crate) fn public_addresses(
    host: &str,
    port: u16,
    local_test: bool,
) -> std::io::Result<Vec<SocketAddr>> {
    let mut addresses = Vec::new();
    for address in (host, port).to_socket_addrs()? {
        if addresses.len() >= 64
            || !(is_public_ip(address.ip()) || local_test && address.ip().is_loopback())
        {
            return Err(std::io::ErrorKind::PermissionDenied.into());
        }
        addresses.push(address);
    }
    if addresses.is_empty() {
        return Err(std::io::ErrorKind::NotFound.into());
    }
    Ok(addresses)
}

/// Check the actual DNS answer handed to the connector. A second lookup
/// after a successful preflight must not switch to a private address.
pub(crate) struct PublicResolver;

impl reqwest::dns::Resolve for PublicResolver {
    fn resolve(&self, name: reqwest::dns::Name) -> reqwest::dns::Resolving {
        Box::pin(async move {
            let host = name.as_str();
            // Strict policy rejects localhost before calling the transport.
            let addresses = public_addresses(host, 0, host.eq_ignore_ascii_case("localhost"))?;
            Ok(Box::new(addresses.into_iter()) as reqwest::dns::Addrs)
        })
    }
}

pub fn validate_public_https_url(raw: &str) -> Result<Url, String> {
    if raw.is_empty() || raw.len() > 4096 {
        return Err("invalid URL length".into());
    }
    let url = Url::parse(raw).map_err(|e| format!("invalid URL: {e}"))?;
    if url.scheme() != "https" {
        return Err("repository URL must use HTTPS".into());
    }
    if !url.username().is_empty() || url.password().is_some() || url.fragment().is_some() {
        return Err("URL must not contain credentials or fragments".into());
    }
    validate_public_host(&url)?;
    Ok(url)
}

fn validate_public_host(url: &Url) -> Result<(), String> {
    let host = url.host_str().ok_or("missing hostname")?;
    if is_forbidden_hostname(host) {
        return Err(format!("blocked private/local host '{host}'"));
    }
    // host_str includes brackets on IPv6 literals. Use the already parsed IP.
    let ip = match url.host() {
        Some(url::Host::Ipv4(ip)) => IpAddr::V4(ip),
        Some(url::Host::Ipv6(ip)) => IpAddr::V6(ip),
        _ => return Ok(()),
    };
    if !is_public_ip(ip) {
        return Err(format!("blocked non-public IP '{ip}'"));
    }
    Ok(())
}

fn is_forbidden_hostname(host: &str) -> bool {
    let trimmed = host.trim_end_matches('.');
    trimmed == "localhost"
        || trimmed.ends_with(".localhost")
        || trimmed.ends_with(".local")
        || trimmed.ends_with(".internal")
        || trimmed.ends_with(".lan")
        || trimmed.ends_with(".home")
        || trimmed.ends_with(".home.arpa")
        || trimmed.ends_with(".onion")
}

pub fn is_public_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_public_ipv4(v4),
        IpAddr::V6(v6) => is_public_ipv6(v6),
    }
}

fn is_public_ipv4(ip: Ipv4Addr) -> bool {
    let [a, b, c, _] = ip.octets();
    let is_doc = (a == 192 && b == 0 && c == 2)
        || (a == 198 && b == 51 && c == 100)
        || (a == 203 && b == 0 && c == 113);
    // Allow CGNAT (100.64.0.0/10) and RFC 2544 (198.18.0.0/15) so users behind
    // carrier-grade NAT or VPN Fake-IP tunnels (Clash/sing-box/Hiddify/Tailscale)
    // are not falsely rejected with permission errors.
    !(ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_broadcast()
        || ip.is_multicast()
        || ip.is_unspecified()
        || a == 0
        || a >= 240
        || is_doc)
}

fn is_public_ipv6(ip: Ipv6Addr) -> bool {
    if let Some(mapped) = ip.to_ipv4_mapped() {
        return is_public_ipv4(mapped);
    }
    let seg0 = ip.segments()[0];
    let is_unique_local = (seg0 & 0xfe00) == 0xfc00;
    let is_link_local = (seg0 & 0xffc0) == 0xfe80;
    let is_doc = ip.segments()[0] == 0x2001 && ip.segments()[1] == 0x0db8;
    !(ip.is_loopback()
        || ip.is_unspecified()
        || ip.is_multicast()
        || is_unique_local
        || is_link_local
        || is_doc)
}

#[cfg(test)]
mod review_tests;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_private_and_loopback_ips() {
        assert!(!is_public_ip(IpAddr::V4(Ipv4Addr::new(127, 0, 0, 1))));
        assert!(!is_public_ip(IpAddr::V4(Ipv4Addr::new(10, 0, 0, 1))));
        assert!(!is_public_ip(IpAddr::V4(Ipv4Addr::new(192, 168, 1, 1))));
        assert!(!is_public_ip(IpAddr::V4(Ipv4Addr::new(169, 254, 169, 254))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(100, 64, 0, 1))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(198, 18, 0, 1))));
        assert!(is_public_ip(IpAddr::V4(Ipv4Addr::new(93, 184, 216, 34))));
        assert!(!is_public_ip(IpAddr::V6(Ipv6Addr::LOCALHOST)));
    }

    #[test]
    fn cached_pages_must_still_match_both_approved_origins_without_dns() {
        let origin = "https://fixture.example.test";
        let policy = NetworkPolicy::strict(vec![origin.into(), "https://[::1]".into()]);
        let page = format!("{origin}/cached");
        policy
            .validate_cached_response(&page, "")
            .expect("direct hit");
        policy
            .validate_cached_response(&page, origin)
            .expect("same origin");
        for denied in [
            "https://removed.example.test/old",
            "https://user@fixture.example.test/",
            "https://[::1]/private",
            "http://fixture.example.test/",
        ] {
            assert!(policy.validate_cached_response(&page, denied).is_err());
            assert!(policy.validate_cached_response(denied, &page).is_err());
        }
    }

    #[test]
    fn rejects_unapproved_origin_and_http_in_strict_mode() {
        let policy = NetworkPolicy::strict(vec!["https://novels.example.org".into()]);
        assert!(
            policy
                .validate_request_url("http://novels.example.org/", false)
                .is_err()
        );
        assert!(
            policy
                .validate_request_url("https://other.example.org/", false)
                .is_err()
        );
        assert!(
            policy
                .validate_request_url("https://127.0.0.1/", false)
                .is_err()
        );
    }
}
