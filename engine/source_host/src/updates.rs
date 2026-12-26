//! Optional, append-only chapter deltas. A seed is taken *before* fetching
//! the complete snapshot so a concurrent publication cannot slip between them.
use crate::{
    content::{rows, share_path},
    policy::{NetworkPolicy, validate_public_https_url},
    protocol::ChapterItem,
};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub const ID: &str = "source.updates";
pub const VERSION: u32 = 1;
pub const MAX_ROWS: u32 = 256;
pub(crate) const MAX_REPLY_BYTES: usize = 512 * 1024;
const INVALID: &str = "source.invalid_response";
const PERMISSION: &str = "source.permission";

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Request {
    pub book_key: String,
    pub cursor: Option<String>,
    pub limit: u32,
}

#[derive(Serialize)]
pub struct Response {
    pub cursor: String,
    pub chapters: Vec<ChapterItem>,
    pub has_more: bool,
}

pub fn valid_cursor(value: &str) -> bool {
    (1..=256).contains(&value.len())
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-' | b'.' | b'~'))
}

fn public_path(raw: &str, policy: &NetworkPolicy) -> Result<url::Url, String> {
    let url = validate_public_https_url(raw).map_err(|_| PERMISSION)?;
    if url.as_str() != raw
        || url.query().is_some()
        || !share_path(url.path())
        || policy.validate_cached_response(raw, "").is_err()
    {
        return Err(PERMISSION.into());
    }
    Ok(url)
}

impl Request {
    pub fn validate(&self, policy: &NetworkPolicy) -> Result<(), String> {
        public_path(&self.book_key, policy)?;
        if !(1..=MAX_ROWS).contains(&self.limit)
            || self.cursor.as_deref().is_some_and(|s| !valid_cursor(s))
        {
            return Err("source.invalid".into());
        }
        Ok(())
    }
}

#[derive(Serialize)]
pub(crate) struct Command<'a> {
    op: &'static str,
    version: u32,
    #[serde(flatten)]
    request: &'a Request,
}

pub(crate) fn command(request: &Request) -> Result<Command<'_>, String> {
    if request.book_key.len() > 4096 || request.cursor.as_ref().is_some_and(|s| s.len() > 256) {
        return Err("source.limit".into());
    }
    Ok(Command {
        op: "updates",
        version: VERSION,
        request,
    })
}

// Reject unknown mutation fields, especially a tombstone passed as a normal
// chapter. ABI 1 chapter responses remain permissive outside this extension.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Row {
    key: String,
    title: String,
    number: Option<f32>,
    date_upload: Option<i64>,
}

#[derive(Deserialize)]
struct Changes(#[serde(deserialize_with = "rows::<_, _, 256>")] Vec<Row>);

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    kind: String,
    version: Option<u32>,
    cursor: Option<String>,
    chapters: Option<Changes>,
    has_more: Option<bool>,
    message: Option<String>,
}

pub(crate) fn checked_response(
    bytes: &[u8],
    request: &Request,
    policy: &NetworkPolicy,
) -> Result<Response, String> {
    if bytes.len() > MAX_REPLY_BYTES {
        return Err("source.limit".into());
    }
    #[derive(Deserialize)]
    struct Object(#[serde(deserialize_with = "crate::media::object")] Reply);
    let Object(reply) = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    if reply.kind == "error" {
        if reply.cursor.is_some() || reply.chapters.is_some() || reply.has_more.is_some() {
            return Err(INVALID.into());
        }
        return Err(crate::runtime::guest_code(reply.message.as_deref().ok_or(INVALID)?).into());
    }
    let cursor = reply.cursor.ok_or(INVALID)?;
    let has_more = reply.has_more.ok_or(INVALID)?;
    let Changes(rows) = reply.chapters.ok_or(INVALID)?;
    if reply.kind != "updates"
        || reply.version != Some(VERSION)
        || reply.message.is_some()
        || !valid_cursor(&cursor)
        || rows.len() > request.limit as usize
        || (has_more && rows.is_empty())
        || (!rows.is_empty() && request.cursor.as_ref().is_none_or(|old| old == &cursor))
    {
        return Err(INVALID.into());
    }
    let book = public_path(&request.book_key, policy)?;
    let mut keys = HashSet::with_capacity(rows.len());
    for row in &rows {
        if public_path(&row.key, policy)?.origin() != book.origin() {
            return Err(PERMISSION.into());
        }
        if !keys.insert(&row.key)
            || row.title.trim().is_empty()
            || row.title.len() > 2048
            || row.title.contains(char::is_control)
            || row.number.is_some_and(|n| !n.is_finite())
            || row.date_upload.is_some_and(|n| n <= 0)
        {
            return Err(INVALID.into());
        }
    }
    let chapters = rows
        .into_iter()
        .map(|row| ChapterItem {
            key: row.key,
            title: row.title,
            number: row.number,
            date_upload: row.date_upload,
        })
        .collect();
    Ok(Response {
        cursor,
        chapters,
        has_more,
    })
}
