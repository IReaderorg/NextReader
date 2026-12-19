//! Bind a queued selection to the signed-in subject and project. Neither the
//! subject nor the credentials are copied into queue or conflict records.
use super::{ACCOUNT, DEVICE, STALE, db_error, expect_revision, now, valid_id};
use crate::data::{credentials, sqlite::SqliteLibrary};
use rusqlite::{Connection, OptionalExtension};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use url::Url;
use zeroize::{Zeroize, Zeroizing};

// A sealed legacy or unreadable session may save offline work, but no account
// can send it. Users must select a fresh snapshot after resolving sign-in.
const UNBOUND: [u8; 32] = [0; 32];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Session {
    project_url: String,
    user_id: String,
    access_token: String,
    #[serde(default)]
    expires_at_ms: i64,
}

impl Drop for Session {
    fn drop(&mut self) {
        self.access_token.zeroize();
    }
}

#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
struct Projects {
    supabase_url: String,
    auth_url: String,
    reading_url: String,
    library_url: String,
}

fn origin(value: &str) -> Result<String, String> {
    let value = value.trim();
    if value.len() > 2048
        || value.chars().any(|c| c.is_whitespace() || c.is_control())
        || value.contains(['\\', '@', '?', '#'])
    {
        return Err("cloud.config".into());
    }
    let parsed = Url::parse(value).map_err(|_| "cloud.config")?;
    if parsed.scheme() != "https"
        || parsed.domain().is_none()
        || !parsed.path().trim_matches('/').is_empty()
    {
        return Err("cloud.config".into());
    }
    Ok(parsed.origin().ascii_serialization())
}

fn checked_header(value: &str) -> bool {
    !value.is_empty() && value.len() <= 16 * 1024 && value.bytes().all(|b| b.is_ascii_graphic())
}

fn scope(origin: &str, user: &str) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"nextreader/sync/subject/v1\0")
        .chain_update(origin)
        .chain_update(b"\0")
        .chain_update(user)
        .finalize()
        .into()
}

fn credential_stamp(conn: &Connection) -> Result<Option<[u8; 32]>, String> {
    credentials::stamp_in(conn, credentials::KEYS[1])
}

fn session(conn: &Connection) -> Result<Session, String> {
    let raw = Zeroizing::new(
        credentials::read_in(conn, credentials::KEYS[1])
            .map_err(|_| ACCOUNT)?
            .ok_or(ACCOUNT)?,
    );
    let session: Session = serde_json::from_str(&raw).map_err(|_| ACCOUNT)?;
    if !valid_id(&session.user_id) || !checked_header(&session.access_token) {
        return Err(ACCOUNT.into());
    }
    Ok(session)
}

fn configured(conn: &Connection, library: bool, signed: bool) -> Result<Option<String>, String> {
    let mut configured = None;
    let mut select = conn
        .prepare_cached(
            "SELECT value_json FROM app_kv WHERE key IN ('flutter.syncConfig.v1','syncConfig.v1')",
        )
        .map_err(db_error)?;
    let mut rows = select.query([]).map_err(db_error)?;
    while let Some(row) = rows.next().map_err(db_error)? {
        let outer: String = row.get(0).map_err(|_| ACCOUNT)?;
        if outer.len() > crate::data::kv::MAX_VALUE_JSON_BYTES {
            return Err(ACCOUNT.into());
        }
        let inner: String = serde_json::from_str(&outer).map_err(|_| ACCOUNT)?;
        let config: Projects = serde_json::from_str(&inner).map_err(|_| ACCOUNT)?;
        let service = if library {
            &config.library_url
        } else {
            &config.reading_url
        };
        for candidate in std::iter::once(service).chain(signed.then_some(&config.auth_url)) {
            let value = if candidate.trim().is_empty() {
                &config.supabase_url
            } else {
                candidate
            };
            if !value.trim().is_empty() {
                let next = origin(value).map_err(|_| ACCOUNT)?;
                if configured.as_ref().is_some_and(|old| old != &next) {
                    return Err(ACCOUNT.into());
                }
                configured = Some(next);
            }
        }
    }
    Ok(configured)
}

fn device_identity(conn: &Connection) -> Result<String, String> {
    let (device, fingerprint, revoked) = conn
        .query_row(
            "SELECT id,fingerprint,revoked FROM cloud_devices WHERE is_current=1",
            [],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, bool>(2)?,
                ))
            },
        )
        .optional()
        .map_err(db_error)?
        .ok_or(DEVICE)?;
    if revoked || !valid_id(&device) || !valid_id(&fingerprint) {
        return Err(DEVICE.into());
    }
    Ok(format!("{device}:{fingerprint}"))
}

fn guest_id(project: &str, device: &str) -> String {
    format!("guest-{}", super::hex_digest(&scope(project, device)))
}

pub(super) fn queued_scope(conn: &Connection) -> Result<[u8; 32], String> {
    let device = device_identity(conn)?;
    if credential_stamp(conn)?.is_some() {
        let owner = session(conn).and_then(|signed| {
            origin(&signed.project_url).map(|auth| scope(&auth, &signed.user_id))
        });
        return Ok(owner.unwrap_or(UNBOUND));
    }
    let configured = configured(conn, false, false)?.unwrap_or_default();
    Ok(scope(&configured, &guest_id(&configured, &device)))
}

pub(super) struct Account {
    pub project: String,
    pub user: String,
    pub scope: [u8; 32],
    pub key: Zeroizing<String>,
    pub authorization: Zeroizing<String>,
    credential: Option<[u8; 32]>,
    selected: [u8; 32],
    library: bool,
    expires: i64,
}

impl Account {
    pub fn open(db: &str, url: &str, key: String, library: bool) -> Result<Self, String> {
        let project = origin(url)?;
        let key = Zeroizing::new(key);
        if !checked_header(&key) {
            return Err("cloud.config".into());
        }
        let mut library_db = SqliteLibrary::open(db)?;
        let conn = library_db.connection();
        let device = device_identity(conn)?;
        let credential = credential_stamp(conn)?;
        let (user, authorization, expires) = if credential.is_some() {
            let signed = session(conn)?;
            if origin(&signed.project_url).map_err(|_| ACCOUNT)? != project {
                return Err(ACCOUNT.into());
            }
            (
                signed.user_id.clone(),
                Zeroizing::new(format!("Bearer {}", signed.access_token)),
                signed.expires_at_ms,
            )
        } else {
            // Old clients used the literal "device-current" for every guest.
            // A device-scoped guest avoids cross-user reads and overwrites.
            (
                guest_id(&project, &device),
                Zeroizing::new(format!("Bearer {}", key.as_str())),
                0,
            )
        };
        let scope = scope(&project, &user);
        let selected = if library || credential.is_some() {
            scope
        } else {
            queued_scope(conn)?
        };
        Ok(Self {
            selected,
            project,
            user,
            scope,
            key,
            authorization,
            credential,
            library,
            expires,
        })
    }

    pub fn accepts(&self, binding: Option<[u8; 32]>) -> bool {
        binding != Some(UNBOUND) && (binding == Some(self.scope) || binding == Some(self.selected))
    }

    pub fn check(&self, conn: &Connection, revision: i64) -> Result<(), String> {
        expect_revision(conn, revision)?;
        if credential_stamp(conn)? != self.credential {
            return Err(STALE.into());
        }
        if self.expires > 0 && self.expires <= now()? {
            return Err(ACCOUNT.into());
        }
        if configured(conn, self.library, self.credential.is_some())?
            .is_some_and(|saved| saved != self.project)
        {
            return Err(ACCOUNT.into());
        }
        Ok(())
    }
}
