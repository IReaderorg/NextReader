//! Optional media negotiation. Reviewing a descriptor never resolves DNS,
//! opens a player, fetches content, or grants permission for a later request.
use crate::capabilities::{self, Capability, Negotiation};
use crate::policy::{NetworkPolicy, validate_public_https_url};
use nextreader_source_sdk::media::{Advertisement, Part, Request, Response, VERSION, VideoChoice};
use nextreader_source_sdk::page::{self, Action};
use nextreader_source_sdk::protocol::{SourceManifest, SourceResponse};
use serde::de::{MapAccess, Visitor, value::MapAccessDeserializer};
use serde::{Deserialize, Deserializer};
use std::collections::HashSet;
use std::time::{SystemTime, UNIX_EPOCH};

mod source_types;
pub use source_types::{PackageTypes, SourceTypes};

const MAX_ENRICHED_MANIFEST: usize = 64 * 1024;
pub(crate) const MAX_REPLY_BYTES: usize = 256 * 1024;
const INVALID: &str = "media.invalid";
pub(crate) const LIMIT: &str = "media.limit";
const UNSUPPORTED: &str = "media.unsupported";
const PERMISSION: &str = "media.permission";
const EXPIRED: &str = "media.expired";

#[derive(Clone, Debug, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ManifestReview {
    pub manifest: SourceManifest,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub media: Option<Advertisement>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub page_actions: Vec<Action>,
}

#[derive(Deserialize)]
struct Header {
    #[serde(default, deserialize_with = "declared")]
    extensions: Option<Extensions>,
}

#[derive(Default, Deserialize)]
pub(crate) struct Extensions {
    #[serde(default, deserialize_with = "declared")]
    media: Option<Advertisement>,
    #[serde(default, deserialize_with = "declared")]
    page: Option<PageDeclaration>,
    #[serde(default, rename = "capabilities", deserialize_with = "present")]
    has_capabilities: bool,
    #[serde(skip)]
    negotiated: Negotiation,
}

// Keep the legacy manifest path unchanged. Only declarations requesting
// negotiation need a typed pass with capability-specific validation errors.
fn present<'de, D: Deserializer<'de>>(d: D) -> Result<bool, D::Error> {
    serde::de::IgnoredAny::deserialize(d)?;
    Ok(true)
}

fn negotiate(bytes: &[u8]) -> Result<Negotiation, String> {
    #[derive(Deserialize)]
    struct Envelope {
        extensions: Requested,
    }
    #[derive(Deserialize)]
    struct Requested {
        capabilities: Vec<Entry>,
    }
    #[derive(Deserialize)]
    struct Entry(#[serde(deserialize_with = "object")] Capability);
    let envelope: Envelope = serde_json::from_slice(bytes).map_err(|_| capabilities::INVALID)?;
    capabilities::negotiate(
        envelope
            .extensions
            .capabilities
            .into_iter()
            .map(|row| row.0),
    )
}

#[derive(Deserialize)]
struct PageDeclaration {
    version: u32,
    actions: Vec<String>,
}

// Absent fields are legacy. A present field must be an object, never null or
// a positional array. Decode directly from the stream to reject repeated keys.
fn declared<'de, T: Deserialize<'de>, D: Deserializer<'de>>(d: D) -> Result<Option<T>, D::Error> {
    object(d).map(Some)
}

pub(crate) fn object<'de, T: Deserialize<'de>, D: Deserializer<'de>>(d: D) -> Result<T, D::Error> {
    struct Object<T>(std::marker::PhantomData<T>);
    impl<'de, T: Deserialize<'de>> Visitor<'de> for Object<T> {
        type Value = T;
        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("object")
        }
        fn visit_map<A: MapAccess<'de>>(self, map: A) -> Result<T, A::Error> {
            T::deserialize(MapAccessDeserializer::new(map))
        }
    }
    d.deserialize_map(Object(std::marker::PhantomData))
}

pub fn decode_manifest(bytes: &[u8]) -> Result<ManifestReview, String> {
    decode_contract(bytes).map(|(review, _)| review)
}

pub(crate) fn decode_contract(bytes: &[u8]) -> Result<(ManifestReview, Negotiation), String> {
    let Extensions {
        media,
        page,
        negotiated,
        ..
    } = extensions(bytes)?;
    if negotiated.extractor_only() && (page.is_some() || media.is_some()) {
        return Err(capabilities::INCOMPATIBLE.into());
    }
    let page_actions = page
        .into_iter()
        .filter(|ad| ad.version == page::VERSION)
        .flat_map(|ad| ad.actions)
        .filter_map(|s| match s.as_str() {
            "book_details" => Some(Action::BookDetails),
            "chapters" => Some(Action::Chapters),
            _ => None,
        })
        .collect();
    match serde_json::from_slice::<SourceResponse>(bytes).map_err(|_| INVALID)? {
        SourceResponse::Manifest { manifest }
            if negotiated.extractor_only() && manifest.supports_latest =>
        {
            Err(capabilities::INCOMPATIBLE.into())
        }
        SourceResponse::Manifest { manifest } => Ok((
            ManifestReview {
                manifest,
                media,
                page_actions,
            },
            negotiated,
        )),
        SourceResponse::Error { message } => {
            Err(crate::runtime::guest_code_or(&message, INVALID).into())
        }
        _ => Err(INVALID.into()),
    }
}

/// Keep the full v1 budget for legacy replies. Reject oversized enriched
/// replies before allocating collections of declared tokens.
pub(crate) fn extensions(bytes: &[u8]) -> Result<Extensions, String> {
    if bytes.len() > crate::runtime::MAX_GUEST_PAYLOAD {
        return Err(LIMIT.into());
    }
    let mut declarations = if bytes.len() > MAX_ENRICHED_MANIFEST {
        #[derive(Deserialize)]
        struct Legacy {
            #[serde(default, rename = "extensions", deserialize_with = "reject")]
            _extensions: (),
        }
        fn reject<'de, D: Deserializer<'de>>(_: D) -> Result<(), D::Error> {
            Err(serde::de::Error::custom("extension too large"))
        }
        serde_json::from_slice::<Legacy>(bytes).map_err(|_| LIMIT)?;
        Extensions::default()
    } else {
        let header: Header = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        header.extensions.unwrap_or_default()
    };
    if declarations.has_capabilities {
        declarations.negotiated = negotiate(bytes)?;
    }
    if let Some(page) = &declarations.page
        && (page.version == 0 || !tokens(&page.actions))
    {
        return Err("page.invalid".into());
    }
    if let Some(ad) = &declarations.media {
        if ad.version == 0 || !tokens(&ad.kinds) || !tokens(&ad.capabilities) {
            return Err(INVALID.into());
        }
        if ad.required
            && (ad.version != VERSION
                || ad.kinds.iter().any(|kind| !supports(ad, kind))
                || ad
                    .capabilities
                    .iter()
                    .any(|cap| !matches!(cap.as_str(), "text" | "images" | "video")))
        {
            return Err(UNSUPPORTED.into());
        }
    }
    Ok(declarations)
}

fn tokens(tokens: &[String]) -> bool {
    let mut seen = HashSet::new();
    (1..=16).contains(&tokens.len())
        && tokens.iter().all(|token| {
            (1..=64).contains(&token.len())
                && token.bytes().all(|c| {
                    c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, b'-' | b'_' | b'.')
                })
                && seen.insert(token)
        })
}

/// Unknown optional identifiers are retained but cannot enable an operation.
pub fn supports(ad: &Advertisement, kind: &str) -> bool {
    let capability = match kind {
        "novel" => "text",
        "manga" | "manhua" => "images",
        "movie" | "serial" => "video",
        _ => return false,
    };
    ad.version == VERSION
        && ad.kinds.iter().any(|x| x == kind)
        && ad.capabilities.iter().any(|x| x == capability)
}

pub(crate) fn label(value: &str, limit: usize) -> bool {
    value.len() <= limit && !value.trim().is_empty() && !value.contains(char::is_control)
}

pub(crate) fn identity(value: &str) -> bool {
    label(value, 256)
        && value.trim() == value
        && !value.contains(['?', '#', '\\'])
        && !value.contains("://")
}

pub(crate) fn resolve(
    advertisement: Option<&Advertisement>,
    request: &Request,
    policy: &NetworkPolicy,
    call: impl FnOnce() -> Result<Vec<u8>, String>,
) -> Result<Response, String> {
    let ad = advertisement
        .filter(|ad| supports(ad, &request.media_kind))
        .ok_or(UNSUPPORTED)?;
    if !identity(&request.work_key) {
        return Err(INVALID.into());
    }
    let bytes = call()?;
    if bytes.len() > MAX_REPLY_BYTES {
        return Err(LIMIT.into());
    }
    #[derive(Deserialize)]
    struct Descriptor(#[serde(deserialize_with = "object")] Response);
    let Descriptor(response) = serde_json::from_slice(&bytes).map_err(|_| {
        match serde_json::from_slice::<SourceResponse>(&bytes) {
            Ok(SourceResponse::Error { message }) => {
                crate::runtime::guest_code_or(&message, INVALID)
            }
            _ => INVALID,
        }
    })?;
    if response.version != VERSION
        || response.work_key != request.work_key
        || response.media_kind != request.media_kind
        || response.items.is_empty()
    {
        return Err(INVALID.into());
    }
    if response.items.len() > 128 {
        return Err(LIMIT.into());
    }
    let kind = response.media_kind.as_str();
    if kind == "movie" && response.items.len() != 1 {
        return Err(INVALID.into());
    }
    let mut keys = HashSet::new();
    let mut episodes = HashSet::new();
    let mut parts = 0;
    for item in &response.items {
        if !identity(&item.key)
            || !keys.insert(&item.key)
            || !label(&item.title, 512)
            || item.parts.is_empty()
        {
            return Err(INVALID.into());
        }
        parts += item.parts.len();
        if parts > 512 {
            return Err(LIMIT.into());
        }
        if kind == "serial" {
            let season = item.season.unwrap_or(1);
            let episode = item.episode.ok_or(INVALID)?;
            if season == 0 || episode == 0 || !episodes.insert((season, episode)) {
                return Err(INVALID.into());
            }
        } else if item.season.is_some() || item.episode.is_some() {
            return Err(INVALID.into());
        }
        let mut part_keys = HashSet::new();
        let mut has_text = false;
        for part in &item.parts {
            let key = match part {
                Part::Text { key, text } if kind == "novel" && !text.trim().is_empty() => {
                    has_text = true;
                    key
                }
                Part::Image { key, url, alt } if matches!(kind, "novel" | "manga" | "manhua") => {
                    if !ad.capabilities.iter().any(|cap| cap == "images") {
                        return Err(UNSUPPORTED.into());
                    }
                    if alt.as_ref().is_some_and(|s| s.len() > 1024) {
                        return Err(LIMIT.into());
                    }
                    check_link(policy, url)?;
                    key
                }
                Part::Video { key, choices }
                    if matches!(kind, "movie" | "serial")
                        && item.parts.len() == 1
                        && item.direction.is_none() =>
                {
                    check_video(policy, choices)?;
                    key
                }
                _ => return Err(INVALID.into()),
            };
            if !identity(key) || !part_keys.insert(key) {
                return Err(INVALID.into());
            }
        }
        if kind == "novel" && !has_text {
            return Err(INVALID.into());
        }
    }
    Ok(response)
}

fn check_link(policy: &NetworkPolicy, url: &str) -> Result<(), String> {
    if url.contains('\\')
        || url.contains(char::is_whitespace)
        || url.contains(char::is_control)
        || validate_public_https_url(url).is_err()
        || policy.validate_cached_response(url, "").is_err()
    {
        return Err(PERMISSION.into());
    }
    Ok(())
}

fn check_video(policy: &NetworkPolicy, choices: &[VideoChoice]) -> Result<(), String> {
    if choices.is_empty() {
        return Err(INVALID.into());
    }
    if choices.len() > 8 {
        return Err(LIMIT.into());
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| EXPIRED)?
        .as_secs();
    for choice in choices {
        if !label(&choice.quality, 64) {
            return Err(INVALID.into());
        }
        if choice.expires_at.is_some_and(|expiry| expiry <= now) {
            return Err(EXPIRED.into());
        }
        check_link(policy, &choice.url)?;
        if choice.subtitles.len() > 8 {
            return Err(LIMIT.into());
        }
        for subtitle in &choice.subtitles {
            if !label(&subtitle.language, 64) {
                return Err(INVALID.into());
            }
            check_link(policy, &subtitle.url)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
