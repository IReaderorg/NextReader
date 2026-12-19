use super::{LIMIT, UNAVAILABLE};
use crate::domain::diagnostics::SourceDiagnostics;
use nextreader_source_host::{
    policy::{is_public_ip, validate_public_https_url},
    repository::{SourceInstaller, is_valid_source_id},
};
use url::{Host, Url};

const INVALID: &str = "diagnostics.invalidSource";
const REGISTRY_BYTES: u64 = 4 * 1024 * 1024;
const MAX_ORIGINS: usize = 32;

/// Only a public HTTPS origin may leave the service. In particular do not
/// build a display URL by trimming a path off an untrusted string.
fn public_origin(raw: &str) -> Option<String> {
    if raw.len() > 4096 || raw.contains('\\') || raw.chars().any(char::is_control) {
        return None;
    }
    let url = Url::parse(raw).ok()?;
    if url.scheme() != "https" {
        return None;
    }
    match url.host()? {
        Host::Domain(host) => {
            let name = host.trim_end_matches('.');
            if !name.contains('.')
                || name.len() > 253
                || name.split('.').any(|label| {
                    label.is_empty()
                        || label.len() > 63
                        || !label
                            .bytes()
                            .all(|c| c.is_ascii_alphanumeric() || c == b'-')
                })
            {
                return None;
            }
        }
        Host::Ipv4(ip) if !is_public_ip(ip.into()) => return None,
        Host::Ipv6(ip) if !is_public_ip(ip.into()) => return None,
        _ => {}
    }
    let origin = url.origin().ascii_serialization();
    validate_public_https_url(&origin).ok()?;
    Some(origin)
}

fn origins(values: &[String]) -> Result<Vec<String>, String> {
    if values.len() > MAX_ORIGINS {
        return Err(LIMIT.into());
    }
    let mut result = Vec::new();
    for origin in values.iter().filter_map(|s| public_origin(s)) {
        if !result.contains(&origin) {
            result.push(origin);
        }
    }
    Ok(result)
}

fn language(value: &str) -> bool {
    // Keep only a language code, optional script and optional region.
    // Locale variants and arbitrary private-use subtags stay on the device.
    if value.len() > 12 {
        return false;
    }
    let letters = |s: &str| s.bytes().all(|c| c.is_ascii_alphabetic());
    let mut tags = value.split(['-', '_']).peekable();
    if !tags
        .next()
        .is_some_and(|s| (2..=3).contains(&s.len()) && letters(s))
    {
        return false;
    }
    tags.next_if(|s| s.len() == 4 && letters(s));
    tags.next_if(|s| {
        (s.len() == 2 && letters(s)) || (s.len() == 3 && s.bytes().all(|c| c.is_ascii_digit()))
    });
    tags.next().is_none()
}

pub fn source_diagnostics(dir: &str, source_id: String) -> Result<SourceDiagnostics, String> {
    if !is_valid_source_id(&source_id) {
        return Err(INVALID.into());
    }
    let source = SourceInstaller::new(dir)
        .installed_source_bounded(&source_id, REGISTRY_BYTES)
        .map_err(|error| {
            if error == "registry.limit" {
                LIMIT
            } else {
                UNAVAILABLE
            }
        })?
        .ok_or(INVALID)?;
    Ok(SourceDiagnostics {
        id: source.id,
        version: source.version,
        language: if language(&source.lang) {
            source.lang
        } else {
            String::new()
        },
        enabled: source.enabled,
        sha256: if source.sha256.len() == 64 && source.sha256.bytes().all(|c| c.is_ascii_hexdigit())
        {
            source.sha256
        } else {
            String::new()
        },
        base_origin: source
            .approved_origins
            .first()
            .and_then(|s| public_origin(s)),
        repository_origin: source.repository_url.as_deref().and_then(public_origin),
        local_install: source.repository_url.is_none(),
        approved_origins: origins(&source.approved_origins)?,
        cover_origins: origins(&source.cover_origins)?,
    })
}
