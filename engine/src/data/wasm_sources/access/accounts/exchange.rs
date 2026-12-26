//! Same-origin OAuth device grant for public clients. No guest headers,
//! redirects, ambient cookies, browser state, logs or background polling.
use super::{AUTH, BUSY, CANCELLED, DENIED, DeviceAccount, EXPIRED, INVALID, LIFETIME};
use nextreader_source_host::{
    http::{ControlledRequest, HttpTransport},
    policy::validate_public_https_url,
};
use serde::Deserialize;
use std::{
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};
use url::form_urlencoded;
use zeroize::Zeroizing;

const NETWORK: &str = "source.network";

pub(super) struct Prompt {
    pub device: Zeroizing<String>,
    pub code: String,
    pub website: String,
    pub interval: Duration,
    pub lifetime: Duration,
}

pub(super) struct Tokens {
    pub access: Zeroizing<String>,
    pub refresh: Option<Zeroizing<String>>,
    pub deadline: Instant,
}

pub(super) enum Outcome {
    Access(Tokens),
    Pending(bool),
}

#[derive(Deserialize)]
struct DeviceResponse {
    device_code: String,
    user_code: String,
    verification_uri: String,
    expires_in: u32,
    interval: Option<u32>,
}

#[derive(Deserialize)]
struct TokenResponse {
    access_token: String,
    token_type: String,
    expires_in: Option<u32>,
    refresh_token: Option<String>,
    scope: Option<String>,
}

#[derive(Deserialize)]
struct Rejection<'a> {
    error: &'a str,
}

fn opaque(value: &str) -> bool {
    (1..=4096).contains(&value.len()) && value.bytes().all(|c| c.is_ascii_graphic())
}

fn post(
    client: &DeviceAccount,
    endpoint: &str,
    values: &[(&str, &str)],
    cancelled: &AtomicBool,
) -> Result<(u16, Zeroizing<Vec<u8>>), String> {
    if cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    let url = validate_public_https_url(endpoint).map_err(|_| DENIED)?;
    if url.origin().ascii_serialization() != client.origin
        || url.query().is_some()
        || url.fragment().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
    {
        return Err(DENIED.into());
    }
    let mut form = form_urlencoded::Serializer::new(String::new());
    form.append_pair("client_id", &client.client_id);
    for &(name, value) in values {
        form.append_pair(name, value);
    }
    let body = Zeroizing::new(form.finish());
    let headers = [
        (
            "User-Agent".into(),
            concat!("NextReader/", env!("CARGO_PKG_VERSION")).into(),
        ),
        (
            "Content-Type".into(),
            "application/x-www-form-urlencoded".into(),
        ),
        ("Accept".into(), "application/json".into()),
        ("Cache-Control".into(), "no-store".into()),
    ];
    let raw = super::super::super::transport()
        .send_controlled(&ControlledRequest {
            url: &url,
            method: "POST",
            headers: &headers,
            body: Some(body.as_bytes()),
            timeout: Duration::from_secs(12),
            max_bytes: 32 * 1024,
            cancelled,
        })
        .map_err(|_| NETWORK)?;
    let bytes = Zeroizing::new(raw.body);
    if cancelled.load(Ordering::Acquire) {
        return Err(CANCELLED.into());
    }
    match raw.status {
        429 => return Err(BUSY.into()),
        401 | 403 => return Err(AUTH.into()),
        300..=399 => return Err(DENIED.into()),
        200 | 400 => {}
        _ => return Err(NETWORK.into()),
    }
    let mut types = raw
        .headers
        .iter()
        .filter(|(k, _)| k.eq_ignore_ascii_case("content-type"));
    let mime = types
        .next()
        .and_then(|(_, v)| v.split(';').next())
        .ok_or(INVALID)?;
    if !mime.trim().eq_ignore_ascii_case("application/json") || types.next().is_some() {
        return Err(INVALID.into());
    }
    Ok((raw.status, bytes))
}

pub(super) fn begin(client: &DeviceAccount, cancelled: &AtomicBool) -> Result<Prompt, String> {
    let scopes = client.scopes.join(" ");
    let params = [("scope", scopes.as_str())];
    let (status, body) = post(
        client,
        &client.device_endpoint,
        if scopes.is_empty() { &[] } else { &params },
        cancelled,
    )?;
    if status != 200 {
        return Err(AUTH.into());
    }
    let data: DeviceResponse = serde_json::from_slice(&body).map_err(|_| INVALID)?;
    let device = Zeroizing::new(data.device_code);
    if !opaque(&device)
        || !(4..=36).contains(&data.user_code.len())
        || !data
            .user_code
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
        || data.verification_uri.len() > 1024
    {
        return Err(INVALID.into());
    }
    let url = validate_public_https_url(&data.verification_uri).map_err(|_| DENIED)?;
    if url.origin().ascii_serialization() != client.origin
        || url.query().is_some()
        || url.fragment().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.as_str() != data.verification_uri
    {
        return Err(DENIED.into());
    }
    let interval = data.interval.unwrap_or(5).max(5);
    let lifetime = data.expires_in.min(900);
    if lifetime <= interval {
        return Err(EXPIRED.into());
    }
    Ok(Prompt {
        device,
        code: data.user_code,
        website: data.verification_uri,
        interval: Duration::from_secs(interval.into()),
        lifetime: Duration::from_secs(lifetime.into()),
    })
}

pub(super) fn exchange(
    client: &DeviceAccount,
    credential: &str,
    refresh: bool,
    cancelled: &AtomicBool,
) -> Result<Outcome, String> {
    let values = if refresh {
        [
            ("grant_type", "refresh_token"),
            ("refresh_token", credential),
        ]
    } else {
        [
            ("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
            ("device_code", credential),
        ]
    };
    let (status, body) = post(client, &client.token_endpoint, &values, cancelled)?;
    if status == 400 {
        let reply: Rejection<'_> = serde_json::from_slice(&body).map_err(|_| INVALID)?;
        return match reply.error {
            "authorization_pending" if !refresh => Ok(Outcome::Pending(false)),
            "slow_down" if !refresh => Ok(Outcome::Pending(true)),
            "expired_token" | "invalid_grant" => Err(EXPIRED.into()),
            "access_denied" => Err(DENIED.into()),
            _ => Err(AUTH.into()),
        };
    }
    let reply: TokenResponse = serde_json::from_slice(&body).map_err(|_| INVALID)?;
    let access = Zeroizing::new(reply.access_token);
    let renewal = reply.refresh_token.map(Zeroizing::new);
    if !reply.token_type.eq_ignore_ascii_case("bearer")
        || access.is_empty()
        || !super::super::valid_bearer(&access)
        || renewal.as_deref().is_some_and(|s| !opaque(s))
        || reply.scope.is_some_and(|s| {
            s.len() > 1040
                || s.split_ascii_whitespace()
                    .any(|v| !client.scopes.iter().any(|scope| scope == v))
        })
    {
        return Err(DENIED.into());
    }
    let seconds = reply
        .expires_in
        .map(u64::from)
        .unwrap_or(300)
        .min(LIFETIME.as_secs());
    if seconds == 0 {
        return Err(EXPIRED.into());
    }
    Ok(Outcome::Access(Tokens {
        access,
        refresh: renewal,
        deadline: Instant::now() + Duration::from_secs(seconds),
    }))
}
