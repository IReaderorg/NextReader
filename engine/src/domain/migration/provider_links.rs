//! Reviewed edition identities are independent from a book's active download
//! source. An ID match is evidence to show, never permission to merge books.
use super::{ProviderDraft, ProviderEdition, ProviderExternalId, ProviderState};
use crate::domain::{hex_digest, linked};
use sha2::{Digest, Sha256};
use std::collections::HashSet;

pub(crate) const INVALID: &str = "migration.invalid";
pub(crate) const LIMIT: &str = "migration.limit";
pub(crate) const STALE: &str = "migration.stale";
pub(crate) const MAX_EDITIONS: usize = 32;
pub(crate) const MAX_PROFILE_BYTES: usize = 128 * 1024;
const MAX_ALIASES: usize = 8;
const MAX_IDS: usize = 8;

pub(crate) fn valid_key(key: &str) -> bool {
    key.len() == 64
        && key
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

pub(crate) fn fingerprint(tag: &[u8], value: &impl serde::Serialize) -> Result<String, String> {
    let encoded = serde_json::to_vec(value).map_err(|_| INVALID)?;
    Ok(hex_digest(
        &Sha256::new()
            .chain_update(tag)
            .chain_update(encoded)
            .finalize(),
    ))
}

fn clean(value: &str, max: usize) -> Result<&str, String> {
    if value.len() > max {
        return Err(LIMIT.into());
    }
    if value.chars().any(char::is_control) {
        return Err(INVALID.into());
    }
    Ok(value.trim())
}

fn number(value: &str) -> Result<u64, String> {
    if !value.bytes().all(|b| b.is_ascii_digit()) {
        return Err(INVALID.into());
    }
    value
        .parse()
        .ok()
        .filter(|n| *n != 0)
        .ok_or_else(|| INVALID.into())
}

// ISBN-10 and its 978-prefixed ISBN-13 must resolve the same edition. Reject
// bad checksums rather than turning a single mistyped digit into a match.
fn isbn(value: &str) -> Result<String, String> {
    let compact = value.replace([' ', '-'], "").to_ascii_uppercase();
    let mut digits = match compact.len() {
        10 => {
            let mut sum = 0u32;
            for (i, digit) in compact.bytes().enumerate() {
                let n = match digit {
                    b'X' if i == 9 => 10,
                    b'0'..=b'9' => u32::from(digit - b'0'),
                    _ => return Err(INVALID.into()),
                };
                sum += (10 - i as u32) * n;
            }
            if !sum.is_multiple_of(11) {
                return Err(INVALID.into());
            }
            format!("978{}", &compact[..9])
        }
        13 if (compact.starts_with("978") || compact.starts_with("979"))
            && compact.bytes().all(|b| b.is_ascii_digit()) =>
        {
            compact[..12].to_owned()
        }
        _ => return Err(INVALID.into()),
    };
    let sum: u32 = digits
        .bytes()
        .enumerate()
        .map(|(i, b)| u32::from(b - b'0') * if i % 2 == 0 { 1 } else { 3 })
        .sum();
    digits.push(char::from(b'0' + ((10 - sum % 10) % 10) as u8));
    if compact.len() == 13 && compact != digits {
        return Err(INVALID.into());
    }
    Ok(digits)
}

pub(crate) fn external(scheme: &str, value: &str) -> Result<ProviderExternalId, String> {
    let mut scheme = clean(scheme, 32)?.to_ascii_lowercase();
    let value = clean(value, 64)?;
    if scheme == "myanimelist" {
        scheme = "mal".into();
    }
    let value = match scheme.as_str() {
        "isbn" => isbn(value)?,
        "anilist" | "mal" | "tmdb" => number(value)?.to_string(),
        "imdb" => {
            let raw = value.to_ascii_lowercase();
            let id = number(raw.strip_prefix("tt").ok_or(INVALID)?)?;
            format!("tt{id:07}")
        }
        _ => return Err(INVALID.into()),
    };
    Ok(ProviderExternalId { scheme, value })
}

fn canonical_url(value: &str) -> Result<String, String> {
    let url = linked::parse_url(clean(value, 4096)?).map_err(|_| INVALID)?;
    // Identity links are portable. Never retain signed delivery URLs or
    // authentication parameters in a provider review or a backup.
    if url.query_pairs().any(|(key, _)| {
        matches!(
            key.to_ascii_lowercase().as_str(),
            "token"
                | "access_token"
                | "api_key"
                | "apikey"
                | "signature"
                | "password"
                | "authorization"
                | "sessionid"
                | "x-amz-signature"
                | "x-goog-signature"
        )
    }) {
        return Err(INVALID.into());
    }
    Ok(url.into())
}

fn normalize(edition: &mut ProviderEdition) -> Result<(), String> {
    if edition.aliases.len() > MAX_ALIASES || edition.external_ids.len() > MAX_IDS {
        return Err(LIMIT.into());
    }
    edition.title = clean(&edition.title, 512)?.to_owned();
    edition.kind = clean(&edition.kind, 32)?.to_ascii_lowercase();
    edition.language = clean(&edition.language, 35)?
        .replace('_', "-")
        .to_ascii_lowercase();
    edition.translation_group = clean(&edition.translation_group, 128)?.to_owned();
    if edition.title.is_empty()
        || !edition.kind.starts_with(|c: char| c.is_ascii_lowercase())
        || !edition
            .kind
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
        || !edition.language.is_empty()
            && edition
                .language
                .split('-')
                .enumerate()
                .any(|(index, part)| {
                    !(1..=8).contains(&part.len())
                        || !part
                            .bytes()
                            .all(|b| b.is_ascii_alphabetic() || index != 0 && b.is_ascii_digit())
                })
    {
        return Err(INVALID.into());
    }
    match (
        &mut edition.source_id,
        &mut edition.book_url,
        edition.local_book_id,
    ) {
        (Some(source), Some(url), None) => {
            linked::validate_source_id(source).map_err(|_| INVALID)?;
            *url = canonical_url(url)?;
            for alias in &mut edition.aliases {
                *alias = canonical_url(alias)?;
            }
        }
        (None, None, Some(id)) if id > 0 && edition.aliases.is_empty() => {}
        _ => return Err(INVALID.into()),
    }
    let mut ids = HashSet::new();
    for id in &mut edition.external_ids {
        *id = external(&id.scheme, &id.value)?;
        if !ids.insert(id.clone()) {
            return Err(INVALID.into());
        }
    }
    Ok(())
}

pub(crate) fn proposed(
    current: &ProviderState,
    draft: ProviderDraft,
) -> Result<ProviderState, String> {
    if draft.book_id != current.book_id || draft.revision != current.revision {
        return Err(STALE.into());
    }
    if draft.editions.len() > MAX_EDITIONS {
        return Err(LIMIT.into());
    }
    let mut editions = draft.editions;
    let mut keys = HashSet::new();
    let mut preferred = HashSet::new();
    let mut local = HashSet::new();
    let mut urls = HashSet::new();
    for edition in &mut editions {
        normalize(edition)?;
        if edition.key.is_empty() {
            edition.key = fingerprint(
                b"nextreader/provider-edition/v1\0",
                &(
                    &current.work_key,
                    current.revision,
                    &edition.source_id,
                    &edition.book_url,
                    edition.local_book_id,
                ),
            )?;
        } else if !valid_key(&edition.key)
            || !current.editions.iter().any(|old| old.key == edition.key)
        {
            return Err(INVALID.into());
        }
        if !keys.insert(edition.key.clone())
            || edition.preferred
                && !preferred.insert((
                    edition.kind.clone(),
                    edition.language.clone(),
                    edition.translation_group.to_lowercase(),
                ))
            || edition.local_book_id.is_some_and(|id| !local.insert(id))
        {
            return Err(INVALID.into());
        }
        if let Some(source) = &edition.source_id {
            for url in edition.book_url.iter().chain(&edition.aliases) {
                if !urls.insert((source.clone(), url.clone())) {
                    return Err(INVALID.into());
                }
            }
        }
    }
    let state = ProviderState {
        book_id: current.book_id,
        work_key: current.work_key.clone(),
        revision: current.revision,
        editions,
    };
    // Reserve room for every remapped u32 in a portable restore, as well as
    // the next review revision. A valid profile must fit on either device.
    let spare = |id: u32| 10 - id.to_string().len();
    let remap = spare(state.book_id)
        + spare(state.revision)
        + state
            .editions
            .iter()
            .filter_map(|e| e.local_book_id)
            .map(spare)
            .sum::<usize>();
    if serde_json::to_vec(&state).map_err(|_| INVALID)?.len() + remap > MAX_PROFILE_BYTES {
        return Err(LIMIT.into());
    }
    Ok(state)
}

/// Storage and portable archives must already contain canonical identities.
/// Rebuilding lookup rows from these records never consults a provider.
pub(crate) fn validate_stored(state: &ProviderState) -> Result<(), String> {
    if state.book_id == 0
        || state.revision == 0
        || !valid_key(&state.work_key)
        || state.editions.len() > MAX_EDITIONS
    {
        return Err(INVALID.into());
    }
    let draft = ProviderDraft {
        book_id: state.book_id,
        revision: state.revision,
        editions: state.editions.clone(),
    };
    if proposed(state, draft)? != *state {
        return Err(INVALID.into());
    }
    Ok(())
}
