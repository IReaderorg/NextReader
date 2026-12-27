//! Drive appDataFolder transport. Callers supply only a file identifier.
//! Never follow provider redirects or pass a bearer token to a supplied URL.
use super::{
    AUTHORIZATION, DENIED, DrivePreview, INVALID, LIMIT, RESPONSE, STALE, STORAGE,
    account::Session, identifier, random_id, service_error, transfer::Transfer, visible_ascii,
};
use crate::data::{backup, service_http};
use crate::domain::{
    drive::{DriveBackupChoice, DriveFile},
    hex_digest, valid_position_revision,
};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::fs::File;
use std::io::{Cursor, Read, Write};
use std::path::Path;
use time::{OffsetDateTime, format_description::well_known::Rfc3339};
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

fn validate_id(id: &str, revision: Option<&str>) -> Result<(), String> {
    if identifier(id, 256) && revision.is_none_or(valid_position_revision) {
        Ok(())
    } else {
        Err(INVALID.into())
    }
}

fn file_status(status: u16, allowed: &[u16], reviewed: bool) -> Result<(), String> {
    if reviewed && matches!(status, 404 | 410) {
        return Err(STALE.into());
    }
    require(status, allowed)
}

fn get_json<T: serde::de::DeserializeOwned>(
    url: &str,
    account: &Session,
    reviewed: bool,
) -> Result<T, String> {
    let (status, data) = service_http::send_bytes(
        "GET",
        url,
        &[("Authorization", account.bearer.as_str())],
        None,
        JSON_LIMIT,
    )
    .map_err(service_error)?;
    file_status(status, &[200], reviewed)?;
    serde_json::from_slice(&data).map_err(|_| RESPONSE.into())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RemoteFile {
    #[serde(flatten)]
    file: DriveFile,
    size: Option<String>,
    modified_time: Option<String>,
    version: Option<String>,
    sha256_checksum: Option<String>,
}

impl RemoteFile {
    fn choice(&self, account: &[u8; 32]) -> Result<DriveBackupChoice, String> {
        let decimal = |text: &str| {
            if text.len() > 20 || !text.bytes().all(|b| b.is_ascii_digit()) {
                return Err(RESPONSE);
            }
            text.parse::<u64>().map_err(|_| RESPONSE)
        };
        let bytes = self
            .size
            .as_deref()
            .map(decimal)
            .transpose()?
            .map(|n| i64::try_from(n).map_err(|_| RESPONSE))
            .transpose()?;
        if let Some(version) = &self.version {
            decimal(version)?;
        }
        let modified_at_ms = self
            .modified_time
            .as_deref()
            .map(|text| {
                if text.len() > 64 {
                    return Err(RESPONSE);
                }
                let stamp = OffsetDateTime::parse(text, &Rfc3339).map_err(|_| RESPONSE)?;
                i64::try_from(stamp.unix_timestamp_nanos().div_euclid(1_000_000))
                    .map_err(|_| RESPONSE)
            })
            .transpose()?;
        if self
            .sha256_checksum
            .as_deref()
            .is_some_and(|s| !valid_position_revision(s))
        {
            return Err(RESPONSE.into());
        }
        // Keep the provider's full timestamp precision, version and optional
        // digest inside the opaque revision. Missing fields are distinct.
        let mut hash = Sha256::new()
            .chain_update(b"nextreader/drive/backup-choice/v1\0")
            .chain_update(account);
        for field in [
            Some(&self.file.id),
            Some(&self.file.name),
            self.size.as_ref(),
            self.modified_time.as_ref(),
            self.version.as_ref(),
            self.sha256_checksum.as_ref(),
        ] {
            if let Some(text) = field {
                hash.update([1]);
                hash.update((text.len() as u32).to_be_bytes());
                hash.update(text.as_bytes());
            } else {
                hash.update([0]);
            }
        }
        Ok(DriveBackupChoice {
            file: self.file.clone(),
            modified_at_ms,
            bytes,
            revision: hex_digest(&hash.finalize()),
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Page {
    files: Vec<RemoteFile>,
    next_page_token: Option<String>,
}

pub fn list(db: &str) -> Result<Vec<DriveFile>, String> {
    let session = Session::load(db)?;
    list_files(db, &session, "nextPageToken,files(id,name)", |row| {
        Ok(row.file)
    })
}

pub fn backup_choices(db: &str) -> Result<Vec<DriveBackupChoice>, String> {
    let session = Session::load(db)?;
    let account = session.manifest_binding(db)?;
    list_files(
        db,
        &session,
        "nextPageToken,files(id,name,size,modifiedTime,version,sha256Checksum)",
        |row| row.choice(&account),
    )
}

fn list_files<T>(
    db: &str,
    session: &Session,
    fields: &str,
    project: impl Fn(RemoteFile) -> Result<T, String>,
) -> Result<Vec<T>, String> {
    let mut seen = HashSet::new();
    let mut ids = HashSet::new();
    let mut files = Vec::new();
    let mut next = None::<String>;
    for _ in 0..32 {
        let mut request = Url::parse(FILES).map_err(|_| INVALID)?;
        request.query_pairs_mut().extend_pairs([
            ("spaces", "appDataFolder"),
            ("fields", fields),
            ("q", "trashed = false"),
            ("pageSize", "100"),
            ("orderBy", "modifiedTime desc"),
        ]);
        if let Some(token) = next.take() {
            request.query_pairs_mut().append_pair("pageToken", &token);
        }
        let page: Page = get_json(request.as_str(), session, false)?;
        Session::verify(db, &session.fingerprint)?;
        if page.files.len() > 100 {
            return Err(LIMIT.into());
        }
        for row in page.files {
            let file = &row.file;
            if identifier(&file.id, 256) && valid_name(&file.name) && ids.insert(file.id.clone()) {
                if files.len() >= 2048 {
                    return Err(LIMIT.into());
                }
                files.push(project(row)?);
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
    #[serde(flatten)]
    entry: RemoteFile,
    spaces: Vec<String>,
    trashed: bool,
}

// A pasted bearer may have a broader scope than drive.appdata. Re-check the
// file's actual space before a destructive action or reading private bytes.
fn metadata(
    db: &str,
    id: &str,
    session: &Session,
    revision: Option<&str>,
) -> Result<RemoteFile, String> {
    let extra = if revision.is_some() {
        ",modifiedTime,version,sha256Checksum"
    } else {
        ""
    };
    let url = format!("{FILES}/{id}?fields=id,name,spaces,trashed,size{extra}");
    let file: Metadata = get_json(&url, session, revision.is_some())?;
    Session::verify(db, &session.fingerprint)?;
    if file.spaces != ["appDataFolder"] {
        return Err(DENIED.into());
    }
    if file.entry.file.id != id || file.trashed || !valid_name(&file.entry.file.name) {
        return Err(if revision.is_some() { STALE } else { DENIED }.into());
    }
    if let Some(expected) = revision {
        let account = session.manifest_binding(db)?;
        if file.entry.choice(&account)?.revision != expected {
            return Err(STALE.into());
        }
    }
    Ok(file.entry)
}

pub fn delete(db: &str, file_id: &str) -> Result<(), String> {
    delete_file(db, file_id, None)
}

pub fn delete_choice(db: &str, file_id: &str, revision: &str) -> Result<(), String> {
    delete_file(db, file_id, Some(revision))
}

fn delete_file(db: &str, file_id: &str, revision: Option<&str>) -> Result<(), String> {
    validate_id(file_id, revision)?;
    let session = Session::load(db)?;
    // This is a preflight check. A provider version is not an HTTP condition
    // and a remote edit can still race the subsequent DELETE.
    metadata(db, file_id, &session, revision)?;
    let url = format!("{FILES}/{file_id}");
    let (status, _) = service_http::send_bytes(
        "DELETE",
        &url,
        &[("Authorization", session.bearer.as_str())],
        None,
        4096,
    )
    .map_err(service_error)?;
    file_status(status, &[200, 204], revision.is_some())?;
    Session::verify(db, &session.fingerprint)
}

pub fn preview(db: &str, file_id: &str, transfer: &str) -> Result<DrivePreview, String> {
    preview_file(db, file_id, transfer, None)
}

pub fn preview_choice(
    db: &str,
    file_id: &str,
    transfer: &str,
    revision: &str,
) -> Result<DrivePreview, String> {
    preview_file(db, file_id, transfer, Some(revision))
}

fn preview_file(
    db: &str,
    file_id: &str,
    transfer: &str,
    revision: Option<&str>,
) -> Result<DrivePreview, String> {
    validate_id(file_id, revision)?;
    let job = Transfer::start(db, transfer)?;
    let session = Session::load(db)?;
    let description = metadata(db, file_id, &session, revision);
    job.check()?;
    let description = description?;
    let mismatch = if revision.is_some() { STALE } else { RESPONSE };
    let mut checksum = description
        .sha256_checksum
        .filter(|_| revision.is_some())
        .map(|expected| (Sha256::new(), expected));
    let size = description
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
    file_status(response.status, &[200], revision.is_some())?;
    if let (Some(a), Some(b)) = (size, response.content_length)
        && a != b
    {
        return Err(mismatch.into());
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
        if let Some((hash, _)) = &mut checksum {
            hash.update(&buf[..count]);
        }
        file.write_all(&buf[..count]).map_err(|_| STORAGE)?;
    }
    if expected.is_some_and(|size| size != length) {
        return Err(mismatch.into());
    }
    if let Some((hash, expected)) = checksum
        && hex_digest(&hash.finalize()) != expected
    {
        return Err(STALE.into());
    }
    if revision.is_some() {
        // The metadata may have changed during the transfer, even at the
        // same byte length. Never stage a ticket for a superseded selection.
        drop(reader);
        job.check()?;
        Session::verify(db, &session.fingerprint)?;
        let current = metadata(db, file_id, &session, revision);
        job.check()?;
        current?;
    }
    file.flush().map_err(|_| STORAGE)?;
    job.stage(file, session)
}

pub fn upload(db: &str, transfer: &str) -> Result<DriveFile, String> {
    upload_file(db, transfer, None)
}

pub fn upload_checked(db: &str, transfer: &str, revision: i64) -> Result<DriveFile, String> {
    upload_file(db, transfer, Some(revision))
}

fn upload_file(db: &str, transfer: &str, revision: Option<i64>) -> Result<DriveFile, String> {
    let job = Transfer::start(db, transfer)?;
    let session = match revision {
        Some(expected) => Session::load_checked(db, expected)?,
        None => Session::load(db)?,
    };
    job.check()?;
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
