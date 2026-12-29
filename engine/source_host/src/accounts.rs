//! Public device authorization metadata only. A matching declaration does
//! not grant an origin or let a guest see any part of an account session.
use crate::{
    content::{rows, share_path, strings},
    policy::{NetworkPolicy, validate_public_https_url},
    repository::approve_manifest_origins,
};
use serde::{Deserialize, Serialize};

pub const ID: &str = "source.accounts";
pub const VERSION: u32 = 1;
pub const MAX_REPLY_BYTES: usize = 32 * 1024;
const INVALID: &str = "source.invalid_response";
const DENIED: &str = "source.permission";

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DeviceAccount {
    pub origin: String,
    pub client_id: String,
    pub device_endpoint: String,
    pub token_endpoint: String,
    #[serde(default, deserialize_with = "strings")]
    pub scopes: Vec<String>,
}

pub(crate) fn command() -> impl Serialize {
    #[derive(Serialize)]
    struct Command {
        op: &'static str,
        version: u32,
    }
    Command {
        op: "accounts",
        version: VERSION,
    }
}

#[derive(Deserialize)]
struct Accounts(#[serde(deserialize_with = "rows::<_, _, 8>")] Vec<DeviceAccount>);

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    kind: String,
    version: Option<u32>,
    accounts: Option<Accounts>,
    message: Option<String>,
}

fn symbol(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~')
}

fn endpoint(raw: &str, origin: &str) -> Result<url::Url, String> {
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    if raw.len() > 1024
        || raw.contains('\\')
        || raw.split_once("://").is_none_or(|(_, suffix)| {
            suffix
                .split('/')
                .next()
                .is_none_or(|authority| authority.contains('@'))
        })
        || url.host_str().is_none_or(|host| host.ends_with('.'))
        || url.as_str() != raw
        || url.query().is_some()
        || url.path().contains("//")
        || !share_path(url.path())
        || NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED)? != origin
    {
        return Err(DENIED.into());
    }
    Ok(url)
}

impl DeviceAccount {
    /// Only the reviewed endpoints may receive host authorization requests.
    /// The interactive verification page is a separate, non-credential route.
    pub fn checked_endpoint(&self, raw: &str) -> Result<url::Url, String> {
        if self.device_endpoint == self.token_endpoint
            || (raw != self.device_endpoint && raw != self.token_endpoint)
        {
            return Err(DENIED.into());
        }
        endpoint(raw, &self.origin)
    }

    pub fn verification_uri(&self, raw: &str) -> Result<url::Url, String> {
        let uri = endpoint(raw, &self.origin)?;
        let path = uri.path().trim_end_matches('/');
        for endpoint in [&self.device_endpoint, &self.token_endpoint] {
            if self
                .checked_endpoint(endpoint)?
                .path()
                .trim_end_matches('/')
                == path
            {
                return Err(DENIED.into());
            }
        }
        Ok(uri)
    }
}

pub(crate) fn checked_response(
    bytes: &[u8],
    bases: &[String],
) -> Result<Vec<DeviceAccount>, String> {
    if bytes.len() > MAX_REPLY_BYTES {
        return Err("source.limit".into());
    }
    #[derive(Deserialize)]
    struct Object(#[serde(deserialize_with = "crate::media::object")] Reply);
    let Object(reply) = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    if reply.kind == "error" && reply.accounts.is_none() {
        return Err(crate::runtime::guest_code(reply.message.as_deref().ok_or(INVALID)?).into());
    }
    if reply.kind != "accounts" || reply.version != Some(VERSION) || reply.message.is_some() {
        return Err(INVALID.into());
    }
    let Accounts(accounts) = reply.accounts.ok_or(INVALID)?;
    if accounts.is_empty() {
        return Err(INVALID.into());
    }
    let origins = accounts
        .iter()
        .map(|account| account.origin.clone())
        .collect::<Vec<_>>();
    // Compare canonical origins only, including the port. The installer helper
    // also rejects duplicates. No origin is added to a live network policy.
    approve_manifest_origins(bases, &origins)?;
    for account in &accounts {
        if !(1..=128).contains(&account.client_id.len())
            || !account.client_id.bytes().all(symbol)
            || account.scopes.len() > 16
            || account.scopes.iter().enumerate().any(|(index, scope)| {
                !(1..=64).contains(&scope.len())
                    || account.scopes[..index].contains(scope)
                    || !scope.bytes().all(|byte| symbol(byte) || byte == b':')
            })
        {
            return Err(INVALID.into());
        }
        account.checked_endpoint(&account.device_endpoint)?;
        account.checked_endpoint(&account.token_endpoint)?;
    }
    Ok(accounts)
}

#[cfg(test)]
mod authorization_cases {
    use super::*;

    #[test]
    fn manual_verification_is_distinct_from_authorization_posts() {
        let mut account = DeviceAccount {
            origin: "https://publisher.test".into(),
            client_id: "reader".into(),
            device_endpoint: "https://publisher.test/device".into(),
            token_endpoint: "https://publisher.test/token".into(),
            scopes: vec![],
        };
        assert!(
            account
                .verification_uri("https://publisher.test/start")
                .is_ok()
        );
        assert!(
            account
                .checked_endpoint("https://publisher.test/start")
                .is_err()
        );
        for uri in [
            "https://publisher.test/token/",
            "https://publisher.test/device",
            "https://publisher.test/start?code=synthetic",
            "https://other.test/start",
            "https://publisher.test:444/start",
        ] {
            assert!(account.verification_uri(uri).is_err());
        }
        account.device_endpoint.clone_from(&account.token_endpoint);
        assert!(account.checked_endpoint(&account.token_endpoint).is_err());
    }
}
