//! Personal manifests live only in NextReader's existing Drive appDataFolder.
//! A read grants one write attempt. A failed or ambiguous attempt requires a new read.
use super::{
    account::Session,
    files::{CREATE, FILES, session_url},
    identifier,
};
use crate::data::{cloud_sync, service_http};
use serde::Deserialize;
use std::{io::Cursor, sync::Mutex};
use url::Url;

const NAME: &str = "sync_manifest.json";
const MAX: usize = 8 * 1024 * 1024;
const JSON: &str = "application/json";
const ACCOUNT: &str = "personal.account";
const INVALID: &str = "personal.invalid";
const LIMIT: &str = "personal.limit";
const NETWORK: &str = "personal.network";
const CONFLICT: &str = "personal.conflict";
const UNCERTAIN: &str = "personal.uncertain";

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
struct Metadata {
    id: String,
    name: String,
    spaces: Vec<String>,
    mime_type: String,
    trashed: bool,
    version: String,
    size: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Page {
    next_page_token: Option<String>,
    incomplete_search: Option<bool>,
    files: Vec<Metadata>,
}

enum Ticket {
    Create,
    Replace(Metadata, String),
}

pub(in crate::data) struct ManifestClient {
    db: String,
    revision: i64,
    session: Session,
    binding: [u8; 32],
    ticket: Mutex<Option<Ticket>>,
}

fn transport(error: String) -> String {
    if error == "service.limit" {
        LIMIT
    } else {
        NETWORK
    }
    .into()
}

fn require(status: u16, writing: bool) -> Result<(), String> {
    match status {
        200 => Ok(()),
        201 if writing => Ok(()),
        401 | 403 => Err(ACCOUNT.into()),
        404 | 409 | 412 | 428 => Err(CONFLICT.into()),
        413 => Err(LIMIT.into()),
        _ if writing => Err(UNCERTAIN.into()),
        _ => Err(NETWORK.into()),
    }
}

impl ManifestClient {
    pub(in crate::data) fn new(db: &str) -> Result<Self, String> {
        let revision = cloud_sync::revision(db).map_err(|_| ACCOUNT)?;
        let session = Session::load(db).map_err(|_| ACCOUNT)?;
        let binding = session.manifest_binding(db).map_err(|_| ACCOUNT)?;
        let client = Self {
            db: db.to_owned(),
            revision,
            session,
            binding,
            ticket: Mutex::new(None),
        };
        client.verify()?;
        Ok(client)
    }

    pub(in crate::data) fn binding(&self) -> [u8; 32] {
        self.binding
    }

    fn verify(&self) -> Result<(), String> {
        Session::verify(&self.db, &self.session.fingerprint).map_err(|_| ACCOUNT)?;
        if cloud_sync::revision(&self.db).map_err(|_| ACCOUNT)? != self.revision {
            return Err(CONFLICT.into());
        }
        Ok(())
    }

    fn auth(&self) -> (&'static str, &str) {
        ("Authorization", self.session.bearer.as_str())
    }

    // A user-supplied token might have broader authority. Never accept a shortcut,
    // a file outside app data, or an incomplete/ambiguous name search.
    fn locate(&self) -> Result<Option<Metadata>, String> {
        self.verify()?;
        let mut url = Url::parse(FILES).map_err(|_| INVALID)?;
        url.query_pairs_mut().extend_pairs([
            ("spaces", "appDataFolder"),
            ("fields", "nextPageToken,incompleteSearch,files(id,name,spaces,mimeType,trashed,version,size)"),
            ("q", "trashed = false and name = 'sync_manifest.json'"),
            ("pageSize", "2"),
        ]);
        let (status, data) =
            service_http::send_bytes("GET", url.as_str(), &[self.auth()], None, 32 * 1024)
                .map_err(transport)?;
        self.verify()?;
        require(status, false)?;
        let mut page: Page = serde_json::from_slice(&data).map_err(|_| INVALID)?;
        if page.files.len() > 1
            || page.incomplete_search == Some(true)
            || page.next_page_token.is_some_and(|s| !s.is_empty())
        {
            return Err(CONFLICT.into());
        }
        let Some(file) = page.files.pop() else {
            return Ok(None);
        };
        if !identifier(&file.id, 256)
            || file.name != NAME
            || file.trashed
            || file.spaces != ["appDataFolder"]
            || file.version.parse::<u64>().is_err()
            || !matches!(
                file.mime_type.as_str(),
                JSON | "application/octet-stream" | "text/plain"
            )
        {
            return Err(INVALID.into());
        }
        match file.size.parse::<usize>() {
            Ok(1..=MAX) => Ok(Some(file)),
            Ok(0) | Err(_) => Err(INVALID.into()),
            _ => Err(LIMIT.into()),
        }
    }

    pub(in crate::data) fn fetch(&mut self) -> Result<Option<Vec<u8>>, String> {
        *self.ticket.get_mut().map_err(|_| CONFLICT)? = None;
        let Some(file) = self.locate()? else {
            *self.ticket.get_mut().map_err(|_| CONFLICT)? = Some(Ticket::Create);
            return Ok(None);
        };
        let url = format!("{FILES}/{}?alt=media", file.id);
        let (status, tag, data) =
            service_http::get_with_validator(&url, &[self.auth()], MAX).map_err(transport)?;
        self.verify()?;
        require(status, false)?;
        if self.locate()?.as_ref() != Some(&file) || file.size != data.len().to_string() {
            return Err(CONFLICT.into());
        }
        // Unversioned reads remain useful for pull-only sync; never downgrade to
        // a blind write or treat the metadata version as an HTTP precondition.
        if let Some(tag) = tag {
            *self.ticket.get_mut().map_err(|_| CONFLICT)? = Some(Ticket::Replace(file, tag));
        }
        Ok(Some(data))
    }

    fn create_session(&self, length: usize) -> Result<zeroize::Zeroizing<String>, String> {
        let metadata = serde_json::json!({"name":NAME,"parents":["appDataFolder"],"mimeType":JSON})
            .to_string();
        let size = metadata.len() as u64;
        let response = service_http::send(
            "POST",
            &format!("{CREATE}?uploadType=resumable&fields=id,version"),
            &[
                self.auth(),
                ("Content-Type", JSON),
                ("X-Upload-Content-Type", JSON),
                ("X-Upload-Content-Length", &length.to_string()),
            ],
            Some((Box::new(Cursor::new(metadata)), size)),
            4096,
        )
        .map_err(|_| UNCERTAIN)?;
        require(response.status, true)?;
        self.verify()?;
        session_url(response.location).map_err(|_| INVALID.into())
    }

    pub(in crate::data) fn save(&self, bytes: Vec<u8>) -> Result<(), String> {
        let ticket = self
            .ticket
            .lock()
            .map_err(|_| CONFLICT)?
            .take()
            .ok_or(CONFLICT)?;
        if bytes.is_empty() {
            return Err(INVALID.into());
        }
        if bytes.len() > MAX {
            return Err(LIMIT.into());
        }
        let length = bytes.len();
        let original = self.locate()?;
        let headers = [self.auth(), ("Content-Type", JSON)];
        let result = match ticket {
            Ticket::Replace(file, tag) if original.as_ref() == Some(&file) => {
                service_http::send_bytes(
                    "PATCH",
                    &format!("{CREATE}/{}?uploadType=media&fields=id,version", file.id),
                    &[headers[0], headers[1], ("If-Match", &tag)],
                    Some(bytes),
                    4096,
                )
            }
            Ticket::Create if original.is_none() => {
                // Drive names are not unique. Create a fresh file only, check again
                // before sending private bytes and detect competing creations below.
                let upload = self.create_session(length)?;
                if self.locate()?.is_some() {
                    return Err(CONFLICT.into());
                }
                service_http::send_bytes("PUT", &upload, &headers, Some(bytes), 4096)
            }
            _ => return Err(CONFLICT.into()),
        };
        let (status, response) = result.map_err(|_| UNCERTAIN)?;
        require(status, true)?;
        #[derive(Deserialize)]
        struct Written {
            id: String,
            version: String,
        }
        let written: Written = serde_json::from_slice(&response).map_err(|_| UNCERTAIN)?;
        let file = self.locate().map_err(|_| UNCERTAIN)?.ok_or(UNCERTAIN)?;
        if file.id != written.id
            || file.version != written.version
            || file.size != length.to_string()
            || original.is_some_and(|prior| prior.id != file.id || prior.version == file.version)
        {
            return Err(UNCERTAIN.into());
        }
        Ok(())
    }
}
