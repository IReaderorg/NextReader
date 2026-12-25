use super::{address, authorization, service_http};
use std::{cell::Cell, io::Cursor};
use zeroize::Zeroizing;

const FILE: &str = "/sync_manifest.json";
const LIMIT: usize = 8 * 1024 * 1024;
const INVALID: &str = "personal.invalid";
const CONFLICT: &str = "personal.conflict";

pub(in crate::data) fn manifest_url(folder: &str) -> Result<String, String> {
    let folder = address(folder).map_err(|_| INVALID)?;
    address(&format!("{}{FILE}", folder.trim_end_matches('/'))).map_err(|_| INVALID.into())
}

enum Condition {
    Missing,
    Present(String),
}

pub(in crate::data) struct ManifestClient {
    url: String,
    auth: Zeroizing<String>,
    condition: Cell<Option<Condition>>,
}

impl ManifestClient {
    pub(in crate::data) fn new(
        url: &str,
        username: &str,
        password: String,
    ) -> Result<Self, String> {
        let auth = authorization(username, password).map_err(|_| INVALID)?;
        let folder = url.strip_suffix(FILE).ok_or(INVALID)?;
        if manifest_url(folder)? != url {
            return Err(INVALID.into());
        }
        Ok(Self {
            url: url.into(),
            auth,
            condition: Cell::new(None),
        })
    }

    pub(in crate::data) fn fetch(&mut self) -> Result<Option<Vec<u8>>, String> {
        self.condition.set(None);
        let (status, tag, bytes) = service_http::get_with_validator(
            &self.url,
            &[
                ("Authorization", self.auth.as_str()),
                ("Cache-Control", "no-cache, no-store"),
                ("Accept-Encoding", "identity"),
            ],
            LIMIT,
        )
        .map_err(|error| match error.as_str() {
            "service.limit" => "personal.limit",
            "service.invalid" => INVALID,
            _ => "personal.network",
        })?;
        match status {
            200 if !bytes.is_empty() => {
                self.condition
                    .set(Some(Condition::Present(tag.ok_or(CONFLICT)?)));
                Ok(Some(bytes))
            }
            200 => Err(INVALID.into()),
            404 => {
                self.condition.set(Some(Condition::Missing));
                Ok(None)
            }
            401 | 403 => Err("personal.account".into()),
            409 | 412 | 423 => Err(CONFLICT.into()),
            _ => Err("personal.network".into()),
        }
    }

    pub(in crate::data) fn save(&self, bytes: Vec<u8>) -> Result<(), String> {
        if bytes.is_empty() {
            return Err(INVALID.into());
        }
        if bytes.len() > LIMIT {
            return Err("personal.limit".into());
        }
        // Consume before transmission. Even a timeout requires a fresh read.
        let condition = self.condition.take().ok_or(CONFLICT)?;
        let header = match &condition {
            Condition::Missing => ("If-None-Match", "*"),
            Condition::Present(tag) => ("If-Match", tag.as_str()),
        };
        let size = bytes.len() as u64;
        let response = service_http::send(
            "PUT",
            &self.url,
            &[
                ("Authorization", self.auth.as_str()),
                header,
                ("Content-Type", "application/json"),
            ],
            Some((Box::new(Cursor::new(bytes)), size)),
            16 * 1024,
        )
        .map_err(|_| "personal.uncertain")?;
        match (condition, response.status) {
            (Condition::Missing, 201) | (Condition::Present(_), 200 | 204) => Ok(()),
            (_, 401 | 403) => Err("personal.account".into()),
            (_, 404 | 409 | 412 | 423 | 428) => Err(CONFLICT.into()),
            (_, 413) => Err("personal.limit".into()),
            _ => Err("personal.uncertain".into()),
        }
    }
}
