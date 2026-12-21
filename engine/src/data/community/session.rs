//! The canonical credential shape is shared with cloud sync. Compare the
//! original sealed session and the configuration revision before accepting a
//! grant. Never hold a SQLite transaction or registry lock over HTTP.
use super::{remote::AuthAction, *};
use crate::data::{credentials, sqlite::SqliteLibrary, sync_config};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use zeroize::{Zeroize, Zeroizing};

const KEY: &str = credentials::KEYS[1];
pub(super) type Stamp = [u8; 32];

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(in crate::data) struct Session {
    project_url: String,
    pub access_token: String,
    #[serde(default)]
    pub refresh_token: String,
    pub user_id: String,
    #[serde(default)]
    pub email: String,
    #[serde(default)]
    expires_at_ms: i64,
}

impl Drop for Session {
    fn drop(&mut self) {
        self.access_token.zeroize();
        self.refresh_token.zeroize();
    }
}

fn token(raw: &str) -> bool {
    !raw.is_empty() && raw.len() <= 16 * 1024 && raw.bytes().all(|b| b.is_ascii_graphic())
}

pub(super) fn account_id(raw: &str) -> bool {
    !raw.is_empty()
        && raw.len() <= 160
        && raw
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b':'))
}

impl Session {
    pub fn from_grant(raw: &Value, origin: &str, fallback: &str) -> Result<Self> {
        let now = values::now_ms();
        let expires_at_ms = values::integer(&raw["expires_at"])
            .map(|n| n.saturating_mul(1000))
            .or_else(|| {
                values::integer(&raw["expires_in"])
                    .map(|n| now.saturating_add(n.saturating_mul(1000)))
            })
            .unwrap_or_default();
        let session = Self {
            project_url: origin.into(),
            access_token: text(raw, "access_token"),
            refresh_token: values::default_text(raw, "refresh_token", fallback),
            user_id: text(&raw["user"], "id"),
            email: text(&raw["user"], "email"),
            expires_at_ms,
        };
        if !session.valid(origin) || session.expiring() {
            return Err(INVALID.into());
        }
        Ok(session)
    }

    pub(in crate::data) fn valid(&self, origin: &str) -> bool {
        self.project_url == origin
            && !origin.is_empty()
            && token(&self.access_token)
            && (self.refresh_token.is_empty() || token(&self.refresh_token))
            && account_id(&self.user_id)
            && self.email.len() <= 1024
            && ![&self.access_token, &self.refresh_token]
                .iter()
                .any(|token| {
                    token.len() >= 8
                        && (self.user_id.contains(token.as_str())
                            || self.email.contains(token.as_str()))
                })
            && self.expires_at_ms >= 0
    }

    pub fn expiring(&self) -> bool {
        self.expires_at_ms > 0 && self.expires_at_ms <= values::now_ms() + 30_000
    }
}

pub(super) struct Vault {
    raw: Option<Zeroizing<String>>,
    pub stamp: Option<Stamp>,
    pub session: Option<Session>,
    pub issue: Option<String>,
}

fn read<T>(client: &Client<'_>, action: impl FnOnce(&Connection) -> Result<T>) -> Result<T> {
    let mut library = SqliteLibrary::open(client.db).map_err(|_| STORAGE)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    sync_config::check_revision_in(&tx, client.config.revision).map_err(config_error)?;
    let result = action(&tx)?;
    tx.commit().map_err(|_| STORAGE)?;
    Ok(result)
}

impl Vault {
    pub fn load(client: &Client<'_>) -> Result<Self> {
        read(client, |conn| {
            let stamp = credentials::stamp_in(conn, KEY).map_err(|_| STORAGE)?;
            let raw = credentials::read_in(conn, KEY)
                .map_err(|_| STORAGE)?
                .map(Zeroizing::new);
            let session = client
                .endpoint(Role::Auth, false)
                .ok()
                .and_then(|endpoint| {
                    serde_json::from_str::<Session>(raw.as_ref()?)
                        .ok()
                        .filter(|s| s.valid(&endpoint.url))
                });
            Ok(Self {
                stamp,
                session,
                raw,
                issue: None,
            })
        })
    }

    pub fn replace(client: &Client<'_>, session: Option<Session>) -> Result<Self> {
        let expected = client.vault.as_ref().ok_or(STORAGE)?;
        let raw = session
            .as_ref()
            .map(serde_json::to_string)
            .transpose()
            .map_err(|_| STORAGE)?
            .map(Zeroizing::new);
        let mut stamp = None;
        let applied = credentials::replace_with(
            client.db,
            KEY,
            expected.raw.as_ref().map(|s| s.to_string()),
            raw.as_ref().map(|s| s.to_string()),
            |conn| {
                sync_config::check_revision_in(conn, client.config.revision)?;
                stamp = credentials::stamp_in(conn, KEY)?;
                Ok(())
            },
        )
        .map_err(config_error)?;
        if !applied {
            return Err(STALE.into());
        }
        profile::invalidate(client);
        Ok(Self {
            stamp,
            raw,
            session,
            issue: None,
        })
    }
}

impl Client<'_> {
    pub fn current(&self) -> Result<()> {
        read(self, |conn| {
            if let Some(vault) = &self.vault
                && credentials::stamp_in(conn, KEY).map_err(|_| STORAGE)? != vault.stamp
            {
                return Err(STALE.into());
            }
            Ok(())
        })
    }
}

// A refresh token may rotate after one call. Concurrent readers await only
// the matching encrypted session, then fetch the accepted value themselves.
type Renewal = OnceLock<Result<Option<Stamp>>>;
fn renewal(stamp: Stamp) -> Result<Arc<Renewal>> {
    static ACTIVE: Mutex<Vec<(Stamp, Weak<Renewal>)>> = Mutex::new(Vec::new());
    let mut active = ACTIVE.lock().map_err(|_| STORAGE)?;
    active.retain(|(_, task)| task.strong_count() > 0);
    if let Some(task) = active
        .iter()
        .find(|(key, _)| *key == stamp)
        .and_then(|(_, task)| task.upgrade())
    {
        return Ok(task);
    }
    if active.len() >= 16 {
        return Err(BUSY.into());
    }
    let task = Arc::new(OnceLock::new());
    active.push((stamp, Arc::downgrade(&task)));
    Ok(task)
}

pub(super) fn refresh(client: &Client<'_>) -> Result<Option<Vault>> {
    let Some(current) = client.session() else {
        return Ok(None);
    };
    if current.refresh_token.is_empty() {
        return Ok(None);
    }
    let stamp = client.vault.as_ref().and_then(|v| v.stamp).ok_or(STALE)?;
    let shared = renewal(stamp)?;
    let accepted = shared.get_or_init(|| renew(client, current)).clone()?;
    let latest = Vault::load(client)?;
    if latest.stamp != accepted
        || latest
            .session
            .as_ref()
            .is_some_and(|s| s.user_id != current.user_id)
    {
        return Err(STALE.into());
    }
    Ok(Some(latest))
}

fn renew(client: &Client<'_>, current: &Session) -> Result<Option<Stamp>> {
    let (status, reply) = client.auth(
        AuthAction::Refresh,
        Some(json!({"refresh_token":current.refresh_token})),
        None,
    )?;
    if matches!(status, 400 | 401) {
        let code = field(&reply, "error_code").or_else(|| field(&reply, "code"));
        if matches!(
            code,
            Some("refresh_token_not_found" | "refresh_token_already_used" | "session_not_found")
        ) {
            return Ok(Vault::replace(client, None)?.stamp);
        }
    }
    if !(200..=299).contains(&status) {
        return Err(UNAVAILABLE.into());
    }
    let next = Session::from_grant(&reply, &current.project_url, &current.refresh_token)?;
    if next.user_id != current.user_id {
        return Err(INVALID.into());
    }
    Ok(Vault::replace(client, Some(next))?.stamp)
}
