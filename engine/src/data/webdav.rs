//! One-shot native transfers. No credentials in preferences, handles or errors.
use super::{
    backup,
    restore::{PreparedRestore, RestorePreview},
    service_http,
};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use std::{
    fs::File,
    io::{self, Seek},
    path::Path,
    sync::Mutex,
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

mod manifest;
pub(super) use manifest::{ManifestClient, manifest_url};

const INVALID: &str = "webdav.invalid";
const FAILED: &str = "webdav.failed";
const BUSY: &str = "webdav.busy";
const UNCERTAIN: &str = "webdav.uncertain";
const EXPIRED: &str = "webdav.expired";
const TTL: Duration = Duration::from_secs(600);

struct Ticket {
    db: String,
    token: String,
    preview: String,
    file: File,
    created: Instant,
}

// Bound disk usage and reject concurrent transfers without queueing credentials.
static SESSION: Mutex<Option<Ticket>> = Mutex::new(None);
static TARGET: Mutex<Option<(String, Instant)>> = Mutex::new(None);

fn random() -> Result<String, String> {
    let mut bytes = [0; 16];
    getrandom::fill(&mut bytes).map_err(|_| FAILED)?;
    Ok(format!("{:032x}", u128::from_be_bytes(bytes)))
}

fn address(raw: &str) -> Result<String, String> {
    let Some(rest) = raw.strip_prefix("https://") else {
        return Err(INVALID.into());
    };
    if raw.len() > 4096
        || raw.contains(['?', '#', '\\'])
        || rest.starts_with('/')
        || rest.split('/').next().is_none_or(|host| host.contains('@'))
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(INVALID.into());
    }
    let url =
        nextreader_source_host::policy::validate_public_https_url(raw).map_err(|_| INVALID)?;
    Ok(url.to_string())
}

pub fn source(url: &str) -> Result<String, String> {
    let url = address(url)?;
    if !url.ends_with(".nrb") {
        return Err(INVALID.into());
    }
    Ok(url)
}

pub fn target(folder: &str) -> Result<String, String> {
    let folder = address(folder)?;
    let url = source(&format!(
        "{}/NextReader-{}.nrb",
        folder.trim_end_matches('/'),
        random()?
    ))?;
    *TARGET.lock().map_err(|_| FAILED)? = Some((url.clone(), Instant::now()));
    Ok(url)
}

fn authorization(username: &str, password: String) -> Result<Zeroizing<String>, String> {
    let password = Zeroizing::new(password);
    if username.is_empty()
        || username.len() > 256
        || username.contains(':')
        || password.is_empty()
        || password.len() > 2048
        || username
            .chars()
            .chain(password.chars())
            .any(char::is_control)
    {
        return Err(INVALID.into());
    }
    let raw = Zeroizing::new(format!("{username}:{}", password.as_str()));
    let mut header = Zeroizing::new(String::from("Basic "));
    STANDARD.encode_string(raw.as_bytes(), &mut header);
    Ok(header)
}

pub fn upload(
    db: &str,
    url: &str,
    username: &str,
    password: String,
    approved: bool,
) -> Result<(), String> {
    let auth = authorization(username, password)?;
    if !approved || source(url)? != url {
        return Err(INVALID.into());
    }
    let _guard = SESSION.try_lock().map_err(|_| BUSY)?;
    {
        let mut target = TARGET.lock().map_err(|_| FAILED)?;
        if !target
            .as_ref()
            .is_some_and(|(issued, at)| issued == url && at.elapsed() < TTL)
        {
            return Err(EXPIRED.into());
        }
        *target = None;
    }
    let file = backup::export_file(db).map_err(|_| FAILED)?;
    let size = file.metadata().map_err(|_| FAILED)?.len();
    if size == 0 || size > backup::MAX_FILE as u64 {
        return Err(FAILED.into());
    }
    // A dropped connection after PUT is ambiguous. Never retry or clean up
    // remotely. Only 201 Created acknowledges a new resource.
    let response = service_http::send(
        "PUT",
        url,
        &[
            ("Authorization", auth.as_str()),
            ("If-None-Match", "*"),
            ("Content-Type", "application/octet-stream"),
        ],
        Some((Box::new(file), size)),
        16 * 1024,
    )
    .map_err(|_| UNCERTAIN)?;
    match response.status {
        201 => Ok(()),
        300..=499 => Err(FAILED.into()),
        _ => Err(UNCERTAIN.into()),
    }
}

pub fn preview(
    db: &str,
    url: &str,
    username: &str,
    password: String,
    approved: bool,
) -> Result<RestorePreview, String> {
    let auth = authorization(username, password)?;
    if !approved || source(url)? != url {
        return Err(INVALID.into());
    }
    let mut session = SESSION.try_lock().map_err(|_| BUSY)?;
    if session
        .as_ref()
        .is_some_and(|ticket| ticket.created.elapsed() < TTL)
    {
        return Err(BUSY.into());
    }
    *session = None;
    let mut response = service_http::send(
        "GET",
        url,
        &[("Authorization", auth.as_str())],
        None,
        backup::MAX_FILE,
    )
    .map_err(|_| FAILED)?;
    drop(auth);
    if response.status != 200 {
        return Err(FAILED.into());
    }
    let folder = Path::new(db).parent().ok_or(FAILED)?;
    let mut file = tempfile::tempfile_in(folder).map_err(|_| FAILED)?;
    let size = io::copy(&mut response.body, &mut file).map_err(|_| FAILED)?;
    if size == 0
        || size > backup::MAX_FILE as u64
        || response
            .content_length
            .is_some_and(|expected| size != expected)
    {
        return Err(FAILED.into());
    }
    file.rewind().map_err(|_| FAILED)?;
    let mut plan = PreparedRestore::read(file.try_clone().map_err(|_| FAILED)?, false)
        .and_then(|input| input.preview(db))
        .map_err(|_| FAILED)?;
    file.rewind().map_err(|_| FAILED)?;
    let token = random()?;
    *session = Some(Ticket {
        db: db.to_owned(),
        token: token.clone(),
        preview: plan.preview_id,
        file,
        created: Instant::now(),
    });
    plan.preview_id = token;
    Ok(plan)
}

pub fn finish(db: &str, preview_id: &str, apply: bool) -> Result<(), String> {
    let mut session = SESSION.try_lock().map_err(|_| BUSY)?;
    if !session
        .as_ref()
        .is_some_and(|ticket| ticket.db == db && ticket.token == preview_id)
    {
        return Err(EXPIRED.into());
    }
    let ticket = session.take().ok_or(EXPIRED)?;
    if !apply {
        return Ok(());
    }
    if ticket.created.elapsed() >= TTL {
        return Err(EXPIRED.into());
    }
    PreparedRestore::read(ticket.file, false)
        .and_then(|input| input.confirm(db, &ticket.preview))
        .and_then(|approved| approved.apply())
        .map(|_| ())
        .map_err(|_| EXPIRED.into())
}
