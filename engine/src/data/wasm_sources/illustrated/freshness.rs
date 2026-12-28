//! Remaining temporary freshness for one image response, including redirects.
//! A positive result never authorizes a permanent download.
use time::{OffsetDateTime, format_description::well_known::Rfc2822};

pub(super) const MAX_TTL: usize = 7 * 24 * 60 * 60;

pub(super) fn lifetime(headers: &[(String, String)], allow_default: bool, now: u64) -> usize {
    remaining(headers, allow_default, now).unwrap_or(0)
}

fn remaining(headers: &[(String, String)], allow_default: bool, now: u64) -> Option<usize> {
    let mut budget = 64 * 1024_usize;
    let (mut date, mut expires, mut age) = (None, None, None);
    let (mut max_age, mut shared_age) = (None, None);
    for (key, raw) in headers {
        budget = budget.checked_sub(key.len())?.checked_sub(raw.len())?;
        if key.is_empty() || key.len() > 256 {
            return None;
        }
        let value = raw.trim_matches([' ', '\t']);
        match key.to_ascii_lowercase().as_str() {
            "date" if date.is_none() => date = Some(http_date(value)?),
            "expires" if expires.is_none() => expires = Some(http_date(value)?),
            "age" if age.is_none() => age = Some(seconds(value)?),
            "date" | "expires" | "age" => return None,
            "cookie"
            | "cookie2"
            | "set-cookie"
            | "set-cookie2"
            | "authorization"
            | "proxy-authorization"
            | "www-authenticate"
            | "proxy-authenticate"
            | "authentication-info"
            | "proxy-authentication-info"
            | "x-api-key"
            | "x-auth-token"
            | "x-access-token" => return None,
            "pragma" if !value.eq_ignore_ascii_case("public") => return None,
            "vary" => {
                // Only anonymous representation selectors, never * or credentials.
                for field in value.split(',') {
                    match field
                        .trim_matches([' ', '\t'])
                        .to_ascii_lowercase()
                        .as_str()
                    {
                        "accept" | "accept-encoding" | "accept-language" | "origin"
                        | "user-agent" => {}
                        _ => return None,
                    }
                }
            }
            "cache-control" => {
                for part in value.split(',') {
                    let part = part.trim_matches([' ', '\t']);
                    let (name, arg) = part
                        .split_once('=')
                        .map_or((part, None), |(name, arg)| (name, Some(arg)));
                    match (name.to_ascii_lowercase().as_str(), arg) {
                        ("max-age", Some(v)) if max_age.is_none() => max_age = Some(delta(v)?),
                        ("s-maxage", Some(v)) if shared_age.is_none() => {
                            shared_age = Some(delta(v)?)
                        }
                        ("stale-if-error" | "stale-while-revalidate", Some(v)) => {
                            delta(v)?;
                        }
                        (
                            "public" | "immutable" | "must-revalidate" | "proxy-revalidate"
                            | "no-transform",
                            None,
                        ) => {}
                        // Includes private, no-store, no-cache, duplicates and
                        // malformed or unrecognized extensions. Never guess.
                        _ => return None,
                    }
                }
            }
            _ => {}
        }
    }
    // Shared-cache or stale allowances alone cannot authorize a local copy.
    if !allow_default && max_age.is_none() && expires.is_none() {
        return None;
    }
    let issued = date.unwrap_or(now);
    let age = age.unwrap_or(0).max(now.saturating_sub(issued));
    // Age consumes the origin's budget. Our own seven days begin when
    // this device receives the image, even on a warm CDN cache hit.
    let ttl = max_age
        .unwrap_or(u64::MAX)
        .min(shared_age.unwrap_or(u64::MAX))
        .min(expires.map_or(u64::MAX, |end| end.saturating_sub(issued)));
    Some(ttl.saturating_sub(age).min(MAX_TTL as u64) as usize)
}

fn seconds(value: &str) -> Option<u64> {
    if value.len() > 20 || !value.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    value.parse().ok()
}

fn delta(value: &str) -> Option<u64> {
    match value.strip_prefix('"') {
        Some(quoted) => seconds(quoted.strip_suffix('"')?),
        None => seconds(value),
    }
}

fn http_date(value: &str) -> Option<u64> {
    // Accept only the unambiguous GMT wire form, not arbitrary mail dates.
    if value.len() != 29 || value.get(3..5) != Some(", ") || !value.ends_with(" GMT") {
        return None;
    }
    let parsed = OffsetDateTime::parse(value, &Rfc2822).ok()?;
    let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
    if !value.starts_with(days[parsed.weekday().number_days_from_monday() as usize]) {
        return None;
    }
    u64::try_from(parsed.unix_timestamp()).ok()
}
