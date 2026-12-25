//! Same user_id / manifest / updated_at contract as IReader. A PATCH
//! must match both the observed timestamp and the authenticated subject.
use super::*;
use crate::data::service_http;
use std::time::Duration;
use url::Url;

mod legacy;

pub(super) struct Existing {
    pub document: Value,
    pub version: Option<i64>,
}

fn table(target: &SyncProjectInput) -> Result<Url, String> {
    Url::parse(&format!("{}/rest/v1/sync_manifest", target.url)).map_err(|_| INVALID.into())
}

fn request(
    method: &str,
    url: &Url,
    project: &SyncProjectInput,
    access: Option<&str>,
    payload: Option<Vec<u8>>,
    bound: usize,
) -> Result<(u16, Vec<u8>), String> {
    let auth = access.map(|token| Zeroizing::new(format!("Bearer {token}")));
    let mut headers = vec![
        ("apikey", project.anon_key.as_str()),
        ("Accept", "application/json"),
    ];
    if let Some(bearer) = &auth {
        headers.push(("Authorization", bearer.as_str()));
    }
    if payload.is_some() {
        headers.push(("Content-Type", "application/json"));
        headers.push(("Prefer", "return=representation"));
    }
    let writing = payload.is_some();
    service_http::send_project_bytes(
        method,
        url.as_str(),
        &headers,
        payload,
        bound,
        Duration::from_secs(30),
    )
    .map_err(|e| {
        match e.as_str() {
            "service.limit" => LIMIT,
            "service.invalid" => INVALID,
            _ if writing => "personal.uncertain",
            _ => NETWORK,
        }
        .to_owned()
    })
}

fn send(
    method: &str,
    url: &Url,
    project: &SyncProjectInput,
    access: Option<&str>,
    payload: Option<Vec<u8>>,
    bound: usize,
) -> Result<Value, String> {
    let writing = payload.is_some();
    let (status, data) = request(method, url, project, access, payload, bound)?;
    match status {
        200..=299 => serde_json::from_slice(&data).map_err(|_| INVALID.into()),
        401 | 403 => Err(ACCOUNT.into()),
        409 | 412 => Err(CONFLICT.into()),
        404 => Err("personal.schema".into()),
        _ if writing => Err("personal.uncertain".into()),
        _ => Err(NETWORK.into()),
    }
}

pub(super) fn probe(target: &SyncProjectInput) -> Result<(), String> {
    let mut url = table(target)?;
    url.query_pairs_mut()
        .append_pair("select", "updated_at")
        .append_pair("limit", "0");
    // Authenticated-only databases may refuse an anonymous read. The Auth
    // settings endpoint confirms the key without asking for any user rows.
    match send("GET", &url, target, None, None, 4096) {
        Ok(Value::Array(rows)) if rows.is_empty() => Ok(()),
        Err(error) if error == ACCOUNT => {
            let url =
                Url::parse(&format!("{}/auth/v1/settings", target.url)).map_err(|_| INVALID)?;
            if send("GET", &url, target, None, None, 65536)?.is_object() {
                Ok(())
            } else {
                Err(INVALID.into())
            }
        }
        Err(error) => Err(error),
        _ => Err(INVALID.into()),
    }
}

pub(super) fn fetch(
    project: &SyncProjectInput,
    session: &ProjectSession,
) -> Result<Existing, String> {
    let mut url = table(project)?;
    url.query_pairs_mut()
        .append_pair("select", "manifest,updated_at")
        .append_pair("user_id", &format!("eq.{}", session.user_id))
        .append_pair("limit", "2");
    let rows = send("GET", &url, project, Some(&session.access_token), None, MAX)?;
    let mut rows = match rows {
        Value::Array(values) => values,
        _ => return Err(INVALID.into()),
    };
    if rows.len() > 1 {
        return Err(CONFLICT.into());
    }
    let Some(mut item) = rows.pop() else {
        return Ok(Existing {
            document: json!({"version":1}),
            version: None,
        });
    };
    let version = item["updated_at"]
        .as_i64()
        .filter(|n| *n >= 0 && *n < super::super::MAX_TIME)
        .ok_or(INVALID)?;
    let document = item["manifest"].take();
    if !document.is_object()
        || document
            .get("version")
            .is_some_and(|v| v.as_u64() != Some(1))
    {
        return Err(INVALID.into());
    }
    Ok(Existing {
        document,
        version: Some(version),
    })
}

/// Only explicit recovery may consult IReader's earlier book mirror. Even a
/// valid empty manifest takes precedence over that potentially stale mirror.
pub(super) fn recover(
    project: &SyncProjectInput,
    session: &ProjectSession,
) -> Result<Existing, String> {
    if !session.valid(&project.url) || session.expiring() || project.anon_key.trim().is_empty() {
        return Err(ACCOUNT.into());
    }
    let normalized = super::project(&project.url, &project.anon_key)?;
    if normalized.url != project.url || normalized.anon_key != project.anon_key {
        return Err(INVALID.into());
    }
    let existing = fetch(project, session)?;
    if existing.version.is_some() {
        return Ok(existing);
    }
    legacy::read(project, session)
}

pub(super) fn save(
    project: &SyncProjectInput,
    session: &ProjectSession,
    document: &Value,
    previous: Option<i64>,
    stamp: i64,
) -> Result<(), String> {
    let mut url = table(project)?;
    url.query_pairs_mut().append_pair("select", "updated_at");
    let mut body = json!({"updated_at": stamp});
    let method = if let Some(previous) = previous {
        url.query_pairs_mut()
            .append_pair("user_id", &format!("eq.{}", session.user_id))
            .append_pair("updated_at", &format!("eq.{previous}"));
        "PATCH"
    } else {
        body["user_id"] = json!(session.user_id);
        "POST"
    };
    body["manifest"] = document.clone();
    let bytes = serde_json::to_vec(&body).map_err(|_| INVALID)?;
    if bytes.len() > MAX - 1024 {
        return Err(LIMIT.into());
    }
    let rows = send(
        method,
        &url,
        project,
        Some(&session.access_token),
        Some(bytes),
        4096,
    )?;
    if rows
        .as_array()
        .is_none_or(|rows| rows.len() != 1 || rows[0]["updated_at"].as_i64() != Some(stamp))
    {
        return Err(CONFLICT.into());
    }
    Ok(())
}
