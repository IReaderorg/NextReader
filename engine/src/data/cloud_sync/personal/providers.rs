use super::*;
use crate::data::{drive, webdav};
use serde::{Deserialize, Serialize};
use zeroize::Zeroize;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct DavAccount {
    url: String,
    username: String,
    password: String,
}
impl Drop for DavAccount {
    fn drop(&mut self) {
        self.username.zeroize();
        self.password.zeroize();
    }
}

pub(super) fn choose(conn: &Connection, provider: &str) -> Result<PersonalStatus, String> {
    // Switching accounts never moves a chapter-body or automatic upload approval.
    conn.execute(
        "UPDATE personal_sync SET provider=?1,revision=revision+1,prefs=NULL,watch=0,dirty=1,
         reader_base=NULL,last_sync=0,applied=0 WHERE singleton=1",
        [provider],
    )
    .map_err(|_| STORAGE)?;
    Ok(read(conn, None)?.status)
}

pub fn activate(
    db: &str,
    revision: i64,
    provider: PersonalProvider,
) -> Result<PersonalStatus, String> {
    let drive = if provider == PersonalProvider::Drive {
        Some(drive::ManifestClient::new(db)?.binding())
    } else {
        None
    };
    transaction(db, Immediate, |conn| {
        let local = read(conn, Some(revision))?;
        if provider == local.status.provider
            && (provider != PersonalProvider::Drive || local.drive_scope == drive)
        {
            return Ok(local.status);
        }
        let key = match provider {
            PersonalProvider::Disabled => "disabled",
            PersonalProvider::Supabase if !local.status.supabase_url.is_empty() => "supabase",
            PersonalProvider::Drive => {
                conn.execute(
                    "UPDATE personal_sync SET drive_scope=?1 WHERE singleton=1",
                    [drive],
                )
                .map_err(|_| STORAGE)?;
                "drive"
            }
            PersonalProvider::WebDav if local.dav.is_some() => "webDav",
            _ => return Err(ACCOUNT.into()),
        };
        choose(conn, key)
    })
}

pub fn web_dav_url(folder: &str) -> Result<String, String> {
    webdav::manifest_url(folder)
}

pub fn web_dav(
    db: &str,
    revision: i64,
    url: String,
    username: String,
    password: String,
) -> Result<PersonalStatus, String> {
    let input = DavAccount {
        url,
        username,
        password,
    };
    // This validates the destination without opening a network connection.
    webdav::ManifestClient::new(&input.url, &input.username, input.password.clone())?;
    transaction(db, Immediate, |conn| {
        check(conn, revision)?;
        let raw = Zeroizing::new(serde_json::to_string(&input).map_err(|_| INVALID)?);
        let sealed = credentials::seal_personal(conn, &raw).map_err(|_| STORAGE)?;
        conn.execute(
            "UPDATE personal_sync SET dav_url=?1,dav_session=?2 WHERE singleton=1",
            params![input.url, sealed],
        )
        .map_err(|_| STORAGE)?;
        choose(conn, "webDav")
    })
}

pub(super) enum Client {
    Project(SyncProjectInput, ProjectSession),
    Drive(drive::ManifestClient),
    WebDav(webdav::ManifestClient),
}

impl Client {
    pub fn open(db: &str, local: &Local, lease: &Lease) -> Result<Self, String> {
        match local.status.provider {
            PersonalProvider::Supabase => {
                let target = project(&local.project.url, &local.project.anon_key)?;
                let signed = authorize(db, local, lease)?;
                Ok(Self::Project(target, signed))
            }
            PersonalProvider::Drive => {
                let client = drive::ManifestClient::new(db)?;
                if Some(client.binding()) != local.drive_scope {
                    return Err(ACCOUNT.into());
                }
                Ok(Self::Drive(client))
            }
            PersonalProvider::WebDav => {
                let mut dav: DavAccount = transaction(db, Deferred, |conn| {
                    check(conn, local.status.revision)?;
                    let raw =
                        credentials::open_personal(conn, local.dav.as_deref().ok_or(ACCOUNT)?)
                            .map_err(|_| ACCOUNT)?;
                    serde_json::from_str(&raw).map_err(|_| ACCOUNT.into())
                })?;
                if local.status.url != dav.url {
                    return Err(ACCOUNT.into());
                }
                Ok(Self::WebDav(webdav::ManifestClient::new(
                    &dav.url,
                    &dav.username,
                    std::mem::take(&mut dav.password),
                )?))
            }
            PersonalProvider::Disabled => Err(ACCOUNT.into()),
        }
    }

    pub fn session(&self) -> Option<&ProjectSession> {
        if let Self::Project(_, session) = self {
            Some(session)
        } else {
            None
        }
    }

    pub(super) fn recovery(&mut self) -> Result<transport::Existing, String> {
        match self {
            Self::Project(target, session) => transport::recover(target, session),
            _ => self.fetch(),
        }
    }

    pub fn fetch(&mut self) -> Result<transport::Existing, String> {
        let data = match self {
            Self::Project(target, session) => return transport::fetch(target, session),
            Self::Drive(client) => client.fetch()?,
            Self::WebDav(client) => client.fetch()?,
        };
        let Some(data) = data else {
            return Ok(transport::Existing {
                document: json!({"version":1}),
                version: None,
            });
        };
        if data.len() > MAX {
            return Err(LIMIT.into());
        }
        let document: Value = serde_json::from_slice(&data).map_err(|_| INVALID)?;
        if !document.is_object()
            || document
                .get("version")
                .is_some_and(|v| v.as_u64() != Some(1))
        {
            return Err(INVALID.into());
        }
        let stamp = document["timestamp"].as_i64().unwrap_or_default();
        if !(0..super::super::MAX_TIME).contains(&stamp) {
            return Err(INVALID.into());
        }
        Ok(transport::Existing {
            document,
            version: Some(stamp),
        })
    }

    pub fn save(&self, document: &Value, previous: Option<i64>, stamp: i64) -> Result<(), String> {
        match self {
            Self::Project(target, session) => {
                transport::save(target, session, document, previous, stamp)
            }
            Self::Drive(client) => client.save(serde_json::to_vec(document).map_err(|_| INVALID)?),
            Self::WebDav(client) => client.save(serde_json::to_vec(document).map_err(|_| INVALID)?),
        }
    }
}
