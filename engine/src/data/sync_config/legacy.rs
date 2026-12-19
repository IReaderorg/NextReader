//! Decode the retired String preference without treating a partial project
//! as permission to use a different key or destination.
use super::{FEATURE_KEY, LocalSettings, Profile, STORAGE, State, SyncProject, input};
use rusqlite::Connection;
use serde_json::{Map, Value};
use std::borrow::Cow;

fn local(data: &Map<String, Value>) -> LocalSettings {
    let value =
        |name: &str, default: bool| data.get(name).and_then(Value::as_bool).unwrap_or(default);
    let number = |name: &str, low: i64, high: i64, default: i64| {
        data.get(name)
            .and_then(Value::as_i64)
            .unwrap_or(default)
            .clamp(low, high) as u32
    };
    LocalSettings {
        auto_backup_enabled: value("autoBackupEnabled", false),
        backup_interval_hours: number("backupIntervalHours", 6, 168, 24),
        max_local_backups: number("maxLocalBackups", 1, 30, 5),
        include_covers: value("includeCovers", true),
        wifi_sync_enabled: value("wifiSyncEnabled", false),
        wifi_sync_port: number("wifiSyncPort", 1024, 65535, 18787),
    }
}

fn profile(data: &Map<String, Value>) -> (Profile, bool) {
    let mut profile = Profile::default();
    let mut complete = true;
    let field = |key: &str| match data.get(key) {
        Some(Value::String(value)) => Some(value.trim()),
        Some(_) => None,
        None => Some(""),
    };
    for role in SyncProject::ALL {
        let (url, key) = if role == SyncProject::Single {
            (field("supabaseUrl"), field("supabaseAnonKey"))
        } else {
            (
                field(&format!("{}Url", role.key())),
                field(&format!("{}Key", role.key())),
            )
        };
        match (url, key) {
            (Some(""), Some("")) => {}
            (Some(url), Some(key)) => match input::pair(role, url, key) {
                Ok(pair) => {
                    profile.projects.insert(role, pair);
                }
                Err(_) => complete = false,
            },
            _ => complete = false,
        }
    }
    for (name, target) in [
        ("communityProxyUrl", &mut profile.proxy),
        ("pluginRepoUrl", &mut profile.plugin),
    ] {
        match field(name).and_then(|value| input::link(value).ok()) {
            Some(url) => *target = url,
            None => complete = false,
        }
    }
    (profile, complete)
}

pub(in crate::data) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    let mut state = State::read(conn)?;
    let duplicate = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM feature_imports WHERE name=?1 AND from_sqlite=1)",
            [FEATURE_KEY],
            |row| row.get::<_, bool>(0),
        )
        .map_err(|_| STORAGE)?;
    let data = (raw.len() <= input::MAX_BYTES)
        .then(|| serde_json::from_str::<Map<String, Value>>(raw).ok())
        .flatten();
    let mut complete = false;
    if let Some(data) = data {
        let (profile, valid) = profile(&data);
        let local = local(&data);
        if duplicate {
            // The first (Flutter-prefixed) spelling wins. Conflicting
            // snapshots require an explicit choice before any service call.
            complete =
                valid && profile == state.profile && local == state.local && !state.requires_review;
        } else {
            if !profile.projects.is_empty() || !valid {
                state.profile.projects = profile.projects;
            }
            if !profile.proxy.is_empty() {
                state.profile.proxy = profile.proxy;
            }
            if !profile.plugin.is_empty() {
                state.profile.plugin = profile.plugin;
            }
            state.local = local;
            complete = valid;
        }
    }
    // A valid first platform snapshot may arrive after an invalid build
    // bootstrap. A second spelling can only preserve or increase caution.
    state.requires_review = !complete;
    state.write(conn, super::Write::All)?;
    Ok(complete)
}

/// The typed tables retain usable rows. A malformed original may contain
/// credentials, so recovery metadata never stores raw project input.
pub(in crate::data) fn recovery_json(_json: &str) -> Cow<'_, str> {
    Cow::Borrowed("\"{}\"")
}
