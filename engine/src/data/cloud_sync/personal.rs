//! A private IReader manifest has its own destination, consent and vault entry.
//! Signing out here never signs the user out of community or deletes a book.
mod bookmarks;
mod merge;
pub use bookmarks::{resolve_bookmarks, review_bookmarks};
mod providers;
mod transport;
pub use providers::{activate, web_dav, web_dav_url};

use super::{manifest, now, remote::Lease, transaction};
use crate::{
    data::{community::ProjectSession, credentials, sync_config, tracking},
    domain::{
        personal_sync::{
            PersonalProvider, PersonalReader, PersonalRecovery, PersonalRecoveryOptions,
            PersonalSelection, PersonalStatus, PersonalTrigger,
        },
        sync_config::{SyncProject, SyncProjectInput},
    },
};
use rusqlite::{
    Connection,
    TransactionBehavior::{Deferred, Immediate},
    params,
};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use zeroize::Zeroizing;

const INVALID: &str = "personal.invalid";
const STORAGE: &str = "personal.storage";
const ACCOUNT: &str = "personal.account";
const CHANGED: &str = "personal.changed";
const LIMIT: &str = "personal.limit";
const NETWORK: &str = "personal.network";
const CONFLICT: &str = "personal.conflict";
const MAX: usize = 8 * 1024 * 1024;

struct Local {
    status: PersonalStatus,
    project: SyncProjectInput,
    sealed: Option<Vec<u8>>,
    shared: Option<[u8; 32]>,
    baseline: Option<PersonalReader>,
    drive_scope: Option<[u8; 32]>,
    drive_stamp: Option<[u8; 32]>,
    dav: Option<Vec<u8>>,
}

fn read(conn: &Connection, expected: Option<i64>) -> Result<Local, String> {
    let (revision, url, key, sealed, shared, prefs, base, dirty, last_synced_ms, applied, conflicts) =
        conn.query_row(
            "SELECT revision,url,public_key,session,shared_scope,prefs,reader_base,dirty,last_sync,applied,
                    (SELECT conflicts FROM personal_bookmark_base WHERE singleton=1)
             FROM personal_sync WHERE singleton=1", [], |row| Ok((
                row.get::<_, i64>(0)?, row.get::<_, String>(1)?, row.get::<_, String>(2)?,
                row.get::<_, Option<Vec<u8>>>(3)?, row.get::<_, Option<[u8; 32]>>(4)?,
                row.get::<_, Option<String>>(5)?, row.get::<_, Option<String>>(6)?,
                row.get::<_, bool>(7)?, row.get::<_, i64>(8)?, row.get::<_, u32>(9)?,
                row.get::<_, Option<u32>>(10)?,
            )),
        ).map_err(|_| STORAGE)?;
    if expected.is_some_and(|target| target != revision) {
        return Err(CHANGED.into());
    }
    let selection: PersonalSelection = prefs
        .as_deref()
        .map(serde_json::from_str)
        .transpose()
        .map_err(|_| STORAGE)?
        .unwrap_or_default();
    let baseline: Option<PersonalReader> = base
        .as_deref()
        .map(serde_json::from_str)
        .transpose()
        .map_err(|_| STORAGE)?;
    if !selection.valid() || baseline.is_some_and(|value| !value.valid()) {
        return Err(STORAGE.into());
    }
    let (provider_key, drive_scope, web_dav_url, dav) = conn
        .query_row(
            "SELECT provider,drive_scope,dav_url,dav_session FROM personal_sync WHERE singleton=1",
            [],
            |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, Option<[u8; 32]>>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, Option<Vec<u8>>>(3)?,
                ))
            },
        )
        .map_err(|_| STORAGE)?;
    let provider = match provider_key.as_str() {
        "supabase" => PersonalProvider::Supabase,
        "drive" => PersonalProvider::Drive,
        "webDav" => PersonalProvider::WebDav,
        "disabled" => PersonalProvider::Disabled,
        _ => return Err(STORAGE.into()),
    };
    let account = provider == PersonalProvider::Supabase
        && (sealed.is_some()
            || shared.is_some_and(|scope| {
                shared_session(conn, &url, &key)
                    .is_ok_and(|session| binding(&url, &session) == scope)
            }));
    let (approved, connected) = match provider {
        PersonalProvider::Supabase => (url.clone(), account),
        PersonalProvider::Drive => (
            "drive://sync_manifest.json".to_owned(),
            drive_scope.is_some() && super::drive_in(conn)?.connected,
        ),
        PersonalProvider::WebDav => (web_dav_url.clone(), dav.is_some()),
        PersonalProvider::Disabled => (String::new(), false),
    };
    let drive_stamp = if provider == PersonalProvider::Drive && connected {
        credentials::stamp_in(conn, credentials::KEYS[0]).map_err(|_| ACCOUNT)?
    } else {
        None
    };
    let status = PersonalStatus {
        provider,
        has_drive: drive_scope.is_some(),
        web_dav_url,
        supabase_url: url.clone(),
        revision,
        url: approved,
        connected,
        shared_sign_in: shared.is_some(),
        selection,
        last_synced_ms,
        applied,
        pending: dirty,
        bookmark_conflicts: conflicts.filter(|_| connected && selection.chapters),
        reader: None,
    };
    Ok(Local {
        status,
        sealed,
        shared,
        baseline,
        drive_scope,
        drive_stamp,
        dav,
        project: SyncProjectInput {
            project: SyncProject::Single,
            url,
            anon_key: key,
        },
    })
}

pub fn status(db: &str) -> Result<PersonalStatus, String> {
    transaction(db, Deferred, |conn| Ok(read(conn, None)?.status))
}

fn project(url: &str, key: &str) -> Result<SyncProjectInput, String> {
    let row = sync_config::project_pair(SyncProject::Single, url, key).map_err(|_| INVALID)?;
    if !row.url.starts_with("https://") {
        return Err(INVALID.into());
    }
    Ok(row)
}

fn binding(origin: &str, session: &ProjectSession) -> [u8; 32] {
    Sha256::new()
        .chain_update(b"omnira/personal/v1\0")
        .chain_update(origin)
        .chain_update(b"\0")
        .chain_update(&session.user_id)
        .finalize()
        .into()
}

fn shared_session(conn: &Connection, url: &str, key: &str) -> Result<ProjectSession, String> {
    let approved: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sync_configuration WHERE singleton=1 AND requires_review=0)
         AND EXISTS(SELECT 1 FROM sync_projects WHERE role=(
             SELECT role FROM sync_projects WHERE role IN ('auth','single') ORDER BY role LIMIT 1
         ) AND url=?1 AND anon_key=?2)", params![url, key], |r| r.get(0),
    ).map_err(|_| STORAGE)?;
    if !approved {
        return Err(ACCOUNT.into());
    }
    let raw = Zeroizing::new(
        credentials::read_in(conn, credentials::KEYS[1])
            .map_err(|_| ACCOUNT)?
            .ok_or(ACCOUNT)?,
    );
    let session: ProjectSession = serde_json::from_str(&raw).map_err(|_| ACCOUNT)?;
    if !session.valid(url) {
        return Err(ACCOUNT.into());
    }
    Ok(session)
}

fn check(conn: &Connection, revision: i64) -> Result<(), String> {
    let matches: bool = conn
        .query_row(
            "SELECT revision=? FROM personal_sync WHERE singleton=1",
            [revision],
            |row| row.get(0),
        )
        .map_err(|_| STORAGE)?;
    if !matches {
        return Err(CHANGED.into());
    }
    Ok(())
}

fn seal(conn: &Connection, session: &ProjectSession) -> Result<Vec<u8>, String> {
    let raw = Zeroizing::new(serde_json::to_string(session).map_err(|_| INVALID)?);
    credentials::seal_personal(conn, &raw).map_err(|_| STORAGE.into())
}

fn replace(
    conn: &Connection,
    revision: i64,
    url: &str,
    key: &str,
    shared: Option<[u8; 32]>,
    session: Option<&ProjectSession>,
) -> Result<PersonalStatus, String> {
    check(conn, revision)?;
    let sealed = session.map(|value| seal(conn, value)).transpose()?;
    // Consent never moves between accounts, even within one project.
    conn.execute(
        "UPDATE personal_sync SET revision=revision+1,provider=CASE WHEN ?1='' THEN 'disabled' ELSE 'supabase' END,
         url=?1,public_key=?2,shared_scope=?3,
         session=?4,prefs=NULL,reader_base=NULL,dirty=1,watch=0,last_sync=0,applied=0 WHERE singleton=1",
        params![url, key, shared, sealed],
    ).map_err(|_| STORAGE)?;
    Ok(read(conn, None)?.status)
}

pub fn configure(
    db: &str,
    revision: i64,
    url: String,
    key: String,
    import: Option<String>,
) -> Result<PersonalStatus, String> {
    let target = match import {
        Some(text) => {
            let item = sync_config::imported_personal(&text).map_err(|_| INVALID)?;
            project(&item.url, &item.anon_key)?
        }
        None => project(&url, &key)?,
    };
    transaction(db, Immediate, |conn| {
        let local = read(conn, Some(revision))?;
        if local.project == target {
            return providers::choose(conn, "supabase");
        }
        replace(conn, revision, &target.url, &target.anon_key, None, None)
    })
}

pub fn export(db: &str, revision: i64) -> Result<String, String> {
    transaction(db, Deferred, |conn| {
        let local = read(conn, Some(revision))?;
        let row = project(&local.project.url, &local.project.anon_key)?;
        Ok(json!({"url": row.url,"key": row.anon_key,"version":1}).to_string())
    })
}

pub fn link(db: &str, revision: i64, approved_url: String) -> Result<PersonalStatus, String> {
    transaction(db, Immediate, |conn| {
        let key = conn
            .query_row(
                "SELECT anon_key FROM sync_projects WHERE role IN ('single','auth') AND url=?
             ORDER BY role LIMIT 1",
                [&approved_url],
                |row| row.get::<_, String>(0),
            )
            .map_err(|_| ACCOUNT)?;
        let target = project(&approved_url, &key)?;
        let signed = shared_session(conn, &target.url, &target.anon_key)?;
        replace(
            conn,
            revision,
            &target.url,
            &key,
            Some(binding(&target.url, &signed)),
            None,
        )
    })
}

pub fn disconnect(db: &str, revision: i64, clear: bool) -> Result<PersonalStatus, String> {
    transaction(db, Immediate, |conn| {
        let local = read(conn, Some(revision))?;
        match local.status.provider {
            PersonalProvider::Drive => {
                conn.execute(
                    "UPDATE personal_sync SET drive_scope=NULL WHERE singleton=1",
                    [],
                )
                .map_err(|_| STORAGE)?;
                return providers::choose(conn, "disabled");
            }
            PersonalProvider::WebDav => {
                conn.execute(
                    "UPDATE personal_sync SET dav_url='',dav_session=NULL WHERE singleton=1",
                    [],
                )
                .map_err(|_| STORAGE)?;
                return providers::choose(conn, "disabled");
            }
            PersonalProvider::Disabled => return Ok(local.status),
            PersonalProvider::Supabase => {}
        }
        let target = local.project;
        let (url, key) = if clear {
            ("", "")
        } else {
            (target.url.as_str(), target.anon_key.as_str())
        };
        replace(conn, revision, url, key, None, None)
    })
}

pub fn select(
    db: &str,
    revision: i64,
    selection: PersonalSelection,
    approved_url: String,
) -> Result<PersonalStatus, String> {
    if !selection.valid() {
        return Err(INVALID.into());
    }
    transaction(db, Immediate, |conn| {
        let current = read(conn, Some(revision))?.status;
        if current.url != approved_url {
            return Err(CHANGED.into());
        }
        if (selection.launch || selection.changes) && !current.connected {
            return Err(ACCOUNT.into());
        }
        if !selection.chapters {
            conn.execute("DELETE FROM personal_bookmark_base", [])
                .map_err(|_| STORAGE)?;
        }
        let prefs = serde_json::to_string(&selection).map_err(|_| INVALID)?;
        conn.execute(
            "UPDATE personal_sync SET revision=revision+1,prefs=?1,dirty=1,watch=?2,
                reader_base=CASE WHEN ?3 THEN reader_base END WHERE singleton=1",
            params![prefs, selection.changes, selection.reader],
        )
        .map_err(|_| STORAGE)?;
        Ok(read(conn, None)?.status)
    })
}

pub fn cancel(db: &str) {
    Lease::cancel(db);
}

pub fn probe(db: &str, revision: i64, url: String, key: Option<String>) -> Result<(), String> {
    let local = transaction(db, Deferred, |conn| read(conn, Some(revision)))?;
    let target = match key {
        Some(key) => project(&url, &key)?,
        None if local.project.url == url => project(&url, &local.project.anon_key)?,
        _ => return Err(INVALID.into()),
    };
    transport::probe(&target)?;
    transaction(db, Deferred, |conn| check(conn, revision))
}

pub fn sign_in(
    db: &str,
    revision: i64,
    approved_url: String,
    mut login: crate::domain::community::CommunityLogin,
) -> Result<PersonalStatus, String> {
    let valid = crate::domain::community::validation::login(&login, false);
    let password = Zeroizing::new(std::mem::take(&mut login.password));
    valid.map_err(|_| INVALID)?;
    let lease = Lease::enter(db)?;
    let target = transaction(db, Deferred, |conn| {
        credentials::require_unlocked(conn).map_err(|_| STORAGE)?;
        let local = read(conn, Some(revision))?;
        if approved_url != local.project.url {
            return Err(CHANGED.into());
        }
        project(&approved_url, &local.project.anon_key)
    })?;
    lease.check()?;
    let signed = crate::data::community::personal_grant(
        &target,
        Some((login.email.trim(), password.as_str())),
        "",
    )
    .map_err(|_| ACCOUNT)?;
    transaction(db, Immediate, |conn| {
        lease.check()?;
        replace(
            conn,
            revision,
            &target.url,
            &target.anon_key,
            None,
            Some(&signed),
        )
    })
}

fn authorize(db: &str, local: &Local, lease: &Lease) -> Result<ProjectSession, String> {
    let revision = local.status.revision;
    let url = &local.project.url;
    let key = &local.project.anon_key;
    let scope = local.shared;
    let signed = transaction(db, Deferred, |conn| {
        check(conn, revision)?;
        credentials::require_unlocked(conn).map_err(|_| ACCOUNT)?;
        if let Some(scope) = scope {
            let session = shared_session(conn, url, key)?;
            if binding(url, &session) != scope {
                return Err(ACCOUNT.into());
            }
            return Ok(session);
        }
        let raw = credentials::open_personal(conn, local.sealed.as_deref().ok_or(ACCOUNT)?)
            .map_err(|_| ACCOUNT)?;
        let session: ProjectSession = serde_json::from_str(&raw).map_err(|_| ACCOUNT)?;
        if !session.valid(url) {
            return Err(ACCOUNT.into());
        }
        Ok(session)
    })?;
    if !signed.expiring() {
        return Ok(signed);
    }
    lease.check()?;
    if let Some(scope) = scope {
        crate::data::community::ensure_signed_in(db, url).map_err(|_| ACCOUNT)?;
        return transaction(db, Deferred, |conn| {
            check(conn, revision)?;
            let refreshed = shared_session(conn, url, key)?;
            if binding(url, &refreshed) != scope || refreshed.expiring() {
                return Err(ACCOUNT.into());
            }
            Ok(refreshed)
        });
    }
    let fresh = crate::data::community::personal_grant(&local.project, None, &signed.refresh_token)
        .map_err(|_| ACCOUNT)?;
    if fresh.user_id != signed.user_id {
        return Err(ACCOUNT.into());
    }
    // A rotating refresh token has to be retained even if the sheet closed.
    // The compare-and-swap refuses an intervening sign-out or account switch.
    transaction(db, Immediate, |conn| {
        let sealed = seal(conn, &fresh)?;
        let count = conn.execute(
            "UPDATE personal_sync SET session=?1 WHERE singleton=1 AND revision=?2 AND session=?3",
            params![sealed, revision, local.sealed],
        ).map_err(|_| STORAGE)?;
        if count != 1 {
            return Err(CHANGED.into());
        }
        Ok(())
    })?;
    Ok(fresh)
}

fn guard(
    conn: &Connection,
    local: &Local,
    session: Option<&ProjectSession>,
    lease: &Lease,
) -> Result<(), String> {
    lease.check()?;
    check(conn, local.status.revision)?;
    credentials::require_unlocked(conn).map_err(|_| ACCOUNT)?;
    // Drive sign-out changes the shared vault, not the personal settings
    // revision. Check the same grant inside the transaction applying the reply.
    if local.status.provider == PersonalProvider::Drive
        && (local.drive_stamp.is_none()
            || credentials::stamp_in(conn, credentials::KEYS[0]).map_err(|_| ACCOUNT)?
                != local.drive_stamp)
    {
        return Err(CHANGED.into());
    }
    let Some(session) = session else {
        return Ok(());
    };
    if session.expiring() {
        return Err(ACCOUNT.into());
    }
    if let Some(scope) = local.shared {
        let active = shared_session(conn, &local.project.url, &local.project.anon_key)?;
        if binding(&local.project.url, &active) != scope
            || active.access_token != session.access_token
        {
            return Err(CHANGED.into());
        }
    }
    Ok(())
}

#[derive(PartialEq)]
struct Capture {
    document: Value,
    // Local guards only. Never include account revisions in the manifest.
    tracker_revisions: Vec<String>,
}

fn capture(conn: &Connection, selection: &PersonalSelection) -> Result<Capture, String> {
    let mut document = manifest::project(conn, selection)?;
    let tracker_revisions = if selection.tracking {
        let (rows, revisions) =
            tracking::sync_manifest(conn, |book| manifest::book_key(conn, book))?;
        document["tracking"] = Value::Array(rows);
        revisions
    } else {
        Vec::new()
    };
    if serde_json::to_vec(&document).map_err(|_| INVALID)?.len() > MAX {
        return Err(LIMIT.into());
    }
    Ok(Capture {
        document,
        tracker_revisions,
    })
}

fn import_links(conn: &Connection, remote: &Value) -> Result<u32, String> {
    let Some(rows) = remote.get("tracking") else {
        return Ok(0);
    };
    let rows = rows.as_array().ok_or(INVALID)?;
    if rows.is_empty() {
        return Ok(0);
    }
    if rows.len() > 2000 {
        return Err(LIMIT.into());
    }
    let mut keys = std::collections::HashMap::new();
    let mut statement = conn
        .prepare("SELECT id FROM books WHERE favorite=1 ORDER BY id LIMIT 2001")
        .map_err(|_| STORAGE)?;
    let ids = statement
        .query_map([], |row| row.get::<_, u32>(0))
        .map_err(|_| STORAGE)?;
    for item in ids {
        let id = item.map_err(|_| STORAGE)?;
        if keys.len() >= 2000 {
            return Err(LIMIT.into());
        }
        if keys.insert(manifest::book_key(conn, id)?, id).is_some() {
            return Err(CONFLICT.into());
        }
    }
    if let Some(removals) = remote["tombstones"].as_array() {
        for item in removals {
            if item["itemType"] == "BOOK"
                && let Some(key) = item["globalId"].as_str()
            {
                keys.remove(key);
            }
        }
    }
    tracking::import_manifest(conn, rows, |key| keys.get(key).copied())
}

/// Separate from ordinary sync: a user must see the exact additions and
/// approve this manifest and account before an import may create local rows.
pub fn recover(
    db: &str,
    revision: i64,
    approved_url: &str,
    preview_id: Option<&str>,
) -> Result<PersonalRecovery, String> {
    recovery(db, revision, approved_url, Recovery::All(preview_id)).map(|out| out.preview)
}

pub fn recovery_options(
    db: &str,
    revision: i64,
    approved_url: &str,
) -> Result<PersonalRecoveryOptions, String> {
    recovery(db, revision, approved_url, Recovery::Options)
}

pub fn recover_selected(
    db: &str,
    revision: i64,
    approved_url: &str,
    preview_id: &str,
    mut slots: Vec<u32>,
) -> Result<PersonalRecovery, String> {
    if preview_id.len() != 64
        || !preview_id
            .bytes()
            .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
    {
        return Err(CHANGED.into());
    }
    if slots.len() > manifest::BOOKS {
        return Err(LIMIT.into());
    }
    if slots.is_empty() || slots.iter().any(|&slot| slot >= manifest::BOOKS as u32) {
        return Err(INVALID.into());
    }
    slots.sort_unstable();
    if slots.windows(2).any(|pair| pair[0] == pair[1]) {
        return Err(INVALID.into());
    }
    recovery(
        db,
        revision,
        approved_url,
        Recovery::Selected(preview_id, &slots),
    )
    .map(|out| out.preview)
}

#[derive(Clone, Copy)]
enum Recovery<'a> {
    All(Option<&'a str>),
    Options,
    Selected(&'a str, &'a [u32]),
}

fn selection_token(local: &Local, client: &providers::Client) -> Result<Sha256, String> {
    let token = Sha256::new()
        .chain_update(b"omnira/recover-selected/v1")
        .chain_update(serde_json::to_vec(&local.status.selection).map_err(|_| INVALID)?);
    account_token(local, client, token)
}

fn account_token(
    local: &Local,
    client: &providers::Client,
    token: Sha256,
) -> Result<Sha256, String> {
    // Bind to the account that fetched this manifest. Access-token refresh
    // alone does not change the Supabase subject or the Drive account.
    Ok(match client {
        providers::Client::Project(project, session) => token
            .chain_update(b"supabase")
            .chain_update(binding(&project.url, session))
            .chain_update(Sha256::digest(project.anon_key.as_bytes())),
        providers::Client::Drive(drive) => {
            token.chain_update(b"drive").chain_update(drive.binding())
        }
        providers::Client::WebDav(_) => token
            .chain_update(b"webdav")
            .chain_update(Sha256::digest(local.dav.as_deref().ok_or(ACCOUNT)?)),
    })
}

fn recovery(
    db: &str,
    revision: i64,
    approved_url: &str,
    request: Recovery<'_>,
) -> Result<PersonalRecoveryOptions, String> {
    let preview_id = match request {
        Recovery::All(id) => id,
        Recovery::Options => None,
        Recovery::Selected(id, _) => Some(id),
    };
    if preview_id.is_some_and(|id| id.len() != 64) {
        return Err(CHANGED.into());
    }
    let lease = Lease::enter(db)?;
    let local = transaction(db, Deferred, |conn| read(conn, Some(revision)))?;
    if local.status.url != approved_url || !local.status.selection.books {
        return Err(CHANGED.into());
    }
    if !local.status.connected {
        return Err(ACCOUNT.into());
    }
    let mut client = providers::Client::open(db, &local, &lease)?;
    transaction(db, Deferred, |conn| {
        guard(conn, &local, client.session(), &lease)
    })?;
    let existing = client.recovery()?;
    lease.check()?;
    let encoded = serde_json::to_vec(&existing.document).map_err(|_| INVALID)?;
    if encoded.len() > MAX {
        return Err(LIMIT.into());
    }
    let scope = match request {
        Recovery::All(_) => Sha256::new().chain_update(b"omnira/recover/v1"),
        Recovery::Options | Recovery::Selected(_, _) => selection_token(&local, &client)?
            .chain_update(existing.version.unwrap_or(-1).to_be_bytes()),
    };
    let revision_token = scope
        .chain_update(revision.to_be_bytes())
        .chain_update(Sha256::digest(approved_url.as_bytes()))
        .chain_update(Sha256::digest(&encoded));
    drop(encoded);
    transaction(
        db,
        if preview_id.is_some() {
            Immediate
        } else {
            Deferred
        },
        |conn| {
            guard(conn, &local, client.session(), &lease)?;
            let (mut plan, mut selection) = match request {
                Recovery::All(_) => (
                    manifest::recover(conn, &existing.document, &local.status.selection, false)?,
                    None,
                ),
                Recovery::Options | Recovery::Selected(_, _) => {
                    let (plan, selection) = manifest::recovery_options(
                        conn,
                        &existing.document,
                        &local.status.selection,
                    )?;
                    (plan, Some(selection))
                }
            };
            let token = crate::domain::hex_digest(
                &revision_token
                    .chain_update(plan.fingerprint.as_bytes())
                    .chain_update(plan.added.to_be_bytes())
                    .chain_update(plan.pending.to_be_bytes())
                    .chain_update(plan.duplicates.to_be_bytes())
                    .chain_update(plan.unavailable.to_be_bytes())
                    .finalize(),
            );
            if let Some(expected) = preview_id {
                if expected != token || (plan.added == 0 && plan.pending == 0) {
                    return Err(CHANGED.into());
                }
                // Recovery is a read from the provider. Preserve any pending local
                // edits but do not schedule an upload just because we imported.
                let dirty: bool = conn
                    .query_row(
                        "SELECT dirty FROM personal_sync WHERE singleton=1",
                        [],
                        |row| row.get(0),
                    )
                    .map_err(|_| STORAGE)?;
                match request {
                    Recovery::Selected(_, slots) => {
                        plan = manifest::recover_selected(
                            conn,
                            selection.take().ok_or(CHANGED)?,
                            slots,
                        )?;
                    }
                    Recovery::All(_) => {
                        let actual = manifest::recover(
                            conn,
                            &existing.document,
                            &local.status.selection,
                            true,
                        )?;
                        if actual.fingerprint != plan.fingerprint
                            || actual.added != plan.added
                            || actual.pending != plan.pending
                            || actual.unavailable != plan.unavailable
                        {
                            return Err(CHANGED.into());
                        }
                    }
                    Recovery::Options => return Err(CHANGED.into()),
                }
                guard(conn, &local, client.session(), &lease)?;
                conn.execute(
                    "UPDATE personal_sync SET revision=revision+1,dirty=?1 WHERE singleton=1",
                    [dirty],
                )
                .map_err(|_| STORAGE)?;
            }
            lease.check()?;
            Ok(PersonalRecoveryOptions {
                preview: PersonalRecovery {
                    added: plan.added,
                    pending: plan.pending,
                    duplicates: plan.duplicates,
                    unavailable: plan.unavailable,
                    titles: plan.titles,
                    preview_id: token,
                },
                choices: selection.map(|review| review.choices).unwrap_or_default(),
            })
        },
    )
}

pub fn run(
    db: &str,
    revision: i64,
    approved_url: String,
    trigger: PersonalTrigger,
    wifi: bool,
    reader: Option<PersonalReader>,
) -> Result<PersonalStatus, String> {
    let lease = Lease::enter(db)?;
    let local = transaction(db, Deferred, |conn| read(conn, Some(revision)))?;
    if local.status.url != approved_url {
        return Err(CHANGED.into());
    }
    let prefs = local.status.selection;
    let reader = reader.filter(|_| prefs.reader);
    if prefs.reader && reader.is_none_or(|value| !value.valid()) {
        return Err(INVALID.into());
    }
    if trigger != PersonalTrigger::Manual {
        let due = match trigger {
            PersonalTrigger::Launch => prefs.launch,
            PersonalTrigger::Change => {
                prefs.changes
                    && (local.status.pending || reader != local.baseline)
                    && now()?.saturating_sub(local.status.last_synced_ms) >= 60_000
            }
            PersonalTrigger::Manual => false,
        };
        if !due || (prefs.wifi && !wifi) {
            return Ok(local.status);
        }
    }
    if !local.status.connected {
        return Err(ACCOUNT.into());
    }
    let mut client = providers::Client::open(db, &local, &lease)?;
    let (outgoing, bookmarks) = transaction(db, Deferred, |conn| {
        guard(conn, &local, client.session(), &lease)?;
        let base = prefs
            .chapters
            .then(|| bookmarks::Baseline::load(conn, &local, &client))
            .transpose()?;
        Ok((capture(conn, &prefs)?, base))
    })?;
    lease.check()?;
    let mut existing = client.fetch()?;
    lease.check()?;
    let (mut combined, settings) = merge::combine(
        &existing.document,
        outgoing.document.clone(),
        reader,
        local.baseline,
    )?;
    let marks = bookmarks
        .map(|base| base.plan(&outgoing.document, &existing.document, &mut combined))
        .transpose()?;
    let input_still_current = |conn: &Connection| -> Result<(), String> {
        guard(conn, &local, client.session(), &lease)?;
        if capture(conn, &prefs)? != outgoing {
            return Err(CHANGED.into());
        }
        lease.check()
    };
    if existing.version.is_none() || combined != existing.document {
        let stamp = now()?.max(existing.version.unwrap_or_default().saturating_add(1));
        combined["timestamp"] = json!(stamp);
        // Keep the original account's identifier out of the public device label.
        combined["deviceId"] = json!("Omnira");
        transaction(db, Deferred, input_still_current)?;
        client.save(&combined, existing.version, stamp)?;
    }
    drop(combined);
    transaction(db, Immediate, |conn| {
        input_still_current(conn)?;
        if let Some(plan) = marks {
            plan.prepare_local(conn, &mut existing.document)?;
        }
        let mut applied = manifest::apply(conn, &existing.document, &prefs)?;
        if prefs.tracking {
            applied = applied.saturating_add(import_links(conn, &existing.document)?);
        }
        let settings = settings.map(PersonalReader::for_omnira);
        let baseline = settings
            .map(|value| serde_json::to_string(&value))
            .transpose()
            .map_err(|_| INVALID)?;
        lease.check()?;
        conn.execute(
            "UPDATE personal_sync SET revision=revision+1,dirty=0,last_sync=?1,applied=?2,reader_base=?3
             WHERE singleton=1", params![now()?,applied,baseline],
        ).map_err(|_| STORAGE)?;
        let mut view = read(conn, None)?.status;
        view.reader = settings.filter(|next| Some(*next) != reader);
        Ok(view)
    })
}

#[cfg(test)]
mod tests;
