use super::{AUTH, Approved, INVALID, LIMIT, RawHttpResponse, Request, UNSUPPORTED, header};
use crate::http::{decode_text, is_event_stream, request::interval};
use serde::Serialize;
use std::collections::BTreeMap;
use url::Url;

#[derive(Serialize)]
pub(crate) struct Response {
    status: u16,
    final_url: String,
    headers: BTreeMap<String, String>,
    body: String,
    bytes: Vec<u8>,
}

impl Response {
    pub(super) fn echoes(&self, secret: &str) -> bool {
        self.body.contains(secret)
            || self.headers.values().any(|value| value.contains(secret))
            || self.final_url.contains(secret)
    }
}

fn range(req: &Request, response: &RawHttpResponse) -> Result<(), String> {
    if response.status != 206 {
        if req.range.is_some() && response.status == 200 {
            return Err(UNSUPPORTED.into());
        }
        return Ok(());
    }
    let (first, last) = req.range.ok_or(INVALID)?;
    let (span, total) = header(response, "content-range")?
        .and_then(|s| s.strip_prefix("bytes "))
        .and_then(|s| s.split_once('/'))
        .ok_or(INVALID)?;
    let (start, end) = interval(span).ok_or(INVALID)?;
    let total = total.parse::<u64>().map_err(|_| INVALID)?;
    if start != first || end > last || end >= total || end - start + 1 != response.body.len() as u64
    {
        return Err(INVALID.into());
    }
    Ok(())
}

// Host-managed login responses must not become a way for a guest to read
// secrets via an echo endpoint. Check incoming cookies as well as sent ones.
pub(super) fn sensitive(text: &str, approved: &Approved, cookies: &[&str]) -> bool {
    if text.is_empty() {
        return false;
    }
    let lower = text.to_ascii_lowercase();
    if [
        "\"access_token\"",
        "\"refresh_token\"",
        "\"id_token\"",
        "\"accesstoken\"",
        "\"refreshtoken\"",
        "\"token\"",
        "\"authorization\"",
        "\"session_token\"",
    ]
    .into_iter()
    .any(|key| {
        lower
            .split(key)
            .skip(1)
            .any(|s| s.trim_start().starts_with(':'))
    }) || ["access_token=", "refresh_token=", "authorization: bearer "]
        .into_iter()
        .any(|needle| lower.contains(needle))
    {
        return true;
    }
    let echoed = |pair: &str| {
        text.contains(pair)
            || pair.split_once('=').is_some_and(|(_, secret)| {
                !secret.is_empty()
                    && (text == secret
                        || if secret.len() >= 4 {
                            text.contains(secret)
                        } else {
                            text.contains(&format!("\"{secret}\""))
                        })
            })
    };
    approved
        .headers
        .iter()
        .any(|(name, value)| match name.as_str() {
            "authorization" => value
                .strip_prefix("Bearer ")
                .is_some_and(|s| text.contains(s)),
            "cookie" => value.split("; ").any(echoed),
            _ => false,
        })
        || cookies
            .iter()
            .any(|cookie| cookie.split(';').next().is_some_and(echoed))
}

pub(super) fn finish(
    req: &Request,
    approved: &Approved,
    mut url: Url,
    mut raw: RawHttpResponse,
    limit: usize,
) -> Result<Response, String> {
    range(req, &raw)?;
    let content_type = header(&raw, "content-type")?;
    if content_type.is_some_and(is_event_stream)
        || header(&raw, "content-encoding")?.is_some_and(|s| !s.eq_ignore_ascii_case("identity"))
    {
        return Err(UNSUPPORTED.into());
    }

    let cookies: Vec<&str> = raw
        .headers
        .iter()
        .filter(|(k, _)| k.eq_ignore_ascii_case("set-cookie"))
        .map(|(_, v)| v.as_str())
        .collect();
    if cookies.len() > 16
        || cookies
            .iter()
            .any(|v| v.is_empty() || v.len() > 4096 || v.contains(char::is_control))
    {
        return Err(LIMIT.into());
    }
    let mut headers = BTreeMap::new();
    for name in [
        "accept-ranges",
        "content-type",
        "content-length",
        "content-range",
        "etag",
        "last-modified",
        "retry-after",
    ] {
        if let Some(value) = header(&raw, name)? {
            if sensitive(value, approved, &cookies) {
                return Err(AUTH.into());
            }
            headers.insert(name.to_owned(), value.to_owned());
        }
    }
    let hidden = req.method == "HEAD"
        || raw.status == 204
        || (300..400).contains(&raw.status)
        || ((req.bearer || req.cookies) && raw.status >= 400);
    let (body, bytes) = if hidden {
        (String::new(), Vec::new())
    } else if req.bytes {
        if sensitive(&String::from_utf8_lossy(&raw.body), approved, &cookies) {
            return Err(AUTH.into());
        }
        (String::new(), std::mem::take(&mut raw.body))
    } else {
        let text = decode_text(&raw.body, content_type);
        if text.len() > limit {
            return Err(LIMIT.into());
        }
        if sensitive(&text, approved, &cookies) {
            return Err(AUTH.into());
        }
        (text, Vec::new())
    };
    if let Some(jar) = &approved.jar {
        let mut jar = jar.lock().map_err(|_| AUTH)?;
        for value in cookies {
            // A response cannot widen an origin-bound cookie to its parent.
            let scoped = value
                .split(';')
                .enumerate()
                .filter_map(|(i, part)| {
                    let domain = i != 0
                        && part
                            .split_once('=')
                            .is_some_and(|(k, _)| k.trim().eq_ignore_ascii_case("domain"));
                    (!domain).then_some(part)
                })
                .collect::<Vec<_>>()
                .join(";");
            jar.store_set_cookie(&scoped, &url);
        }
    }
    url.set_query(None);
    Ok(Response {
        status: raw.status,
        final_url: url.to_string(),
        headers,
        body,
        bytes,
    })
}
