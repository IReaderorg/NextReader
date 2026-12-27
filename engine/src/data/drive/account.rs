//! The vault authenticates the session, SQLite describes it. Commit both via
//! a conditional credential write. Never hold a database lock during HTTP.
use super::{
    AUTHORIZATION, DENIED, EXPIRED, INVALID, RESPONSE, STALE, STORAGE, authorization, digest,
    service_error, transfer, visible_ascii,
};
use crate::data::{cloud_sync, credentials, service_http};
use crate::domain::{
    cloud_sync::{CloudDrive, CloudSyncState},
    drive::DriveAuthorization,
};
use rusqlite::TransactionBehavior;
use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use zeroize::{Zeroize, Zeroizing};

const KEY: &str = credentials::KEYS[0];
const UNAVAILABLE: &str = "drive.unavailable";
const TOKEN_URL: &str = "https://oauth2.googleapis.com/token";
// Protect process-local browser callbacks alongside revisioned writes.
// Other processes still have to satisfy the SQLite and vault checks.
static CHANGES: Mutex<()> = Mutex::new(());

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct Tokens {
    // Local to this authorization. It is never supplied by Google or sent to it.
    #[serde(default)]
    grant: String,
    #[serde(default, alias = "access_token")]
    access_token: String,
    #[serde(default, alias = "refresh_token")]
    refresh_token: String,
}

impl Drop for Tokens {
    fn drop(&mut self) {
        self.access_token.zeroize();
        self.refresh_token.zeroize();
    }
}

impl Tokens {
    fn valid(&self) -> bool {
        visible_ascii(&self.access_token, 8192)
            && (self.refresh_token.is_empty() || visible_ascii(&self.refresh_token, 8192))
    }
}

fn credential(db: &str) -> Result<Option<Zeroizing<String>>, String> {
    credentials::read(db, KEY)
        .map(|value| value.map(Zeroizing::new))
        .map_err(|_| UNAVAILABLE.into())
}

fn decode(raw: Option<&str>) -> Result<Tokens, String> {
    let tokens: Tokens =
        serde_json::from_str(raw.ok_or(AUTHORIZATION)?).map_err(|_| AUTHORIZATION)?;
    let refresh_only = tokens.access_token.is_empty() && visible_ascii(&tokens.refresh_token, 8192);
    if !tokens.valid() && !refresh_only {
        return Err(AUTHORIZATION.into());
    }
    Ok(tokens)
}

pub(crate) fn credential_flags(raw: Option<&str>) -> (bool, bool) {
    match decode(raw) {
        Ok(tokens) => (
            !tokens.access_token.is_empty(),
            !tokens.refresh_token.is_empty(),
        ),
        Err(_) => (false, false),
    }
}

pub(super) struct Session {
    pub bearer: Zeroizing<String>,
    pub fingerprint: String,
}

impl Session {
    pub(super) fn manifest_binding(&self, db: &str) -> Result<[u8; 32], String> {
        use sha2::{Digest, Sha256};
        let raw = credential(db)?.ok_or(AUTHORIZATION)?;
        if digest(&raw) != self.fingerprint {
            return Err(STALE.into());
        }
        let tokens = decode(Some(&raw))?;
        // A pre-upgrade grant receives its existing fingerprint on the next refresh.
        let grant = if tokens.grant.is_empty() {
            &self.fingerprint
        } else {
            &tokens.grant
        };
        Ok(Sha256::new()
            .chain_update(b"nextreader/drive/manifest/v1\0")
            .chain_update(grant.as_bytes())
            .finalize()
            .into())
    }

    pub fn load(db: &str) -> Result<Self, String> {
        Self::from_credential(credential(db)?)
    }

    pub(super) fn load_checked(db: &str, revision: i64) -> Result<Self, String> {
        let _guard = CHANGES.lock().map_err(|_| STORAGE)?;
        // CHANGES is process-local. Read the approval revision and credential
        // from one SQLite snapshot so another process cannot swap the account.
        let raw = cloud_sync::transaction(db, TransactionBehavior::Deferred, |conn| {
            cloud_sync::expect_revision(conn, revision)?;
            credentials::read_in(conn, KEY).map(|value| value.map(Zeroizing::new))
        })
        .map_err(|error| if error == STALE { STALE } else { UNAVAILABLE })?;
        Self::from_credential(raw)
    }

    fn from_credential(raw: Option<Zeroizing<String>>) -> Result<Self, String> {
        let raw = raw.ok_or(AUTHORIZATION)?;
        let tokens = decode(Some(&raw))?;
        if tokens.access_token.is_empty() {
            return Err(AUTHORIZATION.into());
        }
        Ok(Self {
            bearer: Zeroizing::new(format!("Bearer {}", tokens.access_token)),
            fingerprint: digest(&raw),
        })
    }

    pub fn verify(db: &str, fingerprint: &str) -> Result<(), String> {
        if credential(db)?.is_some_and(|current| digest(&current) == fingerprint) {
            Ok(())
        } else {
            Err(STALE.into())
        }
    }
}

fn snapshot(db: &str, revision: i64) -> Result<(CloudDrive, Option<String>), String> {
    cloud_sync::transaction(db, TransactionBehavior::Deferred, |conn| {
        cloud_sync::expect_revision(conn, revision)?;
        let metadata = cloud_sync::drive_in(conn)?;
        let pending = cloud_sync::pending_drive_in(conn)?.map(|(key, _)| key);
        Ok((metadata, pending))
    })
}

fn metadata_update(
    db: &str,
    revision: i64,
    drive: &CloudDrive,
    pending: Option<(&str, i64)>,
) -> Result<CloudSyncState, String> {
    cloud_sync::transaction(db, TransactionBehavior::Immediate, |conn| {
        cloud_sync::expect_revision(conn, revision)?;
        cloud_sync::update_drive_in(conn, drive)?;
        cloud_sync::set_pending_drive_in(conn, pending)?;
        cloud_sync::state_in(conn)
    })
}

fn commit(
    db: &str,
    revision: i64,
    expected: Option<Zeroizing<String>>,
    tokens: Option<&Tokens>,
) -> Result<CloudSyncState, String> {
    let _guard = CHANGES.lock().map_err(|_| STORAGE)?;
    let mut result = None;
    let next = tokens
        .map(serde_json::to_string)
        .transpose()
        .map_err(|_| STORAGE)?;
    let replaced = credentials::replace_with(
        db,
        KEY,
        expected.as_ref().map(|value| value.to_string()),
        next,
        |conn| {
            cloud_sync::expect_revision(conn, revision)?;
            let mut drive = cloud_sync::drive_in(conn)?;
            drive.connected = tokens.is_some();
            drive.has_access_token = tokens.is_some();
            drive.has_refresh_token = tokens.is_some_and(|t| !t.refresh_token.is_empty());
            cloud_sync::update_drive_in(conn, &drive)?;
            result = Some(cloud_sync::state_in(conn)?);
            Ok(())
        },
    )
    .map_err(|error| match error.as_str() {
        "cloud.stale" | "cloud.storage" | "cloud.invalid" => error,
        _ => UNAVAILABLE.into(),
    })?;
    if !replaced {
        return Err(STALE.into());
    }
    authorization::forget(db, None);
    transfer::revoke(db);
    result.ok_or_else(|| STORAGE.into())
}

pub fn configure(
    db: &str,
    client_id: &str,
    account_label: &str,
    revision: i64,
) -> Result<CloudSyncState, String> {
    let client_id = client_id.trim();
    if !client_id.is_empty() && !visible_ascii(client_id, 1024) {
        return Err(INVALID.into());
    }
    let _guard = CHANGES.lock().map_err(|_| STORAGE)?;
    let (mut drive, _) = snapshot(db, revision)?;
    if !drive.client_id.is_empty() && client_id != drive.client_id && drive.connected {
        return Err("drive.disconnect".into());
    }
    drive.client_id = client_id.to_owned();
    drive.account_label = account_label.trim().to_owned();
    let state = metadata_update(db, revision, &drive, None)?;
    authorization::forget(db, None);
    Ok(state)
}

pub fn begin(db: &str, revision: i64, reply: &str) -> Result<DriveAuthorization, String> {
    let _guard = CHANGES.lock().map_err(|_| STORAGE)?;
    let (drive, _) = snapshot(db, revision)?;
    if !visible_ascii(&drive.client_id, 1024) {
        return Err(INVALID.into());
    }
    // Check platform storage before opening a browser.
    credential(db)?;
    let start = authorization::start(db, &drive.client_id, reply)?;
    let result = metadata_update(db, revision, &drive, Some((&start.digest, start.issued_at)));
    match result {
        Ok(state) => {
            authorization::forget(db, Some(&start.digest));
            Ok(DriveAuthorization {
                state,
                url: start.url,
            })
        }
        Err(error) => {
            authorization::cancel_attempt(db, &start.digest);
            Err(error)
        }
    }
}

pub fn cancel_authorization(db: &str, revision: i64) -> Result<CloudSyncState, String> {
    let _guard = CHANGES.lock().map_err(|_| STORAGE)?;
    let (drive, _) = snapshot(db, revision)?;
    let result = metadata_update(db, revision, &drive, None)?;
    authorization::forget(db, None);
    Ok(result)
}

fn token_request(
    client_id: &str,
    client_secret: Option<&str>,
    params: &[(&str, &str)],
) -> Result<Tokens, String> {
    let mut form = url::form_urlencoded::Serializer::new(String::new());
    form.append_pair("client_id", client_id);
    if let Some(secret) = client_secret.map(str::trim).filter(|v| !v.is_empty()) {
        form.append_pair("client_secret", secret);
    }
    form.extend_pairs(params.iter().copied());
    let (status, bytes) = service_http::send_bytes(
        "POST",
        TOKEN_URL,
        &[("Content-Type", "application/x-www-form-urlencoded")],
        Some(form.finish().into_bytes()),
        64 * 1024,
    )
    .map_err(service_error)?;
    let bytes = Zeroizing::new(bytes);
    if status != 200 {
        #[derive(Deserialize)]
        struct Failure {
            error: String,
        }
        if status == 400
            && serde_json::from_slice::<Failure>(&bytes)
                .is_ok_and(|failure| failure.error == "invalid_grant")
        {
            return Err(EXPIRED.into());
        }
        return Err(if matches!(status, 400 | 401 | 403) {
            AUTHORIZATION
        } else {
            RESPONSE
        }
        .into());
    }
    let mut tokens: Tokens = serde_json::from_slice(&bytes).map_err(|_| RESPONSE)?;
    tokens.grant = super::random_id()?;
    if !tokens.valid() {
        return Err(RESPONSE.into());
    }
    Ok(tokens)
}

fn validate_secret(secret: Option<&str>) -> Result<(), String> {
    if secret
        .map(str::trim)
        .is_some_and(|s| !s.is_empty() && !visible_ascii(s, 4096))
    {
        return Err(INVALID.into());
    }
    Ok(())
}

pub fn exchange(
    db: &str,
    callback: &str,
    client_secret: Option<&str>,
    revision: i64,
) -> Result<CloudSyncState, String> {
    validate_secret(client_secret)?;
    let (expected, state, proof) = {
        let _guard = CHANGES.lock().map_err(|_| STORAGE)?;
        let (drive, pending) = snapshot(db, revision)?;
        if !drive.pending {
            return Err(EXPIRED.into());
        }
        let expected = credential(db)?;
        let proof = authorization::take(db, pending.as_deref().ok_or(EXPIRED)?, callback.trim())?;
        // Consume the state before sending a code. A timeout cannot replay it.
        let next = metadata_update(db, revision, &drive, None)?;
        (expected, next, proof.ok_or(DENIED)?)
    };
    let tokens = token_request(
        &state.drive.client_id,
        client_secret,
        &[
            ("grant_type", "authorization_code"),
            ("code", &proof.code),
            ("redirect_uri", &proof.redirect),
            ("code_verifier", &proof.verifier),
        ],
    )?;
    commit(db, state.revision, expected, Some(&tokens))
}

pub fn save_token(
    db: &str,
    access_token: &str,
    refresh_token: Option<&str>,
    revision: i64,
) -> Result<CloudSyncState, String> {
    let tokens = Tokens {
        grant: super::random_id()?,
        access_token: access_token.trim().to_owned(),
        refresh_token: refresh_token.unwrap_or_default().trim().to_owned(),
    };
    if !tokens.valid() {
        return Err(INVALID.into());
    }
    // A manually supplied token may belong to another account.
    commit(db, revision, credential(db)?, Some(&tokens))
}

pub fn refresh(
    db: &str,
    client_secret: Option<&str>,
    revision: i64,
) -> Result<CloudSyncState, String> {
    validate_secret(client_secret)?;
    let expected = credential(db)?;
    let (drive, _) = snapshot(db, revision)?;
    let current = decode(expected.as_ref().map(|s| s.as_str()))?;
    if drive.client_id.is_empty() || current.refresh_token.is_empty() {
        return Err(AUTHORIZATION.into());
    }
    match token_request(
        &drive.client_id,
        client_secret,
        &[
            ("grant_type", "refresh_token"),
            ("refresh_token", &current.refresh_token),
        ],
    ) {
        Ok(mut refreshed) => {
            refreshed.grant = if current.grant.is_empty() {
                digest(expected.as_ref().ok_or(AUTHORIZATION)?.as_str())
            } else {
                current.grant.clone()
            };
            if refreshed.refresh_token.is_empty() {
                refreshed.refresh_token.clone_from(&current.refresh_token);
            }
            commit(db, revision, expected, Some(&refreshed))
        }
        Err(error) if error == EXPIRED => {
            // A delayed invalid_grant must not erase a newer login.
            commit(db, revision, expected, None)?;
            Err(error)
        }
        Err(error) => Err(error),
    }
}

pub fn disconnect(db: &str, revision: i64) -> Result<CloudSyncState, String> {
    commit(db, revision, credential(db)?, None)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn legacy_flags_reflect_valid_vault_contents_without_exposing_credentials() {
        assert_eq!(credential_flags(None), (false, false));
        for bad in [
            "invalid",
            r#"{"accessToken":"bad\r\nheader"}"#,
            r#"{"accessToken":true}"#,
            r#"{"refreshToken":"has spaces"}"#,
        ] {
            assert_eq!(credential_flags(Some(bad)), (false, false));
        }
        assert_eq!(
            credential_flags(Some(r#"{"accessToken":"current"}"#)),
            (true, false)
        );
        assert_eq!(
            credential_flags(Some(r#"{"refreshToken":"renewable"}"#)),
            (false, true)
        );
        assert_eq!(
            credential_flags(Some(
                r#"{"accessToken":"token","refreshToken":"renewable"}"#
            )),
            (true, true)
        );
    }
}
