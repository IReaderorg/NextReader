//! Public Community operations against local HTTP, a temporary database and
//! the production device codec. No environment credentials or external I/O.
use super::*;
use crate::{
    data::{
        credentials,
        service_fixture::{Received, Reply, json, provider, provider_with},
        sync_config,
    },
    domain::{
        community::*,
        sync_config::{SyncDefaults, SyncProject, SyncProjectInput},
    },
};
use serde_json::{Value, json as value};
use std::collections::HashMap;

mod account;
mod content;
#[path = "reading/donation_tests.rs"]
mod donation_tests;
mod forms;
mod glossary;
mod profile_activity;
mod store;

const AUTH: &str = "https://auth.example";
const OTHER: &str = "https://public.example";
const WIDGET: &str = "https://discord.com";
const CATALOG: &str = "https://plugins.example";
const SESSION: &str = "synthetic-user-session";
const USER: &str = "reader-7";
const PUBLIC_KEY: &str = "synthetic-public-key";
const PROFILE: &str = r#"[{"id":"reader-7","username":"Reader","display_name":"Núria","spirit_stones":14,"level":3}]"#;

struct Library {
    _dir: tempfile::TempDir,
    db: String,
    #[cfg(not(target_os = "windows"))]
    slot: String,
}
impl Drop for Library {
    fn drop(&mut self) {
        crate::data::sqlite::evict_path(&self.db);
        #[cfg(not(target_os = "windows"))]
        credentials::device::release_slot(&self.slot);
    }
}

fn library(projects: &[(SyncProject, &str, &str)]) -> Library {
    let dir = tempfile::tempdir().expect("library");
    let db = dir.path().join("community.sqlite").display().to_string();
    let defaults = SyncDefaults {
        projects: projects
            .iter()
            .map(|(role, url, key)| SyncProjectInput {
                project: *role,
                url: (*url).into(),
                anon_key: (*key).into(),
            })
            .collect(),
        community_proxy_url: None,
        plugin_repo_url: Some(format!("{CATALOG}/public.json")),
    };
    sync_config::load(&db, Some(defaults)).expect("settings");
    #[cfg(not(target_os = "windows"))]
    let slot = {
        use credentials::device;
        let slot = device::slot(&db).expect("slot");
        device::unlock(&db, device::create(&db).expect("key")).expect("unlock");
        slot
    };
    Library {
        _dir: dir,
        db,
        #[cfg(not(target_os = "windows"))]
        slot,
    }
}

fn project() -> Library {
    library(&[(SyncProject::Single, AUTH, PUBLIC_KEY)])
}
fn signed() -> Library {
    let lib = project();
    save(&lib.db, Some(&session(AUTH, 0)));
    lib
}

fn session(origin: &str, expires: i64) -> String {
    value!({"projectUrl":origin,"accessToken":SESSION,"refreshToken":"synthetic-refresh","userId":USER,
        "email":"reader@example.test","expiresAtMs":expires}).to_string()
}

fn save(db: &str, session: Option<&str>) {
    credentials::replace(db, credentials::KEYS[1], session.map(str::to_owned)).expect("persist")
}

fn read(db: &str) -> Option<String> {
    credentials::read(db, credentials::KEYS[1]).expect("read session")
}

fn grant() -> Reply {
    json(
        &value!({"access_token":SESSION,"refresh_token":"synthetic-refresh",
        "user":{"id":USER,"email":"reader@example.test"},"expires_in":3600})
        .to_string(),
    )
}

fn login() -> CommunityLogin {
    CommunityLogin {
        email: " reader@example.test ".into(),
        password: "  secret  ".into(),
        username: String::new(),
    }
}
fn reply(status: u16) -> Reply {
    Reply(status, b"private server diagnostic".to_vec(), None)
}
fn profile_rows(admin: bool) -> Vec<Reply> {
    vec![
        json(PROFILE),
        json("[]"),
        json(if admin { "true" } else { "false" }),
        json("[]"), // No equipped user_titles row.
    ]
}
fn body(request: &Received) -> Value {
    serde_json::from_slice(&request.bytes).expect("json body")
}
fn query(request: &Received) -> HashMap<String, String> {
    let path = request.line.split_ascii_whitespace().nth(1).expect("path");
    let (_, params) = path.split_once('?').expect("query");
    url::form_urlencoded::parse(params.as_bytes())
        .into_owned()
        .collect()
}
fn bearer(request: &Received, token: &str) {
    assert_eq!(request.headers["authorization"], format!("Bearer {token}"));
    assert!(!request.line.contains(token));
}
