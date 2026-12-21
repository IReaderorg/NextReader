//! Drive appDataFolder transport. Callers supply only a file identifier.
//! Never follow provider redirects or pass a bearer token to a supplied URL.
use super::{
    AUTHORIZATION, DENIED, DrivePreview, INVALID, LIMIT, RESPONSE, STORAGE, account::Session,
    identifier, random_id, service_error, transfer::Transfer, visible_ascii,
};
use crate::data::{backup, service_http};
use crate::domain::drive::DriveFile;
use serde::Deserialize;
use std::collections::HashSet;
use std::fs::File;
use std::io::{Cursor, Read, Write};
use std::path::Path;
use url::Url;
use zeroize::Zeroizing;

pub(super) const FILES: &str = "https://www.googleapis.com/drive/v3/files";
pub(super) const CREATE: &str = "https://www.googleapis.com/upload/drive/v3/files";
const JSON_LIMIT: usize = 256 * 1024;
const MULTIPART_LIMIT: u64 = 5_000_000;
const MEDIA: &str = "application/octet-stream";

fn require(status: u16, allowed: &[u16]) -> Result<(), String> {
    if allowed.contains(&status) {
        return Ok(());
    }
    Err(match status {
        401 => AUTHORIZATION,
        403 => DENIED,
        413 => LIMIT,
        _ => RESPONSE,
    }
    .into())
}

fn valid_name(name: &str) -> bool {
    name.len() > 4
        && name.len() <= 512
        && name.to_ascii_lowercase().ends_with(".nrb")
        && !name.chars().any(|c| {
            c.is_control() || matches!(c,'/'|'\\'|'\u{2028}'..='\u{202e}'|'\u{2066}'..='\u{2069}')
        })
}

fn validate_id(id: &str) -> Result<(), String> {
    if identifier(id, 256) {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}

fn get_json<T: serde::de::DeserializeOwned>(url: &str, account: &Session) -> Result<T, String> {
    let (status, data) = service_http::send_bytes(
        "GET",
        url,
        &[("Authorization", account.bearer.as_str())],
        None,
        JSON_LIMIT,
    )
    .map_err(service_error)?;
    require(status, &[200])?;
    serde_json::from_slice(&data).map_err(|_| RESPONSE.into())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Page {
    files: Vec<DriveFile>,
    next_page_token: Option<String>,
}

pub fn list(db: &str) -> Result<Vec<DriveFile>, String> {
    let session = Session::load(db)?;
    let mut seen = HashSet::new();
    let mut ids = HashSet::new();
    let mut files = Vec::new();
    let mut next = None::<String>;
    for _ in 0..32 {
        let mut request = Url::parse(FILES).map_err(|_| INVALID)?;
        request.query_pairs_mut().extend_pairs([
            ("spaces", "appDataFolder"),
            ("fields", "nextPageToken,files(id,name)"),
            ("q", "trashed = false"),
            ("pageSize", "100"),
            ("orderBy", "modifiedTime desc"),
        ]);
        if let Some(token) = next.take() {
            request.query_pairs_mut().append_pair("pageToken", &token);
        }
        let page: Page = get_json(request.as_str(), &session)?;
        Session::verify(db, &session.fingerprint)?;
        if page.files.len() > 100 {
            return Err(LIMIT.into());
        }
        for file in page.files {
            if identifier(&file.id, 256) && valid_name(&file.name) && ids.insert(file.id.clone()) {
                if files.len() >= 2048 {
                    return Err(LIMIT.into());
                }
                files.push(file);
            }
        }
        let Some(token) = page.next_page_token.filter(|s| !s.is_empty()) else {
            return Ok(files);
        };
        if !visible_ascii(&token, 2048) || !seen.insert(token.clone()) {
            return Err(RESPONSE.into());
        }
        next = Some(token);
    }
    Err(LIMIT.into())
}

#[derive(Deserialize)]
struct Metadata {
    id: String,
    name: String,
    spaces: Vec<String>,
    trashed: bool,
    size: Option<String>,
}

// A pasted bearer may have a broader scope than drive.appdata. Re-check the
// file's actual space before a destructive action or reading private bytes.
fn metadata(db: &str, id: &str, session: &Session) -> Result<Metadata, String> {
    let url = format!("{FILES}/{id}?fields=id,name,spaces,trashed,size");
    let file: Metadata = get_json(&url, session)?;
    Session::verify(db, &session.fingerprint)?;
    if file.id != id || file.trashed || file.spaces != ["appDataFolder"] || !valid_name(&file.name)
    {
        return Err(DENIED.into());
    }
    Ok(file)
}

pub fn delete(db: &str, file_id: &str) -> Result<(), String> {
    validate_id(file_id)?;
    let session = Session::load(db)?;
    metadata(db, file_id, &session)?;
    let url = format!("{FILES}/{file_id}");
    let (status, _) = service_http::send_bytes(
        "DELETE",
        &url,
        &[("Authorization", session.bearer.as_str())],
        None,
        4096,
    )
    .map_err(service_error)?;
    require(status, &[200, 204])?;
    Session::verify(db, &session.fingerprint)
}

pub fn preview(db: &str, file_id: &str, transfer: &str) -> Result<DrivePreview, String> {
    validate_id(file_id)?;
    let job = Transfer::start(db, transfer)?;
    let session = Session::load(db)?;
    let description = metadata(db, file_id, &session);
    job.check()?;
    let size = description?
        .size
        .map(|size| size.parse::<u64>().map_err(|_| RESPONSE))
        .transpose()?;
    if size.is_some_and(|n| n == 0 || n > backup::MAX_FILE as u64) {
        return Err(LIMIT.into());
    }
    let url = format!("{FILES}/{file_id}?alt=media");
    let result = service_http::send(
        "GET",
        &url,
        &[("Authorization", session.bearer.as_str())],
        None,
        backup::MAX_FILE,
    );
    job.check()?;
    let response = result.map_err(service_error)?;
    require(response.status, &[200])?;
    if let (Some(a), Some(b)) = (size, response.content_length)
        && a != b
    {
        return Err(RESPONSE.into());
    }
    let expected = size.or(response.content_length);
    let mut reader = job.reader(response.body, expected)?;
    let folder = Path::new(db).parent().ok_or(STORAGE)?;
    let mut file = tempfile::tempfile_in(folder).map_err(|_| STORAGE)?;
    let mut length = 0u64;
    let mut buf = [0; 64 * 1024];
    loop {
        let read = reader.read(&mut buf);
        job.check()?;
        let count = read.map_err(service_http::stream_error)?;
        if count == 0 {
            break;
        }
        length += count as u64;
        if length > backup::MAX_FILE as u64 {
            return Err(LIMIT.into());
        }
        file.write_all(&buf[..count]).map_err(|_| STORAGE)?;
    }
    if expected.is_some_and(|size| size != length) {
        return Err(RESPONSE.into());
    }
    file.flush().map_err(|_| STORAGE)?;
    job.stage(file, session)
}

pub fn upload(db: &str, transfer: &str) -> Result<DriveFile, String> {
    let job = Transfer::start(db, transfer)?;
    let session = Session::load(db)?;
    let archive = backup::export_file(db).map_err(|_| STORAGE)?;
    job.check()?;
    Session::verify(db, &session.fingerprint)?;
    let date = time::OffsetDateTime::now_utc().date();
    let file = send_upload(
        db,
        &job,
        &session,
        archive,
        format!("NextReader-{date}.nrb"),
    )?;
    Session::verify(db, &session.fingerprint)?;
    Ok(file)
}

pub(super) fn session_url(location: Option<String>) -> Result<Zeroizing<String>, String> {
    let location = Zeroizing::new(location.ok_or(RESPONSE)?);
    if !visible_ascii(&location, 8192)
        || !location.starts_with(&format!("{CREATE}?"))
        || location.contains(['#', '\\'])
    {
        return Err(RESPONSE.into());
    }
    let url = Url::parse(&location).map_err(|_| RESPONSE)?;
    let mut id = false;
    for (name, value) in url.query_pairs() {
        match name.as_ref() {
            "upload_id" if !id && visible_ascii(&value, 4096) => id = true,
            "upload_id" => return Err(RESPONSE.into()),
            "uploadType" if value != "resumable" => return Err(RESPONSE.into()),
            _ => {}
        }
    }
    if !id {
        return Err(RESPONSE.into());
    }
    Ok(location)
}

pub(super) fn send_upload(
    db: &str,
    job: &Transfer,
    session: &Session,
    archive: File,
    name: String,
) -> Result<DriveFile, String> {
    let length = archive.metadata().map_err(|_| STORAGE)?.len();
    if !(1..=backup::MAX_FILE as u64).contains(&length) {
        return Err(LIMIT.into());
    }
    let data = job.reader(archive, Some(length))?;
    let metadata = serde_json::json!({"name":name,"parents":["appDataFolder"]}).to_string();
    let auth = ("Authorization", session.bearer.as_str());
    let response = if length <= MULTIPART_LIMIT {
        let boundary = random_id()?;
        let header = format!(
            "--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{metadata}\r\n--{boundary}\r\nContent-Type: {MEDIA}\r\n\r\n"
        );
        let end = format!("\r\n--{boundary}--\r\n");
        let size = length + (header.len() + end.len()) as u64;
        let request = Cursor::new(header).chain(data).chain(Cursor::new(end));
        let content = format!("multipart/related; boundary={boundary}");
        service_http::send(
            "POST",
            &format!("{CREATE}?uploadType=multipart&fields=id"),
            &[auth, ("Content-Type", &content)],
            Some((Box::new(request), size)),
            JSON_LIMIT,
        )
    } else {
        // Keep large uploads streaming. A session URI is only valid at the
        // exact provider upload endpoint. Never replay a failed create.
        let size = metadata.len() as u64;
        let start = service_http::send(
            "POST",
            &format!("{CREATE}?uploadType=resumable&fields=id"),
            &[
                auth,
                ("Content-Type", "application/json; charset=UTF-8"),
                ("X-Upload-Content-Type", MEDIA),
                ("X-Upload-Content-Length", &length.to_string()),
            ],
            Some((Box::new(Cursor::new(metadata)), size)),
            4096,
        );
        job.check()?;
        let start = start.map_err(service_error)?;
        require(start.status, &[200, 201])?;
        let location = session_url(start.location)?;
        Session::verify(db, &session.fingerprint)?;
        service_http::send(
            "PUT",
            &location,
            &[auth, ("Content-Type", MEDIA)],
            Some((data, length)),
            JSON_LIMIT,
        )
    };
    job.check()?;
    let mut response = response.map_err(service_error)?;
    require(response.status, &[200, 201])?;
    let mut bytes = Vec::new();
    response
        .body
        .read_to_end(&mut bytes)
        .map_err(service_http::stream_error)?;
    job.check()?;
    #[derive(Deserialize)]
    struct Uploaded {
        id: String,
    }
    let file: Uploaded = serde_json::from_slice(&bytes).map_err(|_| RESPONSE)?;
    if !identifier(&file.id, 256) {
        return Err(RESPONSE.into());
    }
    Ok(DriveFile { id: file.id, name })
}
