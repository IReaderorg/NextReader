//! Installation metadata only. A requirement never authorizes a download,
//! access to another package's session or a change to an existing grant.
use crate::{
    content::rows,
    repository::{is_valid_sha256, is_valid_source_id},
};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub const ID: &str = "source.dependencies";
pub const VERSION: u32 = 1;
pub const MAX_REPLY_BYTES: usize = 16 * 1024;
const MAX_REQUIREMENTS: usize = 16;
const INVALID: &str = "source.invalid_response";

#[derive(Serialize, Deserialize, Clone, Debug, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Requirement {
    pub id: String,
    pub min_version: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub max_version: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
}

impl Requirement {
    fn valid(&self) -> bool {
        is_valid_source_id(&self.id)
            && self.min_version > 0
            && self.max_version.is_none_or(|max| max >= self.min_version)
            && self.sha256.as_deref().is_none_or(is_valid_sha256)
    }

    /// Resolve against an exact, case-sensitive package ID and a verified digest.
    pub fn accepts(&self, id: &str, version: u32, digest: &str) -> bool {
        self.id == id
            && self.valid()
            && version >= self.min_version
            && self.max_version.is_none_or(|max| version <= max)
            && self.sha256.as_deref().is_none_or(|pin| pin == digest)
    }
}

/// A missing declaration on a standalone release is represented by an empty list.
pub fn validate(owner: &str, items: &[Requirement]) -> Result<(), String> {
    if items.len() > MAX_REQUIREMENTS {
        return Err("source.limit".into());
    }
    let mut ids = HashSet::new();
    if !is_valid_source_id(owner)
        || items.iter().any(|item| {
            !item.valid()
                || item.id.eq_ignore_ascii_case(owner)
                || !ids.insert(item.id.to_ascii_lowercase())
        })
    {
        return Err(INVALID.into());
    }
    Ok(())
}

pub(crate) fn checked_response(bytes: &[u8], owner: &str) -> Result<Vec<Requirement>, String> {
    #[derive(Deserialize)]
    struct Object(#[serde(deserialize_with = "crate::media::object")] Reply);

    #[derive(Deserialize)]
    #[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
    enum Reply {
        Dependencies {
            version: u32,
            #[serde(deserialize_with = "rows::<_, _, MAX_REQUIREMENTS>")]
            requirements: Vec<Requirement>,
        },
        Error {
            message: String,
        },
    }

    if bytes.len() > MAX_REPLY_BYTES {
        return Err("source.limit".into());
    }
    let Object(reply) = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    match reply {
        Reply::Dependencies {
            version: VERSION,
            requirements,
        } if !requirements.is_empty() => {
            validate(owner, &requirements)?;
            Ok(requirements)
        }
        Reply::Error { message } => Err(crate::runtime::guest_code(&message).into()),
        _ => Err(INVALID.into()),
    }
}
