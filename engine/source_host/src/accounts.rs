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

fn endpoint(raw: &str, origin: &str) -> Result<(), String> {
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    if raw.len() > 1024
        || url.as_str() != raw
        || url.query().is_some()
        || url.path().contains("//")
        || !share_path(url.path())
        || NetworkPolicy::canonical_origin(&url).map_err(|_| DENIED)? != origin
    {
        return Err(DENIED.into());
    }
    Ok(())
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
        endpoint(&account.device_endpoint, &account.origin)?;
        endpoint(&account.token_endpoint, &account.origin)?;
    }
    Ok(accounts)
}
