//! Installation metadata and extractor routing. A requirement never authorizes a download,
//! access to another package's session or a change to an existing grant.
use crate::{
    content::{Response, Track, rows, valid_extractor_key},
    policy::{NetworkPolicy, validate_public_https_url},
    repository::{is_valid_sha256, is_valid_source_id},
};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub mod choices;

pub const ID: &str = "source.dependencies";
pub const VERSION: u32 = 1;
pub const MAX_REPLY_BYTES: usize = 16 * 1024;
const MAX_REQUIREMENTS: usize = 16;
/// Per selected track. Page counts and operation time remain bounded separately.
/// Real relay chains (listing → link page → file host → mirror → player)
/// regularly need more than four hops, so trusted installs get eight.
pub const MAX_EXTRACTORS: usize = 8;
/// Extractor handles in one choices menu. Download listings commonly offer
/// one handle per quality and per mirror, which exceeded the old 16.
pub const MAX_MENU_HANDLES: usize = 64;
/// All tracks in one choices menu, including direct files and captions.
pub const MAX_MENU_TRACKS: usize = 256;
const INVALID: &str = "source.invalid_response";

/// No URL, query, credentials or origin grants may travel with a lookup.
/// The extra slash makes a hostname selector unambiguous even for an old
/// package whose exact ID was "host".
pub enum ExtractorTarget<'a> {
    Id(&'a str),
    Origin(String),
}

pub fn extractor_reference(value: &str) -> Result<(ExtractorTarget<'_>, &str), String> {
    if value.len() > 256 {
        return Err(INVALID.into());
    }
    let (id, suffix) = value
        .strip_prefix("extract/")
        .and_then(|s| s.split_once('/'))
        .ok_or(INVALID)?;
    let (target, key) = if let ("host", Some((host, key))) = (id, suffix.split_once('/')) {
        let origin = format!("https://{host}");
        let url = validate_public_https_url(&origin).map_err(|_| INVALID)?;
        if NetworkPolicy::reviewable_origin(&url).map_err(|_| INVALID)? != origin {
            return Err(INVALID.into());
        }
        (ExtractorTarget::Origin(origin), key)
    } else if is_valid_source_id(id) && !matches!(id, "." | "..") {
        (ExtractorTarget::Id(id), suffix)
    } else {
        return Err(INVALID.into());
    };
    if !valid_extractor_key(key) {
        return Err(INVALID.into());
    }
    Ok((target, key))
}

/// ABI 1 catalogs could already select an extractor by ID. Only new
/// hostname dispatch and resolver-to-resolver forwarding need this opt-in.
pub(crate) fn require_routing(
    reply: &Response,
    lookup: crate::content::Lookup,
    enabled: bool,
) -> Result<(), String> {
    if enabled {
        return Ok(());
    }
    let selected = lookup.provider() || lookup.selected_extractor();
    for handle in reply
        .work
        .parts
        .iter()
        .flat_map(|p| &p.segments)
        .filter(|s| matches!(s.kind.as_str(), "audio" | "video"))
        .flat_map(|s| &s.tracks)
        .filter_map(|t| t.deferred_key.as_deref())
    {
        if selected
            || handle
                .strip_prefix("extract/host/")
                .is_some_and(|s| s.contains('/'))
        {
            // Unsupported means the caller may try a legacy media path.
            // Emitting an unnegotiated route is an invalid guest response.
            return Err(INVALID.into());
        }
    }
    Ok(())
}

/// A choices reply is one bounded menu for a single selected part. This
/// never selects an extractor or authorizes a request. A single forwarding
/// track retains its original ABI 1 behavior even on a choices-capable host.
pub fn extractor_menu(reply: &Response, first: bool) -> Result<bool, String> {
    let parts = &reply.work.parts;
    let mut tracks = 0usize;
    let mut handles = 0usize;
    let mut invalid_direct = false;
    for segment in parts.iter().flat_map(|part| &part.segments) {
        for track in &segment.tracks {
            tracks += 1;
            if track.deferred_key.is_none() && track.url.as_deref().is_none_or(str::is_empty) {
                invalid_direct = true;
            }
            if let Some(handle) = track.deferred_key.as_deref() {
                handles += 1;
                if !first
                    || handles > MAX_MENU_HANDLES
                    || track.url.is_some()
                    || !matches!(track.kind.as_str(), "video" | "audio")
                    || track.kind != segment.kind
                    || extractor_reference(handle).is_err()
                {
                    return Err("source.permission".into());
                }
            }
        }
    }
    if handles == 0 {
        return Ok(false);
    }
    let [part] = parts.as_slice() else {
        return Err(INVALID.into());
    };
    if reply.next_cursor.is_some()
        || invalid_direct
        || tracks > MAX_MENU_TRACKS
        || !(1..=3).contains(&part.segments.len())
        || part.segments.iter().any(|s| {
            !matches!(s.kind.as_str(), "audio" | "video")
                || !s.tracks.iter().any(|t| t.kind == s.kind)
                || s.tracks
                    .iter()
                    .any(|t| t.kind != s.kind && t.kind != "subtitle")
        })
    {
        return Err(INVALID.into());
    }
    // Reopened discovery must still identify each branch independently.
    // A duplicate is ambiguous even when one of the tracks has expired.
    let mut keys = HashSet::from([part.key.as_str()]);
    for segment in &part.segments {
        if !keys.insert(&segment.key)
            || segment
                .tracks
                .iter()
                .any(|t| t.key.is_empty() || !keys.insert(&t.key))
        {
            return Err(INVALID.into());
        }
    }
    Ok(tracks > 1)
}

/// A legacy redirect replaces one entire response. Multi-choice replies
/// require separate negotiation and selection before any onward request.
pub fn delegation(reply: &Response, first: bool) -> Result<Option<&Track>, String> {
    const DENIED: &str = "source.permission";
    let parts = &reply.work.parts;
    if !parts
        .iter()
        .flat_map(|p| &p.segments)
        .flat_map(|s| &s.tracks)
        .any(|t| t.deferred_key.is_some())
    {
        return Ok(None);
    }
    if first
        && reply.next_cursor.is_none()
        && let [part] = parts.as_slice()
        && let [segment] = part.segments.as_slice()
        && let [track] = segment.tracks.as_slice()
        && matches!(track.kind.as_str(), "video" | "audio")
        && track.kind == segment.kind
        && track.url.is_none()
        && let Some(handle) = &track.deferred_key
        && extractor_reference(handle).is_ok()
    {
        return Ok(Some(track));
    }
    Err(DENIED.into())
}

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

#[cfg(test)]
mod tests;
