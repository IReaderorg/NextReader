//! Sync project ownership, account routing and local backup preferences.
//! Settings views omit public keys. Only explicit export and engine-owned
//! service adapters can read them. Sessions live in the vault.
mod input;
mod legacy;
mod persistence;

use super::{feature_preferences, sqlite::SqliteLibrary};
use crate::domain::sync_config::{
    SyncConfigView, SyncConnections, SyncDefaults, SyncProject, SyncProjectInput, SyncSettingsPatch,
};
pub(crate) use input::origin;
pub(super) use input::pair as project_pair;

pub(super) fn imported_personal(text: &str) -> Result<SyncProjectInput, String> {
    let profile = input::imported(text)?;
    profile
        .effective(SyncProject::Auth)
        .cloned()
        .ok_or_else(|| INVALID.into())
}
pub(super) use legacy::{import_legacy, recovery_json};
use rusqlite::{Connection, TransactionBehavior};
use std::collections::BTreeMap;

pub(super) const FEATURE_KEY: &str = "syncConfig.v1";
const INVALID: &str = "syncConfig.invalid";
const STALE: &str = "syncConfig.stale";
const STORAGE: &str = "syncConfig.storage";
const REVIEW: &str = "syncConfig.review";
const UNCONFIGURED: &str = "syncConfig.unconfigured";

#[derive(Default, Eq, PartialEq)]
struct Profile {
    projects: BTreeMap<SyncProject, SyncProjectInput>,
    proxy: String,
    plugin: String,
}

impl Profile {
    fn effective(&self, role: SyncProject) -> Option<&SyncProjectInput> {
        self.projects
            .get(&role)
            .or_else(|| {
                if role == SyncProject::Analytics {
                    self.projects.get(&SyncProject::Auth)
                } else {
                    None
                }
            })
            .or_else(|| self.projects.get(&SyncProject::Single))
    }
}

#[derive(Eq, PartialEq)]
struct LocalSettings {
    auto_backup_enabled: bool,
    backup_interval_hours: u32,
    max_local_backups: u32,
    include_covers: bool,
    wifi_sync_enabled: bool,
    wifi_sync_port: u32,
}

impl LocalSettings {
    fn validate(&self) -> Result<(), String> {
        if !(6..=168).contains(&self.backup_interval_hours)
            || !(1..=30).contains(&self.max_local_backups)
            || !(1024..=65535).contains(&self.wifi_sync_port)
        {
            return Err(INVALID.into());
        }
        Ok(())
    }

    fn apply(&mut self, patch: SyncSettingsPatch) -> Result<(), String> {
        self.auto_backup_enabled = patch
            .auto_backup_enabled
            .unwrap_or(self.auto_backup_enabled);
        self.backup_interval_hours = patch
            .backup_interval_hours
            .unwrap_or(self.backup_interval_hours);
        self.max_local_backups = patch.max_local_backups.unwrap_or(self.max_local_backups);
        self.include_covers = patch.include_covers.unwrap_or(self.include_covers);
        self.wifi_sync_enabled = patch.wifi_sync_enabled.unwrap_or(self.wifi_sync_enabled);
        self.wifi_sync_port = patch.wifi_sync_port.unwrap_or(self.wifi_sync_port);
        self.validate()
    }
}

struct State {
    revision: i64,
    defaults_applied: bool,
    requires_review: bool,
    profile: Profile,
    local: LocalSettings,
}

impl State {
    fn view(&self) -> SyncConfigView {
        let single = self.profile.projects.get(&SyncProject::Single);
        let url = |role| {
            self.profile
                .effective(role)
                .filter(|_| !self.requires_review)
                .map(|p| p.url.clone())
        };
        let auth_url = url(SyncProject::Auth);
        SyncConfigView {
            revision: self.revision,
            single_url: single.map(|p| p.url.clone()).unwrap_or_default(),
            has_single_key: single.is_some(),
            configured: auth_url.is_some(),
            has_overrides: self
                .profile
                .projects
                .keys()
                .any(|key| *key != SyncProject::Single),
            requires_review: self.requires_review,
            auth_url,
            reading_url: url(SyncProject::Reading),
            library_url: url(SyncProject::Library),
            auto_backup_enabled: self.local.auto_backup_enabled,
            backup_interval_hours: self.local.backup_interval_hours,
            max_local_backups: self.local.max_local_backups,
            include_covers: self.local.include_covers,
            wifi_sync_enabled: self.local.wifi_sync_enabled,
            wifi_sync_port: self.local.wifi_sync_port,
        }
    }

    fn ready(&self) -> Result<&Profile, String> {
        if self.requires_review {
            return Err(REVIEW.into());
        }
        Ok(&self.profile)
    }

    fn replace(&mut self, profile: Profile) {
        self.profile.projects = profile.projects;
        if !profile.proxy.is_empty() {
            self.profile.proxy = profile.proxy;
        }
        self.requires_review = false;
        self.defaults_applied = true;
    }
}

/// Read only the local cover preference from the archive's own snapshot.
pub(super) fn include_covers_in(conn: &Connection) -> Result<bool, String> {
    conn.query_row(
        "SELECT include_covers=1 FROM sync_configuration WHERE singleton=1",
        [],
        |row| row.get(0),
    )
    .map_err(|_| STORAGE.into())
}

/// The caller holds a transaction. Check the approved configuration before
/// reading project material or replacing any account credentials.
pub(super) fn check_revision_in(conn: &Connection, revision: i64) -> Result<(), String> {
    let current = conn
        .query_row(
            "SELECT revision FROM sync_configuration WHERE singleton=1",
            [],
            |row| row.get::<_, i64>(0),
        )
        .map_err(|_| STORAGE)?;
    if current != revision {
        return Err(STALE.into());
    }
    Ok(())
}

fn transaction<T>(
    db: &str,
    behavior: TransactionBehavior,
    revision: Option<i64>,
    operation: impl FnOnce(&Connection, State) -> Result<T, String>,
) -> Result<T, String> {
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let txn = store
        .connection()
        .transaction_with_behavior(behavior)
        .map_err(|_| STORAGE)?;
    if let Some(expected) = revision {
        check_revision_in(&txn, expected)?;
    }
    let state = State::read(&txn)?;
    let result = operation(&txn, state)?;
    txn.commit().map_err(|_| STORAGE)?;
    Ok(result)
}

enum Write {
    Local,
    All,
}

fn edit(
    db: &str,
    revision: i64,
    scope: Write,
    change: impl FnOnce(&mut State) -> Result<(), String>,
) -> Result<SyncConfigView, String> {
    transaction(
        db,
        TransactionBehavior::Immediate,
        Some(revision),
        |conn, mut state| {
            change(&mut state)?;
            feature_preferences::mark_active(conn, FEATURE_KEY).map_err(|_| STORAGE)?;
            state.write(conn, scope)?;
            Ok(state.view())
        },
    )
}

pub fn load(db: &str, defaults: Option<SyncDefaults>) -> Result<SyncConfigView, String> {
    let behavior = if defaults.is_some() {
        TransactionBehavior::Immediate
    } else {
        TransactionBehavior::Deferred
    };
    transaction(db, behavior, None, |conn, mut state| {
        let Some(defaults) = defaults else {
            return Ok(state.view());
        };
        let mut write = None;
        // A catalog can be configured independently of cloud sync. Never
        // replace a saved catalog or activate a malformed build URL.
        if state.profile.plugin.is_empty()
            && let Some(url) = defaults.plugin_repo_url.as_deref()
            && let Ok(url) = input::link(url)
            && !url.is_empty()
        {
            state.profile.plugin = url;
            write = Some(Write::Local);
        }
        if !state.defaults_applied && !state.requires_review && state.profile.projects.is_empty() {
            // A saved endpoint wins even if the build metadata is malformed.
            // Keep local settings accessible while a fresh install needs repair.
            match input::defaults(defaults) {
                Ok(profile) if profile.projects.is_empty() && profile.proxy.is_empty() => {}
                Ok(profile) => {
                    state.profile.projects = profile.projects;
                    if state.profile.proxy.is_empty() {
                        state.profile.proxy = profile.proxy;
                    }
                    state.defaults_applied = true;
                    write = Some(Write::All);
                }
                Err(_) => {
                    state.requires_review = true;
                    state.defaults_applied = true;
                    write = Some(Write::Local);
                }
            }
        }
        if let Some(scope) = write {
            state.write(conn, scope)?;
        }
        Ok(state.view())
    })
}

/// Deliberately restore only the public community bundle. Do not copy
/// a catalog or keep an unrelated proxy from the previous configuration.
pub fn restore_defaults(
    db: &str,
    revision: i64,
    defaults: SyncDefaults,
) -> Result<SyncConfigView, String> {
    let profile = input::defaults(defaults)?;
    if profile.effective(SyncProject::Auth).is_none() {
        return Err(INVALID.into());
    }
    edit(db, revision, Write::All, |state| {
        state.profile.proxy.clear();
        state.replace(profile);
        Ok(())
    })
}

pub fn update(db: &str, revision: i64, patch: SyncSettingsPatch) -> Result<SyncConfigView, String> {
    let reset_peer = patch.wifi_sync_enabled.is_some() || patch.wifi_sync_port.is_some();
    let updated = edit(db, revision, Write::Local, |state| state.local.apply(patch))?;
    if reset_peer {
        super::cloud_sync::peer::close(db);
    }
    Ok(updated)
}

/// Test only the explicitly reviewed Auth origin. Unrelated projects,
/// account sessions and the community relay are never part of this request.
pub fn probe(db: &str, revision: i64, url: &str, anon_key: Option<&str>) -> Result<(), String> {
    let url = origin(url)?;
    let target = transaction(
        db,
        TransactionBehavior::Deferred,
        Some(revision),
        |_, state| {
            if let Some(key) = anon_key {
                return input::pair(SyncProject::Auth, &url, key);
            }
            state
                .ready()?
                .effective(SyncProject::Auth)
                .filter(|row| row.url == url)
                .cloned()
                .ok_or_else(|| INVALID.into())
        },
    )?;
    let unavailable = "syncConfig.unavailable";
    let (status, data) = super::service_http::send_project_bytes(
        "GET",
        &format!("{}/auth/v1/settings", target.url),
        &[("apikey", &target.anon_key), ("Accept", "application/json")],
        None,
        64 * 1024,
        std::time::Duration::from_secs(12),
    )
    .map_err(|_| unavailable)?;
    transaction(db, TransactionBehavior::Deferred, Some(revision), |_, _| {
        Ok(())
    })?;
    if status != 200 {
        return Err(unavailable.into());
    }
    let body: serde_json::Value = serde_json::from_slice(&data).map_err(|_| unavailable)?;
    // A JSON error page from a different service is not an Auth response.
    if !body["external"].is_object() || !body["disable_signup"].is_boolean() {
        return Err(unavailable.into());
    }
    Ok(())
}

pub fn project(
    db: &str,
    revision: i64,
    url: String,
    anon_key: Option<String>,
) -> Result<SyncConfigView, String> {
    edit(db, revision, Write::All, |state| {
        let role = SyncProject::Single;
        let url = origin(&url)?;
        let key = anon_key
            .as_deref()
            .or_else(|| {
                state
                    .profile
                    .projects
                    .get(&role)
                    .filter(|saved| saved.url == url && !state.requires_review)
                    .map(|saved| saved.anon_key.as_str())
            })
            .ok_or(INVALID)?;
        let row = input::pair(role, &url, key)?;
        state.replace(Profile {
            projects: BTreeMap::from([(role, row)]),
            ..Default::default()
        });
        Ok(())
    })
}

pub fn import(db: &str, revision: i64, text: String) -> Result<SyncConfigView, String> {
    let profile = input::imported(&text)?;
    edit(db, revision, Write::All, |state| {
        state.replace(profile);
        Ok(())
    })
}

pub fn clear(db: &str, revision: i64) -> Result<SyncConfigView, String> {
    edit(db, revision, Write::All, |state| {
        state.replace(Profile::default());
        Ok(())
    })
}

pub fn export(db: &str, revision: i64) -> Result<String, String> {
    transaction(
        db,
        TransactionBehavior::Deferred,
        Some(revision),
        |_, state| {
            let project = state
                .ready()?
                .effective(SyncProject::Auth)
                .ok_or(UNCONFIGURED)?;
            Ok(
                serde_json::json!({"url":project.url,"key":project.anon_key,"version":1})
                    .to_string(),
            )
        },
    )
}

/// Resolve public client keys and session destinations for engine services.
pub fn connections(db: &str, revision: Option<i64>) -> Result<SyncConnections, String> {
    transaction(db, TransactionBehavior::Deferred, revision, |_, state| {
        let profile = state.ready()?;
        let projects: Vec<_> = SyncProject::ALL
            .into_iter()
            .filter(|role| *role != SyncProject::Single)
            .filter_map(|project| {
                profile.effective(project).map(|row| SyncProjectInput {
                    project,
                    ..row.clone()
                })
            })
            .collect();
        let auth = profile.effective(SyncProject::Auth);
        let session_projects = projects
            .iter()
            .filter(|target| auth.is_some_and(|origin| origin.url == target.url))
            .map(|target| target.project)
            .collect();
        Ok(SyncConnections {
            revision: state.revision,
            projects,
            session_projects,
            community_proxy_url: state.profile.proxy,
            plugin_repo_url: state.profile.plugin,
        })
    })
}

/// Guest selections are scoped to the currently resolved reading project.
pub(super) fn reading_origin(conn: &Connection) -> Result<Option<String>, String> {
    let state = State::read(conn)?;
    Ok(state
        .ready()?
        .effective(SyncProject::Reading)
        .map(|p| p.url.clone()))
}

/// Recheck each transfer against the current destination, including key
/// rotation or clearing the project while approval was pending.
pub(super) fn check_cloud_project(
    conn: &Connection,
    library: bool,
    signed: bool,
    url: &str,
    key: &str,
) -> Result<(), String> {
    let state = State::read(conn)?;
    let profile = state.ready()?;
    let role = if library {
        SyncProject::Library
    } else {
        SyncProject::Reading
    };
    let Some(project) = profile.effective(role) else {
        // A fresh headless caller may still supply a public pair. A local
        // HTTP service always requires a matching persisted selection.
        return if state.defaults_applied
            || !profile.projects.is_empty()
            || !url.starts_with("https://")
        {
            Err(UNCONFIGURED.into())
        } else {
            Ok(())
        };
    };
    if project.url != url
        || project.anon_key != key
        || signed && profile.effective(SyncProject::Auth).map(|p| p.url.as_str()) != Some(url)
    {
        return Err(INVALID.into());
    }
    Ok(())
}
