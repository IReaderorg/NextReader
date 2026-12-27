use serde::{Deserialize, Serialize};
use std::time::{SystemTime, UNIX_EPOCH};
use url::Url;

/// Per-source isolated cookie entry. Cookies never cross source boundaries.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StoredCookie {
    pub name: String,
    pub value: String,
    pub domain: String,
    pub path: String,
    pub secure: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expires_at_unix: Option<i64>,
}

impl StoredCookie {
    pub fn is_expired(&self, now_unix: i64) -> bool {
        self.expires_at_unix.is_some_and(|exp| exp <= now_unix)
    }
}

#[derive(Debug, Default, Clone, Serialize, Deserialize)]
pub struct CookieJar {
    cookies: Vec<StoredCookie>,
}

const MAX_COOKIES_PER_SOURCE: usize = 128;
pub(crate) const COOKIES_LIMIT: u64 = 1024 * 1024;

impl CookieJar {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn is_empty(&self) -> bool {
        self.cookies.is_empty()
    }

    /// Opaque state comparison shared by the catalog guard and page cache.
    pub(crate) fn identity(&self) -> Result<String, String> {
        let bytes = serde_json::to_vec(self).map_err(|_| "catalog.storage")?;
        if bytes.len() as u64 > COOKIES_LIMIT {
            return Err("catalog.limit".into());
        }
        Ok(crate::runtime::sha256_hex(&bytes))
    }

    pub fn clear(&mut self) {
        self.cookies.clear();
    }

    pub fn prune_expired(&mut self) {
        let now = now_unix_i64();
        self.cookies.retain(|c| !c.is_expired(now));
    }

    pub fn insert(&mut self, cookie: StoredCookie) {
        if cookie.name.is_empty() || cookie.domain.is_empty() {
            return;
        }
        if cookie.is_expired(now_unix_i64()) {
            self.cookies.retain(|c| {
                !(c.name == cookie.name
                    && c.domain.eq_ignore_ascii_case(&cookie.domain)
                    && c.path == cookie.path)
            });
            return;
        }
        if let Some(existing) = self.cookies.iter_mut().find(|c| {
            c.name == cookie.name
                && c.domain.eq_ignore_ascii_case(&cookie.domain)
                && c.path == cookie.path
        }) {
            existing.value = cookie.value;
            existing.secure = cookie.secure;
            existing.expires_at_unix = cookie.expires_at_unix;
            return;
        }
        if self.cookies.len() >= MAX_COOKIES_PER_SOURCE {
            self.cookies.remove(0);
        }
        self.cookies.push(cookie);
    }

    pub fn store_set_cookie(&mut self, header: &str, request_url: &Url) {
        let Some(host) = request_url.host_str() else {
            return;
        };
        let mut parts = header.split(';');
        let Some(pair) = parts.next() else {
            return;
        };
        let Some((raw_name, raw_value)) = pair.split_once('=') else {
            return;
        };
        let name = raw_name.trim();
        let value = raw_value.trim();
        if name.is_empty() {
            return;
        }

        let mut domain = host.to_ascii_lowercase();
        let mut path = "/".to_string();
        let mut secure = false;
        let mut remove = false;
        let mut expires = None;
        let mut expires_at_unix: Option<i64> = None;

        for attr in parts {
            let trimmed = attr.trim();
            if trimmed.eq_ignore_ascii_case("secure") {
                secure = true;
                continue;
            }
            if let Some((k, v)) = trimmed.split_once('=') {
                let key = k.trim();
                let val = v.trim();
                if key.eq_ignore_ascii_case("domain") {
                    let candidate = val.trim_start_matches('.').to_ascii_lowercase();
                    // Only accept domain attributes that match or are a parent of the request host.
                    if host_matches_domain(&host.to_ascii_lowercase(), &candidate) {
                        domain = candidate;
                    }
                } else if key.eq_ignore_ascii_case("path") && val.starts_with('/') {
                    path = val.to_string();
                } else if key.eq_ignore_ascii_case("expires") {
                    expires = time::OffsetDateTime::parse(
                        val,
                        &time::format_description::well_known::Rfc2822,
                    )
                    .ok()
                    .map(|date| date.unix_timestamp());
                } else if key.eq_ignore_ascii_case("max-age")
                    && let Ok(secs) = val.parse::<i64>()
                {
                    if secs <= 0 {
                        remove = true;
                    } else {
                        expires_at_unix = Some(now_unix_i64().saturating_add(secs));
                    }
                }
            }
        }

        // Max-Age has precedence over Expires, regardless of attribute order.
        let expires_at_unix = expires_at_unix.or(expires);
        if remove {
            self.cookies.retain(|c| {
                !(c.name == name && c.domain.eq_ignore_ascii_case(&domain) && c.path == path)
            });
            return;
        }

        self.insert(StoredCookie {
            name: name.to_string(),
            value: value.to_string(),
            domain,
            path,
            secure,
            expires_at_unix,
        });
    }

    pub fn cookie_header(&self, url: &Url) -> Option<String> {
        let host = url.host_str()?.to_ascii_lowercase();
        let req_path = url.path();
        let is_https = url.scheme() == "https";
        let now = now_unix_i64();
        let mut pairs = Vec::new();
        for cookie in &self.cookies {
            if cookie.is_expired(now) {
                continue;
            }
            if cookie.secure && !is_https {
                continue;
            }
            if !host_matches_domain(&host, &cookie.domain) {
                continue;
            }
            if !req_path.strip_prefix(&cookie.path).is_some_and(|rest| {
                rest.is_empty() || cookie.path.ends_with('/') || rest.starts_with('/')
            }) {
                continue;
            }
            pairs.push(format!("{}={}", cookie.name, cookie.value));
        }
        if pairs.is_empty() {
            None
        } else {
            Some(pairs.join("; "))
        }
    }
}

fn now_unix_i64() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

fn host_matches_domain(host: &str, domain: &str) -> bool {
    if host == domain {
        return true;
    }
    host.ends_with(domain)
        && host.len() > domain.len()
        && host.as_bytes()[host.len() - domain.len() - 1] == b'.'
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn expires_is_honored_and_max_age_wins_in_both_orders() {
        let page = Url::parse("https://fiction.test/read").expect("page");
        let expired = "Expires=Wed, 09 Jun 2021 10:18:14 GMT";
        let mut jar = CookieJar::new();
        for attrs in [
            format!("Max-Age=60; {expired}"),
            format!("{expired}; Max-Age=60"),
        ] {
            jar.store_set_cookie(&format!("key=example; Path=/read; {attrs}"), &page);
            assert!(
                jar.cookie_header(&page.join("/read/2").expect("child"))
                    .is_some()
            );
            assert!(
                jar.cookie_header(&page.join("/reader").expect("sibling"))
                    .is_none()
            );
            jar.store_set_cookie(&format!("key=; Path=/read; {expired}"), &page);
            assert!(jar.cookie_header(&page).is_none());
        }
    }

    #[test]
    fn stores_and_matches_cookies_by_domain_and_path() {
        let mut jar = CookieJar::new();
        let url = Url::parse("https://novels.example.org/auth/login").expect("url");
        jar.store_set_cookie("session=abc123; Path=/; HttpOnly; Secure", &url);
        jar.store_set_cookie("cf_clearance=xyz; Domain=.example.org; Path=/", &url);

        let target = Url::parse("https://novels.example.org/chapter/1").expect("url");
        let header = jar.cookie_header(&target).expect("cookies");
        assert!(header.contains("session=abc123"));
        assert!(header.contains("cf_clearance=xyz"));

        let other = Url::parse("https://unrelated.net/chapter/1").expect("url");
        assert!(jar.cookie_header(&other).is_none());
    }
}
